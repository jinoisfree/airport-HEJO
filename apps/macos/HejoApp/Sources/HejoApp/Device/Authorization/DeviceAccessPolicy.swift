import CryptoKit
import Foundation
import HejoCore

@MainActor final class DeviceAccessPolicy: AccessPolicy {
    private struct Access: Codable {
        var generation = UUID()
        var grants: Set<Data> = []
    }

    private struct Pending {
        let generation: UUID
        let digest: Data
        let expiresAt: Double
    }

    private let account: String
    private let store: any DevicePolicyStore
    private let now: () -> Double
    private(set) var failed = false
    private var sessionGrants: [UUID: Set<Data>] = [:]
    private var pending: [String: Pending] = [:]
    private var closed: [String: Double] = [:]

    init(server: String, store: any DevicePolicyStore = DevicePolicyKeychain(),
         now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.account = Data(SHA256.hash(data: Data(server.utf8))).base64EncodedString()
        self.store = store
        self.now = now
        failed = server.isEmpty
    }

    var profiles: [String] { load().keys.sorted() }

    func enabled(_ profile: String) -> Bool { load()[profile] != nil }

    func grantCount(_ profile: String) -> Int {
        guard let access = load()[profile] else { return 0 }
        return access.grants.count + (sessionGrants[access.generation]?.count ?? 0)
    }

    func setEnabled(_ enabled: Bool, profile: String) {
        guard !profile.isEmpty else { return }
        var records = load()
        guard enabled != (records[profile] != nil) else { return }
        if let access = records[profile] { sessionGrants.removeValue(forKey: access.generation) }
        records[profile] = enabled ? Access() : nil
        save(records)
    }

    func revoke(_ profile: String) {
        var records = load()
        guard let access = records[profile] else { return }
        sessionGrants.removeValue(forKey: access.generation)
        records[profile] = Access()
        save(records)
    }

    func endSession() {
        sessionGrants.removeAll()
        for (id, item) in pending { closed[id] = item.expiresAt }
        pending.removeAll()
    }

    // 조회 시 원본을 묶는다. 자동 승인도 실행 직전 authorize(.once)를 거친다.
    func allows(_ request: DeviceRequest) -> Bool {
        let time = now()
        closed = closed.filter { $0.value > time }
        pending = pending.filter { $0.value.expiresAt > time }
        guard closed[request.id] == nil, request.expiresAt > time, request.expiresAt.isFinite,
              request.validTarget, let access = load()[request.profile],
              let digest = request.digest else { return false }
        if let prior = pending[request.id] {
            guard prior.generation == access.generation, prior.digest == digest else {
                pending.removeValue(forKey: request.id)
                closed[request.id] = max(prior.expiresAt, request.expiresAt)
                return false
            }
        } else {
            pending[request.id] = Pending(generation: access.generation, digest: digest, expiresAt: request.expiresAt)
        }
        return [DeviceDecision.session, .topic, .folder, .employee].contains { scope in
            guard let key = request.grant(scope, generation: access.generation) else { return false }
            return scope == .session ? sessionGrants[access.generation]?.contains(key) == true : access.grants.contains(key)
        }
    }

    func authorize(_ request: DeviceRequest, decision: DeviceDecision) -> Bool {
        guard let item = pending.removeValue(forKey: request.id) else { return false }
        closed[request.id] = item.expiresAt
        guard decision != .deny, request.digest == item.digest else { return false }
        var records = load()
        guard var access = records[request.profile], access.generation == item.generation,
              now() < item.expiresAt else { return false }
        if decision == .once { return true }
        guard let key = request.grant(decision, generation: access.generation) else { return false }
        if decision == .session {
            sessionGrants[access.generation, default: []].insert(key)
            return true
        }
        let previous = records
        access.grants.insert(key)
        records[request.profile] = access
        save(records)
        guard !failed else { return false }
        guard now() < item.expiresAt else {
            save(previous)
            return false
        }
        return true
    }

    private func load() -> [String: Access] {
        guard !failed else { return [:] }
        do {
            guard let data = try store.read(account: account) else { return [:] }
            return try JSONDecoder().decode([String: Access].self, from: data)
        } catch {
            failed = true
            endSession()
            return [:]
        }
    }

    private func save(_ records: [String: Access]) {
        guard !failed else { return }
        do {
            try store.write(JSONEncoder().encode(records), account: account)
        } catch {
            failed = true
            endSession()
        }
    }
}

private extension DeviceRequest {
    var validTarget: Bool {
        guard ![id, profile, topicID, deliveryID].contains(""),
              payload.values.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) && $0.unicodeScalars.count <= 4096 })
        else { return false }
        let keys = Set(payload.keys)
        let screen = location == "desktop" || location == "isolated"
        switch op {
        case "command":
            return location == "local" && keys == ["name"] && ["date", "uptime", "pwd"].contains(payload["name"] ?? "")
        case "read", "write":
            guard location == "local", keys == (op == "read" ? ["path"] : ["path", "text"]),
                  let path = payload["path"] else { return false }
            return path.components(separatedBy: "/").allSatisfy { !["", ".", ".."].contains($0) }
        case "observe": return screen && keys == ["app"]
        case "click": return screen && keys == ["app", "element"]
        case "type": return screen && keys == ["app", "element", "text"]
        default: return false
        }
    }

    var digest: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else { return nil }
        return Data(SHA256.hash(data: data))
    }

    // 저장소에는 요청의 경로·본문·인수와 주제 대신 범위별 지문만 남긴다.
    func grant(_ scope: DeviceDecision, generation: UUID) -> Data? {
        guard location == "local" else { return nil }
        var fields = [generation.uuidString, profile, location, scope.rawValue, op]
        switch scope {
        case .session: fields += [topicID, deliveryID]
        case .topic: fields.append(topicID)
        case .employee: break
        case .folder:
            guard op == "read", let path = payload["path"] else { return nil }
            fields += path.components(separatedBy: "/").dropLast()
        default: return nil
        }
        if scope != .folder {
            for (name, value) in payload.sorted(by: { $0.key < $1.key }) { fields += [name, value] }
        }
        guard let data = try? JSONEncoder().encode(fields) else { return nil }
        return Data(SHA256.hash(data: data))
    }
}

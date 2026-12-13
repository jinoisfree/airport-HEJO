import CryptoKit
import Foundation
import HejoCore
import os

enum StudioConsentError: Error { case unavailable, changed }

/// 서버의 consent.fingerprint와 동일한 필드만 사용한다. 인증 정보는 받지 않는다.
struct StudioConsentChange: Encodable {
    let profile, operation: String
    let body: Body

    struct Body: Encodable {
        let revision: Int
        var kind, name, version, action, service: String?
        var scopes: [String]?
    }

    func digest() throws -> String {
        guard profile.wholeMatch(of: /[a-z0-9][a-z0-9_-]{0,63}/) != nil,
              (0..<Int.max).contains(body.revision) else { throw StudioConsentError.changed }
        func valid(_ name: String) -> Bool { name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}/) != nil }
        if operation == "grants" {
            guard let name = body.name, valid(name), ["skill", "tool"].contains(body.kind ?? ""),
                  ["grant", "update", "rollback", "revoke"].contains(body.action ?? ""),
                  body.version?.wholeMatch(of: /[0-9]{1,12}(\.[0-9]{1,12}){2}/) != nil,
                  body.service == nil, body.scopes == nil else { throw StudioConsentError.changed }
        } else {
            guard let service = body.service, valid(service),
                  body.kind == nil, body.name == nil, body.action == nil, body.version == nil,
                  operation == (body.scopes == nil ? "disconnect" : "connections")
            else { throw StudioConsentError.changed }
            if let scopes = body.scopes {
                guard (1...256).contains(scopes.count), Set(scopes).count == scopes.count,
                      scopes.allSatisfy(valid) else { throw StudioConsentError.changed }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return SHA256.hash(data: try encoder.encode(self)).map { String(format: "%02x", $0) }.joined()
    }
}

/// 신원 검증을 마친 서버별 중계만 보유한다. 확인 창과 요청이 살아 있는 동안만 소비할 수 있다.
@MainActor
final class StudioConsentSession {
    let serverID: String
    private let now: () -> ContinuousClock.Instant
    private var pending: (digest: String, deadline: ContinuousClock.Instant, current: @MainActor () -> Bool)?
    private var consumed = false
    private var active = false
    private let endpoint: StudioConsentEndpoint?

    init(serverID: String, endpoint: StudioConsentEndpoint? = nil,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.serverID = serverID
        self.endpoint = endpoint
        self.now = now
    }

    func consume(serverID: String, digest: String) -> Bool {
        guard self.serverID == serverID, let pending, pending.digest == digest else { return false }
        self.pending = nil
        consumed = now() < pending.deadline && pending.current() && (endpoint?.stillTrusted() ?? true)
        return consumed
    }

    /// 서명과 프로세스를 대조한 로컬 중계가 길이 헤더를 제거한 뒤 호출한다.
    /// 서버 식별자는 연결에 묶인 값이다. 요청에서 선택할 수 없다.
    func reply(to data: Data, boundServerID: String) throws -> Data {
        guard data.count <= 1024, boundServerID == serverID,
              let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(request.keys) == ["version", "action", "id", "payload"],
              let version = request["version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
              version == 1, request["action"] as? String == "consume-consent",
              let id = request["id"] as? String, UUID(uuidString: id)?.uuidString.lowercased() == id,
              let payload = request["payload"] as? [String: String], payload.count == 1,
              let digest = payload["sha256"], digest.wholeMatch(of: /[a-f0-9]{64}/) != nil
        else { throw StudioConsentError.changed }
        let ok = consume(serverID: boundServerID, digest: digest)
        let result: Any = ok ? ["consumed": digest] as Any : NSNull()
        return try JSONSerialization.data(withJSONObject: ["id": id, "status": ok ? 200 : 403, "result": result])
    }

    func perform<T: Sendable>(_ change: StudioConsentChange, serverID: String,
                              current: @escaping @MainActor () -> Bool,
                              send: @MainActor () async throws -> T) async throws -> T {
        guard !active, self.serverID == serverID, !serverID.isEmpty, current(), !Task.isCancelled
        else { throw StudioConsentError.changed }
        let digest = try change.digest()
        let listener = try endpoint?.listen(session: self)
        defer { listener?.stop() }
        active = true
        defer { pending = nil; active = false; consumed = false }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            pending = (digest, now() + .seconds(30), { current() && !cancelled.withLock { $0 } })
            let response = try await send()
            guard consumed, current(), !Task.isCancelled, endpoint?.stillTrusted() ?? true else { throw StudioConsentError.changed }
            return response
        } onCancel: { cancelled.withLock { $0 = true } }
    }
}

extension AgentSettingsModel {
    private func confirmed<T: Sendable>(_ change: StudioConsentChange, serverID: String,
                                        isCurrent: @escaping @MainActor () -> Bool,
                                        send: @MainActor (PluginClient) async throws -> T) async throws -> T {
        guard let studioConsent else { throw StudioConsentError.unavailable }
        let initial = selection
        let current: @MainActor () -> Bool = { [weak self] in
            self?.selection == initial && self?.profile == change.profile && isCurrent()
        }
        guard current(), let client = await studioClient(), client.studioServerID == serverID
        else { throw StudioConsentError.changed }
        let result = try await studioConsent.perform(change, serverID: serverID, current: current) {
            try await send(client)
        }
        guard await studioClient()?.studioServerID == serverID, current() else { throw StudioConsentError.changed }
        return result
    }

    func confirmStudioGrant(profile: String, serverID: String, package: StudioPackage, action: String,
                            revision: Int, isCurrent: @escaping @MainActor () -> Bool) async throws -> StudioList<StudioGrant> {
        let change = StudioConsentChange(profile: profile, operation: "grants",
            body: .init(revision: revision, kind: package.kind, name: package.name, version: package.version, action: action))
        let result = try await confirmed(change, serverID: serverID, isCurrent: isCurrent) { client in
            try await client.changeStudioGrant(profile: profile, package: package, action: action, revision: revision)
        }
        let matches = result.items.filter { $0.kind == package.kind && $0.name == package.name }
        guard result.revision == revision + 1,
              action == "revoke" ? matches.isEmpty : matches.map(\.version) == [package.version]
        else { throw StudioConsentError.changed }
        return result
    }

    func confirmStudioConnection(profile: String, serverID: String, service: String, scopes: [String]?,
                                 revision: Int, isCurrent: @escaping @MainActor () -> Bool) async throws -> StudioList<StudioConnection> {
        let change = StudioConsentChange(profile: profile, operation: scopes == nil ? "disconnect" : "connections",
            body: .init(revision: revision, service: service, scopes: scopes))
        let result = try await confirmed(change, serverID: serverID, isCurrent: isCurrent) { client in
            try await client.changeStudioConnection(profile: profile, service: service, scopes: scopes, revision: revision)
        }
        let matches = result.items.filter { $0.service == service }
        guard result.revision == revision + 1, matches.count == (scopes == nil ? 0 : 1),
              matches.first?.scopes.sorted() == scopes?.sorted() else { throw StudioConsentError.changed }
        return result
    }
}

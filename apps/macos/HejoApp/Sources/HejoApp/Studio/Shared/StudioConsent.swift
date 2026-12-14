import CryptoKit
import Foundation
import HejoCore
import os

enum StudioConsentError: Error { case unavailable, changed }

/// 서버의 consent.fingerprint와 동일한 필드만 사용한다. 인증 정보는 받지 않는다.
/// 지문 원문은 {profile, operation, body}를 키 정렬·공백 없는 구분자·UTF-8로 만든 JSON이다.
struct StudioConsentChange: Encodable {
    let profile, operation: String
    let body: Body
    /// operation "push"의 본문. StudioPushConsent로만 만들 수 있다.
    private let push: PushBody?

    struct Body: Encodable {
        let revision: Int
        var kind, name, version, action, service: String?
        var scopes: [String]?
    }

    /// plugin studio/consent.py PUSH_FIELDS와 정확히 같은 10개 필드.
    private struct PushBody: Encodable {
        let jobID, requestID, approvalID, target, remote, branch, commit, base, checksSHA256: String
        let revision: Int
        enum CodingKeys: String, CodingKey {
            case jobID = "job_id", requestID = "request_id", approvalID = "approval_id", target, remote, branch
            case commit, base, checksSHA256 = "checks_sha256", revision
        }
    }

    init(profile: String, operation: String, body: Body) {
        self.profile = profile
        self.operation = operation
        self.body = body
        push = nil
    }

    private init(push consent: StudioPushConsent) {
        profile = consent.developer
        operation = "push"
        body = Body(revision: consent.revision)
        push = PushBody(jobID: consent.jobID, requestID: consent.requestID, approvalID: consent.approvalID,
                        target: consent.target, remote: consent.remote, branch: consent.branch,
                        commit: consent.commit, base: consent.base, checksSHA256: consent.checksSHA256,
                        revision: consent.revision)
    }

    /// 지문 값만 만든다. 일회 동의 등록은 StudioConsentSession.performPush로만 한다.
    static func push(_ consent: StudioPushConsent) -> Self { Self(push: consent) }

    private enum CodingKeys: String, CodingKey { case profile, operation, body }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(profile, forKey: .profile)
        try container.encode(operation, forKey: .operation)
        if let push { try container.encode(push, forKey: .body) } else { try container.encode(body, forKey: .body) }
    }

    private static func validPush(_ push: PushBody) -> Bool {
        func identifier(_ value: String) -> Bool { value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{0,127}/) != nil }
        func object(_ value: String) -> Bool { value.wholeMatch(of: /[a-f0-9]{40}|[a-f0-9]{64}/) != nil }
        // consent.py BRANCH: (?!.*\.\.)(?!.*//)[A-Za-z0-9][A-Za-z0-9._/-]{0,199}(?<![./])
        let branch = push.branch.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\/-]{0,199}/) != nil
            && !push.branch.contains("..") && !push.branch.contains("//")
            && !push.branch.hasSuffix(".") && !push.branch.hasSuffix("/")
        return identifier(push.jobID) && identifier(push.requestID) && identifier(push.approvalID)
            && ["tool", "skill", "public"].contains(push.target)
            && push.remote.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}/) != nil
            && branch && object(push.commit) && (push.base.isEmpty || object(push.base))
            && push.checksSHA256.wholeMatch(of: /[a-f0-9]{64}/) != nil
    }

    /// 지문 원문. 시험이 Python 형식과 바이트 단위로 대조한다.
    func canonicalJSON() throws -> Data {
        guard profile.wholeMatch(of: /[a-z0-9][a-z0-9_-]{0,63}/) != nil,
              (0..<Int.max).contains(body.revision) else { throw StudioConsentError.changed }
        func valid(_ name: String) -> Bool { name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}/) != nil }
        if operation == "push" || push != nil {
            guard operation == "push", let push, push.revision == body.revision, Self.validPush(push)
            else { throw StudioConsentError.changed }
        } else if operation == "grants" {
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
        return try encoder.encode(self)
    }

    func digest() throws -> String {
        SHA256.hash(data: try canonicalJSON()).map { String(format: "%02x", $0) }.joined()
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

    /// 부여·연결 변경용. 푸시는 이 경로로 등록할 수 없다.
    func perform<T: Sendable>(_ change: StudioConsentChange, serverID: String,
                              current: @escaping @MainActor () -> Bool,
                              send: @MainActor () async throws -> T) async throws -> T {
        guard change.operation != "push" else { throw StudioConsentError.changed }
        return try await register(change, serverID: serverID, current: current, send: send)
    }

    /// 푸시 일회 동의의 유일한 등록 경로. 검토 화면의 최종 버튼 동작(ServerPushReviewClient.confirm)만 호출한다.
    /// 문자열·자연어·채팅 입력으로는 만들 수 없다. 30초 안에 한 번만 소비된다.
    func performPush<T: Sendable>(_ consent: StudioPushConsent, serverID: String,
                                  current: @escaping @MainActor () -> Bool,
                                  send: @MainActor () async throws -> T) async throws -> T {
        try await register(.push(consent), serverID: serverID, current: current, send: send)
    }

    private func register<T: Sendable>(_ change: StudioConsentChange, serverID: String,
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

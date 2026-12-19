import Foundation

private let managers = ["onepassword", "bitwarden"]
private let backends = ["local"] + managers
private let kinds = ["login", "payment", "address"]

private struct VaultParams: Encodable {
    var action: String?
    var id: String?
    var kind: String?
    var label: String?
    var origin: String?
    var secret: [String: String]?
    var name: String?
    var enabled: Bool?
    var password: String?
    var expectedRevision: Int?
    var device: String?
    var decision: String?
    var signature: String?

    enum CodingKeys: String, CodingKey {
        case action, id, kind, label, origin, secret, name, enabled, password, device, decision, signature
        case expectedRevision = "expected_revision"
    }
}

private struct VaultRequest: Encodable {
    let profile: String
    let action: String
    let params: VaultParams
    let ticket: String?
}

private struct Ticket: Decodable { let ticket: String }
private struct SavedItem: Decodable { let id: String }
private struct VaultProblem: Decodable { let code: String }

extension PluginClient {
    public func vaultPendingV2(head: String, device: String) async throws -> VaultPendingV2 {
        let page: VaultPendingV2 = try await vault(head, "approval.pending.v2", .init(device: device))
        guard page.registered || (page.items.isEmpty && page.results.isEmpty),
              page.items.allSatisfy({ $0.head == head && $0.device == device }),
              Set(page.items.map { $0.id }).count == page.items.count,
              page.results.allSatisfy({ ($0.profile != head || $0.action == "vault.consent") && $0.at > 0 &&
                  ["pending", "approved", "denied", "expired"].contains($0.decision) &&
                  ["not_started", "running", "succeeded", "failed", "unknown"].contains($0.state)
              }) else { throw VaultClientError.failed }
        return page
    }

    public func vaultDecideV2(_ item: VaultChallengeV2, decision: String, signature: String,
                              password: String? = nil) async throws -> VaultApprovalResult {
        _ = try item.signingData(decision: decision)
        guard item.expires > Int(Date().timeIntervalSince1970), !signature.isEmpty,
              password == nil || (item.action == "vault.unlock" && decision == "approve") else {
            throw VaultClientError.invalidRequest
        }
        let result: VaultApprovalResult = try await vault(item.head, "approval.decide.v2", .init(
            id: item.id, password: password, device: item.device, decision: decision, signature: signature))
        guard result.id == item.id, result.profile == item.profile, result.action == item.action,
              result.decision == (decision == "approve" ? "approved" : "denied"),
              ["not_started", "running", "succeeded", "failed", "unknown"].contains(result.state)
        else { throw VaultClientError.failed }
        return result
    }

    public func vaultPending(head: String, device: String) async throws -> VaultPending {
        let result: VaultPending = try await vault(head, "approval.pending", .init(device: device))
        guard result.registered || (result.items.isEmpty && result.staff == nil),
              result.staff?.allSatisfy({ !$0.key.isEmpty && $0.key != head &&
                  ["installed", "observed", "blocked"].contains($0.value) }) != false,
              Set(result.items.map(\.id)).count == result.items.count else { throw VaultClientError.failed }
        for item in result.items {
            guard item.head == head, item.device == device else { throw VaultClientError.failed }
            _ = try item.signingData(decision: "deny")
        }
        return result
    }

    public func vaultDecide(_ item: VaultChallenge, decision: String, signature: String) async throws {
        struct Outcome: Decodable { let decision: String; let locked: Bool }
        _ = try item.signingData(decision: decision)
        guard item.expires > Int(Date().timeIntervalSince1970), !signature.isEmpty else {
            throw VaultClientError.invalidRequest
        }
        let result: Outcome = try await vault(item.head, "approval.decide", .init(
            id: item.id, device: item.device, decision: decision, signature: signature))
        guard result.decision == decision, result.locked == (decision == "approve") else {
            throw VaultClientError.failed
        }
    }

    /// 활성 출처 전체 조회에 대한 직원별 동의 후 한 번만 호출한다.
    public func vaultItems(profile: String, confirmed: Bool) async throws -> [VaultItem] {
        guard confirmed else { throw VaultClientError.invalidRequest }
        struct List: Decodable { let items: [VaultItem] }
        let result: List = try await vault(profile, "list")
        return result.items.compactMap { item in
            guard backends.contains(item.backend), kinds.contains(item.kind), !item.id.isEmpty else { return nil }
            var bound = item
            bound.owner = profile
            return bound
        }
    }

    public func vaultAdd(profile: String, kind: String, label: String, origin: String?, secret: [String: String]) async throws {
        guard kinds.contains(kind) else { throw VaultClientError.invalidRequest }
        let saved: SavedItem = try await vault(profile, "add", .init(kind: kind, label: label, origin: origin, secret: secret))
        guard !saved.id.isEmpty else { throw VaultClientError.failed }
    }

    public func vaultUpdate(
        profile: String, item: VaultItem, label: String?, origin: String?, secret: [String: String]?
    ) async throws {
        guard item.owner == profile, item.backend == "local" else { throw VaultClientError.invalidRequest }
        guard label != nil || origin != nil || secret != nil, (item.revision ?? 0) >= 0 else {
            throw VaultClientError.invalidRequest
        }
        let saved: SavedItem = try await vault(profile, "update", .init(
            id: item.id, label: label, origin: origin, secret: secret, expectedRevision: item.revision))
        guard saved.id == item.id else { throw VaultClientError.failed }
    }

    public func vaultRemove(profile: String, item: VaultItem) async throws {
        guard item.owner == profile, item.backend == "local" else { throw VaultClientError.invalidRequest }
        struct Removal: Decodable { let removed: Bool }
        let result: Removal = try await vault(profile, "remove", .init(id: item.id))
        guard result.removed else { throw VaultClientError.failed }
    }

    public func vaultSources(profile: String) async throws -> [VaultSource] {
        struct Sources: Decodable { let sources: [VaultSource] }
        let result: Sources = try await vault(profile, "sources")
        return result.sources.filter { backends.contains($0.name) }
    }

    public func vaultSetSource(profile: String, name: String, enabled: Bool) async throws {
        struct Setting: Decodable { let name: String; let enabled: Bool }
        let result: Setting = try await vault(profile, "source.set", .init(name: name, enabled: enabled))
        guard result.name == name, result.enabled == enabled else { throw VaultClientError.failed }
    }

    public func vaultUnlock(profile: String, name: String, password: String) async throws {
        struct Unlock: Decodable { let name: String; let unlocked: Bool }
        let result: Unlock = try await vault(profile, "unlock", .init(name: name, password: password))
        guard result.name == name, result.unlocked else { throw VaultClientError.failed }
    }

    public func vaultLock(profile: String, name: String) async throws {
        struct Lock: Decodable { let locked: Bool }
        let result: Lock = try await vault(profile, "lock", .init(name: name))
        guard result.locked else { throw VaultClientError.failed }
    }

    private func vault<T: Decodable>(_ profile: String, _ action: String, _ params: VaultParams = .init()) async throws -> T {
        let url = core.baseURL
        let loopback = ["127.0.0.1", "localhost", "[::1]"].contains(url.host?.lowercased() ?? "")
        guard url.scheme == "https" || (url.scheme == "http" && loopback),
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw VaultClientError.unsafeConnection }
        guard case .sessionCookie(let cookie) = core.credential, !cookie.isEmpty else { throw VaultClientError.unauthorized }
        guard !profile.isEmpty, params.name.map(managers.contains) ?? true else { throw VaultClientError.invalidRequest }

        if ["approval.pending", "approval.decide", "approval.pending.v2", "approval.decide.v2"].contains(action) {
            return try await postVault(.init(profile: profile, action: action, params: params, ticket: nil))
        }
        let prepared: Ticket = try await postVault(.init(profile: profile, action: "prepare", params: .init(action: action), ticket: nil))
        guard !prepared.ticket.isEmpty else { throw VaultClientError.failed }
        return try await postVault(.init(profile: profile, action: action, params: params, ticket: prepared.ticket))
    }

    private func postVault<T: Decodable>(_ body: VaultRequest) async throws -> T {
        try Task.checkCancellation()
        guard let data = try? JSONEncoder().encode(body), data.count <= 32 * 1024 else { throw VaultClientError.invalidRequest }
        let timeout: TimeInterval = body.action == "list" ? 45 : HTTPCore.requestTimeout
        guard var request = try? core.makeRequest(method: "POST", path: "/vault", body: data, timeout: timeout)
        else { throw VaultClientError.unsafeConnection }
        request.setValue("1", forHTTPHeaderField: "X-Hejo-Vault")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let response: HTTPResponse
        do {
            if let transport = core.transport as? URLSessionTransport {
                response = try await transport.sendVault(request)
            } else {
                response = try await core.transport.send(request)
            }
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .timedOut { throw VaultClientError.timedOut }
            throw VaultClientError.unavailable
        }
        try Task.checkCancellation()
        switch response.status {
        case 200:
            guard let result = try? JSONDecoder().decode(T.self, from: response.body) else { throw VaultClientError.failed }
            return result
        case 400: throw VaultClientError.invalidRequest
        case 401, 403: throw VaultClientError.unauthorized
        case 404:
            let problem = try? JSONDecoder().decode([String: VaultProblem].self, from: response.body)
            throw problem?["error"]?.code == "profile_not_found" ? VaultClientError.unknownProfile : VaultClientError.unavailable
        case 409 where body.action == "update" && body.params.expectedRevision != nil:
            let problem = try? JSONDecoder().decode([String: VaultProblem].self, from: response.body)
            guard problem?["error"]?.code == "vault_revision_conflict" else { throw VaultClientError.failed }
            throw VaultClientError.revisionConflict
        case 503: throw VaultClientError.unavailable
        default: throw VaultClientError.failed
        }
    }
}

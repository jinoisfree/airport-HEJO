import Foundation

/// 금고에서 읽을 수 있는 표시 정보만 보관한다.
public struct VaultItem: Decodable, Sendable, Hashable {
    public let id: String
    public let backend: String
    public let kind: String
    public let label: String
    public let origin: String
    public let revision: Int?

    // 서버 응답의 임의 필드로 직원 귀속을 바꿀 수 없도록 요청한 직원으로만 채운다.
    var owner: String?
    private enum CodingKeys: String, CodingKey { case id, backend, kind, label, origin, revision }

    public init(id: String, backend: String, kind: String, label: String, origin: String, revision: Int? = nil) {
        self.id = id
        self.backend = backend
        self.kind = kind
        self.label = label
        self.origin = origin
        self.revision = revision
    }
}

public struct VaultSource: Decodable, Sendable, Hashable {
    public let name: String
    public let enabled: Bool
    public let installed: Bool
    public let unlocked: Bool

    public init(name: String, enabled: Bool, installed: Bool, unlocked: Bool) {
        self.name = name
        self.enabled = enabled
        self.installed = installed
        self.unlocked = unlocked
    }
}

/// 전송·디코딩 진단이나 서버 메시지는 비밀을 포함할 수 있어 보관하지 않는다.
public enum VaultClientError: Error, Equatable, Sendable {
    case revisionConflict, invalidRequest, unavailable, unauthorized, unknownProfile, failed, timedOut, unsafeConnection
}

public struct VaultPending: Decodable, Sendable {
    public let registered: Bool
    public let items: [VaultChallenge]
    public let staff: [String: String]?
}

public struct VaultChallenge: Codable, Hashable, Sendable, Identifiable {
    public let server, device, session, head, profile, requester, action, manager, id, nonce: String
    public let expires: Int

    public init(server: String, device: String, session: String, head: String, profile: String,
                requester: String, action: String, manager: String, id: String, nonce: String, expires: Int) {
        self.server = server
        self.device = device
        self.session = session
        self.head = head
        self.profile = profile
        self.requester = requester
        self.action = action
        self.manager = manager
        self.id = id
        self.nonce = nonce
        self.expires = expires
    }

    public func signingData(decision: String) throws -> Data {
        guard ["approve", "deny"].contains(decision), action == "lock",
              ["onepassword", "bitwarden"].contains(manager), profile != head, expires > 0
        else { throw VaultClientError.invalidRequest }
        var data = Data()
        for value in ["HEJO-Vault-v1", server, device, session, head, profile, requester,
                      action, manager, id, decision, nonce, String(expires)] {
            guard (1...1024).contains(value.utf8.count),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { throw VaultClientError.invalidRequest }
            var length = UInt32(value.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(contentsOf: value.utf8)
        }
        return data
    }
}

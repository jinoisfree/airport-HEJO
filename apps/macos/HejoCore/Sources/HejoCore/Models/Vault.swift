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

import Foundation

// Hermes 표준 API 응답(계약 1절). Hermes가 소유한 모양이라 앱이 쓰는 키만 읽고 나머지는 무시한다.

/// Hermes 인증 방식. 앱은 비밀번호 로그인(게이트 모드, `/api/status`의 `auth_required: true`)만 지원한다(계약 1.2절).
public enum AuthMode: String, Sendable, Equatable {
    /// 게이트 모드: 로그인 쿠키가 인증이다.
    case gatedLogin
}

/// `GET /api/status`(공개).
public struct HermesStatus: Sendable, Equatable, Codable {
    public var version: String
    public var authRequired: Bool
    public var profiles: [String]
    public var overall: String?

    public init(version: String, authRequired: Bool, profiles: [String] = [], overall: String? = nil) {
        self.version = version
        self.authRequired = authRequired
        self.profiles = profiles
        self.overall = overall
    }


    enum CodingKeys: String, CodingKey {
        case version, profiles, overall
        case authRequired = "auth_required"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        authRequired = try c.decode(Bool.self, forKey: .authRequired)
        profiles = try c.decodeIfPresent([String].self, forKey: .profiles) ?? []
        overall = try c.decodeIfPresent(String.self, forKey: .overall)
    }
}

/// `GET /api/auth/providers`의 항목(게이트 모드 로그인 방식).
public struct AuthProvider: Sendable, Equatable, Codable, Identifiable {
    public var name: String
    public var displayName: String
    public var supportsPassword: Bool

    public var id: String { name }

    public init(name: String, displayName: String, supportsPassword: Bool) {
        self.name = name
        self.displayName = displayName
        self.supportsPassword = supportsPassword
    }

    enum CodingKeys: String, CodingKey {
        case name
        case displayName = "display_name"
        case supportsPassword = "supports_password"
    }
}

struct AuthProvidersResponse: Decodable {
    var providers: [AuthProvider]
}

/// `GET /api/auth/me`(게이트 모드 전용).
public struct HermesUser: Sendable, Equatable, Codable {
    public var userID: String
    public var email: String?
    public var displayName: String?
    public var provider: String?
    public var expiresAt: Int?

    public init(userID: String, email: String? = nil, displayName: String? = nil, provider: String? = nil, expiresAt: Int? = nil) {
        self.userID = userID
        self.email = email
        self.displayName = displayName
        self.provider = provider
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case email, provider
        case userID = "user_id"
        case displayName = "display_name"
        case expiresAt = "expires_at"
    }
}

/// `GET /api/profiles`의 항목(직원 후보). 앱이 쓰는 키만 둔다.
public struct HermesProfile: Sendable, Equatable, Codable, Identifiable {
    public var name: String
    public var isDefault: Bool
    public var displayName: String?
    public var description: String?
    public var role: String?
    public var model: String?
    public var provider: String?

    public var id: String { name }

    public init(
        name: String, isDefault: Bool = false, displayName: String? = nil, description: String? = nil,
        role: String? = nil, model: String? = nil, provider: String? = nil
    ) {
        self.name = name
        self.isDefault = isDefault
        self.displayName = displayName
        self.description = description
        self.role = role
        self.model = model
        self.provider = provider
    }

    enum CodingKeys: String, CodingKey {
        case name, description, role, model, provider
        case isDefault = "is_default"
        case displayName = "display_name"
    }
}

struct HermesProfilesResponse: Decodable {
    var profiles: [HermesProfile]
}

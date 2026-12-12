import Foundation

/// 비밀번호 로그인 결과. `credential`은 이후 요청에 쓰고 키체인에 저장한다.
public struct LoginResult: Sendable, Equatable {
    public let next: String?
    public let credential: HermesCredential
}

/// Hermes 표준 API 클라이언트(계약 1절 중 앱이 쓰는 것만).
///
/// 오류는 `HejoError`로 구별해 던진다: 401 자격 문제, 403 권한 문제, 연결 실패(거부·시간 초과).
/// 조용한 재시도나 빈 결과로 바꾸지 않는다.
public struct HermesClient: Sendable {
    let core: HTTPCore

    public init(
        baseURL: URL = HermesDiscovery.defaultBaseURL,
        credential: HermesCredential? = nil,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        core = HTTPCore(baseURL: baseURL, mountPath: "", credential: credential, transport: transport)
    }

    /// `GET /api/status`(공개). 인증 방식은 `auth_required`로 구분한다.
    public func status() async throws -> HermesStatus {
        try await core.getJSON(HermesStatus.self, path: "/api/status")
    }

    /// 게이트 모드: 로그인 방식 목록. 제공자가 없으면 `HejoError.noAuthProviders`.
    public func authProviders() async throws -> [AuthProvider] {
        try await core.getJSON(AuthProvidersResponse.self, path: "/api/auth/providers").providers
    }

    /// 게이트 모드 비밀번호 로그인. 응답의 세션 쿠키를 `HermesCredential.sessionCookie`로 돌려준다.
    /// 잘못된 자격 증명은 `HejoError.unauthorized`.
    public func passwordLogin(provider: String, username: String, password: String, next: String = "") async throws -> LoginResult {
        struct Body: Encodable {
            let provider: String
            let username: String
            let password: String
            let next: String
        }
        struct Reply: Decodable {
            let ok: Bool
            let next: String?
        }
        let body = try HTTPCore.encodeBody(Body(provider: provider, username: username, password: password, next: next))
        let response = try await core.execute(method: "POST", path: "/auth/password-login", body: body)
        let reply = try core.decode(Reply.self, from: response)
        guard reply.ok else { throw HejoError.unauthorized(ServerMessage(message: "로그인이 거부됐다")) }
        let setCookie = response.header("Set-Cookie") ?? ""
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": setCookie], for: core.baseURL)
        guard !cookies.isEmpty else {
            throw HejoError.decoding("로그인 응답에 세션 쿠키가 없다")
        }
        let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return LoginResult(next: reply.next, credential: .sessionCookie(header))
    }

    /// `GET /api/auth/me`: 현재 로그인 세션(계약 1.2절).
    public func currentUser() async throws -> HermesUser {
        try await core.getJSON(HermesUser.self, path: "/api/auth/me")
    }

    /// `GET /api/profiles`: 직원(프로필) 목록.
    public func profiles() async throws -> [HermesProfile] {
        try await core.getJSON(HermesProfilesResponse.self, path: "/api/profiles").profiles
    }

    /// 지금 자격으로 인증됐는지 `/api/auth/me`로 판정한다(계약 1.2절: 비밀번호 로그인만 지원).
    /// 인증이 안 됐으면 `HejoError.unauthorized`, 권한 문제면 `HejoError.forbidden`.
    public func verifyAuthentication() async throws {
        _ = try await currentUser()
    }
}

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

    /// 루프백 모드: `GET /`의 HTML에서 `window.__HERMES_SESSION_TOKEN__`을 읽는다.
    public func fetchSessionToken() async throws -> HermesCredential {
        let response: HTTPResponse
        do {
            response = try await core.execute(method: "GET", path: "/", accept: "text/html")
        } catch HejoError.http(status: 404, _) {
            throw HejoError.frontendNotBuilt
        }
        let html = String(decoding: response.body, as: UTF8.self)
        let marker = "window.__HERMES_SESSION_TOKEN__=\""
        guard let start = html.range(of: marker),
              let end = html[start.upperBound...].firstIndex(of: "\""),
              start.upperBound < end
        else {
            throw HejoError.sessionTokenNotFound
        }
        return .sessionToken(String(html[start.upperBound..<end]))
    }

    /// 게이트 모드: 로그인 방식 목록. 루프백 모드(제공자 없음)는 `HejoError.noAuthProviders`.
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

    /// `GET /api/auth/me`(게이트 모드 전용. 루프백 모드는 토큰이 맞아도 401로 보인다 — 계약 U2).
    public func currentUser() async throws -> HermesUser {
        try await core.getJSON(HermesUser.self, path: "/api/auth/me")
    }

    /// `GET /api/profiles`: 직원(프로필) 목록.
    public func profiles() async throws -> [HermesProfile] {
        try await core.getJSON(HermesProfilesResponse.self, path: "/api/profiles").profiles
    }

    /// 지금 자격으로 인증됐는지 판정한다. 게이트 모드는 `/api/auth/me`, 루프백 모드는 `/api/profiles`(토큰 필요)를 쓴다.
    /// 인증이 안 됐으면 `HejoError.unauthorized`, 권한 문제면 `HejoError.forbidden`.
    public func verifyAuthentication(mode: AuthMode) async throws {
        switch mode {
        case .gatedLogin: _ = try await currentUser()
        case .loopbackToken: _ = try await profiles()
        }
    }
}

import Foundation

/// 연결에 성공했을 때 알려 주는 요약.
public struct ConnectionInfo: Sendable, Equatable {
    public let hermesVersion: String
    public let authMode: AuthMode
    public let pluginVersion: String
}

/// 로그인이 필요한 이유와 방식.
public struct AuthRequirement: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// 저장된 인증 정보가 없다.
        case noCredential
        /// 저장된(또는 방금 보낸) 인증 정보를 서버가 거부했다(401).
        case credentialRejected
    }

    public let mode: AuthMode
    /// 게이트 모드의 로그인 방식 목록(루프백이면 빈 목록).
    public let providers: [AuthProvider]
    public let reason: Reason
}

/// 화면의 연결 상태(위쪽 막대).
public enum ConnectionState: Sendable, Equatable {
    case connected(ConnectionInfo)
    /// 로그인이 필요하다(자격 문제, 401).
    case authRequired(AuthRequirement)
    /// 연결하지 못했다. 이유는 `HejoError`로 구별된다: 연결 거부·시간 초과, 403 권한 문제, 플러그인 미활성 등.
    case disconnected(HejoError)
}

/// 사용 가능한 클라이언트 묶음.
public struct HejoClients: Sendable {
    public let hermes: HermesClient
    public let plugin: PluginClient
    public let status: HermesStatus
}

public struct ConnectionResult: Sendable {
    public let state: ConnectionState
    /// `state`가 `.connected`일 때만 있다.
    public let clients: HejoClients?
}

/// 감지 → 저장된 인증 정보 확인 → (루프백이면) 토큰 읽기 → 플러그인 확인을 한 번에 하는 진입점.
/// 한 번의 `connect()`는 각 단계를 한 번씩만 시도하며, 실패는 숨기지 않고 `ConnectionState`에 담는다.
public struct HejoConnector: Sendable {
    public let baseURL: URL
    private let transport: any HTTPTransport
    private let store: any CredentialStore

    public init(
        baseURL: URL = HermesDiscovery.defaultBaseURL,
        transport: any HTTPTransport = URLSessionTransport(),
        credentialStore: any CredentialStore
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.store = credentialStore
    }

    /// 검증된 기준 주소(`ConnectionTarget`)로 만든다.
    public init(
        target: ConnectionTarget,
        transport: any HTTPTransport = URLSessionTransport(),
        credentialStore: any CredentialStore
    ) {
        self.init(baseURL: target.baseURL, transport: transport, credentialStore: credentialStore)
    }

    public func connect() async -> ConnectionResult {
        let status: HermesStatus
        switch await HermesDiscovery(baseURL: baseURL, transport: transport).probe() {
        case .failed(let error):
            return Self.disconnected(error)
        case .authRequired(nil):
            return Self.authRequired(mode: .gatedLogin, providers: [], reason: .noCredential)
        case .authRequired(let s?), .connectable(let s):
            status = s
        }
        do {
            return try await resolve(status: status)
        } catch let error as HejoError {
            return Self.disconnected(error)
        } catch {
            return Self.disconnected(.unexpected(String(describing: type(of: error))))
        }
    }

    /// 게이트 모드 비밀번호 로그인. 성공하면 인증 정보를 키체인(저장소)에 저장하고 연결을 다시 맺는다.
    /// 잘못된 자격 증명은 `HejoError.unauthorized`를 던진다.
    public func login(provider: String, username: String, password: String) async throws -> ConnectionResult {
        let hermes = HermesClient(baseURL: baseURL, credential: nil, transport: transport)
        let result = try await hermes.passwordLogin(provider: provider, username: username, password: password)
        try store.save(result.credential)
        return await connect()
    }

    /// 연결 해제: 저장된 인증 정보를 지운다.
    public func disconnect() throws {
        try store.delete()
    }

    // MARK: 내부

    private func resolve(status: HermesStatus) async throws -> ConnectionResult {
        let mode = status.authMode
        let stored = try store.load()
        var credential = stored.flatMap { Self.credential($0, matches: mode) ? $0 : nil }
        var reason: AuthRequirement.Reason = .noCredential

        if let current = credential {
            switch try await verify(current, mode: mode) {
            case .ok: break
            case .rejected:
                credential = nil
                reason = .credentialRejected
            }
        } else if stored != nil {
            reason = .credentialRejected
        }

        if credential == nil {
            switch mode {
            case .loopbackToken:
                // 루프백 모드의 토큰은 서버가 다시 시작하면 바뀐다. 페이지에서 다시 읽는 것이 정해진 복구 방법이다.
                let fresh = try await HermesClient(baseURL: baseURL, credential: nil, transport: transport).fetchSessionToken()
                switch try await verify(fresh, mode: mode) {
                case .ok:
                    try store.save(fresh)
                    credential = fresh
                case .rejected:
                    return Self.authRequired(mode: mode, providers: [], reason: .credentialRejected)
                }
            case .gatedLogin:
                if reason == .credentialRejected { try store.delete() }
                let providers = try await HermesClient(baseURL: baseURL, credential: nil, transport: transport).authProviders()
                return Self.authRequired(mode: mode, providers: providers, reason: reason)
            }
        }

        let hermes = HermesClient(baseURL: baseURL, credential: credential, transport: transport)
        let plugin = PluginClient(baseURL: baseURL, credential: credential, transport: transport)
        do {
            let health = try await plugin.health()
            let info = ConnectionInfo(hermesVersion: status.version, authMode: mode, pluginVersion: health.version)
            return ConnectionResult(
                state: .connected(info), clients: HejoClients(hermes: hermes, plugin: plugin, status: status))
        } catch HejoError.unauthorized {
            return Self.authRequired(mode: mode, providers: [], reason: .credentialRejected)
        }
    }

    private enum Verdict { case ok, rejected }

    /// 401은 `.rejected`, 그 밖의 오류(403·연결 실패)는 그대로 던진다.
    private func verify(_ credential: HermesCredential, mode: AuthMode) async throws -> Verdict {
        let hermes = HermesClient(baseURL: baseURL, credential: credential, transport: transport)
        do {
            try await hermes.verifyAuthentication(mode: mode)
            return .ok
        } catch HejoError.unauthorized {
            return .rejected
        }
    }

    private static func credential(_ credential: HermesCredential, matches mode: AuthMode) -> Bool {
        switch (credential, mode) {
        case (.sessionToken, .loopbackToken), (.sessionCookie, .gatedLogin): return true
        default: return false
        }
    }

    private static func disconnected(_ error: HejoError) -> ConnectionResult {
        ConnectionResult(state: .disconnected(error), clients: nil)
    }

    private static func authRequired(mode: AuthMode, providers: [AuthProvider], reason: AuthRequirement.Reason) -> ConnectionResult {
        ConnectionResult(
            state: .authRequired(AuthRequirement(mode: mode, providers: providers, reason: reason)), clients: nil)
    }
}

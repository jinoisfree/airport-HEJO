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
    /// 로그인 방식 목록.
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
    /// 연결할 때 확인한 플러그인 상태(서버를 가르는 `dbEpoch`).
    public let health: PluginHealth
}

public struct ConnectionResult: Sendable {
    public let state: ConnectionState
    /// `state`가 `.connected`일 때만 있다.
    public let clients: HejoClients?
}

/// 감지 → 게이트(비밀번호 로그인) 확인 → 저장된 인증 정보 확인 → 플러그인 확인을 한 번에 하는 진입점.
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
        // 비밀번호 로그인만 지원한다(계약 1.2절): 게이트가 꺼진 Hermes에는 어떤 인증 경로도 시도하지 않는다.
        guard status.authRequired else { return Self.disconnected(.passwordLoginRequired) }
        let mode = AuthMode.gatedLogin
        let stored = try store.load()
        var credential = stored
        var reason: AuthRequirement.Reason = .noCredential

        if let current = credential {
            switch try await verify(current) {
            case .ok: break
            case .rejected:
                credential = nil
                reason = .credentialRejected
            }
        }

        if credential == nil {
            if reason == .credentialRejected { try store.delete() }
            let providers = try await HermesClient(baseURL: baseURL, credential: nil, transport: transport).authProviders()
            return Self.authRequired(mode: mode, providers: providers, reason: reason)
        }

        let hermes = HermesClient(baseURL: baseURL, credential: credential, transport: transport)
        let plugin = PluginClient(baseURL: baseURL, credential: credential, transport: transport)
        do {
            let health = try await plugin.health()
            let info = ConnectionInfo(hermesVersion: status.version, authMode: mode, pluginVersion: health.version)
            return ConnectionResult(
                state: .connected(info), clients: HejoClients(hermes: hermes, plugin: plugin, status: status, health: health))
        } catch HejoError.unauthorized {
            return Self.authRequired(mode: mode, providers: [], reason: .credentialRejected)
        }
    }

    private enum Verdict { case ok, rejected }

    /// 401은 `.rejected`, 그 밖의 오류(403·연결 실패)는 그대로 던진다.
    private func verify(_ credential: HermesCredential) async throws -> Verdict {
        let hermes = HermesClient(baseURL: baseURL, credential: credential, transport: transport)
        do {
            try await hermes.verifyAuthentication()
            return .ok
        } catch HejoError.unauthorized {
            return .rejected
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

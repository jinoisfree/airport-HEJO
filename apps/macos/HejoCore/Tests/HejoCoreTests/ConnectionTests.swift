import Foundation
import Security
import Testing

@testable import HejoCore

// 보호하는 계약: AC10 주소 자동 감지·로그인·키체인 저장, 계약 1.2절 인증(비밀번호 로그인 쿠키만, 게이트가 꺼진 Hermes는 안내 오류), 401·403·연결 실패의 구별.

private let gateOffStatus = "{\"version\":\"0.21.5\",\"auth_required\":false,\"profiles\":[\"default\"]}"
private let gatedStatus = "{\"version\":\"0.21.5\",\"auth_required\":true,\"profiles\":[\"default\"]}"
private let healthJSON = "{\"plugin\":\"hejo_app\",\"version\":\"1.0.0\",\"contract_version\":\"1\",\"schema_version\":1,\"db_epoch\":\"a1b2\"}"
private let providersJSON = "{\"providers\":[{\"name\":\"example-password\",\"display_name\":\"Example Password\",\"supports_password\":true}]}"
private let meJSON = "{\"user_id\":\"user_example_1\"}"

@Suite("HermesDiscovery", .serialized)
struct HermesDiscoveryTests {
    @Test("기본 주소는 127.0.0.1:9119이고 GET /api/status(인증 헤더 없음)로 감지한다")
    func defaultAddressAndRequest() async throws {
        #expect(HermesDiscovery.defaultBaseURL.absoluteString == "http://127.0.0.1:9119")
        let server = MockServer()
        server.stub(.json(200, gateOffStatus))
        let result = await HermesDiscovery(transport: server.transport).probe()
        #expect(result == .connectable(HermesStatus(version: "0.21.5", authRequired: false, profiles: ["default"])))
        let request = try #require(server.requests.first)
        #expect(request.method == "GET" && request.path == "/api/status")
        #expect(request.url.host == "127.0.0.1" && request.url.port == 9119)
        #expect(request.header("Cookie") == nil)
    }

    @Test("게이트 모드(auth_required: true)는 인증 필요")
    func gatedMeansAuthRequired() async {
        let server = MockServer()
        server.stub(.json(200, gatedStatus))
        let result = await HermesDiscovery(transport: server.transport).probe()
        guard case .authRequired(let status?) = result else { Issue.record("\(result)"); return }
        #expect(status.authRequired)
    }

    @Test("상태 점검이 401이면 인증 필요, 403이면 권한 문제로 연결 실패 쪽에 담긴다")
    func unauthorizedAndForbiddenAreSeparated() async {
        let unauthorized = MockServer()
        unauthorized.stub(.json(401, "{\"detail\":\"Unauthorized\"}"))
        #expect(await HermesDiscovery(transport: unauthorized.transport).probe() == .authRequired(nil))

        let forbidden = MockServer()
        forbidden.stub(.json(403, "{\"detail\":\"no\"}"))
        guard case .failed(.forbidden) = await HermesDiscovery(transport: forbidden.transport).probe() else {
            Issue.record("403은 .failed(.forbidden)이어야 한다"); return
        }
    }

    @Test("연결 거부·시간 초과·해석 불가 응답을 구별해 연결 실패로 돌려준다")
    func connectionFailures() async {
        let refused = MockServer()
        refused.stub(.failure(.cannotConnectToHost))
        #expect(await HermesDiscovery(transport: refused.transport).probe() == .failed(.connectionFailed(.refused)))
        #expect(refused.requests.count == 1, "조용한 재시도 없음")

        let timeout = MockServer()
        timeout.stub(.failure(.timedOut))
        #expect(await HermesDiscovery(transport: timeout.transport).probe() == .failed(.connectionFailed(.timeout)))

        let garbage = MockServer()
        garbage.stub(.json(200, "<html>not hermes</html>"))
        guard case .failed(.decoding) = await HermesDiscovery(transport: garbage.transport).probe() else {
            Issue.record("Hermes가 아닌 응답은 decoding 오류여야 한다"); return
        }
    }
}

@Suite("CredentialStore 프로토콜 대역", .serialized)
struct CredentialStoreTests {
    @Test("InMemoryCredentialStore: 저장·읽기·삭제")
    func inMemoryRoundTrip() throws {
        let store = InMemoryCredentialStore()
        #expect(try store.load() == nil)
        try store.save(.sessionCookie("hermes_session_at=tok_example_1"))
        #expect(try store.load() == .sessionCookie("hermes_session_at=tok_example_1"))
        try store.save(.sessionCookie("hermes_session_at=tok_example_1"))
        #expect(try store.load() == .sessionCookie("hermes_session_at=tok_example_1"))
        try store.delete()
        #expect(try store.load() == nil)
    }

    @Test("키체인 저장소의 질의: 개인 식별자 없는 상수 서비스 이름, 일반 암호 항목, 동기화 끔(키체인은 호출하지 않는다)")
    func keychainQueryAttributes() {
        #expect(KeychainCredentialStore.defaultService == "hejo.app.credentials")
        let query = KeychainCredentialStore().baseQuery()
        #expect(query[kSecAttrService as String] as? String == "hejo.app.credentials")
        #expect(query[kSecAttrAccount as String] as? String == KeychainCredentialStore.defaultAccount)
        #expect((query[kSecClass as String] as? String) == (kSecClassGenericPassword as String))
        #expect((query[kSecAttrSynchronizable as String] as? Bool) == false)
        #expect(query[kSecValueData as String] == nil, "기본 질의에는 비밀 값이 없다")
    }

    @Test("자격 값은 문자열로 찍어도 드러나지 않고, 저장 형식은 값을 그대로 보존한다")
    func credentialIsRedactedButRoundTrips() throws {
        let credential = HermesCredential.sessionCookie("hermes_session_at=tok_example_1")
        #expect(!String(describing: credential).contains("tok_example_1"))
        #expect(!String(reflecting: credential).contains("tok_example_1"))
        let decoded = try JSONDecoder().decode(HermesCredential.self, from: JSONEncoder().encode(credential))
        #expect(decoded == credential)
    }
}

/// 경로별 응답을 정하는 모의 Hermes. 요청 헤더로 토큰·쿠키를 구분한다.
private final class FakeHermes: @unchecked Sendable {
    let server = MockServer()
    private let lock = NSLock()
    var validCookie: String? = "hermes_session_at=tok_example_1"
    var gated: Bool
    var pluginInstalled = true
    var forbidMe = false
    /// `/api/auth/me` 응답이 새로 주는 쿠키. 준 뒤에는 이 쿠키만 통한다.
    var renewal: String?
    /// `/api/auth/me`가 거부하기 직전에 하는 일(그 사이 새로 로그인함).
    var beforeRejecting: @Sendable () -> Void = {}

    init(gated: Bool) {
        self.gated = gated
        server.stub { request in self.respond(request) }   // 시험 대역이라 순환 참조를 감수한다
    }

    private func respond(_ request: RecordedRequest) -> MockOutcome {
        let cookie = request.header("Cookie")
        let authorized = gated && cookie != nil && cookie == validCookie
        switch (request.method, request.path) {
        case ("GET", "/api/status"): return .json(200, gated ? gatedStatus : gateOffStatus)
        case ("GET", "/api/auth/me"):
            if forbidMe { return .json(403, "{\"detail\":\"forbidden\"}") }
            if authorized, let renewal {
                validCookie = renewal
                return .response(status: 200, headers: ["Set-Cookie": "\(renewal); Path=/; HttpOnly"], body: Data(meJSON.utf8))
            }
            if !authorized { beforeRejecting() }
            return authorized ? .json(200, meJSON) : .json(401, "{\"error\":\"unauthenticated\",\"detail\":\"Unauthorized\"}")
        case ("GET", "/api/auth/providers"): return .json(200, providersJSON)
        case ("POST", "/auth/password-login"):
            let body = String(decoding: request.body, as: UTF8.self)
            if body.contains("pw_example_1") {
                return .response(
                    status: 200, headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "hermes_session_at=tok_example_1; Path=/; HttpOnly, hermes_session_pkce=\"\"; Max-Age=0; Path=/"],
                    body: Data("{\"ok\":true,\"next\":\"/\"}".utf8))
            }
            return .json(401, "{\"detail\":\"Invalid credentials\"}")
        case ("GET", "/api/plugins/hejo_app/health"):
            if !pluginInstalled { return .json(404, "{\"detail\":\"Plugin not found\"}") }
            return authorized ? .json(200, healthJSON) : .json(401, "{\"detail\":\"Unauthorized\"}")
        default: return .json(404, "{\"detail\":\"not found\"}")
        }
    }

    func paths() -> [String] { server.requests.map { "\($0.method) \($0.path)" } }
}

@Suite("HejoConnector(연결 상태)", .serialized)
struct HejoConnectorTests {
    private func connector(_ fake: FakeHermes, _ store: InMemoryCredentialStore) -> HejoConnector {
        HejoConnector(transport: fake.server.transport, credentialStore: store)
    }

    @Test("게이트가 꺼진 Hermes(auth_required: false)에는 어떤 인증 경로도 시도하지 않고 비밀번호 로그인 안내 오류로 멈춘다(계약 1.2절)")
    func gateOffIsPasswordLoginRequired() async throws {
        let fake = FakeHermes(gated: false)
        let store = InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1"))
        let result = await connector(fake, store).connect()
        #expect(result.state == .disconnected(.passwordLoginRequired))
        #expect(result.clients == nil)
        #expect(fake.paths() == ["GET /api/status"])  // HTML 토큰 읽기·프로필 조회·플러그인 호출이 없다
        #expect(try store.load() == .sessionCookie("hermes_session_at=tok_example_1"))  // 저장된 쿠키는 건드리지 않는다
        #expect(HejoError.passwordLoginRequired.description == "Hermes에서 비밀번호 로그인을 켜야 합니다")
    }

    @Test("옛 루프백 세션 토큰이 키체인 형식으로 남아 있으면 없는 인증 정보로 본다(복호 실패로 연결을 막지 않는다)")
    func legacyLoopbackTokenJSONIsIgnored() throws {
        let legacy = Data("{\"sessionToken\":{\"_0\":\"tok_old_1\"}}".utf8)
        #expect((try? JSONDecoder().decode(HermesCredential.self, from: legacy)) == nil)
    }

    @Test("게이트: 저장된 쿠키가 없으면 로그인 방식 목록과 함께 인증 필요(저장 없음)")
    func gatedWithoutCredential() async {
        let fake = FakeHermes(gated: true)
        let result = await connector(fake, InMemoryCredentialStore()).connect()
        guard case .authRequired(let requirement) = result.state else { Issue.record("\(result.state)"); return }
        #expect(requirement.mode == .gatedLogin && requirement.reason == .noCredential)
        #expect(requirement.providers.map(\.name) == ["example-password"])
    }

    @Test("게이트: 저장된 쿠키가 거부되면 인증 필요(거부됨)이고 낡은 쿠키는 지운다. 유효하면 /api/auth/me로 확인해 연결된다")
    func gatedStoredCookie() async throws {
        let fake = FakeHermes(gated: true)
        let stale = InMemoryCredentialStore(.sessionCookie("hermes_session_at=expired"))
        let rejected = await connector(fake, stale).connect()
        guard case .authRequired(let requirement) = rejected.state else { Issue.record("\(rejected.state)"); return }
        #expect(requirement.reason == .credentialRejected)
        #expect(try stale.load() == nil)

        fake.beforeRejecting = { try? stale.save(.sessionCookie("hermes_session_at=tok_example_1")) }
        try stale.save(.sessionCookie("hermes_session_at=expired"))
        _ = await connector(fake, stale).connect()
        #expect(try stale.load() == .sessionCookie("hermes_session_at=tok_example_1"), "거부된 뒤 새로 로그인한 값은 지우지 않는다")

        let valid = InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1"))
        let connected = await connector(FakeHermes(gated: true), valid).connect()
        guard case .connected(let info) = connected.state else { Issue.record("\(connected.state)"); return }
        #expect(info.authMode == .gatedLogin)
        #expect(connected.clients?.userID == "user_example_1")
    }

    @Test("연결하는 동안 받은 새 쿠키는 저장되고, 이어지는 확인과 돌려준 두 클라이언트가 함께 쓴다")
    func renewedCookieIsShared() async throws {
        let fake = FakeHermes(gated: true)
        fake.renewal = "hermes_session_at=tok_example_2"
        let store = InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1"))
        let clients = try #require(await connector(fake, store).connect().clients)
        #expect(try store.load() == .sessionCookie("hermes_session_at=tok_example_2"))
        fake.renewal = "hermes_session_at=tok_example_3"
        try await clients.hermes.verifyAuthentication()
        _ = try await clients.plugin.health()
        #expect(try store.load() == .sessionCookie("hermes_session_at=tok_example_3"))
        #expect(fake.server.requests.map { $0.header("Cookie") } == [
            nil, "hermes_session_at=tok_example_1", "hermes_session_at=tok_example_2",
            "hermes_session_at=tok_example_2", "hermes_session_at=tok_example_3",
        ])
    }

    @Test("게이트 로그인: 성공하면 쿠키를 저장소에 저장하고 연결된다. 잘못된 비밀번호는 401(자격 문제)로 던지고 저장하지 않는다")
    func gatedLogin() async throws {
        let fake = FakeHermes(gated: true)
        let store = InMemoryCredentialStore()
        let hermes = connector(fake, store)
        await #expect(throws: HejoError.unauthorized(ServerMessage(message: "Invalid credentials"))) {
            _ = try await hermes.login(provider: "example-password", username: "user@example.com", password: "pw_wrong_1")
        }
        #expect(try store.load() == nil)

        let result = try await hermes.login(provider: "example-password", username: "user@example.com", password: "pw_example_1")
        guard case .connected = result.state else { Issue.record("\(result.state)"); return }
        #expect(try store.load() == .sessionCookie("hermes_session_at=tok_example_1"))
        let health = try #require(fake.server.requests.last)
        #expect(health.header("Cookie") == "hermes_session_at=tok_example_1")
        #expect(health.header("Cookie") == "hermes_session_at=tok_example_1")
    }

    @Test("연결 거부는 연결 끊김, 인증 확인 403은 권한 문제(연결 끊김에 담긴 forbidden), 플러그인 미활성은 따로 구별된다")
    func disconnectedReasonsAreDistinct() async {
        let refused = MockServer()
        refused.stub(.failure(.cannotConnectToHost))
        let r1 = await HejoConnector(transport: refused.transport, credentialStore: InMemoryCredentialStore()).connect()
        #expect(r1.state == .disconnected(.connectionFailed(.refused)))

        let forbidden = FakeHermes(gated: true)
        forbidden.forbidMe = true
        let r2 = await connector(forbidden, InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1"))).connect()
        guard case .disconnected(.forbidden) = r2.state else { Issue.record("\(r2.state)"); return }

        let noPlugin = FakeHermes(gated: true)
        noPlugin.pluginInstalled = false
        let r3 = await connector(noPlugin, InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1"))).connect()
        #expect(r3.state == .disconnected(.pluginNotEnabled))
        #expect(r1.clients == nil && r2.clients == nil && r3.clients == nil)
    }

    @Test("연결 해제는 저장된 인증 정보를 지운다")
    func disconnectClearsCredential() throws {
        let store = InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1"))
        try connector(FakeHermes(gated: true), store).disconnect()
        #expect(try store.load() == nil)
    }
}

import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 1.8절 기준 주소 규칙(스킴 기본값, 비루프백은 https만, 경로·사용자 정보 금지, 포트 범위)과
// 게이트 모드 세션 만료 흐름(만료된 쿠키는 지우고 로그인 화면으로 돌아간다. 비밀번호를 자동으로 다시 보내지 않는다).

private let gatedStatusJSON = "{\"version\":\"0.21.5\",\"auth_required\":true,\"profiles\":[\"default\"]}"
private let providersJSON = "{\"providers\":[{\"name\":\"example-password\",\"display_name\":\"Example\",\"supports_password\":true}]}"
private let expiredJSON = "{\"error\":\"session_expired\",\"detail\":\"Unauthorized\",\"reason\":\"invalid_or_expired_session\",\"login_url\":\"/login\"}"

@Suite("ConnectionTarget")
struct ConnectionTargetTests {
    @Test("기본 주소는 http://127.0.0.1:9119 이고 루프백이다")
    func defaultTarget() {
        #expect(ConnectionTarget.default.baseURL.absoluteString == "http://127.0.0.1:9119")
        #expect(ConnectionTarget.default.isLoopback)
    }

    @Test("올바른 입력은 정해진 기준 주소로 정규화된다", arguments: [
        ("https://example.test:9119", "https://example.test:9119", false),
        ("example.test:9119", "https://example.test:9119", false),
        ("  Example.TEST  ", "https://example.test", false),
        ("https://example.test/", "https://example.test", false),
        ("127.0.0.1:9119", "http://127.0.0.1:9119", true),
        ("localhost", "http://localhost", true),
        ("http://localhost:9119", "http://localhost:9119", true),
        ("https://127.0.0.1:8443", "https://127.0.0.1:8443", true),
        ("[::1]:9119", "http://[::1]:9119", true),
    ])
    func validInputs(input: String, expected: String, loopback: Bool) throws {
        let target = try ConnectionTarget(parsing: input)
        #expect(target.baseURL.absoluteString == expected)
        #expect(target.isLoopback == loopback)
    }

    @Test("규칙에 맞지 않는 입력은 연결을 시도하기 전에 invalidAddress로 거부된다", arguments: [
        "",
        "   ",
        "http://example.test:9119",       // 비루프백은 https만
        "ftp://example.test",
        "https://user:pw@example.test",   // 사용자 정보
        "https://example.test/dashboard", // 경로
        "https://example.test/?a=1",      // 쿼리
        "https://example.test/#frag",     // 조각
        "https://example.test:0",         // 포트 범위
        "https://example.test:70000",
        "https://",
    ])
    func invalidInputs(input: String) {
        #expect(throws: HejoError.self) { _ = try ConnectionTarget(parsing: input) }
        do { _ = try ConnectionTarget(parsing: input) } catch let error as HejoError {
            guard case .invalidAddress = error else { Issue.record("\(input): \(error)"); return }
        } catch { Issue.record("\(error)") }
    }

    @Test("화면에 보이는 주소는 호스트[:포트]이고 IPv6은 대괄호로 감싼다")
    func displayAddress() throws {
        #expect(try ConnectionTarget(parsing: "https://example.test:9119").displayAddress == "example.test:9119")
        #expect(try ConnectionTarget(parsing: "https://example.test").displayAddress == "example.test")
        #expect(try ConnectionTarget(parsing: "[::1]:9119").displayAddress == "[::1]:9119")
    }

    @Test("검증된 주소로 만든 커넥터는 그 주소의 /api/status 로 감지를 시작하고 Host는 URL의 호스트다")
    func connectorUsesTarget() async throws {
        let server = MockServer()
        server.stub { request in
            request.path == "/api/status" ? .json(200, gatedStatusJSON) : .json(200, providersJSON)
        }
        let target = try ConnectionTarget(parsing: "https://example.test:9119")
        let connector = HejoConnector(target: target, transport: server.transport, credentialStore: InMemoryCredentialStore())
        let result = await connector.connect()
        let first = try #require(server.requests.first)
        #expect(first.url.scheme == "https" && first.url.host == "example.test" && first.url.port == 9119)
        #expect(first.path == "/api/status")
        guard case .authRequired(let requirement) = result.state else { Issue.record("\(result.state)"); return }
        #expect(requirement.mode == .gatedLogin && requirement.reason == .noCredential)
    }

    @Test("게이트 모드에서 저장된 세션이 만료(401 session_expired)되면 쿠키를 지우고 로그인 요구로 돌아가며 비밀번호를 보내지 않는다")
    func expiredGateSessionReturnsToLogin() async throws {
        let server = MockServer()
        server.stub { request in
            switch request.path {
            case "/api/status": return .json(200, gatedStatusJSON)
            case "/api/auth/providers": return .json(200, providersJSON)
            default: return .json(401, expiredJSON)
            }
        }
        let store = InMemoryCredentialStore(.sessionCookie("hermes_session_at=at_example_1; hermes_session_rt=rt_example_1"))
        let connector = HejoConnector(target: try ConnectionTarget(parsing: "https://example.test"), transport: server.transport, credentialStore: store)
        let result = await connector.connect()
        guard case .authRequired(let requirement) = result.state else { Issue.record("\(result.state)"); return }
        #expect(requirement.reason == .credentialRejected && requirement.providers.map(\.name) == ["example-password"])
        #expect(try store.load() == nil, "만료된 쿠키는 지워야 한다")
        #expect(server.requests.allSatisfy { $0.path != "/auth/password-login" }, "비밀번호를 자동으로 다시 보내지 않는다")
        #expect(server.requests.count == 3, "조용한 재시도 없음: 상태, 인증 확인, 로그인 방식 목록 각 한 번")
    }
}

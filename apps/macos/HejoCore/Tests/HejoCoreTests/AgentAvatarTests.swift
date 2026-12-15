import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: `AgentSummary.avatar_version`(string | null, 키가 없으면 null)과 `GET /agents/{profile}/avatar`
// (200 PNG 바이트, 404 avatar_not_found = 사진 없음, 404 profile_not_found = 없는 프로필).

@Suite("직원 사진: avatar_version과 GET /agents/{profile}/avatar", .serialized)
struct AgentAvatarTests {
    private let base = "/api/plugins/hejo_app"
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02])

    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    // MARK: avatar_version

    @Test("avatar_version: 값·null·키 없음(예전 서버)을 읽는다, 키 없음은 null과 같다")
    func decodesAvatarVersion() throws {
        let json = """
        [{"profile": "atlas", "display_name": "Atlas", "role": "developer", "avatar_version": "v_example_1"},
         {"profile": "mira", "display_name": "Mira", "role": null, "avatar_version": null},
         {"profile": "nova", "display_name": "Nova", "role": null}]
        """
        let agents = try JSONDecoder().decode([AgentSummary].self, from: Data(json.utf8))
        #expect(agents.map(\.avatarVersion) == ["v_example_1", nil, nil])
        #expect(agents[1] == AgentSummary(profile: "mira", displayName: "Mira"))
        #expect(agents[2] == AgentSummary(profile: "nova", displayName: "Nova"))
    }

    @Test("재인코드는 avatar_version을 늘 넣는다(사진이 없으면 null)")
    func encodesAvatarVersion() throws {
        let with = try encodedJSON(AgentSummary(profile: "atlas", displayName: "Atlas", avatarVersion: "v_example_2"))
        let without = try encodedJSON(AgentSummary(profile: "mira", displayName: "Mira"))
        #expect(with == .object([
            "profile": .string("atlas"), "display_name": .string("Atlas"), "role": .null,
            "avatar_version": .string("v_example_2"),
        ]))
        #expect(without == .object([
            "profile": .string("mira"), "display_name": .string("Mira"), "role": .null, "avatar_version": .null,
        ]))
    }

    @Test("agents(): 목록의 avatar_version이 항목마다 들어온다")
    func agentsListCarriesVersions() async throws {
        let (plugin, _) = client(.json(200, """
        {"items": [{"profile": "atlas", "display_name": "Atlas", "role": null, "avatar_version": "v_example_3"},
                   {"profile": "mira", "display_name": "Mira", "role": null}]}
        """))
        let agents = try await plugin.agents()
        #expect(agents.map(\.avatarVersion) == ["v_example_3", nil])
    }

    // MARK: GET /agents/{profile}/avatar

    @Test("200: PNG 바이트를 그대로 돌려준다, 요청은 GET 한 번·인증 헤더·본문 없음·경로 조각 인코딩")
    func picture() async throws {
        let (plugin, server) = client(.response(status: 200, headers: ["Content-Type": "image/png"], body: png))
        let result = try await plugin.agentAvatar(profile: "atlas/x")
        #expect(result == .png(png))
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "GET")
        #expect(request.url.absoluteString.hasSuffix(base + "/agents/atlas%2Fx/avatar"))
        #expect(request.header("Cookie") == "hermes_session_at=tok_example_1")
        #expect(request.header("Accept") == "image/png")
        #expect(request.body.isEmpty)
    }

    @Test("404 avatar_not_found: 오류가 아니라 .noPicture")
    func noPicture() async throws {
        let (plugin, server) = client(.json(404, #"{"error":{"code":"avatar_not_found","message":"사진 없음","details":{}}}"#))
        #expect(try await plugin.agentAvatar(profile: "mira") == .noPicture)
        #expect(server.requests.count == 1)
    }

    @Test("404 profile_not_found·401·500·연결 실패는 그대로 던진다")
    func otherErrorsThrow() async throws {
        let (missing, _) = client(.json(404, #"{"error":{"code":"profile_not_found","message":"없음","details":{}}}"#))
        await #expect(throws: HejoError.notFound(.profile, ServerMessage(code: "profile_not_found", message: "없음"))) {
            _ = try await missing.agentAvatar(profile: "ghost")
        }
        let (unauthorized, _) = client(.json(401, #"{"detail":"Unauthorized"}"#))
        await #expect(throws: HejoError.unauthorized(ServerMessage(code: nil, message: "Unauthorized"))) {
            _ = try await unauthorized.agentAvatar(profile: "atlas")
        }
        let (broken, _) = client(.json(500, #"{"error":{"code":"internal_error","message":"오류","details":{}}}"#))
        await #expect(throws: HejoError.internalError(ServerMessage(code: "internal_error", message: "오류"))) {
            _ = try await broken.agentAvatar(profile: "atlas")
        }
        let (down, _) = client(.failure(.cannotConnectToHost))
        await #expect(throws: HejoError.connectionFailed(.refused)) { _ = try await down.agentAvatar(profile: "atlas") }
    }

    @Test("오류 분류: avatar_not_found는 404 .notFound(.avatar)")
    func classifiesAvatarNotFound() {
        let error = HejoError.classify(
            status: 404, body: Data(#"{"error":{"code":"avatar_not_found","message":"m","details":{}}}"#.utf8))
        guard case .notFound(.avatar, let message) = error else { Issue.record("\(error)"); return }
        #expect(message.code == "avatar_not_found")
    }
}

import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 4절 `GET /projects/{project_id}/usage`, 5절 `ProjectUsage`, 6절 사용량 규칙(`since`는 시간대가 붙은 ISO 8601),
// 12절 오류(`invalid_request`·`project_not_found`).

@Suite("프로젝트 토큰 사용량 읽기", .serialized)
struct ProjectUsageTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private let seoul = TimeZone(identifier: "Asia/Seoul")!
    private let midnightSeoul = Date(timeIntervalSince1970: 1_767_193_200)  // 2026-01-01T00:00:00+09:00

    @Test("GET /projects/{id}/usage?since=<기기 시간대 오프셋을 붙인 시각>, 응답을 ProjectUsage로 읽는다")
    func requestAndDecode() async throws {
        let (plugin, server) = client(.json(200, #"{"project_id":"proj_example_1","since":"2025-12-31T15:00:00Z","total_tokens":412300,"turns":7}"#))
        let usage = try await plugin.projectUsage(projectID: "proj_example_1", since: midnightSeoul, timeZone: seoul)
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/projects/proj_example_1/usage")
        #expect(request.queryItems == ["since": "2026-01-01T00:00:00+09:00"])
        #expect(request.header("Cookie") == "hermes_session_at=tok_example_1")
        #expect(usage == ProjectUsage(projectID: "proj_example_1", since: "2025-12-31T15:00:00Z", totalTokens: 412300, turns: 7))
    }

    @Test("쿼리의 + 는 %2B로 보낸다(폼 디코딩에서 공백이 되지 않게)")
    func plusIsPercentEncoded() async throws {
        let (plugin, server) = client(.json(200, #"{"project_id":"p","since":"2025-12-31T15:00:00Z","total_tokens":0,"turns":0}"#))
        _ = try await plugin.projectUsage(projectID: "p", since: midnightSeoul, timeZone: seoul)
        let raw = try #require(server.requests.first?.url.absoluteString)
        #expect(raw.contains("since=2026-01-01T00:00:00%2B09:00"))
        #expect(!raw.contains("+"))
    }

    @Test("UTC 시간대면 Z, 초 미만은 버린다, 프로젝트 id는 경로 조각으로 인코딩한다")
    func utcAndPathSegment() async throws {
        let (plugin, server) = client(.json(200, #"{"project_id":"a/b","since":"2026-01-01T00:00:00Z","total_tokens":0,"turns":0}"#))
        _ = try await plugin.projectUsage(projectID: "a/b", since: Date(timeIntervalSince1970: 1_767_225_600.75), timeZone: .gmt)
        let request = try #require(server.requests.first)
        #expect(request.queryItems == ["since": "2026-01-01T00:00:00Z"])
        #expect(request.url.absoluteString.contains("/projects/a%2Fb/usage"))
    }

    @Test("since 형식 오류 400 → .invalidRequest, 없는 프로젝트 404 → .notFound(.project)")
    func errors() async throws {
        let invalid = try ExampleFiles.load("plugin", "projects-usage-invalid-since.json")
        let (plugin, _) = client(invalid.mockOutcome())
        await #expect {
            _ = try await plugin.projectUsage(projectID: "proj_example_1", sinceText: "yesterday")
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
        let missing = try ExampleFiles.load("plugin", "projects-usage-not-found.json")
        let (plugin2, _) = client(missing.mockOutcome())
        await #expect {
            _ = try await plugin2.projectUsage(projectID: "proj_missing", since: Date(timeIntervalSince1970: 1_767_225_600), timeZone: .gmt)
        } throws: { error in
            if case .notFound(.project, _)? = error as? HejoError { return true }
            return false
        }
    }

    @Test("ProjectUsage는 snake_case로 왕복한다")
    func roundTrip() throws {
        let value = ProjectUsage(projectID: "p", since: "2026-01-01T00:00:00Z", totalTokens: 5, turns: 1)
        let data = try JSONEncoder().encode(value)
        let object = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(object == .object([
            "project_id": .string("p"), "since": .string("2026-01-01T00:00:00Z"), "total_tokens": .number(5), "turns": .number(1),
        ]))
        #expect(try JSONDecoder().decode(ProjectUsage.self, from: data) == value)
    }
}

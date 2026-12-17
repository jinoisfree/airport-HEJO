import Foundation
import Testing
@testable import HejoCore

@Suite("클로드 기억 연결과 읽기")
struct ClaudeMemoryClientTests {
    @Test func settingsAndReadOnlyItems() async throws {
        let server = MockServer()
        let api = PluginClient(baseURL: URL(string: "https://example.com")!,
                               credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
        let base = "/api/plugins/hejo_app/head/claude-memory"
        server.stub { request in
            switch (request.method, request.path) {
            case ("GET", base), ("PUT", base):
                return .json(200, #"{"revision":2,"folders":[{"id":"cf_a","path":"/example/memory","label":"app","enabled":true,"state":"ok","count":2}],"candidates":[]}"#)
            case ("POST", base + "/discover"):
                return .json(200, #"{"candidates":[{"path":"/example/memory","label":"app","count":2}]}"#)
            case ("GET", base + "/items"):
                return .json(200, #"{"items":[{"id":"cm_a","folder_id":"cf_a","name":"요약","description":"순서","type":"feedback","modified_at":null}],"next_cursor":"1"}"#)
            case ("GET", base + "/items/cm_a"):
                return .json(200, #"{"id":"cm_a","folder_id":"cf_a","name":"요약","description":"순서","type":"feedback","modified_at":null,"body":"결론부터"}"#)
            default: return .failure(.badServerResponse)
            }
        }
        let state = try await api.claudeMemorySettings()
        #expect(state.folders.first?.state == "ok")
        let candidates = try await api.discoverClaudeMemory(root: "/example")
        let candidate = try #require(candidates.first)
        let saved = try await api.saveClaudeMemorySettings(
            revision: state.revision, folders: [.init(path: candidate.path, enabled: true)])
        let page = try await api.claudeMemoryItems(folderID: saved.folders.first?.id, query: "순서", limit: 1, cursor: "0")
        let row = try #require(page.items.first)
        #expect(row.body == nil && row.folderID == "cf_a" && page.nextCursor == "1")
        let item = try await api.claudeMemoryItem(id: row.id)
        #expect(item.body == "결론부터")
        let requests = server.requests
        try #require(requests.count == 5)
        #expect(requests[1].queryItems.isEmpty)
        #expect(requests[1].bodyJSON?["root"] == .string("/example"))
        #expect(requests[2].queryItems.isEmpty)
        let put = try #require(JSONSerialization.jsonObject(with: requests[2].body) as? [String: Any])
        #expect(put["revision"] as? Int == 2)
        #expect((put["folders"] as? [[String: Any]])?.first?["enabled"] as? Bool == true)
        #expect(requests[3].queryItems == ["folder_id": "cf_a", "q": "순서", "limit": "1", "cursor": "0"])
    }
}

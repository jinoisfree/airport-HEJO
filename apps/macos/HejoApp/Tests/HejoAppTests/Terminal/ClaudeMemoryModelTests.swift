import Foundation
import HejoCore
import Testing

@testable import HejoApp

// 실제 PluginClient를 HeadMemoryService로 호출해 기본 구현으로 빠지거나 쓰기 요청이 나가면 실패한다.
@MainActor
private final class ClaudeReaderTransport: HTTPTransport {
    var enabled = true
    var beforeReply: ((String) -> Void)?
    var queries: [[String: String]] = []
    var methods: [String] = []

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = try #require(request.url)
        methods.append(request.httpMethod ?? "")
        let row = ClaudeMemoryItem(
            id: "cm_a", folderID: "cf_a", name: "순서", description: "요약부터", type: "feedback")
        let encoder = JSONEncoder()
        let data: Data
        switch url.lastPathComponent {
        case "claude-memory":
            let folder = ClaudeMemoryFolder(
                id: "cf_a", path: "/example/memory", label: "예제", enabled: enabled, state: "ok", count: 2)
            data = try encoder.encode(ClaudeMemorySettings(revision: 1, folders: [folder], candidates: []))
        case "items":
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
            queries.append(query)
            if query["cursor"] == nil {
                data = try encoder.encode(ClaudeMemoryPage(items: [row], nextCursor: "30"))
            } else {
                let more = ClaudeMemoryItem(
                    id: "cm_b", folderID: "cf_a", name: "참고", description: "링크", type: "reference")
                data = try encoder.encode(ClaudeMemoryPage(items: [row, more]))
            }
        case "cm_a":
            data = try encoder.encode(ClaudeMemoryItem(
                id: row.id, folderID: row.folderID, name: row.name, description: row.description,
                type: row.type, body: "결론부터 [가림]"))
        default:
            throw URLError(.badServerResponse)
        }
        beforeReply?(url.lastPathComponent)
        return HTTPResponse(status: 200, body: data)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        throw URLError(.unsupportedURL)
    }

    func makeModel() -> ClaudeMemoryModel {
        ClaudeMemoryModel(service: PluginClient(
            baseURL: URL(string: "https://example.com")!,
            credential: .sessionCookie("hermes_session_at=sample"), transport: self))
    }
}

@MainActor
@Suite("클로드 기억 읽기 전용 보기")
struct ClaudeMemoryModelTests {
    @Test func searchPageAndRead() async throws {
        let transport = ClaudeReaderTransport()
        let model = transport.makeModel()
        await model.reload(" 요약 ")
        let item = try #require(model.items.first)
        #expect(model.labels[item.folderID] == "예제")
        #expect(item.description == "요약부터" && item.body == nil)
        #expect(ClaudeMemoryModel.typeLabel(item.type) == "작업 방식")
        await model.loadMore()
        #expect(model.items.map(\.id) == ["cm_a", "cm_b"])
        #expect(model.nextCursor == nil)
        await model.select(item.id)
        #expect(model.detail?.body == "결론부터 [가림]")
        await model.reload("다음")
        #expect(model.detail == nil && model.selectedID == nil)
        #expect(transport.queries == [
            ["q": "요약", "limit": "30"], ["q": "요약", "limit": "30", "cursor": "30"],
            ["q": "다음", "limit": "30"]
        ])
        #expect(transport.methods.allSatisfy { $0 == "GET" })
    }

    @Test func disabledFolderDropsPageAndDetail() async {
        let transport = ClaudeReaderTransport()
        let model = transport.makeModel()
        await model.reload()
        await model.select("cm_a")
        #expect(model.detail != nil)
        transport.enabled = false
        await model.reload()
        #expect(model.items.isEmpty && model.labels.isEmpty)
        #expect(model.detail == nil && model.selectedID == nil && model.nextCursor == nil)
        #expect(transport.queries.count == 1)
    }

    @Test(arguments: ["items", "cm_a"])
    func disconnectedWhileWaiting(_ endpoint: String) async {
        let transport = ClaudeReaderTransport()
        let model = transport.makeModel()
        await model.reload()
        var cleared = false
        transport.beforeReply = { [weak model] path in
            guard path == endpoint else { return }
            cleared = true
            model?.clear()
        }
        if endpoint == "items" {
            await model.loadMore()
        } else {
            await model.select("cm_a")
        }
        #expect(cleared)
        #expect(model.items.isEmpty && model.nextCursor == nil)
        #expect(model.detail == nil && model.selectedID == nil)
        #expect(!model.loading && !model.detailLoading && model.error == nil)
    }
}

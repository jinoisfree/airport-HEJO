import Foundation
import Testing
@testable import HejoCore

@Suite("읽은 자리 알리기")
struct TopicReadTests {
    private let server = MockServer()
    private var api: PluginClient { PluginClient(transport: server.transport) }

    @Test func postsOnlyTheSequence() async throws {
        server.stub(.json(200, #"{"topic_id":"topic_a","seq":7}"#))
        try await api.markTopicRead(id: "topic_a", through: 7)
        #expect(server.requests.count == 1)
        let request = try #require(server.requests.first)
        #expect(request.method == "POST" && request.path == "/api/plugins/hejo_app/topics/topic_a/read")
        #expect(request.bodyJSON == .object(["seq": .number(7)]))
    }

    @Test func storedPositionIsNotUsed() async throws {
        server.stub(.json(200, "{}"))
        try await api.markTopicRead(id: "t", through: 1)
    }

    @Test func olderPluginThrowsOnce() async {
        server.stub(.json(404, #"{"detail":"Not Found"}"#))
        await #expect(throws: HejoError.self) { try await api.markTopicRead(id: "t", through: 1) }
        #expect(server.requests.count == 1)
    }
}

import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@Suite @MainActor struct BoardReplyIntegrationTests {
    @Test func replyIsReadWhenPresentedAndReplayDoesNotReopenIt() async throws {
        let reply = Fixture.message("reply_b", topic: "topic_b", seq: 2, text: "확인했어요")
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_b/messages", .ok(Fixture.page([reply])))
        }
        defer { h.cleanup() }
        let model = h.model
        let event = EventJSON.completed(
            topic: "topic_b", message: reply,
            delivery: Fixture.delivery("dlv_reply_b", message: "request_b", state: "done", reply: "reply_b"))
        h.server.emit("message.completed", id: "first", data: event)
        try #require(await waitUntil { model.hasUnreadReply("topic_b") })
        #expect(model.selectedTopicID == "topic_a")
        model.selectTopic("topic_b")
        try #require(await waitUntil { model.messages.items.last?.id == "reply_b" })
        #expect(model.hasUnreadReply("topic_b"))
        let topic = try #require(model.selectedTopic)
        let host = ViewProbe.host(
            MessageList(model: model, topic: topic).frame(height: 400).environment(\.appearsActive, true),
            width: 480)
        defer { withExtendedLifetime(host) {} }
        #expect(await waitUntil(timeout: .seconds(3)) {
            host.layoutSubtreeIfNeeded()
            return !model.hasUnreadReply("topic_b")
        })
        h.server.emit("message.completed", id: "replay", data: event)
        h.server.emit("message.completed", id: "other", data: EventJSON.completed(
            message: Fixture.message("reply_a", seq: 6, text: "새 답"),
            delivery: Fixture.delivery("dlv_reply_a", message: "request_a", state: "done")))
        try #require(await waitUntil { model.hasUnreadReply("topic_a") })
        #expect(!model.hasUnreadReply("topic_b"))
        model.shutdown()
        #expect(!model.hasUnreadReply("topic_a"))
    }
}

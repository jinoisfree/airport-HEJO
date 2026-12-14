import HejoCore
import Testing
@testable import HejoApp

@Suite struct ReplyReadTrackerTests {
    private func reply(_ seq: Int, topicID: String = "t1") -> Message {
        Message(
            id: "m\(seq)", topicID: topicID, seq: seq, authorKind: .agent,
            authorProfile: "atlas", deliveryID: "d\(seq)", text: "답변", state: .completed,
            createdAt: "2026-01-01T00:00:00Z")
    }

    @Test func onlyVisibleCompletedStaffRepliesCount() {
        var tracker = ReplyReadTracker()
        var message = reply(1)
        for state in [MessageState.streaming, .failed, .cancelled] {
            message.state = state
            tracker.observe(message)
        }
        message.state = .completed
        message.text = "[SILENT]"
        tracker.observe(message)
        message.text = "고객 메시지"
        message.deliveryID = nil
        tracker.observe(message)
        message.authorKind = .user
        tracker.observe(message)
        #expect(!tracker.hasUnreadReply("t1"))
    }

    @Test func olderEventsAndPartialReadsCannotHideANewerReply() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(4))
        tracker.observe(reply(2))
        tracker.markRead(topicID: "t1", through: 2)
        #expect(tracker.hasUnreadReply("t1"))
        tracker.markRead(topicID: "t1", through: 4)
        #expect(!tracker.hasUnreadReply("t1"))
        tracker.markRead(topicID: "t1", through: 2)
        tracker.observe(reply(4))
        #expect(!tracker.hasUnreadReply("t1"))
        tracker.observe(reply(5))
        #expect(tracker.hasUnreadReply("t1"))
    }

    @Test func aPageCanBeReadBeforeReplayAndOnlyForItsTopic() {
        var tracker = ReplyReadTracker()
        tracker.markRead(topicID: "t1", through: 3)
        tracker.observe(reply(3))
        tracker.observe(reply(3, topicID: "t2"))
        #expect(!tracker.hasUnreadReply("t1"))
        #expect(tracker.hasUnreadReply("t2"))
    }
}

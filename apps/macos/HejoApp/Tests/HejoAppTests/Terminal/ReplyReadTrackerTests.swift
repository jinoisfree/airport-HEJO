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
            tracker.observe(message, projectID: "p1")
        }
        message.state = .completed
        message.text = "[SILENT]"
        tracker.observe(message, projectID: "p1")
        message.text = "고객 메시지"
        message.deliveryID = nil
        tracker.observe(message, projectID: "p1")
        message.authorKind = .user
        tracker.observe(message, projectID: "p1")
        #expect(!tracker.hasUnreadReply("t1"))
        #expect(!tracker.hasUnreadReply(projectID: "p1"))
    }

    @Test func olderEventsAndPartialReadsCannotHideANewerReply() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(4), projectID: nil)
        tracker.observe(reply(2), projectID: nil)
        tracker.markRead(topicID: "t1", through: 2)
        #expect(tracker.hasUnreadReply("t1"))
        tracker.markRead(topicID: "t1", through: 4)
        #expect(!tracker.hasUnreadReply("t1"))
        tracker.markRead(topicID: "t1", through: 2)
        tracker.observe(reply(4), projectID: nil)
        #expect(!tracker.hasUnreadReply("t1"))
        tracker.observe(reply(5), projectID: nil)
        #expect(tracker.hasUnreadReply("t1"))
    }

    @Test func aPageCanBeReadBeforeReplayAndOnlyForItsTopic() {
        var tracker = ReplyReadTracker()
        tracker.markRead(topicID: "t1", through: 3)
        tracker.observe(reply(3), projectID: nil)
        tracker.observe(reply(3, topicID: "t2"), projectID: nil)
        #expect(!tracker.hasUnreadReply("t1"))
        #expect(tracker.hasUnreadReply("t2"))
    }

    // MARK: 프로젝트 단위 판정

    @Test func projectStaysUnreadUntilItsLastTopicIsRead() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(2, topicID: "t1"), projectID: "p1")
        tracker.observe(reply(5, topicID: "t2"), projectID: "p1")
        #expect(tracker.hasUnreadReply(projectID: "p1"))
        tracker.markRead(topicID: "t1", through: 2)
        #expect(tracker.hasUnreadReply(projectID: "p1"))
        tracker.markRead(topicID: "t2", through: 5)
        #expect(!tracker.hasUnreadReply(projectID: "p1"))
    }

    @Test func unreadDoesNotLeakToAnotherProject() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(1, topicID: "t1"), projectID: "p1")
        tracker.observe(reply(1, topicID: "t2"), projectID: "p2")
        tracker.markRead(topicID: "t2", through: 1)
        #expect(tracker.hasUnreadReply(projectID: "p1"))
        #expect(!tracker.hasUnreadReply(projectID: "p2"))
        #expect(!tracker.hasUnreadReply(projectID: "p3"))
    }

    @Test func projectLearnedLaterShowsTheExistingUnreadAndNilKeepsTheKnownValue() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(1), projectID: nil)
        #expect(tracker.hasUnreadReply("t1"))
        #expect(!tracker.hasUnreadReply(projectID: "p1"))
        tracker.noteProject(topicID: "t1", projectID: "p1")
        #expect(tracker.hasUnreadReply(projectID: "p1"))
        // 프로젝트를 모르는 다음 답이 이미 아는 값을 지우지 않는다.
        tracker.observe(reply(2), projectID: nil)
        #expect(tracker.hasUnreadReply(projectID: "p1"))
        // 마지막으로 알린 값으로 덮어쓴다.
        tracker.noteProject(topicID: "t1", projectID: "p2")
        #expect(!tracker.hasUnreadReply(projectID: "p1"))
        #expect(tracker.hasUnreadReply(projectID: "p2"))
    }

    @Test func removingATopicClearsItsProjectCopy() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(1, topicID: "t1"), projectID: "p1")
        tracker.remove(topicID: "t1")
        #expect(!tracker.hasUnreadReply(projectID: "p1"))
        #expect(tracker == ReplyReadTracker())
        // 같은 id로 다시 받은 답은 프로젝트를 모르면 어디에도 표시되지 않는다.
        tracker.observe(reply(2, topicID: "t1"), projectID: nil)
        #expect(!tracker.hasUnreadReply(projectID: "p1"))
    }
}

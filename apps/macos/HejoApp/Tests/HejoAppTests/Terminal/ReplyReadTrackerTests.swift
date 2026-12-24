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

    /// 비행기는 읽음과 무관하게 마지막 글이 답이었는지를 본다.
    @Test func finishedTurnsAreRememberedApartFromReading() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(3), projectID: "p1", quiet: true)
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 3 && tracker.endedWithAnswer(topicID: "t1"))
        #expect(!tracker.hasUnreadReply("t1") && tracker.unreadAuthors(projectID: "p1").isEmpty, "통화로 들은 답은 안 읽음이 아니다")
        var stopped = reply(5)
        stopped.state = .cancelled
        tracker.observe(stopped, projectID: "p1")
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 3 && !tracker.endedWithAnswer(topicID: "t1"))
        // 함께 돌던 글은 순번과 다른 순서로 끝난다. 나중에 끝난 것이 답이면 답이다.
        tracker.observe(reply(4), projectID: "p1")
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 4 && tracker.endedWithAnswer(topicID: "t1"))
        tracker.remove(topicID: "t1")
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 0)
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

    // MARK: 답한 직원

    private func reply(_ seq: Int, by author: String, topicID: String = "t1") -> Message {
        var message = reply(seq, topicID: topicID)
        message.authorProfile = author
        return message
    }

    @Test func unreadAuthorsAreForgottenAsTheirRepliesAreRead() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(2, by: "atlas"), projectID: "p1")
        tracker.observe(reply(4, by: "sora"), projectID: "p1")
        tracker.observe(reply(1, by: "mina", topicID: "t2"), projectID: "p1")
        tracker.observe(reply(1, by: "juno", topicID: "t3"), projectID: "p2")
        #expect(tracker.unreadAuthors(projectID: "p1") == ["atlas", "sora", "mina"])
        #expect(tracker.unreadAuthors(projectID: "p2") == ["juno"])
        tracker.markRead(topicID: "t1", through: 2)
        #expect(tracker.unreadAuthors(projectID: "p1") == ["sora", "mina"])
        tracker.markRead(topicID: "t1", through: 4)
        #expect(tracker.unreadAuthors(projectID: "p1") == ["mina"])
        tracker.remove(topicID: "t2")
        #expect(tracker.unreadAuthors(projectID: "p1").isEmpty)
    }

    /// 순번은 시작한 순서라 먼저 시작한 답이 나중에 끝날 수 있다.
    @Test func anEarlierStartedReplyThatFinishesLateStillCounts() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(5, by: "sora"), projectID: "p1")
        tracker.observe(reply(4, by: "atlas"), projectID: "p1")
        #expect(tracker.unreadAuthors(projectID: "p1") == ["atlas", "sora"])
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 5)
    }

    @Test func repliesAlreadyReadOrNotRealAnswersHaveNoUnreadAuthor() {
        var tracker = ReplyReadTracker()
        tracker.markRead(topicID: "t1", through: 3)
        tracker.observe(reply(3, by: "atlas"), projectID: "p1")
        var silent = reply(4, by: "sora")
        silent.text = "[SILENT]"
        tracker.observe(silent, projectID: "p1")
        var stopped = reply(5, by: "mina")
        stopped.state = .cancelled
        tracker.observe(stopped, projectID: "p1")
        #expect(tracker.unreadAuthors(projectID: "p1").isEmpty)
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 3)
    }

    @Test func unreadAuthorsFollowTheProjectLearnedLater() {
        var tracker = ReplyReadTracker()
        tracker.observe(reply(1, by: "atlas"), projectID: nil)
        #expect(tracker.unreadAuthors(projectID: "p1").isEmpty)
        tracker.noteProject(topicID: "t1", projectID: "p1")
        #expect(tracker.unreadAuthors(projectID: "p1") == ["atlas"])
    }

    @Test func readingDoesNotChangeTheLatestAnswer() {
        var tracker = ReplyReadTracker()
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 0)
        tracker.observe(reply(6), projectID: "p1")
        tracker.markRead(topicID: "t1", through: 9)
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 6)
        tracker.remove(topicID: "t1")
        #expect(tracker.latestAnswerSeq(topicID: "t1") == 0)
    }
}

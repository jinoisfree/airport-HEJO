import HejoCore
import Testing

@testable import HejoApp

@Suite struct InstagramActivityTests {
    private func topic(_ id: String, project: String = "p") -> Topic {
        Topic(id: id, projectID: project, title: id, flightNo: 1, flightCode: "HJ1",
              status: .holding, createdAt: "", updatedAt: "",
              origin: TopicOrigin(kind: "customer", source: CustomerSource.instagram, hermesSessionID: id))
    }

    private func message(_ id: String, seq: Int) -> Message {
        Message(id: "\(id)_\(seq)", topicID: id, seq: seq, authorKind: .agent,
                text: "고객 문의", state: .completed, createdAt: "")
    }

    @Test func acceptsOnlyImportedInstagramMessagesForMatchingTopic() {
        var activity = InstagramActivity()
        let a = topic("a")
        let incoming = message("a", seq: 1)
        var other = a
        other.origin?.kind = "unknown"
        #expect(activity.observe(topic: other, message: incoming) == false)
        other.origin = nil
        #expect(activity.observe(topic: other, message: incoming) == false)
        other = a
        other.origin?.source = CustomerSource.naverTalk
        #expect(activity.observe(topic: other, message: incoming) == false)
        #expect(activity.observe(topic: topic("b"), message: incoming) == false)

        var user = incoming
        user.authorKind = .user
        var delivered = incoming
        delivered.deliveryID = "d"
        var streaming = incoming
        streaming.state = .streaming
        for rejected in [user, delivered, streaming] {
            #expect(activity.observe(topic: a, message: rejected) == false)
        }
        #expect(!activity.isUnread(topicID: a.id))
        #expect(activity.observe(topic: a, message: incoming) == true)
        #expect(activity.isUnread(topicID: a.id))
    }

    @Test func lateLookupPreservesArrivalOrder() {
        var activity = InstagramActivity()
        let a = topic("a"), b = topic("b"), c = topic("c")
        #expect(activity.observe(topic: b, message: message("b", seq: 1), arrival: 5) == true)
        #expect(activity.observe(topic: a, message: message("a", seq: 2), arrival: 0) == true)
        #expect(activity.ordered([c, a, b]) == [b, a, c])
        #expect(activity.observe(topic: c, message: message("c", seq: 1)) == true)
        #expect(activity.ordered([c, a, b]) == [c, b, a])
    }

    @Test func readingPreservesOrderAndRejectsReplays() {
        var activity = InstagramActivity()
        let a = topic("a"), b = topic("b"), c = topic("c"), d = topic("d")
        let topics = [d, a, c, b]
        #expect(activity.ordered(topics) == topics)
        #expect(activity.observe(topic: a, message: message("a", seq: 9)) == true)
        #expect(activity.observe(topic: b, message: message("b", seq: 1)) == true)
        activity.markRead(topicID: b.id)
        #expect(activity.ordered(topics) == [b, a, d, c])
        #expect(activity.isUnread(topicID: a.id))
        #expect(!activity.isUnread(topicID: b.id))
        activity.markRead(topicID: a.id)
        for seq in [9, 8] {
            #expect(activity.observe(topic: a, message: message("a", seq: seq)) == false)
        }
        #expect(!activity.isUnread(topicID: a.id))
        #expect(activity.ordered(topics) == [b, a, d, c])
        #expect(activity.observe(topic: a, message: message("a", seq: 10)) == true)
        #expect(activity.isUnread(topicID: a.id))
        #expect(activity.ordered(topics) == [a, b, d, c])
    }

    @Test func arrivalMarksOnlyItsProjectUntilEveryTopicIsRead() {
        var activity = InstagramActivity()
        let a = topic("a", project: "p1"), b = topic("b", project: "p1"), c = topic("c", project: "p2")
        #expect(!activity.hasUnread(projectID: "p1"))
        #expect(activity.observe(topic: a, message: message("a", seq: 1)) == true)
        #expect(activity.observe(topic: b, message: message("b", seq: 1)) == true)
        #expect(activity.hasUnread(projectID: "p1"))
        #expect(!activity.hasUnread(projectID: "p2"))
        activity.markRead(topicID: a.id)
        #expect(activity.hasUnread(projectID: "p1"))
        activity.markRead(topicID: b.id)
        #expect(!activity.hasUnread(projectID: "p1"))

        #expect(activity.observe(topic: c, message: message("c", seq: 1)) == true)
        #expect(activity.hasUnread(projectID: "p2"))
        activity.remove(topicID: c.id)
        #expect(!activity.hasUnread(projectID: "p2"))
    }
}

import Foundation
import HejoCore
import Testing

@testable import HejoApp

private func instagramTopic(_ id: String, no: Int, project: String = "proj_a") -> String {
    Fixture.customerTopic(id, title: "고객 문의", no: no, source: "instagram", project: project)
}

private extension MockHejoServer {
    func importedMessage(_ topic: String, seq: Int, eventID: String) {
        let id = "msg_\(topic)_\(seq)"
        // Fixture.message는 직원 답에 기본 전달 ID를 붙인다. 고객 채널에서 가져온 행은 전달이 없다.
        let message = Fixture.message(id, topic: topic, seq: seq, text: "고객 문의")
            .replacingOccurrences(of: #""delivery_id":"dlv_\#(id)""#, with: #""delivery_id":null"#)
        emit("message.created", id: eventID, data:
            #"{"topic_id":"\#(topic)","message":\#(message),"deliveries":[]}"#)
    }
}

@Suite @MainActor struct InstagramArrivalFlowTests {
    @Test func existingTopicMovesUpWithoutChangingSelectionAndReplayKeepsItRead() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                instagramTopic("topic_a", no: 1), instagramTopic("topic_b", no: 2),
            ], counts: Fixture.counts)))
        }
        defer { h.cleanup() }
        let m = h.model
        let revision = m.instagramArrivalRevision
        h.server.importedMessage("topic_b", seq: 1, eventID: "b1")
        #expect(await waitUntil { m.displayedTopics.first?.id == "topic_b" })
        #expect(m.selectedTopicID == "topic_a")
        #expect(m.isInstagramUnread("topic_b"))
        m.selectTopic("topic_b")
        #expect(await waitUntil { m.messages.hasLoadedInitialPage })
        #expect(!m.isInstagramUnread("topic_b"))

        // 다음 이벤트가 처리될 때까지 기다려 재생 이벤트의 효과를 함께 확인한다.
        h.server.importedMessage("topic_b", seq: 1, eventID: "replay")
        h.server.importedMessage("topic_a", seq: 3, eventID: "a3")
        #expect(await waitUntil { m.isInstagramUnread("topic_a") })
        #expect(!m.isInstagramUnread("topic_b"))
        #expect(m.instagramArrivalRevision == revision + 2)
        #expect(m.displayedTopics.map(\.id) == ["topic_a", "topic_b"])
    }

    @Test func selectedTopicStaysUnreadThroughAutomaticReplyUntilReselected() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([instagramTopic("topic_a", no: 1)])))
        }
        defer { h.cleanup() }
        let m = h.model
        let revision = m.instagramArrivalRevision
        h.server.importedMessage("topic_a", seq: 3, eventID: "a3")
        let reply = Fixture.message("reply", seq: 4, text: "직원 답", state: "streaming")
        h.server.emit("message.created", id: "reply", data:
            #"{"topic_id":"topic_a","message":\#(reply),"deliveries":[]}"#)
        #expect(await waitUntil { m.messages.items.last?.id == "reply" })
        #expect(m.isInstagramUnread("topic_a"))
        #expect(m.instagramArrivalRevision == revision + 1)
        m.selectTopic("topic_a")
        #expect(!m.isInstagramUnread("topic_a"))
        #expect(m.messages.items.last?.id == "reply")
        #expect(h.server.writes.isEmpty)
    }

    @Test func createdTopicAndFirstMessageProduceOneUnreadRow() async {
        let topic = instagramTopic("topic_new", no: 3)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
            $0.plugin("GET", "/topics/topic_new", .ok(topic))
        }
        defer { h.cleanup() }
        let m = h.model
        let revision = m.instagramArrivalRevision
        h.server.emit("topic.updated", id: "new", data:
            #"{"topic":\#(topic),"previous_status":null,"reason":"created","takeoff":false}"#)
        h.server.importedMessage("topic_new", seq: 1, eventID: "first")
        #expect(await waitUntil { m.isInstagramUnread("topic_new") && m.displayedTopics.first?.id == "topic_new" })
        #expect(m.displayedTopics.map(\.id) == ["topic_new", "topic_a", "topic_b"])
        #expect(m.instagramArrivalRevision == revision + 1)
        #expect(m.selectedTopicID == "topic_a")
    }

    @Test func offPageTopicIsPromotedAfterOneTransientLookupFailure() async {
        let attempts = LockedCounter()
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.topic("topic_a", title: "일반", no: 1),
            ], after: "next", counts: Fixture.counts)))
            $0.plugin("GET", "/topics/topic_b") { _ in
                attempts.next() == 0 ? .failure(.timedOut) : .ok(instagramTopic("topic_b", no: 2))
            }
        }
        defer { h.cleanup() }
        let m = h.model
        h.server.importedMessage("topic_b", seq: 8, eventID: "off-page")
        #expect(await waitUntil { m.displayedTopics.first?.id == "topic_b" })
        #expect(h.server.sent("GET", "/topics/topic_b").count == 2)
        #expect(m.isInstagramUnread("topic_b"))
        #expect(m.selectedTopicID == "topic_a")
        #expect(m.displayedTopics.map(\.id) == ["topic_b", "topic_a"])
    }

    @Test func activeBoardExcludesDoneArchivedAndOtherProjectTopics() async {
        let active = instagramTopic("active", no: 5).replacingOccurrences(of: "DEPARTED", with: "BOARDING")
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.topic("topic_a", title: "진행 중", no: 1, status: "BOARDING"),
            ], counts: Fixture.counts)))
            $0.plugin("GET", "/topics/done", .ok(instagramTopic("done", no: 2)))
            $0.plugin("GET", "/topics/other", .ok(instagramTopic("other", no: 4, project: "proj_b")
                .replacingOccurrences(of: "DEPARTED", with: "BOARDING")))
            $0.plugin("GET", "/topics/active", .ok(active))
        }
        defer { h.cleanup() }
        let m = h.model
        m.setFilter(.active)
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        let revision = m.instagramArrivalRevision
        for id in ["done", "other", "active"] {
            h.server.importedMessage(id, seq: 1, eventID: id)
        }
        #expect(await waitUntil { m.isInstagramUnread("done") && m.isInstagramUnread("other") && m.isInstagramUnread("active") })
        #expect(m.displayedTopics.map(\.id) == ["active", "topic_a"])
        #expect(m.instagramArrivalRevision == revision + 1)
        let archived = active.replacingOccurrences(of: #""archived":false"#, with: #""archived":true"#)
        h.server.emit("topic.updated", id: "archive", data:
            #"{"topic":\#(archived),"previous_status":"BOARDING","reason":"archived","takeoff":false}"#)
        #expect(await waitUntil { m.displayedTopics.map(\.id) == ["topic_a"] })
        h.server.emit("topic.updated", id: "restore", data:
            #"{"topic":\#(active),"previous_status":"BOARDING","reason":"unarchived","takeoff":false}"#)
        h.server.importedMessage("active", seq: 2, eventID: "restored-message")
        #expect(await waitUntil { m.instagramArrivalRevision == revision + 2 })
        #expect(m.displayedTopics.map(\.id) == ["active", "topic_a"])
        #expect(m.topicFilter == .active)
        #expect(m.selectedProjectID == "proj_a")
        #expect(m.selectedTopicID == "topic_a")
        m.setFilter(.all)
        m.selectProject("proj_b")
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        #expect(m.displayedTopics.map(\.id) == ["other", "topic_z"])
        #expect(m.isInstagramUnread("other"))
    }
}

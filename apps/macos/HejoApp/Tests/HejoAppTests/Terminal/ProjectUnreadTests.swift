// GATES 프로젝트 박스의 안 읽음 집계를 모의 서버로 확인한다(임시 환경, 실제 키체인·`~/.hermes` 무관).
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private func topicUpdated(_ topic: String) -> String {
    #"{"topic":\#(topic),"previous_status":"BOARDING","reason":"status","takeoff":false}"#
}

@Suite @MainActor struct ProjectUnreadTests {
    /// 보고 있지 않은 프로젝트(proj_b)의 주제에 답이 오면 그 프로젝트만 표시되고, 그 주제에서 답이 보이면 꺼진다.
    @Test func replyInAnotherProjectMarksOnlyThatProjectUntilShown() async throws {
        let reply = Fixture.message("reply_z", topic: "topic_z", seq: 2, text: "정리했어요")
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_b", .ok(Fixture.project(
                "proj_b", "가계부 자동화", lead: nil, members: [Fixture.member("nova", "Nova", role: "researcher")], topics: 1)))
            $0.plugin("GET", "/topics/topic_z/messages", .ok(Fixture.page([reply])))
        }
        defer { h.cleanup() }
        let model = h.model
        #expect(model.selectedProjectID == "proj_a")
        #expect(!model.hasUnread(projectID: "proj_a"))
        #expect(!model.hasUnread(projectID: "proj_b"))

        h.server.emit("topic.updated", id: "z-up", data: topicUpdated(
            Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova")))
        h.server.emit("message.completed", id: "z-done", data: EventJSON.completed(
            topic: "topic_z", message: reply,
            delivery: Fixture.delivery("dlv_reply_z", message: "request_z", profile: "nova", state: "done", reply: "reply_z")))
        try #require(await waitUntil { model.hasUnread(projectID: "proj_b") })
        #expect(!model.hasUnread(projectID: "proj_a"))
        #expect(model.selectedTopicID == "topic_a")

        model.selectProject("proj_b", topic: "topic_z")
        try #require(await waitUntil { model.messages.items.last?.id == "reply_z" })
        // 주제를 열었어도 답이 화면에 보이기 전에는 남는다.
        #expect(model.hasUnread(projectID: "proj_b"))
        let topic = try #require(model.selectedTopic)
        let host = ViewProbe.host(
            MessageList(model: model, topic: topic).frame(height: 400).environment(\.appearsActive, true),
            width: 480)
        defer { withExtendedLifetime(host) {} }
        #expect(await waitUntil(timeout: .seconds(3)) {
            host.layoutSubtreeIfNeeded()
            return !model.hasUnread(projectID: "proj_b")
        })
        #expect(!model.hasUnread(projectID: "proj_a"))
    }

    /// 같은 프로젝트의 두 주제 중 하나만 읽으면 유지되고 마지막을 읽으면 꺼진다(프로젝트는 주제 목록에서 찾는다).
    @Test func oneOfTwoTopicsReadKeepsTheProjectMarkUntilTheLast() async throws {
        let replyA = Fixture.message("reply_a2", topic: "topic_a", seq: 7, text: "다시 정리했어요")
        let replyB = Fixture.message("reply_b", topic: "topic_b", seq: 2, text: "견적 보냈어요")
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_b/messages", .ok(Fixture.page([replyB])))
        }
        defer { h.cleanup() }
        let model = h.model
        // 화면을 띄우지 않으므로 topic_a의 답도 읽히지 않는다.
        h.server.emit("message.completed", id: "a-done", data: EventJSON.completed(
            message: replyA, delivery: Fixture.delivery("dlv_reply_a2", message: "request_a", state: "done", reply: "reply_a2")))
        h.server.emit("message.completed", id: "b-done", data: EventJSON.completed(
            topic: "topic_b", message: replyB,
            delivery: Fixture.delivery("dlv_reply_b", message: "request_b", state: "done", reply: "reply_b")))
        try #require(await waitUntil { model.hasUnreadReply("topic_a") && model.hasUnreadReply("topic_b") })
        #expect(model.hasUnread(projectID: "proj_a"))
        #expect(!model.hasUnread(projectID: "proj_b"))

        model.replyDisplayed(try decoded(replyA))
        #expect(!model.hasUnreadReply("topic_a"))
        #expect(model.hasUnread(projectID: "proj_a"))

        model.selectTopic("topic_b")
        try #require(await waitUntil { model.messages.items.last?.id == "reply_b" })
        model.replyDisplayed(try #require(model.messages.items.last))
        #expect(!model.hasUnread(projectID: "proj_a"))
    }

    /// 프로젝트가 BOARDING인 혼합 상태: 안 읽음이 있어도 글자판은 BOARDING 그대로이고 점이 붙는다.
    @Test func boardingProjectKeepsItsWordAndShowsTheDot() async throws {
        let reply = Fixture.message("reply_z", topic: "topic_z", seq: 2, text: "중간 보고")
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_b", .ok(Fixture.project(
                "proj_b", "가계부 자동화", lead: nil, members: [Fixture.member("nova", "Nova", role: "researcher")],
                topics: 2, status: "BOARDING")))
        }
        defer { h.cleanup() }
        let model = h.model
        h.server.emit("topic.updated", id: "z-up", data: topicUpdated(
            Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova")))
        h.server.emit("message.completed", id: "z-done", data: EventJSON.completed(
            topic: "topic_z", message: reply,
            delivery: Fixture.delivery("dlv_reply_z", message: "request_z", profile: "nova", state: "done", reply: "reply_z")))
        try #require(await waitUntil {
            model.hasUnread(projectID: "proj_b") && model.projects.items.first { $0.id == "proj_b" }?.status == .boarding
        })
        let project = try #require(model.projects.items.first { $0.id == "proj_b" })
        let gate = GatePresentation(status: project.status, hasUnread: model.hasUnread(projectID: project.id))
        #expect(gate.word == "BOARDING")
        #expect(gate.showsUnreadDot)
        #expect(!gate.isArrived)
        #expect(gate.ink == Color(hex: 0x5FE0A0, opacity: 1))
    }

    /// 다른 프로젝트의 인스타 주제에 고객 메시지가 오면 그 프로젝트가 표시되고, 주제를 고르면 꺼진다.
    @Test func instagramArrivalMarksItsProjectUntilTheTopicIsSelected() async throws {
        let instagram = Fixture.customerTopic("ig_b", title: "고객 문의", no: 4, source: "instagram", project: "proj_b")
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/ig_b", .ok(instagram))
            $0.plugin("GET", "/topics/ig_b/messages", .ok(Fixture.page([])))
            $0.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page([instagram], counts: Fixture.counts)))
        }
        defer { h.cleanup() }
        let model = h.model
        let message = Fixture.message("msg_ig_b_1", topic: "ig_b", seq: 1, text: "고객 문의")
            .replacingOccurrences(of: #""delivery_id":"dlv_msg_ig_b_1""#, with: #""delivery_id":null"#)
        h.server.emit("message.created", id: "ig", data: #"{"topic_id":"ig_b","message":\#(message),"deliveries":[]}"#)
        try #require(await waitUntil { model.hasUnread(projectID: "proj_b") })
        #expect(!model.hasUnread(projectID: "proj_a"))
        #expect(model.isInstagramUnread("ig_b"))

        model.selectProject("proj_b", topic: "ig_b")
        #expect(await waitUntil { !model.hasUnread(projectID: "proj_b") })
        #expect(!model.isInstagramUnread("ig_b"))
    }

    private func decoded(_ json: String) throws -> Message {
        try JSONDecoder().decode(Message.self, from: Data(json.utf8))
    }
}

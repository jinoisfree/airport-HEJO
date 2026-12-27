import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct LightHeaderTests {
    private func open(_ harness: TerminalHarness) {
        let model = harness.model
        model.installPresentation(settings: PetSettings(defaults: harness.settings))
        model.presentation.onSwitch = { _ in true }
        #expect(model.switchTerminalMode())
    }

    @Test func missingHeadDoesNotEnableNewTopicOrExposeEmployeeRows() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0, assigned: false) }
        defer { h.cleanup() }
        open(h)
        let m = h.model
        try #require(await waitUntil { m.lightHeadUnassigned })
        #expect(PetSettings(defaults: h.settings).lastTerminalMode == .light)
        #expect(!m.lightReady && m.lightTopicSummary.topics.isEmpty)
        #expect(m.lightTopicSummary.runningCount == nil && m.lightTopicSummary.waitingCount == nil)
        m.startLightTopic()
        #expect(m.topicStart == nil && h.server.writes.isEmpty)
    }

    @Test func missingPagesOrEventsNeverGiveFalseZero() {
        var page = ListState<Topic>()
        page.hasLoadedInitialPage = true
        page.hasMoreBelow = true
        func summary(_ board: PendingBoard? = PendingBoard(), stream: EventStreamStatus = .live) -> LightTopicSummary {
            LightTopicSummary(projectID: "tower", page: page, pending: board, stream: stream)
        }
        #expect(summary().runningCount == nil && summary().waitingCount == nil)
        page.hasMoreBelow = false
        #expect(summary().runningCount == 0 && summary().waitingCount == 0)
        #expect(summary(PendingBoard(truncated: true)).waitingCount == nil)
        #expect(summary(nil).waitingCount == nil)
        #expect(summary(stream: .reconnecting(attempt: 1)).runningCount == nil)
    }

    @Test func searchAndWaitingSelectionPreserveDraftsAndNeverReply() async throws {
        let project = ControlRoomScene.projectID
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([
                Fixture.topic("work", project: project, title: "문서 정리", no: 2, status: "BOARDING", recipient: "default"),
                Fixture.topic("check", project: project, title: "일정 확인", no: 1, status: "PAGING", recipient: "default"),
            ], counts: #"{"all":2,"active":2,"done":0}"#)))
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([
                Fixture.question("question", project: project, topic: "check"),
                Fixture.approval("approval", project: project, topic: "check"),
                Fixture.question("elsewhere", topic: "topic_a"),
            ])))
            for id in ["work", "check"] { server.plugin("GET", "/topics/\(id)/messages", .ok(Fixture.page([]))) }
        }
        defer { h.cleanup() }
        open(h)
        let m = h.model
        try #require(await waitUntil { m.lightTopicSummary.complete })
        let summary = m.lightTopicSummary
        #expect(summary.runningCount == 1 && summary.waitingCount == 1)
        #expect(summary.rows(.topics, query: " 정리 ").map(\.id) == ["work"])
        #expect(summary.rows(.topics, query: "hj001").map(\.id) == ["check"])
        #expect(m.selectLightTopic("work", from: .running))
        m.setDraftText("첫 초안")
        h.server.emit("message.completed", id: "reply", data: EventJSON.completed(
            topic: "check", message: Fixture.message("answer", topic: "check", seq: 2, text: "답"),
            delivery: Fixture.delivery("dlv_answer", message: "request", state: "done", reply: "answer")))
        try #require(await waitUntil { m.hasUnreadReply("check") })
        #expect(!m.selectLightTopic("topic_a", from: .waiting))
        #expect(m.selectLightTopic("check", from: .waiting))
        #expect(m.presentation.pendingFocusTopicID == "check" && m.pendingForSelectedTopic.count == 2)
        #expect(m.draft.text.isEmpty && m.hasUnreadReply("check"))
        #expect(m.selectLightTopic("work", from: .topics))
        #expect(m.draft.text == "첫 초안" && h.server.writes.isEmpty)
    }

    // 헤드가 맡긴 일의 승인도 간단 창의 '확인 필요'에 관제실 주제로 세고, 고르면 그 카드로 이동한다(d7a1a6d8 REQ-02 AC-01).
    @Test func delegatedApprovalCountsAndFocusesInTheHeadTopic() async throws {
        let topic = ControlRoomScene.topicID
        let origin = #","origin":{"topic_id":"\#(topic)","project_id":"\#(ControlRoomScene.projectID)","message_id":"msg_head"}}"#
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([
                String(Fixture.approval("delegated", project: "proj_b", topic: "topic_z").dropLast()) + origin,
                Fixture.approval("direct", project: "proj_b", topic: "topic_z"),
            ])))
        }
        defer { h.cleanup() }
        open(h)
        let m = h.model
        try #require(await waitUntil { m.lightTopicSummary.complete && m.lightTopicSummary.waitingCount != nil })
        #expect(m.lightTopicSummary.waitingCount == 1 && m.lightTopicSummary.waiting.map(\.id) == [topic])
        #expect(m.selectLightTopic(topic, from: .waiting))
        #expect(m.presentation.pendingFocusTopicID == topic && m.pendingForSelectedTopic.map(\.id) == ["delegated"])
        #expect(m.selectLightTopic(topic, from: .topics))
        #expect(m.presentation.pendingFocusTopicID == nil)
    }

    // 맡긴 일이 있는 주제는 전체 터미널의 주제 줄과 같은 상태로 보이고, '진행 중'도 그 상태로 센다(계약 8절).
    @Test(.oneWindow) func delegatedTopicsShowTheSameStatusAsTheFullTerminal() async throws {
        keepTestLoopRunning()
        let project = ControlRoomScene.projectID
        func topic(_ id: String, no: Int, status: String, waiting: String? = nil) -> String {
            let base = Fixture.topic(id, project: project, title: "주제 \(no)", no: no, status: status, recipient: "default")
            guard let waiting else { return base }
            return base.dropLast() + #","waiting_on":[{"delegation_id":"dlg_\#(no)","profile":"nova","topic_id":"topic_z","state":"\#(waiting)"}]}"#
        }
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([
                topic("handed", no: 4, status: "DEPARTED", waiting: "working"),
                topic("failed", no: 3, status: "BOARDING", waiting: "failed"),
                topic("asked", no: 2, status: "DEPARTED", waiting: "working"),
                topic("done", no: 1, status: "DEPARTED"),
            ], counts: #"{"all":4,"active":3,"done":1}"#)))
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("approval", project: project, topic: "asked")])))
            for id in ["handed", "failed", "asked", "done"] { server.plugin("GET", "/topics/\(id)/messages", .ok(Fixture.page([]))) }
        }
        defer { h.cleanup() }
        open(h)
        let m = h.model
        try #require(await waitUntil { m.lightTopicSummary.runningCount != nil && m.lightTopicSummary.waitingCount != nil })
        let summary = m.lightTopicSummary
        #expect(summary.running.map(\.id) == ["handed"] && summary.runningCount == 1)
        #expect(summary.waiting.map(\.id) == ["asked"])

        let list = LightTopicList(model: m, kind: .topics, query: .constant("")) {}
        let window = RowInteraction.show(list.environment(\.palette, TerminalPalette.make(isDark: true)), size: CGSize(width: 306, height: 400))
        defer { RowInteraction.close(window) }
        var labels: [String] = []
        for (id, word) in [("handed", "BOARDING"), ("failed", "DELAYED"), ("asked", "PAGING"), ("done", "DEPARTED")] {
            let topic = try #require(summary.topics.first { $0.id == id })
            #expect(m.waitingEntry(topic).status.rawValue == word)
            let shown = await waitUntil {
                labels = StudioViewLabels.collect(window)
                return labels.contains("\(topic.title), \(topic.flightCode), \(word)")
            }
            #expect(shown, "\(id): \(labels)")
        }
    }

    @Test func newTopicCancelThenRetryUsesOneRequestIdentity() async throws {
        let project = ControlRoomScene.projectID
        let path = "/projects/\(project)/topics/start"
        let topic = Fixture.topic("new", project: project, title: "새 업무", no: 2, recipient: "default")
        let message = Fixture.message("first", topic: "new", seq: 1, user: true, text: "새 업무")
        let delivery = Fixture.delivery("queued", message: "first", profile: "default", state: "queued")
        let result = #"{"topic":\#(topic),"message":\#(message),"deliveries":[\#(delivery)],"recipient_rule":"lead"}"#
        let replies = SequenceResponder([.failure(.timedOut), .created(result)])
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("POST", path) { replies.next($0) }
            server.plugin("GET", "/topics/new", .ok(topic))
            server.plugin("GET", "/topics/new/messages", .ok(Fixture.page([message])))
        }
        defer { h.cleanup() }
        open(h)
        let m = h.model
        try #require(await waitUntil { m.lightTopicSummary.complete })
        m.startLightTopic()
        m.setTopicStartText("  ")
        #expect(!m.canSendTopicStart)
        await m.perform(.dismissOverlay)
        #expect(h.server.writes.isEmpty)
        m.startLightTopic()
        m.setTopicStartText("새 업무")
        await m.perform(.sendTopicStart)
        try #require(m.topicStart?.phase == .unknownResult)
        await m.perform(.retryTopicStart)
        let writes = h.server.sent("POST", path)
        try #require(writes.count == 2)
        #expect(writes[0].bodyText == writes[1].bodyText && writes[0].json["client_message_id"] != nil)
        #expect(await waitUntil { m.selectedTopicID == "new" && m.messages.items.map(\.id) == ["first"] })
        #expect(m.lightTopicSummary.topics.filter { $0.id == "new" }.count == 1)
    }

    @Test func draggingBackToOriginDoesNotCollapse() throws {
        let pointer = LightRoomPointer.PointerView(frame: CGRect(x: 0, y: 0, width: 150, height: 138))
        var clicks = 0
        pointer.click = { clicks += 1 }
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 24), modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        pointer.mouseDown(with: try event(.leftMouseDown, 20))
        pointer.mouseDragged(with: try event(.leftMouseDragged, 32))
        pointer.mouseUp(with: try event(.leftMouseUp, 20))
        #expect(clicks == 0)
        pointer.mouseDown(with: try event(.leftMouseDown, 20))
        pointer.mouseUp(with: try event(.leftMouseUp, 22))
        #expect(clicks == 1)
    }
}

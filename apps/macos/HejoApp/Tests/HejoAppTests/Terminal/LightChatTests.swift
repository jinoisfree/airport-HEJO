import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct LightChatTests {
    @Test func remembersOnlyVisibleRowsUntilTopicOrConnectionEnds() {
        let positions = ChatReadingPosition()
        let fraction = MessageScrollPolicy.visibleFraction(height: 200, viewport: CGRect(x: 0, y: 50, width: 356, height: 80))
        #expect(fraction == 0.25)
        #expect(MessageScrollPolicy.visibleFraction(height: 200, viewport: CGRect(x: 0, y: 200, width: 356, height: 80)) == nil)
        #expect(MessageScrollPolicy.visibleFraction(height: 200, viewport: CGRect(x: 0, y: -80, width: 356, height: 80)) == nil)
        positions["a"] = .init(id: "first", seq: 1, fraction: 0.25)
        positions["b"] = .init(id: "second", seq: 2, fraction: 0.5)
        positions.remove(topicID: "a")
        #expect(positions["a"] == nil && positions["b"]?.fraction == 0.5)
        positions.removeAll()
        #expect(positions["b"] == nil)
    }

    @Test func restoreLoadsMissingPageAndSkipsInvisibleRowsUnlessUserJumps() {
        var page = ListState<Message>()
        let saved = ChatReadingPosition.Row(id: "m5", seq: 5, fraction: 0.3)
        func destination(focus: Bool = false, latest: Bool = false) -> MessageScrollPolicy.Destination {
            MessageScrollPolicy.destination(state: page, saved: saved, pendingIDs: ["pending-a", "pending-b"],
                                            focusPending: focus, latest: latest)
        }
        func row(_ seq: Int, text: String) -> Message {
            Message(id: "m\(seq)", topicID: "topic", seq: seq, authorKind: .agent, text: text,
                    state: .completed, createdAt: Fixture.ts)
        }
        page.items = [row(6, text: "최근 답")]
        page.hasMoreAbove = true
        #expect(destination() == .olderPage(firstID: "m6"))
        page.items = [row(3, text: "예전 답"), row(5, text: "답")] + page.items
        #expect(destination() == .row(saved))
        page.items[1].text = "[silent]"
        #expect(destination() == .row(.init(id: "m6", seq: 6, fraction: 0)))
        #expect(destination(focus: true) == .row(.init(id: "pending-a", seq: nil, fraction: 0)))
        #expect(destination(latest: true) == .latest)
        page.hasMoreBelow = true
        #expect(destination(latest: true) == .reloadLatest)
    }

    @Test func narrowHeaderAndAttachmentsShowAvailableActionsWithoutFetchingFiles() async throws {
        let topicID = ControlRoomScene.topicID
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let message = Fixture.message("msg", topic: topicID, seq: 1, user: true, text: "**본문**")
            server.plugin("GET", "/topics/\(topicID)/messages", .ok(Fixture.page([message])))
        }
        defer { h.cleanup() }
        let model = h.model
        #expect(await model.enterHead())
        try #require(await waitUntil { model.messages.items.first?.id == "msg" })
        let topic = try #require(model.selectedTopic)
        let header = ChatBoardingPass(topic: topic, project: model.selectedProject, model: model)
        let narrow = header.environment(\.isLightTerminal, true)
        let size = ViewProbe.reportedSize(of: narrow, proposedWidth: 356)
        #expect(size.width <= 356 && size.height < BoardingPassMetrics.headerHeight)
        #expect(header.header.menu.deletionTarget != nil)
        header.header.onCopy()
        let clipboard = try #require(model.clipboard as? RecordingClipboard)
        try #require(await waitUntil { clipboard.copied.last?.contains("본문") == true })
        await model.perform(.copyMessage(messageID: "msg"))
        #expect(clipboard.copied.last == "**본문**")
        let file = HejoCore.Attachment(id: "a", name: String(repeating: "긴 이름", count: 32) + ".txt",
                                       mime: "text/plain", size: 12, kind: .file)
        let files = MessageAttachmentsView(attachments: [file])
        let light = files.environment(\.isLightTerminal, true)
        #expect(ViewProbe.fittingHeight(of: light, width: 275) > ViewProbe.fittingHeight(of: files, width: 275))
        #expect(h.server.writes.isEmpty && h.server.sent("GET", "/topics/\(topicID)/attachments").isEmpty)
        #expect((model.fileRevealer as? RecordingRevealer)?.revealed.isEmpty == true)
    }

    @Test func lightRequestsSubmitOnlyOncePerID() async throws {
        let project = ControlRoomScene.projectID
        let topic = ControlRoomScene.topicID
        let approval = "/pending/approve/respond"
        let question = "/pending/question/respond"
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([
                Fixture.approval("approve", project: project, topic: topic),
                Fixture.question("question", project: project, topic: topic),
            ])))
            server.plugin("POST", approval, .ok(#"{"id":"approve","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
            server.plugin("POST", question, .ok(#"{"id":"question","kind":"question","state":"resolved","answers":{"q1":"월별","q2":null},"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { h.cleanup() }
        let model = h.model
        model.installPresentation(settings: PetSettings(defaults: h.settings))
        model.presentation.onSwitch = { _ in true }
        #expect(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.pendingForSelectedTopic.count == 2 })
        let items = model.pendingForSelectedTopic
        model.updateAnswers(["q1": ["월별"]], for: items[1])
        try #require(model.switchTerminalMode())
        #expect(model.pendingForSelectedTopic.isEmpty)
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.pendingForSelectedTopic == items })
        #expect(model.answers(for: items[1]) == ["q1": ["월별"]])
        let a = h.server.gate("POST", approval)
        let q = h.server.gate("POST", question)
        let first = Task { await model.perform(.respondApproval(items[0], .deny)) }
        let second = Task { await model.perform(.respondQuestion(items[1], answers: ["q1": "월별", "q2": nil])) }
        #expect(await waitUntil { h.server.writes.count == 2 })
        let duplicate = Task { await model.perform(.respondApproval(items[0], .allowOnce)) }
        let revised = Task { await model.perform(.respondQuestion(items[1], answers: ["q1": "카테고리별"])) }
        await Task.yield()
        a.open()
        q.open()
        _ = await (first.value, second.value, duplicate.value, revised.value)
        #expect(model.pendingForSelectedTopic.isEmpty)
        #expect(model.answers(for: items[1]).isEmpty)
        #expect(h.server.sent("POST", approval).map(\.json) == [["choice": .string("deny")]])
        #expect(h.server.sent("POST", question).map(\.json) == [["answers": .object(["q1": .string("월별"), "q2": .null])]])
    }
}

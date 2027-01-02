import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor
struct InputPerformanceTests {
    @Test func composingWhileRepliesStreamPreservesTheDraftAndAttachment() async throws {
        let h = await TerminalHarness.make { server in
            runningScene(server)
            server.plugin("POST", "/topics/topic_a/attachments", .created(
                #"{"id":"att_note","name":"note.txt","mime":"text/plain","size":1,"kind":"file"}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        await h.loadComposer()
        await model.attach([PendingFile(name: "note.txt", mime: "text/plain", data: Data([65]))])
        try #require(model.draft.uploadedAttachmentIDs == ["att_note"])
        let topic = try #require(model.selectedTopic)
        try #require(topic.id == "topic_a")
        let window = RowInteraction.show(ComposerView(model: model, topic: topic).frame(width: 540, height: 240),
                                         size: CGSize(width: 540, height: 240))
        defer { RowInteraction.close(window) }
        let field = try #require(editor(in: window.contentView))
        try #require(window.makeFirstResponder(field))

        func delta(_ index: Int, _ text: String, topicID: String = "topic_a") {
            h.server.emit("message.delta", id: "input-\(topicID)-\(index)", data:
                #"{"topic_id":"\#(topicID)","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(index),"text":"\#(text)"}"#)
        }

        let caret = NSRange(location: 1, length: 0)
        field.setMarkedText("ㅎ", selectedRange: caret, replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(await waitUntil { model.draft.text == "ㅎ" && field.hasMarkedText() })
        var activityTopics: [String] = []
        model.onEvent = { event in
            if case .messageActivity(let data) = event { activityTopics.append(data.topicID) }
        }
        delta(0, "다른 주제", topicID: "topic_b")
        h.server.emit("message.activity", id: "input-other-activity", data: EventJSON.activity(
            topic: "topic_b", message: "msg_run", Fixture.activity("other", name: "web_search")))
        delta(0, "답변")
        try #require(await waitUntil { model.messages.items.last?.text == "답변" })
        #expect(window.firstResponder === field && field.hasMarkedText())

        field.setMarkedText("한", selectedRange: caret, replacementRange: field.markedRange())
        h.server.emit("message.activity", id: "input-current-activity", data: EventJSON.activity(
            message: "msg_run", Fixture.activity("current", name: "web_search")))
        delta(1, " 조각")
        try #require(await waitUntil { model.draft.text == "한" && model.messages.items.last?.text == "답변 조각" })
        #expect(activityTopics == ["topic_b", "topic_a"])
        #expect(model.messages.items.last?.activities.map(\.id) == ["current"])
        #expect(field.hasMarkedText())
        field.insertText("한", replacementRange: field.markedRange())
        field.insertText("글", replacementRange: field.selectedRange())
        try #require(await waitUntil { model.draft.text == "한글" && !field.hasMarkedText() })

        let completed = Fixture.message("msg_run", seq: 2, text: "답변 조각", delivery: "dlv_run")
        let delivery = Fixture.delivery("dlv_run", message: "msg_u1", state: "done", reply: "msg_run")
        h.server.emit("message.completed", id: "input-finished", data: EventJSON.completed(message: completed, delivery: delivery))
        try #require(await waitUntil { model.messages.items.last?.state == .completed })
        #expect(model.messages.items.last?.text == "답변 조각")

        #expect(model.historyOlder() && model.draft.text == "처음 질문")
        #expect(model.historyNewer() && model.draft.text == "한글")
        #expect(model.draft.uploadedAttachmentIDs == ["att_note"])
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
    }

    @Test func studioFirstMarkedCharacterStaysInItsOriginalTab() async throws {
        let fake = FakeStudioSessionClient()
        await fake.setJobs([StudioFixture.workspaceJob("w", tabs: StudioWorkspaceTabTests.threeTabs)])
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        try #require(workspace.selectedTab == "m")
        let firstBindings = workspace.composerBindings { _ in }
        let probe = StudioCompositionProbe()
        let window = RowInteraction.show(
            StudioCompositionFixture(workspace: workspace, probe: probe),
            size: CGSize(width: 540, height: 240))
        defer { RowInteraction.close(window) }
        let first = try #require(editor(in: window.contentView))
        try #require(window.makeFirstResponder(first))
        let selection = NSRange(location: 1, length: 0)
        let unspecified = NSRange(location: NSNotFound, length: 0)
        first.setMarkedText("ㅎ", selectedRange: selection, replacementRange: unspecified)
        try #require(first.hasMarkedText() && workspace.inputComposing)
        #expect(workspace.text == "ㅎ")
        firstBindings.send()

        await workspace.selectTab("s3")
        try #require(await waitUntil {
            self.editor(in: window.contentView).map { $0 !== first } == true && !workspace.inputComposing
        })
        #expect(workspace.draftText("w") == "ㅎ")
        #expect(workspace.text.isEmpty)
        #expect(probe.began.count == 1 && probe.finished.map(\.text) == ["ㅎ"])
        #expect(probe.began.first == probe.finished.first?.id)

        firstBindings.text.wrappedValue = "이전 편집기의 늦은 입력"
        firstBindings.send()
        #expect(workspace.text.isEmpty)
        let second = try #require(editor(in: window.contentView))
        try #require(window.makeFirstResponder(second))
        second.setMarkedText("ㄴ", selectedRange: selection, replacementRange: unspecified)
        try #require(second.hasMarkedText() && workspace.inputComposing)
        second.finishMarkedTextForTransition()
        #expect(!second.hasMarkedText() && !workspace.inputComposing)
        #expect(workspace.text == "ㄴ")
        #expect(probe.finished.map(\.text) == ["ㅎ", "ㄴ"])
        #expect(probe.began == probe.finished.map(\.id))
        #expect(Set(probe.began).count == 2)
        #expect(await fake.calls.allSatisfy { $0.command != "message" })

        workspace.text = ""
        await workspace.selectTab("m")
        #expect(workspace.text == "ㅎ")
        workspace.text = ""
        workspace.visible = false
        #expect(!workspace.protectsRoom)
    }

    // 마지막 글자가 조합 중이어도 단추로 보낼 수 있고, 조합 중 Enter로는 보내지 않는다.
    @Test func theSendButtonCommitsTheComposingCharacterAndEnterDoesNot() async throws {
        let fake = FakeStudioSessionClient()
        let job = StudioFixture.job("w")
        await fake.setJobs([job])
        await fake.script("message", .success(job))
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        let window = RowInteraction.show(
            StudioCompositionFixture(workspace: workspace, probe: StudioCompositionProbe()),
            size: CGSize(width: 540, height: 240))
        defer { RowInteraction.close(window) }
        let field = try #require(editor(in: window.contentView))
        try #require(window.makeFirstResponder(field))
        field.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(field.hasMarkedText() && workspace.inputComposing && workspace.text == "ㅎ")
        #expect(field.resolve(.init(key: .returnKey, hasMarkedText: true)) == .passThrough)
        func button() -> StudioViewLabels.Node? {
            StudioViewLabels.nodes(window).first { $0.identifier == "composer.send" }
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(button()?.enabled == true && field.hasMarkedText() && workspace.inputComposing)
        #expect(await fake.count("message") == 0)
        await RowInteraction.click(window, AXNode(element: try #require(button()).element))
        try #require(await waitUntil { workspace.text.isEmpty })
        #expect(!field.hasMarkedText() && !workspace.inputComposing && field.string.isEmpty)
        #expect(await fake.calls.filter { $0.command == "message" }.map(\.text) == ["ㅎ"])
    }

    @Test(arguments: [TimeInterval(1.0 / 60), 1])
    func coveredAndHiddenCanvasesStopTheirClockAndResume(interval: TimeInterval) {
        NSApplication.shared.finishLaunching()
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 100)
        let window = CoverableWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSView(frame: bounds)
        let surface = SceneCanvas.Surface(frame: bounds)
        surface.wantsLayer = true
        root.addSubview(surface)
        window.contentView = root
        var rendered = 0
        surface.configure(SceneCanvas(running: true, interval: interval) { _, _, _, _ in rendered += 1 })
        #expect(surface.isClockRunning)
        surface.updateLayer()
        #expect(rendered == 1)

        window.isCovered = true
        #expect(!surface.isClockRunning)
        surface.updateLayer()
        #expect(rendered == 1)
        window.isCovered = false
        #expect(surface.isClockRunning)

        root.isHidden = true
        #expect(!surface.isClockRunning)
        root.isHidden = false
        #expect(surface.isClockRunning)
        surface.updateLayer()
        #expect(rendered == 2)

        window.contentView = nil
        #expect(!surface.isClockRunning)
    }

    @Test func reconnectConfirmsOnlyDeliveriesWithMatchingEvidence() async throws {
        let path = "/topics/topic_a/messages"
        let user = Fixture.message("msg_sent", seq: 3, user: true, text: "검토해 줘")
        let result = Fixture.sendResult(message: user, deliveries: [
            Fixture.delivery("dlv_completed", message: "msg_sent", state: "running"),
            Fixture.delivery("dlv_unresolved", message: "msg_sent", profile: "nova", state: "queued"),
            Fixture.delivery("dlv_failed", message: "msg_sent", state: "running"),
            Fixture.delivery("dlv_waiting", message: "msg_sent", state: "queued"),
        ])
        let h = await TerminalHarness.make { $0.plugin("POST", path, .created(result)) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        model.setDraftText("검토해 줘")
        try #require(await model.sendDraft())
        try #require(model.draft.deliveries.count == 4)
        #expect(model.draft.unconfirmedDeliveryIDs.isEmpty)

        let completed = Fixture.message("msg_completed", seq: 4, text: "검토했어요", delivery: "dlv_completed")
        let firstPart = Fixture.message("msg_part", seq: 5, profile: "nova", text: "먼저 살펴봤어요", delivery: "dlv_unresolved")
        let partial = String(firstPart.dropLast()) + #","reply_part":true}"#
        let failed = Fixture.message("msg_failed", seq: 6, text: "", state: "failed", delivery: "dlv_failed")
        h.server.plugin("GET", path, .ok(Fixture.page([user, completed, partial, failed])))
        let before = pageReads(h.server, path: path)
        let hold = h.server.gate("GET", path)
        defer { hold.open() }
        h.server.endEventStream()
        try #require(await waitUntil { model.eventStream != .live })
        try #require(await waitUntil { model.eventStream == .live && pageReads(h.server, path: path) > before })
        #expect(model.draft.unconfirmedDeliveryIDs == ["dlv_completed", "dlv_unresolved", "dlv_failed", "dlv_waiting"])

        hold.open()
        try #require(await waitUntil { model.draft.deliveries.count == 3 })
        #expect(model.draft.deliveries.map(\.id) == ["dlv_unresolved", "dlv_failed", "dlv_waiting"])
        #expect(model.draft.deliveries.map(\.state) == [.queued, .failed, .queued])
        #expect(model.draft.unconfirmedDeliveryIDs == ["dlv_unresolved", "dlv_waiting"])
        #expect(model.draft.deliveries.first { $0.id == "dlv_failed" }?.replyMessageID == "msg_failed")

        func start(_ id: String, seq: Int, topic: String = "topic_a", recipient: String = "nova",
                   delivery: String = "dlv_unresolved") {
            let message = Fixture.message(id, topic: topic, seq: seq, profile: recipient, text: "",
                                          state: "streaming", delivery: delivery)
            h.server.emit("message.created", id: id, data:
                #"{"topic_id":"\#(topic)","message":\#(message),"deliveries":[]}"#)
        }
        var receivedBarrier = false
        model.onEvent = { event in
            if case .messageCreated(let data) = event, data.message.id == "msg_start_barrier" { receivedBarrier = true }
        }
        start("msg_other_topic", seq: 7, topic: "topic_b")
        start("msg_other_recipient", seq: 7, recipient: "atlas")
        start("msg_start_barrier", seq: 8, delivery: "dlv_other")
        try #require(await waitUntil { receivedBarrier })
        #expect(model.draft.deliveries.first?.state == .queued)
        #expect(model.draft.unconfirmedDeliveryIDs == ["dlv_unresolved", "dlv_waiting"])

        start("msg_actual_start", seq: 9)
        try #require(await waitUntil { model.draft.deliveries.first?.state == .running })
        #expect(model.draft.unconfirmedDeliveryIDs == ["dlv_waiting"])
    }

    @Test func customerCloseWaitsForTheLatestPageAfterReconnect() async throws {
        let path = "/topics/topic_a/messages"
        let customer = Fixture.customerTopic("topic_a", title: "고객 A 문의", no: 1, source: "instagram")
        let card = #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"text","role":"body","text":"검토"}]}]}],"next":["종결"],"markdown":"검토"}"#
        let old = Fixture.cardMessage("msg_card_old", seq: 2, card: card)
        let fresh = Fixture.cardMessage("msg_card_new", seq: 3, card: card)
        let result = Fixture.sendResult(message: Fixture.message("msg_closed", seq: 4, user: true, text: "종결"), deliveries: [])
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([customer], counts: Fixture.counts)))
            server.plugin("GET", path, .ok(Fixture.page([old])))
            server.plugin("POST", path, .created(result))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        try #require(model.selectedTopic?.isCustomer == true && model.canPressCardButton)
        h.server.plugin("GET", path, .error(503, code: "hermes_unavailable"))
        let before = pageReads(h.server, path: path)
        let hold = h.server.gate("GET", path)
        defer { hold.open() }
        h.server.endEventStream()
        try #require(await waitUntil { model.eventStream != .live })
        #expect(!model.canPressCardButton)
        try #require(await waitUntil { model.eventStream == .live && pageReads(h.server, path: path) > before })
        #expect(!model.canPressCardButton)
        #expect(await model.sendCardButton(messageID: "msg_card_old", label: "종결") == false)
        #expect(h.server.sent("POST", path).isEmpty)

        hold.open()
        try #require(await waitUntil { model.messages.failure?.direction == .initial })
        #expect(!model.canPressCardButton)
        h.server.plugin("GET", path, .ok(Fixture.page([old, fresh])))
        model.retryMessages()
        try #require(await waitUntil { model.canPressCardButton && model.messages.items.last?.id == "msg_card_new" })
        #expect(await model.sendCardButton(messageID: "msg_card_old", label: "종결") == false)
        #expect(await model.sendCardButton(messageID: "msg_card_new", label: "종결"))
        #expect(h.server.sent("POST", path).map { $0.json["text"] } == [.string("종결")])
    }

    @Test func queueSnapshotDistinguishesMissingEmptyAndLateReplies() async throws {
        let pathA = "/topics/topic_a/messages"
        let pathB = "/topics/topic_b/messages"
        let delivery = Fixture.delivery("dlv_queue", message: "msg_queue", state: "queued")
        let known = #"{ "delivery_queue": [\#(delivery)] }"#
        let h = await TerminalHarness.make { server in
            for (path, snapshot) in [(pathA, known), (pathB, #"{"delivery_queue":[]}"#)] {
                server.plugin("GET", path) { request in
                    request.query["include_queue"] == "1" ? .ok(snapshot) : .ok(Fixture.page([]))
                }
            }
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.deliveryQueue?.map(\.id) == ["dlv_queue"] })
        #expect(queueReads(h.server, path: pathA).allSatisfy { $0.query == ["include_queue": "1", "limit": "1"] })

        let lateReply = LockedFlag()
        h.server.plugin("GET", pathA) { request in
            guard request.query["include_queue"] == "1" else { return .ok(Fixture.page([])) }
            lateReply.value = true
            return .ok(known)
        }
        let held = h.server.gate("GET", pathA)
        defer { held.open() }
        let before = queueReads(h.server, path: pathA).count
        h.server.emit("topic.updated", id: "queue-changed", data:
            #"{"topic":\#(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1)),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { queueReads(h.server, path: pathA).count > before })
        #expect(model.deliveryQueue == nil)
        model.selectTopic("topic_b")
        try #require(await waitUntil { model.selectedTopicID == "topic_b" && model.deliveryQueue == [] })
        held.open()
        try #require(await waitUntil { lateReply.value })
        #expect(model.deliveryQueue == [])

        h.server.plugin("GET", pathA, .ok(Fixture.page([])))
        model.selectTopic("topic_a")
        try #require(await waitUntil { model.messages.hasLoadedInitialPage && queueReads(h.server, path: pathA).count > before + 1 })
        #expect(model.deliveryQueue == nil)
    }

    private func queueReads(_ server: MockHejoServer, path: String) -> [MockRequest] {
        server.sent("GET", path).filter { $0.query["include_queue"] != nil }
    }

    private func pageReads(_ server: MockHejoServer, path: String) -> Int {
        server.sent("GET", path).filter { $0.query["include_queue"] == nil }.count
    }

    private func editor(in view: NSView?) -> ComposerNSTextView? {
        if let field = view as? ComposerNSTextView { return field }
        return view?.subviews.lazy.compactMap { editor(in: $0) }.first
    }
}

@MainActor
private final class StudioCompositionProbe {
    var began: [UUID] = []
    var finished: [(id: UUID, text: String)] = []
}

private struct StudioCompositionFixture: View {
    let workspace: StudioWorkspaceModel
    let probe: StudioCompositionProbe

    var body: some View {
        let draftKey = workspace.textKey
        SharedComposer(bindings: workspace.composerBindings { _ in })
            .environment(\.composerCompositionChanged) { id, composing in
                if composing { probe.began.append(id) }
                else { probe.finished.append((id, draftKey.map { workspace.draftText($0) } ?? "")) }
                workspace.updateInputComposition(owner: id, composing: composing)
            }
            .id(draftKey)
    }
}

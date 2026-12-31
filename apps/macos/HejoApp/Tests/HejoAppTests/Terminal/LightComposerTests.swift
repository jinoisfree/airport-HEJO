import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
struct LightComposerTests {
    @Test func compactControlsShowOnlyQueuedSendWithText() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.model.shutdown(); h.cleanup() }
        await h.loadComposer()
        let topic = try #require(h.model.selectedTopic)
        h.model.setDraftText("다음 질문")
        let view = ComposerView(model: h.model, topic: topic).environment(\.isLightTerminal, true)
        for width: CGFloat in [340, 380, 740] {
            let size = ViewProbe.reportedSize(of: view, proposedWidth: width)
            #expect(size.width <= width)
            let nodes = try await composerNodes(view, width: width)
            let buttons = nodes.filter { $0.identifier.hasPrefix("composer.") && $0.enabled }
            let controls = buttons.map(\.identifier)
            #expect(!controls.contains("composer.stop"))
            for id in ["composer.attach", "composer.model", "composer.context", "composer.send"] {
                #expect(controls.contains(id), "\(width)pt \(controls)")
            }
            if width < 400 {
                #expect(controls.contains("composer.settings"))
            } else {
                #expect(controls.contains("composer.reasoning") && controls.contains("composer.permission"))
                #expect(!controls.contains("composer.settings"))
            }
        }
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings").isEmpty)
    }

    // 채팅 칸의 기본 너비(448)에서 이름이 긴 모델·추론 값이 와도 입력창이 칸을 밀어내지 않고, 모든 조작에 닿을 수 있다.
    @Test(arguments: [(model: "model-example-1", reasoning: "\"High\""), ("model-example-1", "null"), ("model-example-with-a-very-long-name-20261223", "\"High\"")])
    func fullComposerStaysInsideTheChatColumn(model: String, reasoning: String) async throws {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("GET", "/topics/topic_a/agents/atlas/settings", .ok(
                Fixture.settings(model: model).replacingOccurrences(of: #""value":"High""#, with: #""value":"# + reasoning)))
        }
        defer { h.model.shutdown(); h.cleanup() }
        await h.loadComposer()
        let topic = try #require(h.model.selectedTopic)
        h.model.setDraftText("다음 질문")
        let view = ComposerView(model: h.model, topic: topic)
        for width in [TerminalColumnLayout.chatMinimum, 560, 900] {
            let size = ViewProbe.reportedSize(of: view, proposedWidth: width)
            #expect(size.width <= width, "\(model) \(reasoning) \(width): \(size)")
            let controls = try await composerNodes(view, width: width).filter(\.enabled).map(\.identifier)
            #expect(!controls.contains("composer.stop"))
            for id in ["composer.attach", "composer.model", "composer.context", "composer.send"] {
                #expect(controls.contains(id), "\(width)pt \(controls)")
            }
            let direct = controls.contains("composer.reasoning") && controls.contains("composer.permission")
            #expect(direct != controls.contains("composer.settings"), "\(width)pt \(controls)")
            if width == 900 { #expect(direct, "넓으면 세 버튼을 모두 보인다") }
        }
    }

    @Test func editorExpandsThroughSixLinesOnlyInLightMode() {
        func height(_ count: Int, light: Bool) -> CGFloat {
            let text = Array(repeating: "한글", count: count).joined(separator: "\n")
            let bindings = ComposerBindings(
                text: .constant(text), placeholder: "질문", running: false, canSend: true,
                model: String(repeating: "긴 모델 이름", count: 12), reasoning: "High", permission: "Ask",
                disabledReason: "", send: {}, stop: {})
            let view = SharedComposer(bindings: bindings).environment(\.isLightTerminal, light)
            return ViewProbe.fittingHeight(of: view, width: 316)
        }
        let heights = (1...7).map { height($0, light: true) }
        for i in 1...5 { #expect(heights[i] > heights[i - 1], "\(heights)") }
        #expect(heights[6] == heights[5])
        // 전체의 기존 제한은 기본 글꼴 다섯 줄 분량이다. 대체 글꼴의 실제 줄 수와 다를 수 있다.
        #expect(height(7, light: false) == height(10, light: false))
        #expect(height(7, light: false) < heights[5])
    }

    @Test func lightEditorKeepsFailedAttachmentAndReusesQueuedSendID() async throws {
        let id = ControlRoomScene.topicID
        let messages = "/topics/\(id)/messages"
        let settings = "/topics/\(id)/agents/default/settings"
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", messages, .ok(Fixture.page([
                Fixture.message("msg_active", topic: id, seq: 1, profile: "default", text: "", state: "streaming")
            ])))
            server.plugin("GET", settings, .ok(Fixture.settings(topic: id, profile: "default")))
            server.plugin("GET", "/topics/\(id)/agents/default/context", .ok(Fixture.context(topic: id, profile: "default")))
            server.plugin("POST", "/topics/\(id)/attachments", .error(413, code: "attachment_too_large"))
            server.plugin("POST", "/topics/\(id)/interrupt", .ok(#"{"interrupted":["dlv_msg_active"]}"#))
            server.plugin("POST", messages, .failure(.timedOut))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        try #require(await waitUntil { model.headProject != nil })
        model.presentation.onSwitch = { _ in true }
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopicID == id && model.isRunning })
        await h.loadComposer()
        model.setDraftText("다음 질문")
        let topic = try #require(model.selectedTopic)
        let view = ComposerView(model: model, topic: topic).environment(\.isLightTerminal, true)
        let host = ViewProbe.host(view, width: 340)
        let editor = try #require(findEditor(host))
        #expect(editor.resolve(.init(key: .returnKey, hasMarkedText: true)) == .passThrough)
        #expect(editor.resolve(.init(key: .returnKey, shift: true)) == .insertNewline)
        editor.onPasteImage?(PendingFile(name: "image.png", mime: "image/png", data: Data(count: 4)))
        try #require(await waitUntil { model.draft.attachments.first?.isFailed == true })
        #expect(!model.canSendDraft)
        #expect(model.draft.text == "다음 질문")
        let chip = try #require(model.draft.attachments.first)
        model.removeAttachment(chipID: chip.id)
        #expect(model.canSendDraft)
        editor.onKeyAction?(.stop)
        try #require(await waitUntil { model.isStopRequested("default") })
        #expect(model.draft.text == "다음 질문")
        editor.onKeyAction?(.send(.queue))
        try #require(await waitUntil { h.server.sent("POST", messages).count == 1 && !model.isSending })
        #expect(model.draft.text == "다음 질문")
        let result = Fixture.sendResult(
            message: Fixture.message("msg_queue", topic: id, seq: 2, user: true, text: "다음 질문"),
            deliveries: [Fixture.delivery("dlv_queue", message: "msg_queue", profile: "default", state: "queued")])
        h.server.plugin("POST", messages, .created(result))
        editor.onKeyAction?(.send(.queue))
        // 입력칸은 보내기 전에 비워진다. 요청이 서버에 닿고 응답까지 온 뒤에 센다.
        try #require(await waitUntil { h.server.sent("POST", messages).count == 2 && !model.isSending })
        #expect(model.draft.text.isEmpty)
        let posts = h.server.sent("POST", messages)
        let ids = posts.compactMap { $0.json["client_message_id"] }
        #expect(ids.count == 2 && ids.first == ids.last)
        #expect(posts.allSatisfy { $0.json["mode"] == .string("queue") })
        #expect(h.server.sent("POST", "/topics/topic_a/interrupt").isEmpty)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
        #expect(h.server.sent("PUT", settings).isEmpty)
        withExtendedLifetime(host) {}
    }

    @Test("설정을 읽지 못하면 두 창 모두 '미확인'과 [다시 읽기]를 보이고, 다시 읽힌 뒤에만 ⇧Tab이 값을 보낸다", arguments: [true, false])
    func retryRestoresKnownPermissionAndCompressionOnlyForHead(light: Bool) async throws {
        let id = ControlRoomScene.topicID
        let path = "/topics/\(id)/agents/default"
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", path + "/settings", .failure(.timedOut))
            server.plugin("GET", path + "/context", .ok(Fixture.context(topic: id, profile: "default")))
            server.plugin("PUT", path + "/settings", .ok(Fixture.settings(topic: id, profile: "default", permission: "Accept edits")))
            server.plugin("POST", path + "/compress", .ok(
                #"{"topic_id":"\#(id)","profile":"default","compressed":true,"used":5000,"limit":200000,"percent":3,"estimated":false,"source":"hermes_usage","updated_at":"2026-01-01T00:20:00Z"}"#))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        try #require(await waitUntil { model.headProject != nil })
        if light {
            model.presentation.onSwitch = { _ in true }
            try #require(model.switchTerminalMode())
        } else {
            #expect(await model.enterHead())
        }
        try #require(await waitUntil { (!light || model.lightReady) && model.selectedTopic?.id == id })
        model.composerTargetChanged(profile: model.composerRecipient.primaryProfile)
        try #require(await waitUntil { model.composer.failure != nil })
        let topic = try #require(model.selectedTopic)
        let view = ComposerView(model: model, topic: topic).environment(\.isLightTerminal, light)
        var nodes = try await composerNodes(view, width: 720)
        var permission = try #require(nodes.first { $0.identifier == "composer.permission" })
        #expect(!permission.enabled && permission.label == "미확인")
        #expect(nodes.contains { $0.label == "다시 읽기" && $0.enabled })
        await model.perform(.cyclePermission)
        #expect(h.server.sent("PUT", path + "/settings").isEmpty)

        h.server.plugin("GET", path + "/settings", .ok(Fixture.settings(topic: id, profile: "default")))
        model.retryComposerSettings()
        try #require(await waitUntil { model.composer.settings?.permission.value == .ask })
        #expect(h.server.sent("PUT", path + "/settings").isEmpty)
        nodes = try await composerNodes(view, width: 720)
        permission = try #require(nodes.first { $0.identifier == "composer.permission" })
        #expect(permission.enabled && permission.label == "Ask")
        #expect(!nodes.contains { $0.label == "다시 읽기" })
        let host = ViewProbe.host(view, width: 720)
        try #require(findEditor(host)).onKeyAction?(.cyclePermission)
        try #require(await waitUntil { model.composer.settings?.permission.value == .acceptEdits })
        #expect(h.server.sent("PUT", path + "/settings").map(\.json) == [["permission": .string("Accept edits")]])

        #expect(await model.compressContext())
        #expect(model.composer.context?.percent == 3)
        #expect(h.server.sent("POST", path + "/compress").count == 1)
        #expect(h.server.sent("POST", "/topics/topic_a/agents/atlas/compress").isEmpty)
    }

    @Test func changingTopicInvalidatesAnOpenPermissionChoice() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        await h.loadComposer()
        let session = ComposerPickerSession(model: h.model)
        session.open(.permission)
        let option = try #require(session.rows.first { $0.option?.isCurrent == false })
        h.model.selectTopic("topic_b")
        await h.loadComposer()
        session.activate(option)
        #expect(session.openKind == nil)
        await Task.yield()
        #expect(h.server.sent("PUT", "/topics/topic_b/agents/atlas/settings").isEmpty)
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings").isEmpty)
    }

    private func findEditor(_ view: NSView) -> ComposerNSTextView? {
        if let editor = view as? ComposerNSTextView { return editor }
        for child in view.subviews {
            if let editor = findEditor(child) { return editor }
        }
        return nil
    }
}

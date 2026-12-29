import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct ComposerSwitchTests {
    @Test func bothEditorsFitTheLightAndFullWindowWithReducedMotion() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let topic = try #require(h.model.selectedTopic)
        for writing in [false, true] {
            h.model.switchComposer(toNew: writing)
            try #require(h.model.writingNewTopic == writing)
            for width: CGFloat in [390, 1280] {
                let view = ChatComposer(model: h.model, topic: topic).environment(\.isLightTerminal, width == 390)
                for dark in [false, true] {
                    let size = ViewProbe.reportedSize(of: view, proposedWidth: width, dark: dark)
                    #expect(size.width <= width && size.height > 30, "\(width) \(dark) \(writing) \(size)")
                }
            }
        }
    }

    @Test func switchingDuringReplyKeepsSeparateFilesAndPostsToTheVisibleDestination() async throws {
        let rig = await SendRig.make()
        defer { rig.close() }
        let model = rig.model
        rig.h.server.plugin("POST", "/topics/topic_a/attachments",
                            .created(#"{"id":"att_chat","name":"chat.txt","mime":"text/plain","size":1,"kind":"file"}"#))
        rig.h.server.plugin("POST", StartFixture.path, .created(StartFixture.result(text: "새 질문")))
        StartFixture.install(rig.h.server, text: "새 질문")
        model.setDraftText("답에 이어서")
        await model.attach([PendingFile(name: "chat.txt", mime: "text/plain", data: Data([65]))])
        let stage = await TopicStartWindow(model)
        defer { stage.close() }
        func click(_ id: String) async throws {
            let node = try #require(RowInteraction.find(stage.window, identifier: id).first)
            await RowInteraction.click(stage.window, node)
            await stage.settle()
        }
        try await click("composer.newTopic")
        let editor = try #require(stage.input)
        #expect(editor.string.isEmpty)
        editor.insertText("새 질문", replacementRange: NSRange(location: 0, length: 0))
        model.attachToTopicStart([PendingFile(name: "new.txt", mime: "text/plain", data: Data([66]))])
        try await rig.fence()
        #expect(model.isRunning)
        try await click("composer.chat")
        #expect(model.draft.text == "답에 이어서")
        #expect(model.draft.uploadedAttachmentIDs == ["att_chat"])
        try await click("composer.send")
        try #require(await waitUntil { rig.posts.count == 1 })
        #expect(rig.postedTexts == ["답에 이어서"])
        #expect(rig.postedModes == [model.chatPreferences.defaultSendMode.rawValue])
        #expect(rig.posts.first?.json["attachments"] == .array([.string("att_chat")]))
        #expect(rig.h.server.sent("POST", StartFixture.path).isEmpty)
        try await click("composer.newTopic")
        #expect(stage.input?.string == "새 질문")
        #expect(model.topicStart?.attachments.map(\.name) == ["new.txt"])
        model.setTopicStartSecret(true)
        #expect(!model.canSendTopicStart)
        model.setTopicStartSecret(false)
        await stage.settle()
        try await click("topicstart.send")
        try #require(await waitUntil { model.selectedTopicID == StartFixture.topicID })
        let starts = rig.h.server.sent("POST", StartFixture.path)
        #expect(starts.count == 1 && rig.posts.count == 1)
        #expect(starts.first?.json["text"] == .string("새 질문"))
        #expect(starts.first?.json["mode"] == nil)
        #expect(starts.first?.json["attachments"] == .array([
            .object(["name": .string("new.txt"), "mime": .string("text/plain"), "data_base64": .string("Qg==")])
        ]))
        #expect(model.topicStart == nil)
    }

    @Test func lateStartDoesNotRedirectAChatDraftOrSendItTwice() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result(text: "먼저 보낸 글")))
        }
        defer { h.cleanup() }
        let m = h.model
        let gate = h.server.gate("POST", StartFixture.path)
        defer { gate.open() }
        m.setDraftText("이어 쓸 글")
        m.switchComposer(toNew: true)
        m.setTopicStartText("먼저 보낸 글")
        #expect(await m.sendDraft() == false)
        let task = Task { await m.sendTopicStart() }
        try #require(await waitUntil { h.server.sent("POST", StartFixture.path).count == 1 })
        m.switchComposer(toNew: false)
        m.setDraftText("이어 쓸 글 수정")
        gate.open()
        #expect(await task.value == nil)
        #expect(m.draft.text == "이어 쓸 글 수정")
        #expect(m.selectedTopicID == "topic_a")
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
        m.switchComposer(toNew: true)
        #expect(m.topicStart?.text == "")
        #expect(h.server.sent("POST", StartFixture.path).count == 1)
    }

    @Test func changingProjectsRestoresOnlyTheMatchingNewDraftAndLegacyCard() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        m.setDraftText("기존 A")
        m.switchComposer(toNew: true)
        m.setTopicStartText("새 A")
        m.setTopicStartSecret(true)
        m.selectProject("proj_b")
        try #require(await waitUntil { m.selectedTopic?.id == "topic_z" })
        #expect(!m.writingNewTopic && m.draft.text.isEmpty)
        m.switchComposer(toNew: true)
        #expect(m.topicStart?.text == "" && m.topicStart?.secret == false)
        m.setTopicStartText("새 B")
        m.selectProject("proj_a")
        try #require(await waitUntil { m.selectedTopic?.id == "topic_a" })
        #expect(m.draft.text == "기존 A")
        m.overlay = .newTopic
        #expect(m.topicStart?.text == "새 A" && m.topicStart?.secret == true)
        m.overlay = nil
        m.switchComposer(toNew: true)
        #expect(m.topicStart?.text == "" && m.topicStart?.secret == false)
        #expect(m.hasParkedStart)
    }

    @Test func oldActionsQueuedBeforeTheSwitchNeverSendToEitherSide() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        m.setDraftText("이어 쓰기")
        m.submit(.sendDraft(.queue))
        m.switchComposer(toNew: true)
        m.setTopicStartText("새로 쓰기")
        m.submit(.sendTopicStart)
        m.switchComposer(toNew: false)
        m.submit(.setDraftText("이후 입력"))
        try #require(await waitUntil { m.draft.text == "이후 입력" })
        #expect(m.hasNewTopicDraft)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
        #expect(h.server.sent("POST", StartFixture.path).isEmpty)
    }
}

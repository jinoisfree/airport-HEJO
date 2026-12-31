import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct ComposerSwitchTests {
    @Test func tabOnlySwitchesAnEmptyUnmarkedEditor() {
        let field = ComposerNSTextView()
        var count = 0
        field.onEmptyTab = { count += 1 }
        let tab = ComposerKeyEvent(key: .tab)
        #expect(!field.handlePrefixTab(ComposerKeyEvent(key: .tab, shift: true), repeatKey: false))
        #expect(!field.handlePrefixTab(ComposerKeyEvent(key: .tab, hasMarkedText: true), repeatKey: false))
        field.keyContext.mentionOpen = true
        #expect(!field.handlePrefixTab(tab, repeatKey: false))
        field.keyContext.mentionOpen = false
        field.string = "/"
        #expect(!field.handlePrefixTab(tab, repeatKey: false))
        field.string = "글"
        #expect(!field.handlePrefixTab(tab, repeatKey: false))
        field.string = ""
        #expect(field.handlePrefixTab(tab, repeatKey: false))
        #expect(field.handlePrefixTab(tab, repeatKey: true))
        #expect(count == 1)
    }

    @Test func emptyTabReturnsFocusToTheOtherEditor() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let stage = await TopicStartWindow(h.model)
        defer { stage.close() }
        h.model.switchComposer(toNew: true)
        try #require(await waitUntil { stage.input != nil && stage.window.firstResponder === stage.input })
        let editor = try #require(stage.input)
        func tab(_ field: ComposerNSTextView, repeating: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: stage.window.windowNumber, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: repeating, keyCode: 48))
            field.keyDown(with: event)
        }
        try tab(editor)
        try #require(!h.model.writingNewTopic)
        try #require(await waitUntil {
            guard let field = stage.window.firstResponder as? ComposerNSTextView else { return false }
            return field !== editor && !h.model.writingNewTopic
        })
        let chat = try #require(stage.window.firstResponder as? ComposerNSTextView)
        try tab(chat, repeating: true)
        #expect(!h.model.writingNewTopic)
        try tab(chat)
        #expect(h.model.writingNewTopic)
    }

    @Test func firstPostCarriesAllThreeChoices() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
            StartFixture.install($0)
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        model.switchComposer(toNew: true)
        model.setTopicStartText("메일 확인해 줘")
        model.chooseStartSetting(.model(.init(provider: "example-provider", id: "model-example-2")), profile: "atlas")
        model.chooseStartSetting(.reasoning(.high), profile: "atlas")
        model.chooseStartSetting(.permission(.bypass), profile: "atlas")
        _ = await model.perform(.sendTopicStart)
        let posts = h.server.sent("POST", StartFixture.path)
        #expect(posts.count == 1)
        let post = try #require(posts.first)
        #expect(post.json["settings"] == .object(["atlas": .object([
            "model": .object(["provider": .string("example-provider"), "id": .string("model-example-2")]),
            "reasoning": .string("High"), "permission": .string("Bypass")
        ])]))
        // 격리한 플러그인 시험에서 고정된 대역의 요청 본문만 재생한다.
        if ProcessInfo.processInfo.environment["HEJO_TEST_START_BODY"] == "1" {
            print("HEJO_TEST_START_BODY=" + post.body.base64EncodedString())
        }
    }

    @Test func settingsFollowRecipientsAndSurviveRejection() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .error(400, code: "invalid_request", message: "unknown field", details: #"{"field":"settings"}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.switchComposer(toNew: true)
        m.setTopicStartText("@nova 질문")
        let session = ComposerPickerSession(model: m, starting: true)
        session.open(.reasoning)
        session.activate(try #require(session.rows.first { $0.option?.choice == .reasoning(.high) }))
        #expect(session.reasoningChip.title == "High")
        m.setTopicStartText("@mira 질문")
        #expect(session.reasoningChip.title != "High")
        session.open(.permission)
        session.activate(try #require(session.rows.first { $0.option?.choice == .permission(.plan) }))
        m.switchComposer(toNew: false)
        #expect(m.topicStart == nil)
        m.switchComposer(toNew: true)
        #expect(m.topicStart?.settings["nova"]?.reasoning == .high)
        _ = await m.perform(.sendTopicStart)
        let posts = h.server.sent("POST", StartFixture.path)
        #expect(posts.count == 1)
        #expect(posts.first?.json["settings"] == .object(["mira": .object(["permission": .string("Plan")])]))
        #expect(m.topicStart?.text == "@mira 질문")
        #expect(m.topicStart?.settings["mira"]?.permission == .plan)
        #expect(m.topicStart?.notice?.contains("서버") == true)
    }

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
                    let large = ViewProbe.reportedSize(of: view.dynamicTypeSize(.accessibility3), proposedWidth: width, dark: dark)
                    #expect(large.width <= width && large.height > 30)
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
        for id in ["composer.newTopic", "composer.chat"] {
            #expect(RowInteraction.find(stage.window, identifier: id).isEmpty)
        }
        try await click("composer.prefix")
        let editor = try #require(stage.input)
        #expect(editor.string.isEmpty)
        editor.insertText("새 질문", replacementRange: NSRange(location: 0, length: 0))
        model.attachToTopicStart([PendingFile(name: "new.txt", mime: "text/plain", data: Data([66]))])
        try await rig.fence()
        #expect(model.isRunning)
        try await click("composer.prefix")
        #expect(model.draft.text == "답에 이어서")
        #expect(model.draft.uploadedAttachmentIDs == ["att_chat"])
        try await click("composer.send")
        try #require(await waitUntil { rig.posts.count == 1 })
        #expect(rig.postedTexts == ["답에 이어서"])
        #expect(rig.postedModes == [model.chatPreferences.defaultSendMode.rawValue])
        #expect(rig.posts.first?.json["attachments"] == .array([.string("att_chat")]))
        #expect(rig.h.server.sent("POST", StartFixture.path).isEmpty)
        try await click("composer.prefix")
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
        #expect(m.topicStart?.text == "새 A" && m.topicStart?.secret == true)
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

    /// 양쪽에 글과 첨부를 두고 New topic을 고른다.
    private func writeBothSides(_ m: TerminalModel, on server: MockHejoServer) async {
        server.plugin("POST", "/topics/topic_a/attachments",
                      .created(#"{"id":"att_chat","name":"chat.txt","mime":"text/plain","size":1,"kind":"file"}"#))
        m.setDraftText("이어 쓸 글")
        await m.attach([PendingFile(name: "chat.txt", mime: "text/plain", data: Data([65]))])
        m.switchComposer(toNew: true)
        m.setTopicStartText("새 주제 글")
        m.attachToTopicStart([PendingFile(name: "new.txt", mime: "text/plain", data: Data([66]))])
    }

    private func expectNewTopicSide(_ m: TerminalModel, _ place: String) {
        #expect(m.writingNewTopic, "\(place)")
        #expect(m.topicStart?.text == "새 주제 글" && m.topicStart?.attachments.map(\.name) == ["new.txt"], "\(place)")
        #expect(m.draft.text == "이어 쓸 글" && m.draft.uploadedAttachmentIDs == ["att_chat"], "\(place)")
    }

    @Test func unrelatedCardsKeepTheChosenSideAndBothDrafts() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result(text: "새 주제 글")))
            StartFixture.install($0, text: "새 주제 글")
        }
        defer { h.cleanup() }
        let m = h.model
        await writeBothSides(m, on: h.server)
        for card: TerminalOverlay in [
            .newProject, .renameProject("proj_a"), .confirmDeleteProject("proj_a"), .confirmRemoveMember("nova"),
            .renameTopic("topic_a"), .changeWorkspace("proj_a"), .customerChannel("proj_a"), .confirmDeleteTopics(1),
        ] {
            m.overlay = card
            #expect(!m.writingNewTopic && !m.canSendTopicStart, "\(card)")
            m.overlay = nil
            expectNewTopicSide(m, "\(card)")
        }
        m.overlay = .newProject
        m.overlay = .renameTopic("topic_a")
        m.tapOverlayBackground()
        expectNewTopicSide(m, "카드에서 카드로")

        m.switchComposer(toNew: false)
        m.overlay = .newProject
        m.overlay = nil
        #expect(!m.writingNewTopic && m.hasNewTopicDraft && m.draft.text == "이어 쓸 글")

        m.switchComposer(toNew: true)
        m.overlay = .newProject
        m.overlay = nil
        #expect(await m.sendTopicStart() == nil)
        #expect(h.server.sent("POST", StartFixture.path).first?.json["text"] == .string("새 주제 글"))
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
    }

    @Test func otherScreensKeepTheChosenSideAndBothDrafts() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        await writeBothSides(m, on: h.server)
        let stage = await TopicStartWindow(m)
        defer { stage.close() }
        for screen: TerminalNavigation.Screen in [.settings, .artifacts, .schedule, .skills] {
            m.navigation.show(screen)
            await stage.settle()
            #expect(!m.writingNewTopic && !m.canSendTopicStart, "\(screen)")
            m.navigation.showChat()
            await stage.settle()
            expectNewTopicSide(m, "\(screen)")
            #expect(stage.input?.string == "새 주제 글", "\(screen)")
        }
        await m.showCrewManager()
        await stage.settle()
        m.dismissCrewManager()
        await stage.settle()
        expectNewTopicSide(m, "직원 관리")

        m.switchComposer(toNew: false)
        m.navigation.show(.settings)
        await stage.settle()
        m.navigation.showChat()
        await stage.settle()
        #expect(!m.writingNewTopic && m.hasNewTopicDraft && m.draft.text == "이어 쓸 글")

        // 새 주제 창은 화면이 바뀌어도 쓰던 글을 그대로 든다.
        m.overlay = .newTopic
        m.navigation.show(.settings)
        await stage.settle()
        #expect(m.topicStart?.text == "새 주제 글" && m.topicStart?.attachments.map(\.name) == ["new.txt"])
        m.navigation.showChat()
        await stage.settle()
        #expect(m.overlay == .newTopic && m.topicStart?.text == "새 주제 글")
        m.overlay = nil
        #expect(!m.writingNewTopic && m.hasNewTopicDraft)
    }

    /// 다른 주제를 열었거나 새 주제 창을 썼으면 지금처럼 Chat에 남는다.
    @Test func openingAnotherTopicOrTheNewTopicWindowStillEndsInChat() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        m.switchComposer(toNew: true)
        m.setTopicStartText("새 주제 글")
        m.overlay = .newProject
        m.selectTopic("topic_b")
        try #require(m.selectedTopicID == "topic_b")
        m.overlay = nil
        #expect(!m.writingNewTopic && m.hasNewTopicDraft)
        m.selectTopic("topic_a")
        #expect(!m.writingNewTopic && m.hasNewTopicDraft)

        m.switchComposer(toNew: true)
        m.overlay = .newProject
        m.overlay = .newTopic
        #expect(m.topicStart?.text == "새 주제 글")
        m.overlay = nil
        #expect(!m.writingNewTopic && m.topicStart == nil && m.hasNewTopicDraft)
    }

    /// 보낸 뒤 카드를 열었으면 늦은 성공이 그 카드를 닫거나 주제를 옮기지 않는다.
    @Test func lateStartDoesNotCloseAnUnrelatedCard() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result(text: "먼저 보낸 글")))
        }
        defer { h.cleanup() }
        let m = h.model
        let gate = h.server.gate("POST", StartFixture.path)
        defer { gate.open() }
        m.switchComposer(toNew: true)
        m.setTopicStartText("먼저 보낸 글")
        let task = Task { await m.sendTopicStart() }
        try #require(await waitUntil { h.server.sent("POST", StartFixture.path).count == 1 })
        m.overlay = .newProject
        gate.open()
        #expect(await task.value == nil)
        #expect(m.overlay == .newProject && m.selectedTopicID == "topic_a")
        m.overlay = nil
        #expect(m.writingNewTopic && m.topicStart?.text == "" && m.topicStart?.isEditable == true)
        #expect(h.server.sent("POST", StartFixture.path).count == 1)
    }

    /// 다른 화면에서 카드를 여닫아도 입력창이 다시 보일 때까지는 접혀 있고, 돌아오면 New topic이다.
    @Test func aCardClosedOnAnotherScreenWaitsForTheChat() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        await writeBothSides(m, on: h.server)
        let stage = await TopicStartWindow(m)
        defer { stage.close() }
        m.navigation.show(.settings)
        await stage.settle()
        m.overlay = .newProject
        m.overlay = nil
        #expect(!m.writingNewTopic && !m.canSendTopicStart)
        await stage.settle()
        #expect(!m.writingNewTopic && !m.canSendTopicStart)
        m.navigation.showChat()
        await stage.settle()
        expectNewTopicSide(m, "카드를 닫고 돌아옴")
        #expect(stage.input?.string == "새 주제 글")
    }

    // MARK: 앱이 주제를 잠깐 바꿨다가 되돌리는 길

    enum Detour: CaseIterable, Sendable { case finance, artifact, farArtifact, schedule, headSchedule, light, reconnect }

    /// 모든 길로 갈 수 있는 모델과 창. 처음 보는 주제는 `topic_a`다.
    private func detourScene() async throws -> (TerminalHarness, TopicStartWindow) {
        let h = await TerminalHarness.make {
            ScheduleRoutes.install($0)
            ArtifactRoutes.install($0, [
                ArtifactRoutes.artifact("own", .document), ArtifactRoutes.artifact("doc", .document, topic: "topic_b"),
                ArtifactRoutes.artifact("far", .document, topic: "topic_z"),
            ])
            FinanceScene.install($0)
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result(text: "새 주제 글")))
            StartFixture.install($0, text: "새 주제 글")
        }
        let m = h.model
        m.installPresentation(settings: PetSettings(defaults: h.settings))
        m.presentation.onSwitch = { _ in true }
        try #require(await waitUntil { m.schedules.state.phase == .ready && m.headProject != nil })
        return (h, await TopicStartWindow(m))
    }

    private func press(_ item: TerminalNavigationRail.Item, _ stage: TopicStartWindow) throws {
        func find(_ view: NSView) -> NavigationButton? {
            if let button = view as? NavigationButton, button.accessibilityIdentifier() == "nav." + item.rawValue { return button }
            return view.subviews.lazy.compactMap(find).first
        }
        try #require(stage.window.contentView.flatMap(find)).choose()
    }

    private func leave(_ detour: Detour, _ h: TerminalHarness, _ stage: TopicStartWindow) async throws {
        let m = h.model
        let shown: String?
        switch detour {
        case .finance:
            try press(.finance, stage)
            shown = FinanceScene.topicID
        case .artifact, .farArtifact:
            m.openArtifacts()
            await m.artifacts.open(detour == .artifact ? "doc" : "far", version: nil)
            shown = detour == .artifact ? "topic_b" : "topic_z"
        case .schedule, .headSchedule:
            m.openSchedule()
            m.schedules.send(detour == .schedule ? .openTopic(ScheduleRoutes.job) : .talkToHead)
            shown = detour == .schedule ? "topic_b" : ControlRoomScene.topicID
        case .light:
            try #require(m.switchTerminalMode())
            shown = ControlRoomScene.topicID
        case .reconnect:
            h.server.plugin("GET", "/health", .error(503, code: "unavailable"))
            await m.connectAndLoad()
            try #require(!m.phase.isConnected)
            shown = nil
        }
        try #require(await waitUntil { m.selectedTopicID == shown && (shown == nil || m.selectedTopic != nil) }, "\(detour)")
        await stage.settle()
    }

    private func comeBack(_ detour: Detour, _ h: TerminalHarness, _ stage: TopicStartWindow) async throws {
        let m = h.model
        switch detour {
        case .finance: try press(.chat, stage)
        case .artifact, .farArtifact, .schedule, .headSchedule: m.navigation.leave { m.navigation.showChat() }
        case .light: try #require(m.switchTerminalMode())
        case .reconnect:
            h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: h.server.epoch)))
            await m.connectAndLoad()
        }
        try #require(await waitUntil { m.selectedTopic?.id == "topic_a" }, "\(detour)")
        await stage.settle()
        #expect(m.presentation.mode == .full && m.navigation.screen == .chat && m.phase.isConnected, "\(detour)")
    }

    @Test(arguments: Detour.allCases)
    func aMoveTheAppUndoesKeepsTheChosenSideAndBothDrafts(detour: Detour) async throws {
        let (h, stage) = try await detourScene()
        defer { stage.close(); h.model.shutdown(); h.cleanup() }
        let m = h.model
        await writeBothSides(m, on: h.server)
        for round in 1...2 {
            try await leave(detour, h, stage)
            #expect(!m.writingNewTopic && !m.canSendTopicStart, "\(round)")
            _ = await m.sendTopicStart()
            try await comeBack(detour, h, stage)
            expectNewTopicSide(m, "\(detour) \(round)")
            #expect(stage.input?.string == "새 주제 글", "\(round)")
        }
        #expect(h.server.sent("POST", StartFixture.path).isEmpty)

        // Chat을 고르고 다녀오면 Chat이고, 직접 다른 주제에 다녀와도 Chat이다.
        m.switchComposer(toNew: false)
        try await leave(detour, h, stage)
        try await comeBack(detour, h, stage)
        #expect(!m.writingNewTopic && m.hasNewTopicDraft && m.draft.text == "이어 쓸 글")
        m.switchComposer(toNew: true)
        m.selectTopic("topic_b")
        await stage.settle()
        m.selectTopic("topic_a")
        await stage.settle()
        #expect(!m.writingNewTopic && m.hasNewTopicDraft && m.draft.text == "이어 쓸 글")
    }

    /// 보낸 뒤 앱이 다른 대화를 보이는 동안 온 성공은 화면이나 주제를 옮기지 않는다.
    @Test(arguments: Detour.allCases)
    func lateStartDuringADetourMovesNothing(detour: Detour) async throws {
        let (h, stage) = try await detourScene()
        defer { stage.close(); h.model.shutdown(); h.cleanup() }
        let m = h.model
        let gate = h.server.gate("POST", StartFixture.path)
        defer { gate.open() }
        await writeBothSides(m, on: h.server)
        let task = Task { await m.sendTopicStart() }
        try #require(await waitUntil { h.server.sent("POST", StartFixture.path).count == 1 })
        try await leave(detour, h, stage)
        let place = (m.selectedTopicID, m.navigation.screen, m.presentation.mode)
        gate.open()
        _ = await task.value
        await stage.settle()
        #expect(m.selectedTopicID == place.0 && m.navigation.screen == place.1 && m.presentation.mode == place.2)
        try await comeBack(detour, h, stage)
        #expect(m.writingNewTopic && m.topicStart?.text == "" && m.topicStart?.isEditable == true)
        #expect(m.draft.text == "이어 쓸 글" && h.server.sent("POST", StartFixture.path).count == 1)
    }

    @Test func lateStartWhileLightModeIsLoadingMovesNothing() async throws {
        let (h, stage) = try await detourScene()
        defer { stage.close(); h.model.shutdown(); h.cleanup() }
        let m = h.model
        let start = h.server.gate("POST", StartFixture.path)
        defer { start.open() }
        await writeBothSides(m, on: h.server)
        let task = Task { await m.sendTopicStart() }
        try #require(await waitUntil { h.server.sent("POST", StartFixture.path).count == 1 })
        let head = h.server.gate("GET", "/projects/" + ControlRoomScene.projectID)
        defer { head.open() }
        try #require(m.switchTerminalMode())
        #expect(!m.writingNewTopic && !m.canSendTopicStart)
        start.open()
        _ = await task.value
        #expect(m.selectedTopicID == "topic_a")
        head.open()
        try #require(await waitUntil { m.lightReady && m.selectedTopic?.id == ControlRoomScene.topicID })
        try await comeBack(.light, h, stage)
        #expect(m.writingNewTopic && m.topicStart?.text == "")
    }

    /// 앱이 옮긴 동안이라도 사용자가 직접 다른 대화를 고르면 Chat이고, 나중에 원래 주제를 골라도 뒤집히지 않는다.
    @Test func choosingAnotherTopicDuringADetourEndsInChat() async throws {
        let (h, stage) = try await detourScene()
        defer { stage.close(); h.model.shutdown(); h.cleanup() }
        let m = h.model
        await writeBothSides(m, on: h.server)
        func expectChat(_ place: String) async {
            await stage.settle()
            #expect(m.selectedTopicID == "topic_a" && m.navigation.screen == .chat, "\(place)")
            #expect(!m.writingNewTopic && m.hasNewTopicDraft && m.draft.text == "이어 쓸 글", "\(place)")
            m.switchComposer(toNew: true)
        }

        try await leave(.artifact, h, stage)
        #expect(await m.leaveToTopic("topic_b"))
        await stage.settle()
        m.selectTopic("topic_a")
        await expectChat("결과물의 대화로 감")

        try await leave(.artifact, h, stage)
        #expect(await m.leaveToTopic("topic_b"))
        m.openArtifacts()
        await m.artifacts.open("own", version: nil)
        try #require(await waitUntil { m.selectedTopicID == "topic_a" })
        #expect(await m.leaveToTopic("topic_a"))
        await expectChat("다른 대화에 머문 뒤 결과물에서 옴")

        try await leave(.finance, h, stage)
        #expect(await m.openTopic(id: "topic_z"))
        try #require(await waitUntil { m.selectedTopic?.id == "topic_z" })
        m.selectProject("proj_a")
        try #require(await waitUntil { m.selectedTopic?.id == "topic_a" })
        await expectChat("금융에서 다른 프로젝트로 감")

        m.selectProject("proj_b")
        m.selectProject("proj_a")
        try #require(await waitUntil { m.selectedTopic?.id == "topic_a" })
        await expectChat("프로젝트를 바꿨다 옴")
    }

    /// 관제실에서 쓰던 New topic은 라이트 모드에도 남지만, 거기서 다른 대화를 고르면 Chat이다.
    @Test func headTopicsChosenInLightModeEndInChat() async throws {
        let (h, stage) = try await detourScene()
        defer { stage.close(); h.model.shutdown(); h.cleanup() }
        let m = h.model
        let head = ControlRoomScene.projectID
        h.server.plugin("GET", "/projects/\(head)/topics", .ok(Fixture.page(
            [Fixture.topic(ControlRoomScene.topicID, project: head, title: "오늘 할 일", no: 1, recipient: "default"),
             Fixture.topic("topic_twr2", project: head, title: "내일 할 일", no: 2, recipient: "default")],
            counts: #"{"all":2,"active":0,"done":2}"#)))
        h.server.plugin("GET", "/topics/topic_twr2/messages", .ok(Fixture.page([])))
        #expect(await m.enterHead())
        try #require(await waitUntil { m.selectedTopic?.id == ControlRoomScene.topicID })
        m.switchComposer(toNew: true)
        m.setTopicStartText("헤드에게 새 글")
        try #require(m.switchTerminalMode())
        try #require(await waitUntil { m.lightReady && m.selectedTopic?.id == ControlRoomScene.topicID })
        await stage.settle()
        #expect(m.writingNewTopic && m.topicStart?.text == "헤드에게 새 글")

        // 라이트 모드에서 연결이 다시 이어져도 남는다.
        await m.connectAndLoad()
        try #require(await waitUntil { m.lightReady && m.selectedTopic?.id == ControlRoomScene.topicID })
        await stage.settle()
        #expect(m.writingNewTopic && m.topicStart?.text == "헤드에게 새 글")

        m.selectTopic("topic_twr2")
        await stage.settle()
        #expect(!m.writingNewTopic)
        m.selectTopic(ControlRoomScene.topicID)
        await stage.settle()
        #expect(!m.writingNewTopic && m.hasNewTopicDraft)
    }

    /// 다시 이어졌는데 그 주제가 없으면 첫 주제의 Chat이다.
    @Test func reconnectingAfterTheTopicIsGoneEndsInChat() async throws {
        let (h, stage) = try await detourScene()
        defer { stage.close(); h.model.shutdown(); h.cleanup() }
        let m = h.model
        await writeBothSides(m, on: h.server)
        try await leave(.reconnect, h, stage)
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: Fixture.counts)))
        for path in ["/topics/topic_a", "/topics/topic_a/messages"] {
            h.server.plugin("GET", path, .json(404, #"{"error":{"code":"topic_not_found","message":"없음"}}"#))
        }
        h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: h.server.epoch)))
        await m.connectAndLoad()
        try #require(await waitUntil { m.selectedTopic?.id == "topic_b" })
        await stage.settle()
        #expect(!m.writingNewTopic && !m.canSendTopicStart)
    }

    private static let defaults = #"{"profile":"atlas","model":{"provider":"anthropic","id":"claude-sonnet-5-5"},"reasoning":"high","approvals":{"mode":"manual","timeout":60},"toolsets":[],"skills":[],"format_guide":true,"format_guide_set":false}"#

    @Test func firstReplyUsesOnlyExplicitSelectionsThenStartsFresh() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/agents/atlas/config", .ok(Self.defaults))
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
            StartFixture.install($0)
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        model.switchComposer(toNew: true)
        let session = ComposerPickerSession(model: model, starting: true)
        await session.loadStartDefaults()
        #expect(session.modelChip.title == "Sonnet 5.5 (기본)")
        #expect(session.reasoningChip.title == "High (기본)")
        #expect(session.permissionChip.title == "Ask (기본)")
        #expect(model.topicStart?.settings.isEmpty == true)
        session.open(.reasoning)
        session.activate(try #require(session.rows.first { $0.option?.choice == .reasoning(.medium) }))
        model.switchComposer(toNew: false)
        model.switchComposer(toNew: true)
        #expect(session.reasoningChip.title == "Medium")
        model.setTopicStartText("메일 확인해 줘")
        _ = await model.perform(.sendTopicStart)
        let post = try #require(h.server.sent("POST", StartFixture.path).first)
        #expect(post.json["settings"] == .object(["atlas": .object(["reasoning": .string("Medium")])]))
        #expect(post.json["to"] == nil)
        try #require(await waitUntil { model.selectedTopic?.id == StartFixture.topicID })
        model.switchComposer(toNew: true)
        #expect(model.topicStart?.settings.isEmpty == true)
    }

    @Test func renderMacPrefix() async throws {
        guard let path = ProcessInfo.processInfo.environment["HEJO_PREFIX_PNG"] else { return }
        var scenes: [TerminalHarness] = []
        defer { for scene in scenes { scene.model.shutdown(); scene.cleanup() } }
        for i in 0..<4 {
            let scene = await TerminalHarness.make {
                $0.plugin("GET", "/agents/atlas/config", .ok(Self.defaults))
            }
            await scene.loadComposer()
            scenes.append(scene)
            let model = scene.model
            if i == 1 { model.setDraftText("다음 달 별자리 관측 일정도 정리해 줘.") }
            if i >= 2 { model.switchComposer(toNew: true) }
            if i == 3 { model.setTopicStartText("다음 달 별자리 관측 일정을 정리해 줘.\n달이 뜨는 시각도 함께 알려 줘.") }
        }
        let labels = ["이어서 · 빈 칸", "이어서 · 글 있음", "New topic · 빈 칸", "New topic · 여러 줄"]
        let models = scenes.map(\.model)
        let grid = HStack(spacing: 0) {
            ForEach([true, false], id: \.self) { dark in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<4, id: \.self) { index in
                        let model = models[index]
                        Text((dark ? "어두운 화면   /   " : "밝은 화면   /   ") + labels[index])
                            .font(.headline).padding(.leading, 22).frame(height: 36)
                        if let topic = model.selectedTopic {
                            ChatComposer(model: model, topic: topic).frame(width: 760)
                        }
                    }
                }
                .frame(width: 780, height: 680)
                .environment(\.palette, TerminalPalette.make(isDark: dark))
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(dark ? Color(hex: 0x202126) : Color(hex: 0xF1F2F4))
            }
        }
        let window = RowInteraction.show(grid, size: CGSize(width: 1560, height: 680))
        defer { RowInteraction.close(window) }
        let view = try #require(window.contentView)
        try #require(await waitUntil { RowInteraction.find(window, identifier: "composer.prefix").count == 8 })
        try #require(await waitUntil {
            RowInteraction.find(window, identifier: "composer.reasoning").filter {
                $0.label == "High (기본)" || $0.title == "High (기본)"
            }.count == 4
        })
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path))
    }
}

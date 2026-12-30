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
        #expect(!m.writingNewTopic && !m.hasNewTopicDraft)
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
        #expect(!m.writingNewTopic && m.topicStart == nil && !m.hasNewTopicDraft)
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
}

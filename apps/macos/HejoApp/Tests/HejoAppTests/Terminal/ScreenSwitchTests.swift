// 화면 전환: 채팅·설정·아티팩트·예약·스킬·금융 가운데 늘 하나만 보이고, 어느 길로 떠나도 쓰던 글과 보던 대화를 지킨다. 모의 서버만 쓴다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private typealias Screen = TerminalNavigation.Screen

/// 다섯 화면을 모두 열 수 있는 모델. 답을 기다리는 주제는 `topic_b` 하나다.
@MainActor
private final class SwitchScene {
    let harness: TerminalHarness
    private let context: SettingsContext  // 화면 상태는 설정을 약하게 참조한다
    private let clearDefaults: () -> Void
    var model: TerminalModel { harness.model }
    var navigation: TerminalNavigation { harness.model.navigation }

    init(assigned: Bool = true, _ customize: (MockHejoServer) -> Void = { ArtifactRoutes.install($0) }) async {
        harness = await TerminalHarness.make { server in
            ControlRoomScene.install(server, assigned: assigned)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("pnd_1", topic: "topic_b")])))
            customize(server)
        }
        let (defaults, cleanup) = makeDefaults()
        clearDefaults = cleanup
        context = navigationFixture(defaults)
        harness.model.navigation.context = context
        let model = harness.model
        #expect(await waitUntil { model.head != nil && model.attentionCount == 1 })
    }

    func open(_ screen: Screen) {
        let navigation = navigation
        switch screen {
        case .chat: navigation.leave { navigation.showChat() }
        case .settings: navigation.openSettings()
        case .artifacts: model.openArtifacts()
        case .schedule: model.openSchedule()
        case .skills: model.openSkillMarket()
        }
    }

    func close() {
        model.shutdown()
        harness.cleanup()
        clearDefaults()
    }
}

@MainActor
@Suite("화면 전환 · 모델")
struct ScreenSwitchTests {
    private static let screens: [Screen] = [.chat, .settings, .artifacts, .schedule, .skills]

    @Test("어떤 순서로 열어도 한 화면만 켜지고, 채팅의 통화 줄은 채팅에서만 보이는 것으로 친다")
    func onlyOneScreenIsOn() async {
        let scene = await SwitchScene()
        defer { scene.close() }
        let navigation = scene.navigation
        for first in Self.screens {
            for next in Self.screens {
                scene.open(first)
                scene.open(next)
                #expect(navigation.screen == next, "\(first) → \(next)")
                #expect(navigation.showingSettings == (next == .settings))
                #expect(navigation.showingArtifacts == (next == .artifacts))
                #expect(navigation.showingSchedule == (next == .schedule))
                #expect(navigation.showingSkillMarket == (next == .skills))
                #expect(TopBarView(model: scene.model).callBarVisible == (next == .chat), "\(next)의 통화 줄")
            }
        }
        scene.open(.chat)
        #expect(!TopBarView(model: scene.model, showingFinance: true).callBarVisible)
    }

    /// 스킬 화면에서 다른 곳으로 가는 길.
    enum Exit: CaseIterable, Sendable { case chat, settings, artifacts, headMemory, topic, controlRoom, attention }

    private func take(_ exit: Exit, _ scene: SwitchScene) async {
        switch exit {
        case .chat: scene.open(.chat)
        case .settings: scene.open(.settings)
        case .artifacts: scene.open(.artifacts)
        case .headMemory: scene.model.openHeadMemory()
        case .topic: #expect(await scene.model.openTopic(id: "topic_b") == false, "묻는 동안에는 열었다고 하지 않는다")
        case .controlRoom: #expect(await scene.model.enterHead() == false, "묻는 동안에는 열었다고 하지 않는다")
        case .attention: scene.model.jumpToNextAttention()
        }
    }

    @Test("스킬에서 쓰던 글이 있으면 어느 길로 떠나도 먼저 묻고, 버리기를 고른 뒤에만 옮긴다", arguments: Exit.allCases)
    func skillDraftIsAskedOnEveryWayOut(exit: Exit) async throws {
        let scene = await SwitchScene()
        defer { scene.close() }
        let model = scene.model
        model.openSkillMarket()
        let market = try #require(model.skillMarket)
        await market.settled()
        market.send(.draftChanged(id: "key:TEST", dirty: true))
        let project = model.selectedProjectID, topic = model.selectedTopicID

        await take(exit, scene)
        #expect(market.state.prompt == .discardDraft)
        #expect(model.navigation.screen == .skills)
        #expect(model.selectedProjectID == project && model.selectedTopicID == topic)
        market.send(.cancelPrompt)
        #expect(model.navigation.screen == .skills && market.state.prompt == nil)

        await take(exit, scene)
        market.send(.confirmPrompt)
        #expect(market.state.prompt == nil)
        switch exit {
        case .chat: #expect(model.navigation.screen == .chat && model.selectedTopicID == topic)
        case .settings, .headMemory: #expect(model.navigation.screen == .settings)
        case .artifacts: #expect(model.navigation.screen == .artifacts)
        case .topic, .attention: #expect(model.navigation.screen == .chat && model.selectedTopicID == "topic_b")
        case .controlRoom: #expect(model.navigation.screen == .chat && model.selectedProjectID == ControlRoomScene.projectID)
        }
    }

    @Test("아티팩트에서 어느 화면으로 나가도 들어오기 전 대화로 돌아간다", arguments: [TerminalNavigation.Screen.chat, .settings, .skills])
    func leavingArtifactsRestoresTheConversation(next: TerminalNavigation.Screen) async {
        let scene = await SwitchScene()
        defer { scene.close() }
        let model = scene.model
        model.selectTopic("topic_b")
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        #expect(model.selectedTopicID == "topic_a")
        scene.open(next)
        #expect(model.navigation.screen == next && model.selectedTopicID == "topic_b")
        let forgotten = model.deskReturn == nil
        #expect(forgotten)
    }

    @Test("아티팩트에서 고른 대화로 가면 들어오기 전 대화로 되돌리지 않는다")
    func openingATopicFromArtifactsStaysThere() async {
        let scene = await SwitchScene()
        defer { scene.close() }
        let model = scene.model
        model.selectTopic("topic_b")
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        #expect(await model.leaveToTopic("topic_a"))
        #expect(model.navigation.screen == .chat && model.selectedTopicID == "topic_a")
        scene.open(.settings)
        scene.open(.chat)
        #expect(model.selectedTopicID == "topic_a")
    }

    private func financeScene() async -> SwitchScene {
        await SwitchScene {
            ArtifactRoutes.install($0)
            FinanceScene.install($0)
        }
    }

    @Test("관제실에서 금융에 들어갔다 나오면 관제실로 돌아온다")
    func leavingFinanceReturnsToTheControlRoom() async {
        let scene = await financeScene()
        defer { scene.close() }
        let model = scene.model
        #expect(await model.enterHead())
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        #expect(await model.enterFinance(projectID: FinanceScene.projectID))
        #expect(model.isFinanceSelected)
        model.leaveFinance()
        #expect(model.selectedProjectID == ControlRoomScene.projectID && model.selectedTopicID == ControlRoomScene.topicID)
    }

    @Test("아티팩트에서 금융 주제로 갔다 나오면 결과물의 대화가 아니라 들어오기 전 대화로 돌아간다")
    func leavingFinanceReachedFromArtifactsRestoresTheConversation() async {
        let scene = await financeScene()
        defer { scene.close() }
        let model = scene.model
        model.selectTopic("topic_b")
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        #expect(model.selectedTopicID == "topic_a")
        #expect(model.openInChat { $0.selectProject(FinanceScene.projectID, topic: FinanceScene.topicID) })
        #expect(await waitUntil { model.isFinanceSelected })
        model.leaveFinance()
        #expect(model.selectedProjectID == "proj_a" && model.selectedTopicID == "topic_b")
    }
}

@MainActor
@Suite("화면 전환 · 왼쪽 메뉴", .serialized, .oneWindow)
struct ScreenSwitchMenuTests {
    private func buttons(_ panel: HostedPanel) -> [NavigationButton] {
        func walk(_ view: NSView) -> [NavigationButton] { (view as? NavigationButton).map { [$0] } ?? view.subviews.flatMap(walk) }
        panel.draw()
        return walk(panel.host)
    }

    private func press(_ item: TerminalNavigationRail.Item, _ panel: HostedPanel) throws {
        try #require(buttons(panel).first { $0.accessibilityIdentifier() == "nav." + item.rawValue }).choose()
    }

    /// 바뀐 값이 화면에 닿고 그 뒤의 일까지 끝날 틈을 준다.
    private func settle(_ panel: HostedPanel) async {
        for _ in 0..<5 {
            panel.draw()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 메뉴에서 그 항목 하나만 켜지고, 그 화면만 창에 있다. 뒤늦게 다른 화면으로 바뀌지 않는지도 본다.
    private func expectOnly(_ item: TerminalNavigationRail.Item, _ panel: HostedPanel, _ comment: Comment? = nil) async {
        func matches() -> Bool {
            buttons(panel).filter { $0.isAccessibilitySelected() }.map { $0.accessibilityIdentifier() } == ["nav." + item.rawValue]
                && panel.count(SettingsEscapeView.self) == (item == .settings ? 1 : 0)
                && panel.count(ArtifactKeys.MonitorView.self) == (item == .artifacts ? 1 : 0)
        }
        #expect(await waitUntil { matches() }, comment)
        await settle(panel)
        #expect(matches(), comment)
    }

    @Test("금융을 끼워 다섯 메뉴를 오가도 고른 화면 하나만 보인다")
    func menuShowsOneScreen() async throws {
        let scene = await SwitchScene()
        let panel = HostedPanel(TerminalRootView(model: scene.model))
        defer { panel.close(); scene.close() }
        await expectOnly(.chat, panel)
        for item in [TerminalNavigationRail.Item.finance, .settings, .artifacts, .finance, .skills, .finance, .artifacts, .skills, .settings, .chat] {
            try press(item, panel)
            await expectOnly(item, panel, "\(item.rawValue)")
        }
    }

    @Test("금융이 열린 채 메뉴 막대에서 설정을 열면 금융이 닫히고, 설정을 닫아도 다시 나오지 않는다")
    func settingsFromOutsideClosesFinance() async throws {
        let scene = await SwitchScene()
        let panel = HostedPanel(TerminalRootView(model: scene.model))
        defer { panel.close(); scene.close() }
        try press(.finance, panel)
        await expectOnly(.finance, panel)
        scene.navigation.openSettings()
        await expectOnly(.settings, panel)
        scene.open(.chat)
        await expectOnly(.chat, panel)
    }

    @Test("다른 프로젝트의 결과물을 보다가 금융을 열어도 보던 대화로 돌아가며 금융이 열려 있다")
    func financeOpensFromAnotherProjectsArtifact() async throws {
        let scene = await SwitchScene {
            ArtifactRoutes.install($0, [ArtifactRoutes.artifact("doc", .document, topic: "topic_z")])
            $0.plugin("GET", "/topics/topic_z", .ok(Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova")))
        }
        let model = scene.model
        let panel = HostedPanel(TerminalRootView(model: model))
        defer { panel.close(); scene.close() }
        try press(.artifacts, panel)
        await model.artifacts.open("doc", version: nil)
        #expect(await waitUntil { model.selectedProjectID == "proj_b" })
        await expectOnly(.artifacts, panel)
        try press(.finance, panel)
        await expectOnly(.finance, panel)
        #expect(model.selectedProjectID == "proj_a" && model.selectedTopicID == "topic_a")
    }

    @Test("통화 준비 안내가 뜨면 채팅을 덮은 화면이 닫힌다. 스킬에서 쓰던 글이 있으면 먼저 묻는다")
    func callSetupReturnsToChat() async throws {
        let scene = await SwitchScene(assigned: false)
        let model = scene.model
        let panel = HostedPanel(TerminalRootView(model: model))
        defer { panel.close(); scene.close() }
        for screen in [Screen.settings, .artifacts, .skills] {
            scene.open(screen)
            await settle(panel)
            model.voiceCall.start()
            #expect(model.voiceCall.phase == .needsSetup(.headMissing))
            #expect(await waitUntil { panel.draw(); return model.navigation.screen == .chat }, "\(screen)")
            model.voiceCall.dismiss()
            await settle(panel)
        }
        scene.open(.skills)
        let market = try #require(model.skillMarket)
        await settle(panel)
        await market.settled()
        market.send(.draftChanged(id: "key:TEST", dirty: true))
        model.voiceCall.start()
        #expect(await waitUntil { panel.draw(); return market.state.prompt == .discardDraft })
        #expect(model.navigation.screen == .skills)
        market.send(.confirmPrompt)
        #expect(model.navigation.screen == .chat)
    }
}

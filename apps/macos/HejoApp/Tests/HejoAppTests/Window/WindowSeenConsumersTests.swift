// 창이 "열려 있음"과 사용자가 "보고 있음"을 나눠 쓰는 쪽(알림·개발실·자동 업데이트·앱 다시 열기)의 판단.
// 알림은 가짜로 받고 설정은 임시 UserDefaults만 쓴다.
import AppKit
import Foundation
import Testing
@testable import HejoApp

@MainActor
@Suite struct WindowSeenConsumersTests {
    typealias F = StudioFixture

    private func notice(_ id: String) -> NotificationNotice {
        NotificationNotice(id: id, kind: .approval, title: "허락이 필요해요", body: "HJ001", topicID: nil)
    }

    // MARK: AC12 알림

    // 앱이 활성이고 창도 맨 앞일 때만 "앞에 있다"고 본다.
    @Test func activityNeedsBothTheAppAndTheWindow() {
        for (active, seen) in [(true, true), (true, false), (false, true), (false, false)] {
            let activity = SystemAppActivity(terminalSeen: { seen }, appActive: { active })
            #expect(activity.isActive == (active && seen), "활성 \(active), 창이 앞 \(seen)")
        }
    }

    // HEJO가 활성 앱이어도 창이 앞이 아니면 알림을 버리지 않고 설정한 경로로 보낸다. 창을 다시 보면 앱 안 표시로 돌아온다.
    @Test func activeAppStillDeliversWhileTheWindowIsNotInFront() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let seen = Box(false)
        let shown = Box<[NotificationRoute]>([])
        let dispatcher = NotificationDispatcher(
            store: rig.store, notifications: rig.notifications,
            activity: SystemAppActivity(terminalSeen: { seen.value }, appActive: { true }),
            showInApp: { _, route in shown.value.append(route) })

        #expect(await dispatcher.deliver(notice("a")) == .system(sound: true))
        #expect(rig.notifications.posted.map(\.id) == ["a"] && shown.value.isEmpty)

        seen.value = true
        #expect(await dispatcher.deliver(notice("b")) == .inApp)
        #expect(rig.notifications.posted.count == 1 && shown.value == [.inApp])

        seen.value = false
        rig.store.notificationDisplay = .petBubble
        #expect(await dispatcher.deliver(notice("c")) == .petBubble)
        #expect(rig.notifications.posted.count == 1 && shown.value == [.inApp, .petBubble])
    }

    // MARK: AC14 개발실

    // 창이 앞이 아니면 지금 고른 작업의 확인 요청도 알린다. `visible`의 뜻은 그대로라 화면을 떠났을 때도 알린다.
    @Test func selectedStudioJobNotifiesWhileTheWindowIsNotInFront() async {
        let fake = FakeStudioSessionClient()
        await fake.setJobs([F.leadJob("a")])
        await fake.setLead(F.leadPerson)
        let notifier = RecordingAttentionNotifier()
        let model = StudioWorkspaceModel(client: fake, notifier: notifier, inbox: StudioDevRoomInbox())
        let seen = Box(true)
        model.windowSeen = { seen.value }
        await model.configure(developer: "dev", server: "server-1")
        #expect(model.selectedID == "a" && model.visible)

        await fake.setJobs([F.leadJob("a", attention: "start")])
        await model.reload()
        #expect(notifier.notices.isEmpty, "보고 있는 작업은 알리지 않는다")

        seen.value = false
        await fake.setJobs([F.leadJob("a", attention: "question")])
        await model.reload()
        #expect(notifier.notices.map(\.attention) == ["question"])

        seen.value = true
        model.visible = false
        await fake.setJobs([F.leadJob("a", attention: "review")])
        await model.reload()
        #expect(notifier.notices.map(\.attention) == ["question", "review"])
    }
}

/// 실제 터미널 창에 이은 판단. 가림은 `coverage`로 정해 화면의 다른 앱에 흔들리지 않는다.
@Suite(.serialized, .oneWindow) @MainActor struct WindowSeenRealWindowTests {
    private func makeTerminal(_ defaults: UserDefaults) -> TerminalWindowController {
        _ = NSApplication.shared
        let dependencies = TerminalDependencies(
            connect: { fatalError("연결 금지") }, login: { _, _, _ in fatalError("로그인 금지") })
        let terminal = TerminalWindowController(
            dependencies: dependencies.memoryPhotos(), sizeSettings: PetSettings(defaults: defaults), startsModel: false)
        terminal.coverage = { _ in false }
        return terminal
    }

    // AC12·AC14: 알림과 개발실이 묻는 `windowSeen`은 닫힘·가려짐이면 거짓, 맨 앞이면 참이다(부를 때마다 새로 본다).
    @Test func windowSeenFollowsTheRealWindow() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let terminal = makeTerminal(defaults)
        defer { terminal.hide() }
        let presentation = terminal.model.presentation
        let activity = SystemAppActivity(terminalSeen: { presentation.windowSeen() }, appActive: { true })
        #expect(!activity.isActive)
        // `show`는 올린 직후의 가림을 잠시 무시하므로 창만 직접 띄운다.
        terminal.panel.orderFrontRegardless()
        #expect(activity.isActive)
        terminal.coverage = { _ in true }
        #expect(!activity.isActive)
        terminal.coverage = { _ in false }
        #expect(activity.isActive)
    }

    // AC13: 조용한 자동 업데이트는 창을 닫았을 때만 한다. 가려졌거나 최소화한 창은 닫은 것이 아니다.
    @Test func quietUpdateWaitsUntilTheWindowIsClosed() async throws {
        let rig = try UpdaterRig(source: FakeReleaseSource(releases: []))
        defer { rig.cleanup() }
        let terminal = makeTerminal(rig.defaults)
        defer { terminal.hide() }
        rig.updater.attach(terminal: terminal, pet: nil, settingsVisible: { false })
        defer { for token in rig.updater.observers { NotificationCenter.default.removeObserver(token) } }
        // 개발실 모델은 앱 전체에서 찾으므로, 함께 도는 다른 개발실 시험이 글을 비울 때까지 기다린다.
        await settle({ rig.updater.canInstallQuietly() }, rounds: 5000)
        #expect(rig.updater.canInstallQuietly(), "닫혀 있으면 설치해도 된다")

        terminal.show()
        #expect(!rig.updater.canInstallQuietly())
        terminal.coverage = { _ in true }
        #expect(!rig.updater.canInstallQuietly(), "가려진 창")

        terminal.panel.miniaturize(nil)
        await settle({ terminal.panel.isMiniaturized && !terminal.isVisible }, rounds: 2000)
        try #require(terminal.panel.isMiniaturized && !terminal.isVisible, "최소화가 끝나지 않았다")
        #expect(!rig.updater.canInstallQuietly(), "최소화한 창")

        terminal.panel.orderFrontRegardless()
        #expect(!rig.updater.canInstallQuietly(), "되살린 창")
        terminal.hide()
        await settle({ rig.updater.canInstallQuietly() }, rounds: 5000)
        #expect(rig.updater.canInstallQuietly())
    }

    // 앱을 다시 열면 가려진 창은 앞으로 가져오고 기본 동작을 막는다. 닫혀 있거나 맨 앞이면 기본 동작에 맡긴다.
    @Test func reopeningTheAppRaisesOnlyACoveredWindow() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let terminal = makeTerminal(defaults)
        defer { terminal.hide() }
        let app = AppDelegate()
        app.attachForTesting(terminal: terminal, pet: nil)
        #expect(app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        #expect(!terminal.isVisible, "닫힌 창을 스스로 열지 않는다")

        terminal.panel.orderFrontRegardless()
        #expect(app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))

        terminal.coverage = { _ in true }
        #expect(!app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
        #expect(terminal.isVisible && terminal.windowState == .front)
    }
}

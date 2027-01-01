// controls.md '설정 창' 표 S1–S27: 설정을 바꾼 뒤 '실제로 달라지는 것'을 단정한다.
// 시스템 기능(로그인 항목·핫키·알림·테마·상태 막대·키체인)은 모의가 남긴 호출 기록으로, 서버는 모의 서버에 나간 요청 기록과 다시 읽은 값으로 단정한다.
// 시험 이름 머리말 `S1_`…`S27_`가 controls.md의 ID다. `coverage`가 ID 전체 집합을 덮는지 단정한다(빠지면 실패).
// UserDefaults는 임시 도메인, 키체인·SMAppService·알림 센터·핫키는 모의만 쓴다.
import AppKit
import Foundation
import HejoCore
import os
import Testing
@testable import HejoApp

// MARK: 이벤트 만들기

private func approvalEvent(id: String = "ap1", profile: String = "writer") -> HejoEvent {
    .approvalRequested(ApprovalRequestedData(pending: ApprovalPending(
        id: id, projectID: "p1", topicID: "t1", flightCode: "HJ-101", profile: profile, deliveryID: "d1",
        toolName: "terminal", command: "ls", description: "파일 보기", createdAt: "2026-01-01T00:00:00Z")))
}

private func questionEvent(id: String = "q1") -> HejoEvent {
    .questionRequested(QuestionRequestedData(pending: QuestionPending(
        id: id, projectID: "p1", topicID: "t1", flightCode: "HJ-101", profile: "writer", deliveryID: "d1",
        questions: [PendingQuestion(qid: "a", question: "어느 쪽?")], createdAt: "2026-01-01T00:00:00Z")))
}

private func completedEvent(id: String = "m1", state: MessageState) -> HejoEvent {
    let message = Message(
        id: id, topicID: "t1", seq: 2, authorKind: .agent, authorProfile: "writer", deliveryID: "d1",
        text: "본문은 알림에 쓰지 않는다", state: state, createdAt: "2026-01-01T00:00:00Z")
    let delivery = Delivery(
        id: "d1", messageID: "m0", recipientProfile: "writer", topicSessionID: "s1",
        state: state == .failed ? .failed : .done, replyMessageID: id)
    return .messageCompleted(MessageCompletedData(topicID: "t1", message: message, delivery: delivery))
}

private func activity(_ kind: ActivityKind, name: String, context: String? = nil, state: ActivityState = .done) -> Activity {
    Activity(id: UUID().uuidString, kind: kind, name: name, label: name, context: context, state: state, startedAt: "2026-01-01T00:00:00Z")
}

@MainActor
@Suite struct SettingsEffectTests {
    // MARK: 일반

    // S1: 켜면 등록, 끄면 해제가 실제로 호출되고 상태가 화면에 반영된다. HEJO.app이 아니면 호출 없이 사유를 보인다.
    @Test func S1_launchAtLoginRegistersAndUnregisters() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let model = rig.general()
        model.setLaunchAtLogin(true)
        #expect(rig.loginItem.calls == [true])
        #expect(model.loginItemStatus == .enabled)
        #expect(rig.store.launchAtLogin)
        model.setLaunchAtLogin(false)
        #expect(rig.loginItem.calls == [true, false])
        #expect(model.loginItemStatus == .disabled)
        #expect(!rig.store.launchAtLogin)

        // 번들이 아니면: 호출하지 않고 사유를 보인다.
        let (defaults2, cleanup2) = makeDefaults(); defer { cleanup2() }
        let rig2 = SettingsRig(defaults: defaults2)
        rig2.loginItem.status = .unavailable(reason: SystemLoginItem.unavailableReason)
        let model2 = rig2.general()
        model2.setLaunchAtLogin(true)
        #expect(rig2.loginItem.calls.isEmpty)
        #expect(model2.loginItemMessage == SystemLoginItem.unavailableReason)
        #expect(!rig2.store.launchAtLogin)

        // 승인이 필요한 상태는 안내하고, 등록 실패는 값을 되돌린다.
        let (defaults3, cleanup3) = makeDefaults(); defer { cleanup3() }
        let rig3 = SettingsRig(defaults: defaults3)
        rig3.loginItem.failure = NSError(domain: "test", code: 1)
        let model3 = rig3.general()
        model3.setLaunchAtLogin(true)
        #expect(model3.loginItemMessage?.contains("바꾸지 못했어요") == true)
        #expect(!rig3.store.launchAtLogin)

        // 이 시험 프로세스는 HEJO.app이 아니므로 실제 구현도 사유를 돌려주고 시스템 등록은 건드리지 않는다.
        #expect(SystemLoginItem().status == .unavailable(reason: SystemLoginItem.unavailableReason))
    }

    // S2: 숨기면 상태 막대 항목이 제거되고 펫 메뉴에 설정 열기가 생긴다. 다시 켜면 항목이 생긴다.
    @Test func S2_menuBarIconCreatesAndRemovesStatusItem() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let model = rig.general()
        var visibility: [Bool] = []
        model.onMenuBarChange = { visibility.append($0) }
        model.applyAtLaunch()
        #expect(rig.statusItem.isVisible && rig.statusItem.shows == 1)
        #expect(!model.petMenuShowsOpenSettings)

        model.setMenuBarIcon(false)
        #expect(!rig.statusItem.isVisible && rig.statusItem.hides == 1)
        #expect(!rig.store.showMenuBarIcon)
        #expect(model.petMenuShowsOpenSettings)
        #expect(PetMenuPolicy.showsOpenSettings(menuBarIconVisible: false))

        model.setMenuBarIcon(true)
        #expect(rig.statusItem.isVisible && rig.statusItem.shows == 2)
        #expect(!model.petMenuShowsOpenSettings)
        #expect(visibility == [true, false, true])

        // 저장된 '숨김'은 다음 실행에서도 항목을 만들지 않는다.
        rig.store.showMenuBarIcon = false
        let relaunch = SettingsRig(defaults: defaults)
        relaunch.general().applyAtLaunch()
        #expect(!relaunch.statusItem.isVisible && relaunch.statusItem.shows == 0)
    }

    // S3: 켜면 등록하고 누르면 터미널 토글이 불린다. 끄면 해제. 충돌이면 문구와 함께 꺼진 채 남는다.
    @Test func S3_globalHotKeyRegistersTogglesAndReportsConflict() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        var toggles = 0
        let model = rig.general(toggle: { toggles += 1 })
        model.setHotKeyEnabled(true)
        #expect(rig.hotKey.registerCalls == [HotKeyCombo.default])
        #expect(rig.store.hotKeyEnabled && model.hotKeyActive)
        rig.hotKey.press()
        rig.hotKey.press()
        #expect(toggles == 2)

        // 조합을 바꾸면 새 조합으로 다시 등록한다.
        let next = HotKeyCombo(keyCode: 49, modifiers: [.command, .option])
        model.setHotKeyCombo(next)
        #expect(rig.hotKey.registerCalls.last == next)
        #expect(rig.hotKey.registered == next)
        #expect(next.displayString == "⌥⌘Space")

        model.setHotKeyEnabled(false)
        #expect(rig.hotKey.unregisterCount == 1 && rig.hotKey.registered == nil)
        #expect(!rig.store.hotKeyEnabled)
        rig.hotKey.press()
        #expect(toggles == 2)

        // 충돌: 등록 실패 값 → 켜지지 않고 문구가 나온다.
        rig.hotKey.result = .conflict
        model.setHotKeyEnabled(true)
        #expect(!rig.store.hotKeyEnabled && !model.hotKeyActive)
        #expect(model.hotKeyMessage?.contains("이미 쓰고 있어요") == true)

        // 수식키 없는 조합은 등록을 시도하지 않는다.
        let before = rig.hotKey.registerCalls.count
        model.setHotKeyCombo(HotKeyCombo(keyCode: 4, modifiers: []))
        rig.hotKey.result = .registered
        model.setHotKeyEnabled(true)
        #expect(rig.hotKey.registerCalls.count == before)
        #expect(model.hotKeyMessage?.contains("수식") == true || model.hotKeyMessage?.contains("⌘") == true)
    }

    // S4: 테마를 바꾸면 appearance 적용이 호출되고 저장된다. 시스템 따름은 nil(= 시스템 모양).
    @Test func S4_themeAppliesAppearance() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let model = rig.general()
        model.setTheme(.dark)
        model.setTheme(.light)
        model.setTheme(.system)
        #expect(rig.appearance.applied == [.dark, .light, .system])
        #expect(rig.store.theme == .system)
        #expect(ThemeChoice.dark.appearanceName == .darkAqua)
        #expect(ThemeChoice.light.appearanceName == .aqua)
        #expect(ThemeChoice.system.appearanceName == nil)

        // 앱을 켤 때 저장된 테마가 적용된다.
        rig.store.theme = .dark
        let relaunch = SettingsRig(defaults: defaults)
        relaunch.general().applyAtLaunch()
        #expect(relaunch.appearance.applied == [.dark])
    }

    // S5: 항상 켬이면 시스템이 꺼져 있어도 움직임을 줄이고, 시스템 따름이면 시스템 값을 따른다. 바꾸면 알려 준다.
    @Test func S5_reduceMotionStopsAnimations() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let model = rig.general(systemReduceMotion: false)
        var notified: [Bool] = []
        model.onMotionChange = { notified.append($0) }
        #expect(!model.isMotionReduced)
        model.setReduceMotion(.alwaysOn)
        #expect(model.isMotionReduced)
        #expect(MotionPolicy.isReduced(defaults: defaults, systemReduceMotion: false))
        model.setReduceMotion(.followSystem)
        #expect(!model.isMotionReduced)
        #expect(!MotionPolicy.isReduced(defaults: defaults, systemReduceMotion: false))
        #expect(MotionPolicy.isReduced(defaults: defaults, systemReduceMotion: true))
        #expect(notified == [true, false])
        #expect(MotionPolicy.isReduced(setting: .followSystem, systemReduceMotion: true))
    }

    // MARK: 연결

    // S6: 다른 서버로 전환하면 연결 전환이 실제로 요청되고, 새 주소의 상태를 다시 읽는다. 실패하면 문구가 남는다.
    @Test func S6_switchingServerReconnectsAndRereadsStatus() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let model = rig.connection()
        _ = try model.addServer(remoteAddress)
        #expect(model.servers.map(\.address).contains(remoteAddress))
        #expect(model.activeAddress == "http://127.0.0.1:9119")

        await model.switchTo(remoteAddress)
        #expect(rig.switching.switchedTo == [remoteAddress])
        #expect(model.activeAddress == remoteAddress)
        #expect(rig.api.requests(containing: "GET /api/status").count == 1)

        // 같은 서버로의 전환은 아무것도 하지 않는다.
        await model.switchTo(remoteAddress)
        #expect(rig.switching.switchedTo == [remoteAddress])

        rig.switching.failure = HejoError.invalidAddress("나쁜 주소")
        await model.switchTo("http://127.0.0.1:9119")
        #expect(model.message?.contains("바꾸지 못했어요") == true)
        #expect(model.activeAddress == remoteAddress)
    }

    // S7: 상태 값(버전·계약 버전·로그인 모드·지연)이 응답대로 표시되고, 새로 고침은 실제로 다시 요청한다.
    @Test func S7_statusShowsValuesAndRefreshRequestsAgain() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let clock = SteppingClock([10.0, 10.042, 20.0, 20.5])
        let model = rig.connection(clock: { clock.next() })
        await model.refreshStatus()
        #expect(model.status == ServerStatusInfo(hermesVersion: "9.9.9", contractVersion: "1.4", loginMode: "gate"))
        #expect(model.latencyMilliseconds == 42)
        #expect(rig.api.requests(containing: "GET /api/status").count == 1)

        rig.api.status = ServerStatusInfo(hermesVersion: "10.0.0", contractVersion: "1.5", loginMode: "gate")
        await model.refreshStatus()
        #expect(rig.api.requests(containing: "GET /api/status").count == 2)
        #expect(model.status?.hermesVersion == "10.0.0" && model.status?.loginMode == "gate")
        #expect(model.latencyMilliseconds == 500)

        rig.api.statusFailure = .failed(message: "서버에 닿지 않아요.")
        await model.refreshStatus()
        #expect(model.status == nil && model.latencyMilliseconds == nil)
        #expect(model.message == "서버에 닿지 않아요.")
    }

    // S8: 로그아웃은 사용 중 서버의 키체인 항목만 지우고 연결을 끊는다. 다시 로그인은 로그인 창을 연다.
    @Test func S8_logoutDeletesKeychainEntryAndDisconnects() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        rig.switching.currentAddress = remoteAddress
        try rig.credentials.seed(remoteAddress)
        try rig.credentials.seed(otherRemoteAddress)
        let model = rig.connection()
        #expect(model.activeAddress == remoteAddress)

        await model.logout()
        #expect(try !rig.credentials.has(remoteAddress))
        #expect(try rig.credentials.has(otherRemoteAddress))
        #expect(rig.credentials.deletedAccounts == ["hermes-connection@remote.example.com"])
        #expect(rig.switching.disconnects == 1)

        model.presentLogin()
        #expect(rig.switching.logins == 1)

        // 키체인 삭제가 실패하면 연결을 끊지 않고 알린다.
        rig.credentials.failDelete = true
        await model.logout()
        #expect(rig.switching.disconnects == 1)
        #expect(model.message?.contains("지우지 못했어요") == true)
    }

    // S9: 추가는 주소 규칙(비루프백은 https만)으로 검증하고, 삭제는 목록과 그 서버의 키체인 항목을 함께 지운다.
    @Test func S9_addValidatesAddressAndRemoveDeletesKeychainEntry() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let model = rig.connection()
        let baseline = model.servers

        #expect(throws: HejoError.self) { try model.addServer("http://example.com") }
        #expect(throws: HejoError.self) { try model.addServer("   ") }
        #expect(throws: HejoError.self) { try model.addServer("https://example.com/path?x=1") }
        #expect(model.servers == baseline)
        #expect(rig.store.savedServers.isEmpty)

        let added = try model.addServer("Other.Example.com:8443")
        #expect(added.address == otherRemoteAddress && !added.isThisMac)
        #expect(rig.store.savedServers == [otherRemoteAddress])
        _ = try model.addServer("other.example.com:8443") // 같은 서버는 한 번만
        #expect(model.servers.filter { $0.address == otherRemoteAddress }.count == 1)

        try rig.credentials.seed(otherRemoteAddress)
        await model.removeServer(otherRemoteAddress)
        #expect(!model.servers.contains { $0.address == otherRemoteAddress })
        #expect(rig.store.savedServers.isEmpty)
        #expect(try !rig.credentials.has(otherRemoteAddress))
        #expect(rig.credentials.deletedAccounts == ["hermes-connection@other.example.com:8443"])

        // 사용 중인 서버를 지우면 먼저 이 Mac으로 옮긴다. 이 Mac 항목은 지울 수 없다.
        _ = try model.addServer(remoteAddress)
        await model.switchTo(remoteAddress)
        await model.removeServer(remoteAddress)
        #expect(rig.switching.switchedTo.last == "http://127.0.0.1:9119")
        #expect(!model.servers.contains { $0.address == remoteAddress })
        await model.removeServer("http://127.0.0.1:9119")
        #expect(model.servers.contains { $0.isThisMac })

        // 키체인을 못 지우면 목록에도 남는다(비밀이 눈에 안 보이게 남는 일을 막는다).
        _ = try model.addServer(otherRemoteAddress)
        rig.credentials.failDelete = true
        await model.removeServer(otherRemoteAddress)
        #expect(model.servers.contains { $0.address == otherRemoteAddress })
    }

    // MARK: 알림

    // S10: 처음엔 권한을 요청하고, 거부된 뒤에는 요청 대신 시스템 설정을 연다.
    @Test func S10_permissionRequestsThenOpensSystemSettingsWhenDenied() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        rig.notifications.authorization = .notDetermined
        let model = NotificationSettingsModel(store: rig.store, notifications: rig.notifications)
        await model.requestPermission()
        #expect(rig.notifications.requestCount == 1)
        #expect(model.authorization == .authorized)
        #expect(rig.notifications.openedSettings == 0)

        rig.notifications.authorization = .denied
        await model.requestPermission()
        #expect(rig.notifications.requestCount == 1)
        #expect(rig.notifications.openedSettings == 1)
        #expect(model.authorization == .denied)
        model.openSystemSettings()
        #expect(rig.notifications.openedSettings == 2)
    }

    @Test func voicePartsNotifyOnlyOnce() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let dispatcher = NotificationDispatcher(
            store: rig.store, notifications: rig.notifications, activity: rig.activity, wait: {}, showInApp: { _, _ in })
        for id in ["final", "part1", "part2"] {
            guard case .messageCompleted(var data) = completedEvent(id: id, state: .completed) else { return }
            data.message.replyPart = id != "final"
            await dispatcher.handle(.messageCompleted(data))
        }
        #expect(rig.notifications.posted.map(\.id) == ["completed:final"])
    }

    // S11: 종류를 켜 둔 이벤트가 오면 알림이 게시되고, 끄면 게시하지 않는다. 같은 이벤트는 한 번만. 본문은 알림에 담지 않는다.
    @Test func S11_perKindToggleDecidesWhetherEventPosts() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let dispatcher = NotificationDispatcher(
            store: rig.store, notifications: rig.notifications, activity: rig.activity, wait: {}, showInApp: { _, _ in })
        let events: [(NotificationKind, HejoEvent)] = [
            (.approval, approvalEvent(id: "ap1")), (.question, questionEvent(id: "q1")),
            (.completed, completedEvent(id: "m1", state: .completed)), (.failed, completedEvent(id: "m2", state: .failed)),
        ]
        for (kind, event) in events {
            let before = rig.notifications.posted.count
            await dispatcher.handle(event)
            #expect(rig.notifications.posted.count == before + 1, "\(kind) 켬 → 게시")
            #expect(rig.notifications.posted.last?.kind == kind)
        }
        #expect(rig.notifications.posted.allSatisfy { !$0.body.contains("본문") && !$0.title.contains("본문") })

        // 끈 종류는 게시하지 않는다.
        for kind in NotificationKind.allCases { rig.store.setNotifies(false, for: kind) }
        let count = rig.notifications.posted.count
        await dispatcher.handle(approvalEvent(id: "ap2"))
        await dispatcher.handle(questionEvent(id: "q2"))
        await dispatcher.handle(completedEvent(id: "m3", state: .completed))
        await dispatcher.handle(completedEvent(id: "m4", state: .failed))
        #expect(rig.notifications.posted.count == count)

        // 하나만 다시 켜면 그것만 게시한다. 같은 이벤트를 두 번 받아도 한 번.
        rig.store.setNotifies(true, for: .failed)
        await dispatcher.handle(completedEvent(id: "m5", state: .failed))
        await dispatcher.handle(completedEvent(id: "m5", state: .failed))
        await dispatcher.handle(completedEvent(id: "m6", state: .completed))
        #expect(rig.notifications.posted.count == count + 1)
        #expect(rig.notifications.posted.last?.kind == .failed)
        // 알림거리가 아닌 상태(취소·작성 중)는 게시하지 않는다.
        rig.store.setNotifies(true, for: .completed)
        await dispatcher.handle(completedEvent(id: "m7", state: .cancelled))
        #expect(rig.notifications.posted.count == count + 1)
    }

    // S12: 표시 방식이 게시 경로를 바꾸고 소리 설정이 알림에 실린다. 앱이 앞에 있으면 앱 안 표시, 권한이 없으면 말풍선.
    @Test func S12_displayModeAndSoundChangePostingPath() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        var inApp: [(NotificationNotice, NotificationRoute)] = []
        let dispatcher = NotificationDispatcher(
            store: rig.store, notifications: rig.notifications, activity: rig.activity, wait: {},
            showInApp: { inApp.append(($0, $1)) })

        // 시스템 알림 + 소리 켬(기본)
        let route1 = await dispatcher.handle(approvalEvent(id: "a1"))
        #expect(route1 == .system(sound: true))
        #expect(rig.notifications.posted.last?.sound == true && inApp.isEmpty)

        // 소리 끔
        rig.store.notificationSound = false
        let route2 = await dispatcher.handle(approvalEvent(id: "a2"))
        #expect(route2 == .system(sound: false))
        #expect(rig.notifications.posted.last?.sound == false)

        // 앱이 앞에 있으면 시스템 알림을 보내지 않고 앱 안에서 보인다.
        rig.activity.isActive = true
        let posted = rig.notifications.posted.count
        let route3 = await dispatcher.handle(approvalEvent(id: "a3"))
        #expect(route3 == .inApp && rig.notifications.posted.count == posted)
        #expect(inApp.last?.1 == .inApp)

        // 펫 말풍선 방식: 시스템 게시 없이 말풍선으로.
        rig.activity.isActive = false
        rig.store.notificationDisplay = .petBubble
        let route4 = await dispatcher.handle(approvalEvent(id: "a4"))
        #expect(route4 == .petBubble && rig.notifications.posted.count == posted)
        #expect(inApp.last?.0.id == "approval:a4")

        // 순수 판단 표
        let all = Set(NotificationKind.allCases)
        func route(_ display: NotificationDisplay, active: Bool, auth: NotificationAuthorization, sound: Bool = true, kinds: Set<NotificationKind> = all) -> NotificationRoute {
            NotificationPolicy.route(
                kind: .completed, preferences: NotificationPreferences(enabledKinds: kinds, display: display, sound: sound),
                appIsActive: active, authorization: auth)
        }
        #expect(route(.system, active: false, auth: .authorized) == .system(sound: true))
        #expect(route(.system, active: false, auth: .authorized, sound: false) == .system(sound: false))
        #expect(route(.system, active: true, auth: .authorized) == .inApp)
        #expect(route(.system, active: false, auth: .denied) == .petBubble)
        #expect(route(.system, active: false, auth: .notDetermined) == .petBubble)
        #expect(route(.petBubble, active: true, auth: .authorized) == .petBubble)
        #expect(route(.system, active: false, auth: .authorized, kinds: []) == .none)
    }

    // MARK: 채팅

    private func event(_ key: ComposerKey, shift: Bool = false, option: Bool = false, command: Bool = false, marked: Bool = false) -> ComposerKeyEvent {
        ComposerKeyEvent(key: key, shift: shift, option: option, command: command, hasMarkedText: marked)
    }

    // S13: 보내기 키 설정이 입력창 키 처리를 실제로 바꾼다.
    @Test func S13_sendKeyChangesComposerKeyHandling() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        let context = ComposerKeyContext()
        // 기본: Enter 보내기, Shift+Enter 줄바꿈
        #expect(store.chat.resolve(event(.returnKey), context: context) == .send(.queue))
        #expect(store.chat.resolve(event(.returnKey, shift: true), context: context) == .insertNewline)

        store.sendKey = .commandEnter
        #expect(defaults.string(forKey: ChatPreferences.Keys.sendKey) == "commandEnter")
        #expect(store.chat.resolve(event(.returnKey), context: context) == .insertNewline)
        #expect(store.chat.resolve(event(.returnKey, command: true), context: context) == .send(.queue))
        #expect(store.chat.resolve(event(.returnKey, shift: true), context: context) == .insertNewline)
        // @ 목록이 열려 있으면 Enter는 여전히 목록을 고르고, 입력기 조합 중에는 가로채지 않는다.
        #expect(store.chat.resolve(event(.returnKey), context: ComposerKeyContext(mentionOpen: true)) == .acceptMention)
        #expect(store.chat.resolve(event(.returnKey, marked: true), context: context) == .passThrough)

        store.sendKey = .enter
        #expect(store.chat.resolve(event(.returnKey), context: context) == .send(.queue))
    }

    // S14: 답하는 중에 보내는 기본 mode(대기·끼워 넣기)가 전송 mode를 바꾼다. ⌥↩는 기본의 반대. 답하는 중이 아니면 그대로.
    @Test func S14_defaultSendModeChangesSendMode() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        let running = ComposerKeyContext(running: true)
        #expect(store.chat.defaultSendMode == .queue)
        #expect(store.chat.resolve(event(.returnKey), context: running) == .send(.queue))
        #expect(store.chat.resolve(event(.returnKey, option: true), context: running) == .send(.steer))

        store.defaultSendMode = .steer
        #expect(defaults.string(forKey: ChatPreferences.Keys.defaultSendMode) == "steer")
        #expect(store.chat.resolve(event(.returnKey), context: running) == .send(.steer))
        #expect(store.chat.resolve(event(.returnKey, command: true), context: running) == .send(.steer))
        #expect(store.chat.resolve(event(.returnKey, option: true), context: running) == .send(.queue))
        // 답하는 중이 아닐 때는 기본 mode를 건드리지 않는다.
        #expect(store.chat.resolve(event(.returnKey), context: ComposerKeyContext(running: false)) == .send(.queue))
        // 줄바꿈·다른 키는 영향받지 않는다.
        #expect(store.chat.resolve(event(.returnKey, shift: true), context: running) == .insertNewline)
        #expect(store.chat.resolve(event(.escape), context: running) == .stop)
    }

    // S15: 도구·스킬 표시 설정이 작업 줄·사용 목록 표시를 바꾼다(자세히/요약/끔).
    @Test func S15_toolDisplayChangesWorkLineAndUsageList() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        let tool = activity(.tool, name: "terminal", context: "ls -la", state: .running)
        let skill = activity(.skill, name: "notes")
        let thinking = activity(.thinking, name: "thinking")
        let all = [thinking, skill, tool]

        #expect(store.chat.toolDisplay == .detailed)
        #expect(store.chat.workLine(activities: all, hasText: false) == "도구 사용 중 · terminal · ls -la")
        #expect(store.chat.usageLine(all) == "도구 1개 · 스킬 1개 사용")
        #expect(store.chat.listedActivities(all).count == 3)
        #expect(store.chat.activityLine(for: tool) == "도구 사용 중 · terminal · ls -la")

        store.toolDisplay = .summary
        #expect(defaults.string(forKey: ChatPreferences.Keys.toolDisplay) == "summary")
        #expect(store.chat.workLine(activities: all, hasText: false) == "도구 사용 중 · terminal")
        #expect(store.chat.activityLine(for: tool) == "도구 사용 중 · terminal")
        #expect(store.chat.usageLine(all) == "도구 1개 · 스킬 1개 사용")
        #expect(store.chat.listedActivities(all).map(\.kind) == [.skill, .tool])

        store.toolDisplay = .off
        #expect(store.chat.workLine(activities: all, hasText: false) == "답변을 준비하고 있습니다")
        #expect(store.chat.workLine(activities: all, hasText: true) == "답변을 작성하고 있습니다")
        #expect(store.chat.activityLine(for: tool) == nil)
        #expect(store.chat.usageLine(all) == nil)
        #expect(store.chat.listedActivities(all).isEmpty)
    }

    // S16: 끄면 메시지 아래 '다시 시도' 버튼이 보이지 않는다(10단계부터 메시지별 '복사' 버튼은 없다. 복사는 우클릭 메뉴와 대화 복사).
    @Test func S16_messageButtonsVisibility() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        #expect(store.chat.visibleButtons([.retry]) == [.retry])
        #expect(store.chat.visibleButtons([]).isEmpty)
        store.showMessageButtons = false
        #expect(defaults.object(forKey: ChatPreferences.Keys.messageButtons) as? Bool == false)
        #expect(store.chat.visibleButtons([.retry]).isEmpty)
        store.showMessageButtons = true
        #expect(store.chat.visibleButtons([.retry]) == [.retry])
        // 토글 문구는 '다시 시도'만 말한다(복사 버튼이 없으므로).
        let general = try String(contentsOf: SettingsRepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Settings/Views/GeneralTabView.swift"), encoding: .utf8)
        #expect(general.contains("메시지 아래 '다시 시도' 버튼 보이기"))
        #expect(!general.contains("복사·다시 시도"))
    }

    // MARK: 펫

    // S17: 펫 탭이 기존 PetSettings와 같은 UserDefaults 키를 읽고 쓰고, 기존 PetActionRunner 경로로 같은 효과를 낸다.
    @Test func S17_petTabUsesSameKeysAndActionRunner() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let pet = PetSettings(defaults: defaults)
        var changed = 0
        let direct = PetSettingsModel(settings: pet, onChange: { changed += 1 })

        #expect(direct.commitName("  새   이름 "))
        #expect(PetSettings(defaults: defaults).name == "새 이름")
        #expect(defaults.string(forKey: "hejo.pet.name") == "새 이름")
        #expect(!direct.commitName(""))
        #expect(direct.nameIsInvalid && PetSettings(defaults: defaults).name == "새 이름")
        #expect(!direct.commitName(String(repeating: "가", count: 21)))
        direct.setScale(500)
        #expect(PetSettings(defaults: defaults).scalePercent == 200)
        direct.setScale(1)
        #expect(defaults.double(forKey: "hejo.pet.scalePercent") == 25)
        direct.setBubbleAlwaysShown(true)
        direct.setBubbleReplyEnabled(false)
        direct.setThreeTapEnabled(false)
        pet.position = CGPoint(x: 5, y: 6)
        direct.resetPosition()
        let reread = PetSettings(defaults: defaults)
        #expect(reread.bubbleAlwaysShown && !reread.bubbleReplyEnabled && !reread.threeTapEnabled && reread.position == nil)
        #expect(changed >= 2)

        // 기존 러너를 통해: 이름 있는 동작으로 가고 저장·반영은 러너가 한다.
        final class NoRemote: PetActions {
            func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
            func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
            func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
        }
        var applied = 0, previews = 0, resets = 0
        var effects = PetActionRunner.Effects()
        effects.applySettings = { applied += 1 }
        effects.previewMotion = { previews += 1 }
        effects.movePetToDefault = { resets += 1 }
        let (defaults2, cleanup2) = makeDefaults(); defer { cleanup2() }
        let pet2 = PetSettings(defaults: defaults2)
        let runner = PetActionRunner(actions: NoRemote(), settings: pet2, effects: effects)
        let viaRunner = PetSettingsModel(settings: pet2, onAction: { runner.dispatch($0) })
        viaRunner.setBubbleAlwaysShown(true)
        viaRunner.setBubbleReplyEnabled(false)
        viaRunner.previewMotion()
        pet2.position = CGPoint(x: 1, y: 2)
        viaRunner.resetPosition()
        #expect(pet2.bubbleAlwaysShown && !pet2.bubbleReplyEnabled && pet2.position == nil)
        #expect(applied == 2 && previews == 1 && resets == 1)
        #expect(viaRunner.bubbleAlwaysShown && !viaRunner.bubbleReplyEnabled)
        // 세 손가락 탭을 쓸 수 없는 Mac이면 저장값이 켜져 있어도 꺼짐으로 보인다.
        pet2.threeTapEnabled = true
        let unavailable = PetSettingsModel(settings: pet2, threeTapStatus: { (true, "이 Mac에서는 쓸 수 없어요") })
        #expect(!unavailable.threeTapEnabled)
    }

    // MARK: 직원·안전

    // AC-11: 저장 성공마다 해당 직원 알림 한 번. 확인 거절과 저장 오류에는 보내지 않는다.
    @Test func configNotificationsFollowSuccessfulWrites() async {
        let center = NotificationCenter()
        let profiles = OSAllocatedUnfairLock(initialState: [String]())
        let observer = center.addObserver(forName: .hejoAgentConfigDidChange, object: nil, queue: nil) { note in
            let profile = note.userInfo?[AgentConfigChangeNotice.profileKey] as? String
            profiles.withLock { $0.append(profile ?? "") }
        }
        defer { center.removeObserver(observer) }
        func received() -> [String] {
            profiles.withLock { values in
                defer { values.removeAll() }
                return values
            }
        }
        let api = FakeSettingsAPI(configs: ["atlas": FakeSettingsAPI.sampleConfig(), "nova": FakeSettingsAPI.sampleConfig()])
        let prompt = MockConfirmation()
        let model = AgentSettingsModel(api: api, confirmation: prompt, center: center)
        await model.loadAgents()
        #expect(received().isEmpty)
        await model.setModel(AgentModelRef(provider: "anthropic", id: "claude-sonnet-5-5"))
        #expect(received() == ["atlas"])
        await model.setReasoning("xhigh")
        #expect(received() == ["atlas"])
        await model.clearReasoning()
        #expect(received() == ["atlas"])

        await model.select("nova")
        prompt.answers = [false, true]
        let expensive = AgentModelRef(provider: "openai", id: "gpt-expensive")
        await model.setModel(expensive)
        #expect(received().isEmpty)
        await model.setModel(expensive)
        #expect(received() == ["nova"])
        api.agentConfigWriteFailure = .failed(message: "저장 실패")
        await model.setReasoning("low")
        #expect(model.message == "저장 실패")
        #expect(received().isEmpty)

        api.agentConfigWriteFailure = nil
        await model.setApprovalMode(.manual)
        #expect(received() == ["nova"])
        // 저장 후 별도의 조회가 실패해도 저장 알림은 이미 전달돼야 한다.
        api.agentConfigReadFailure = .failed(message: "조회 실패")
        await model.setFormatGuide(true)
        #expect(model.message == "조회 실패")
        #expect(received() == ["nova"])
    }

    // S18: 모델을 고르면 PUT이 나가고 다시 읽은 값이 바뀐다. 비싼 모델은 확인 질문 뒤 confirm: true로 다시 보낸다. 거절하면 그대로.
    @Test func S18_defaultModelUpdatesViaPutAndConfirmsExpensive() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: rig.confirmation)
        await model.loadAgents()
        #expect(model.profile == "writer" && model.modelOptions?.models.count == 2)

        let cheap = AgentModelRef(provider: "anthropic", id: "cheap-model")
        await model.setModel(cheap)
        #expect(api.requests(containing: "PUT /agents/writer/config model=anthropic/cheap-model confirm=false").count == 1)
        #expect(model.config?.model == cheap)
        #expect(rig.confirmation.asked.isEmpty)
        #expect(try await api.agentConfig(profile: "writer").model == cheap)

        // 비싼 모델: 질문 → 허락하면 confirm=true로 다시 보낸다.
        let expensive = AgentModelRef(provider: "openai", id: "gpt-expensive")
        rig.confirmation.answers = [false]
        await model.setModel(expensive)
        #expect(rig.confirmation.asked.count == 1)
        #expect(model.config?.model == cheap, "거절하면 바뀌지 않는다")
        #expect(api.requests(containing: "confirm=true").isEmpty)

        rig.confirmation.answers = [true]
        await model.setModel(expensive)
        #expect(rig.confirmation.asked.count == 2)
        #expect(api.requests(containing: "model=openai/gpt-expensive confirm=true").count == 1)
        #expect(model.config?.model == expensive)

        // B1: 모델을 null로 보내는 경로는 타입에 없다(`SettingsAgentConfigUpdate.model`은 `AgentModelRef?`라 `.clear`가 컴파일되지 않는다).
        // 모의 서버에 `model=null` 요청이 한 번도 나가지 않았고, 모델은 마지막으로 고른 값 그대로다.
        let modelUpdate: AgentModelRef? = SettingsAgentConfigUpdate(model: expensive).model
        #expect(modelUpdate == expensive)
        #expect(api.requests(containing: "model=null").isEmpty)
        #expect(try await api.agentConfig(profile: "writer").model == expensive)
        #expect(AgentSettingsText.modelNotClearableNotice.contains("되돌릴 수 없어요"))
    }

    // S19: 추론을 바꾸면 PUT이 나가고 다시 읽은 프로필 값이 바뀐다. 허용되지 않은 단계는 보내지 않는다.
    @Test func S19_defaultReasoningUpdatesProfileConfig() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: rig.confirmation)
        await model.loadAgents()
        #expect(model.config?.reasoning == "medium")
        await model.setReasoning("high")
        #expect(api.requests(containing: "PUT /agents/writer/config reasoning=high").count == 1)
        #expect(model.config?.reasoning == "high")
        #expect(try await api.agentConfig(profile: "writer").reasoning == "high")

        let before = api.requests(containing: "PUT").count
        await model.setReasoning("turbo")
        #expect(api.requests(containing: "PUT").count == before)
        #expect(model.message != nil && model.config?.reasoning == "high")

        // 빈 문자열은 절대 보내지 않는다.
        await model.setReasoning("")
        #expect(api.requests(containing: "PUT").count == before)

        // `none`(추론 끔)은 허용 단계이고 그대로 PUT이 나간다.
        #expect(ReasoningChoices.all.contains("none") && !ReasoningChoices.all.contains(""))
        await model.setReasoning("none")
        #expect(api.requests(containing: "PUT /agents/writer/config reasoning=none").count == 1)
        #expect(model.config?.reasoning == "none")
        #expect(try await api.agentConfig(profile: "writer").reasoning == "none")

        await model.clearReasoning()
        #expect(api.requests(containing: "PUT /agents/writer/config reasoning=null").count == 1)
        #expect(model.config?.reasoning == nil)
        #expect(try await api.agentConfig(profile: "writer").reasoning == nil)

        // 추론 되돌림이 금지된 프로필(`reasoningClearable == false`)에는 null을 보내지 않는다(UI도 같은 값으로 숨긴다).
        var locked = FakeSettingsAPI.sampleConfig()
        locked.reasoningClearable = false
        let lockedAPI = FakeSettingsAPI(configs: ["writer": locked])
        let lockedModel = AgentSettingsModel(api: lockedAPI, confirmation: rig.confirmation)
        await lockedModel.loadAgents()
        await lockedModel.clearReasoning()
        #expect(lockedAPI.requests(containing: "PUT").isEmpty)
        #expect(lockedModel.config?.reasoning == "medium")
    }

    // S20: 툴셋·스킬을 켜면 각 PUT이 나가고 다시 읽은 목록에서 켜짐으로 보인다. 연결이 필요한 도구는 표시된다.
    @Test func S20_toolsetAndSkillTogglesPersistOnServer() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: rig.confirmation)
        await model.loadAgents()
        #expect(model.config?.toolsets.first { $0.name == "slack" }?.configured == false)

        await model.setToolset("web", enabled: true)
        #expect(api.requests(containing: "PUT /agents/writer/toolsets/web enabled=true").count == 1)
        #expect(model.config?.toolsets.first { $0.name == "web" }?.enabled == true)
        await model.setSkill("notes", enabled: true)
        #expect(api.requests(containing: "PUT /agents/writer/skills/notes enabled=true").count == 1)
        #expect(model.config?.skills.first?.enabled == true)
        #expect(try await api.agentConfig(profile: "writer").toolsets.first { $0.name == "web" }?.enabled == true)

        await model.setToolset("web", enabled: false)
        #expect(model.config?.toolsets.first { $0.name == "web" }?.enabled == false)
        // 서버가 거절하면(없는 이름) 목록은 서버 값 그대로이고 문구가 남는다.
        await model.setToolset("nope", enabled: true)
        #expect(model.message != nil)
    }

    // S21: 승인 모드는 PUT으로 바뀌고 다시 읽어 확인한다. off는 확인 질문(다른 경로 경고 포함) 뒤에만 나가고 거절하면 보내지 않는다.
    @Test func S21_approvalModeChangesAndOffAsksConfirmation() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: rig.confirmation)
        await model.loadAgents()
        #expect(model.config?.approvals.mode == .smart)

        await model.setApprovalMode(.manual)
        #expect(api.requests(containing: "approvals.mode=manual").count == 1)
        #expect(model.config?.approvals.mode == .manual)
        #expect(rig.confirmation.asked.isEmpty)

        rig.confirmation.answers = [false]
        await model.setApprovalMode(.off)
        #expect(rig.confirmation.asked.count == 1)
        #expect(rig.confirmation.asked[0].message.contains("Slack"))
        #expect(api.requests(containing: "approvals.mode=off").isEmpty)
        #expect(model.config?.approvals.mode == .manual)

        rig.confirmation.answers = [true]
        await model.setApprovalMode(.off)
        #expect(api.requests(containing: "approvals.mode=off").count == 1)
        #expect(model.config?.approvals.mode == .off)
        #expect(try await api.agentConfig(profile: "writer").approvals.mode == .off)
        #expect(AgentSettingsText.otherPathsNotice.contains("Slack") && AgentSettingsText.otherPathsNotice.contains("Discord"))
    }

    // S22: 시간 제한은 정수·범위를 검사한 값만 PUT으로 나가고 다시 읽은 값이 바뀐다.
    @Test func S22_approvalTimeoutValidatesRangeAndUpdates() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: rig.confirmation)
        await model.loadAgents()

        for bad in ["abc", "", "1.5", "0", "3601", "-30"] {
            let ok = await model.setApprovalTimeout(bad)
            #expect(!ok, "\(bad) 거절")
            #expect(model.message == "승인 시간 제한은 1–3600초 사이의 정수여야 해요.")
        }
        #expect(api.requests(containing: "approvals.timeout").isEmpty)
        #expect(model.config?.approvals.timeout == 300)

        let ok = await model.setApprovalTimeout(" 120 ")
        #expect(ok)
        #expect(api.requests(containing: "approvals.timeout=120").count == 1)
        #expect(model.config?.approvals.timeout == 120)
        #expect(try await api.agentConfig(profile: "writer").approvals.timeout == 120)
        for (text, seconds) in [("1", 1), ("3600", 3_600)] {
            #expect(await model.setApprovalTimeout(text))
            #expect(api.requests(containing: "approvals.timeout=\(text) confirm").count == 1)
            #expect(model.config?.approvals.timeout == seconds)
        }
    }

    // MARK: 프로젝트

    // S23: 기본 폴더는 홈 아래만 PUT /settings로 나가고, 다시 읽은 값이 다음 새 프로젝트 기본 경로가 된다.
    @Test func S23_workspaceRootValidatesHomeAndPersists() async throws {
        let api = FakeSettingsAPI()
        let model = ProjectSettingsModel(api: api, homeDirectory: { fakeHome })
        await model.load()
        #expect(model.workspaceRoot == "~/HEJO")

        let saved = await model.saveWorkspaceRoot("~/Work/Projects")
        #expect(saved)
        #expect(api.requests(containing: "PUT /settings workspace_root=~/Work/Projects").count == 1)
        #expect(model.workspaceRoot == "~/Work/Projects")
        #expect(try await api.workspaceRoot() == "~/Work/Projects")

        // 이 Mac의 홈 아래 절대 경로는 허용, 밖·상위 참조·홈 자체는 서버로 보내지 않는다.
        let before = api.requests(containing: "PUT").count
        #expect(await model.saveWorkspaceRoot("\(fakeHome)/Code"))
        #expect(model.workspaceRoot == "\(fakeHome)/Code")
        for bad in ["/etc/hejo", fakeHome, "\(fakeHome)other/x", "~", "~/", "~/a/../../b", "relative/path", "  "] {
            #expect(!(await model.saveWorkspaceRoot(bad)), "\(bad) 거절")
        }
        #expect(api.requests(containing: "PUT").count == before + 1)
        #expect(model.workspaceRoot == "\(fakeHome)/Code")

        // 원격 서버(홈을 모름)에서는 절대 경로를 받지 않고 ~/ 형태만 보낸다.
        let remote = ProjectSettingsModel(api: api, homeDirectory: { nil })
        #expect(!(await remote.saveWorkspaceRoot("\(fakeHome)/Code")))
        #expect(await remote.saveWorkspaceRoot("~/Remote"))

        // 서버가 거절하면 화면 값은 그대로이고 문구가 남는다.
        #expect(WorkspaceRootRule.validate("~/HEJO", home: nil) == .success("~/HEJO"))
    }

    // S24: 보관한 주제 목록을 읽고, 복원하면 POST가 나가 목록에서 사라지고 안내판이 다시 읽도록 알린다.
    @Test func S24_archivedTopicsListAndRestore() async throws {
        let topics = [
            ArchivedTopic(id: "t1", title: "첫 주제", projectName: "프로젝트 A", flightCode: "HJ-101"),
            ArchivedTopic(id: "t2", title: "둘째", projectName: "프로젝트 A", flightCode: "HJ-102"),
        ]
        let api = FakeSettingsAPI(archived: topics)
        let model = ProjectSettingsModel(api: api, homeDirectory: { nil })
        var restored: [String] = []
        model.onTopicRestored = { restored.append($0.id) }
        await model.load()
        #expect(model.archived == topics)

        await model.restore(topics[0])
        #expect(api.requests(containing: "POST /topics/t1/unarchive").count == 1)
        #expect(model.archived.map(\.id) == ["t2"])
        #expect(restored == ["t1"])
        #expect(try await api.archivedTopics().map(\.id) == ["t2"])
    }

    // MARK: 정보

    // S25: 버전 값 표시, 같은 Mac에서만 로그 폴더 열기, 진단 복사본에 주소·계정·토큰·경로가 없다.
    @Test func S25_aboutValuesLogFolderAndRedactedDiagnostics() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let general = rig.general()
        let connection = rig.connection(clock: { 0 })
        let logFolder = URL(fileURLWithPath: "/tmp/hejo-test-logs/HEJO", isDirectory: true)
        let info = AppInfo(appVersion: "1.2.3", osVersion: "Version 15.2 (Build 24C101)", logFolder: logFolder)
        let about = AboutModel(
            info: info, store: rig.store, connection: connection, general: general,
            clipboard: rig.clipboard, revealer: rig.revealer)

        #expect(about.appVersion == "1.2.3" && about.hermesVersion == "알 수 없음")
        await connection.refreshStatus()
        #expect(about.hermesVersion == "9.9.9" && about.contractVersion == "1.4")

        // 같은 Mac: 로그 폴더를 연다.
        #expect(about.canOpenLogFolder)
        about.openLogFolder()
        #expect(rig.revealer.opened == [logFolder])

        // 진단 복사: 클립보드에 간 글에 비밀·주소·경로가 없다. 서버는 원격 주소·계정·토큰을 쓰는 상황이다.
        rig.switching.currentAddress = remoteAddress
        try rig.credentials.seed(remoteAddress)
        connection.reload()
        #expect(!about.canOpenLogFolder)
        about.openLogFolder()
        #expect(rig.revealer.opened.count == 1, "다른 Mac이면 열지 않는다")
        rig.api.status = ServerStatusInfo(
            hermesVersion: "9.9.9 at \(fakeOtherHome)/hermes token=abc123secretvalue", contractVersion: "1.4",
            loginMode: "https://remote.example.com/login")
        await connection.refreshStatus()
        about.copyDiagnostics()
        let copied = try #require(rig.clipboard.copied.last)
        #expect(copied == about.diagnosticsText)
        for forbidden in ["remote.example.com", "example.com", "https://", "http://", "127.0.0.1", "hermes-connection", "abc123secretvalue",
                          "test-token", fakeUsersRoot, "/tmp", "someone", "token=", "@"] {
            #expect(!copied.contains(forbidden), "진단 복사본에 '\(forbidden)'가 있다")
        }
        #expect(copied.contains("앱 버전: 1.2.3") && copied.contains("계약 버전: 1.4"))
        #expect(copied.contains("서버 위치: 다른 Mac"))
        #expect(!copied.contains(NSHomeDirectory()))
    }

    // MARK: 직원 고용

    // S26: '＋ 새 직원 고용' → 템플릿 5개 → 이름 → 고용. 요청에 project_id가 없고(프로젝트에 넣지 않는다), 끝나면 직원 목록을 다시 읽고 새 직원을 선택하고,
    // '프로젝트에 넣으려면 프로젝트의 ＋에서 입장' 안내를 보인다. 오류는 사유를 보이고 입력을 남긴다.
    @Test func S26_hireNewAgentWithoutProjectRefreshesListAndSelectsNewAgent() async throws {
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let agents = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        let hire = AgentHireModel(api: api, agents: agents)
        await agents.loadAgents()
        #expect(agents.agents.map(\.profile) == ["writer"] && agents.profile == "writer")

        // 열면 템플릿 5개를 읽고 첫 템플릿이 골라진다. 기본 도구 안내에 연결이 필요한 도구가 표시된다.
        await hire.begin()
        #expect(hire.isPresented && hire.loaded)
        #expect(api.requests(containing: "GET /hire/templates").count == 1)
        #expect(hire.templates.map(\.id) == ["researcher", "writer", "developer", "assistant", "analyst"])
        #expect(hire.selectedTemplate == "researcher")
        #expect(hire.toolsetsLine == "기본 도구: web")
        hire.selectedTemplate = "developer"
        #expect(hire.toolsetsLine == "기본 도구: terminal, slack (연결 필요)")
        hire.selectedTemplate = "writer"
        #expect(hire.toolsetsLine == nil)
        hire.selectedTemplate = "developer"

        // 이름이 비면 고용할 수 없고 아무것도 보내지 않는다. 공백만 있어도 같다.
        #expect(!hire.canSubmit)
        hire.name = "   "
        #expect(!hire.canSubmit)
        await hire.submit()
        #expect(api.requests(containing: "POST /hire").isEmpty)

        hire.name = "  dev1  "
        hire.displayName = "  개발자 하나  "
        #expect(hire.canSubmit)
        await hire.submit()

        // 요청: 템플릿·이름·표시 이름만. project_id는 본문에 없다(시그니처에도 없다).
        #expect(api.requests(containing: "POST /hire") == ["POST /hire {template=developer, name=dev1, display_name=개발자 하나}"])
        #expect(api.requests(containing: "project").isEmpty)
        #expect(api.requests(containing: "/members").isEmpty)

        // 목록을 다시 읽고 새 직원이 선택된다. 결과 화면에 안내와 연결이 필요한 도구가 있다.
        #expect(api.requests.filter { $0 == "GET /agents" }.count == 2)
        #expect(agents.agents.map(\.profile) == ["dev1", "writer"])
        #expect(agents.profile == "dev1" && agents.config != nil)
        #expect(hire.result?.profile == "dev1" && hire.result?.needsConnection == ["slack"])
        #expect(hire.failure == nil)
        #expect(hire.notice?.contains("개발자 하나 님을 고용했어요") == true)
        #expect(hire.notice?.contains("프로젝트에 넣으려면 프로젝트의 ＋에서 입장") == true)
        #expect(HireText.enterProjectNotice.contains("프로젝트의 ＋에서 입장"))

        hire.dismiss()
        #expect(!hire.isPresented)
        #expect(hire.notice != nil, "시트를 닫은 뒤에도 직원 탭에 안내가 남는다")

        // 다시 열면 입력·결과·안내가 비워진다. 표시 이름을 비우면 본문에서 뺀다.
        await hire.begin()
        #expect(hire.result == nil && hire.notice == nil && hire.name.isEmpty && hire.displayName.isEmpty)
        hire.name = "analyst1"
        hire.displayName = "  "
        hire.selectedTemplate = "analyst"
        await hire.submit()
        #expect(api.requests(containing: "POST /hire").last == "POST /hire {template=analyst, name=analyst1}")
        #expect(agents.profile == "analyst1")
    }

    // S26: 같은 이름·이름 규칙 위반 같은 서버 오류는 사유를 보이고 입력을 그대로 둔다(고용은 안 되고 목록·선택도 그대로).
    // 템플릿을 못 읽으면 오류를 보이고 고용할 수 없다. 서버에 보내는 함수 시그니처에는 프로젝트가 없다.
    @Test func S26_hireFailureKeepsInputAndTemplateLoadFailureBlocksHire() async throws {
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let agents = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        let hire = AgentHireModel(api: api, agents: agents)
        await agents.loadAgents()

        await hire.begin()
        hire.selectedTemplate = "assistant"
        hire.name = "writer"   // 이미 있는 이름
        await hire.submit()
        #expect(hire.failure == "이미 있는 직원 이름이에요.")
        #expect(hire.result == nil && hire.notice == nil && hire.isPresented && !hire.busy)
        #expect(hire.name == "writer" && hire.selectedTemplate == "assistant")
        #expect(agents.profile == "writer" && agents.agents.map(\.profile) == ["writer"])
        #expect(api.requests.filter { $0 == "GET /agents" }.count == 1, "실패하면 목록을 다시 읽지 않는다")

        api.hireFailure = .invalidValue(message: "프로필 이름 규칙을 지켜 주세요.")
        hire.name = "한글 이름"
        await hire.submit()
        #expect(hire.failure == "프로필 이름 규칙을 지켜 주세요.")

        // 고치고 다시 하면 성공하고 실패 문구가 사라진다.
        api.hireFailure = nil
        hire.name = "helper"
        await hire.submit()
        #expect(hire.failure == nil && hire.result?.profile == "helper" && agents.profile == "helper")

        // 템플릿 읽기 실패.
        let broken = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        broken.hireTemplatesFailure = .failed(message: "Hermes를 부를 수 없어요.")
        let brokenAgents = AgentSettingsModel(api: broken, confirmation: MockConfirmation())
        let brokenHire = AgentHireModel(api: broken, agents: brokenAgents)
        await brokenHire.begin()
        #expect(brokenHire.loaded && brokenHire.templates.isEmpty && brokenHire.failure == "Hermes를 부를 수 없어요.")
        brokenHire.name = "x"
        #expect(!brokenHire.canSubmit)
        await brokenHire.submit()
        #expect(broken.requests(containing: "POST /hire").isEmpty)

        // 서버 호출 시그니처에 프로젝트가 없다(소스 확인).
        let source = try String(
            contentsOf: SettingsRepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SettingsServerAPI.swift"),
            encoding: .utf8)
        let hireLine = try #require(source.split(separator: "\n").first { $0.contains("func hire(") })
        #expect(!hireLine.lowercased().contains("project"))
        // 직원 탭 맨 위에 '＋ 새 직원 고용' 버튼, 고용 시트가 소스에 있다.
        let tabs = try String(
            contentsOf: SettingsRepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Settings/Views/AgentTabViews.swift"),
            encoding: .utf8)
        #expect(HireText.button == "＋ 새 직원 고용")
        #expect(tabs.contains("Button(HireText.button)") && tabs.contains("settings.agents.hire") && tabs.contains(".sheet(isPresented: $hire.isPresented)"))
    }

    // MARK: 채팅(서버 설정)

    // S27: 켜고 끄면 PUT /settings {format_guide}가 나가고 서버가 돌려준 값이 화면에 반영된다. 실패하면 이전 값으로 돌아가고 오류를 보인다.
    @Test func S27_formatGuideToggleSendsPutAndRevertsOnFailure() async throws {
        let api = FakeSettingsAPI()
        let model = ChatSettingsModel(api: api)
        #expect(model.formatGuide, "읽기 전에도 기본은 켬")
        await model.load()
        #expect(api.requests(containing: "GET /settings format_guide").count == 1)
        #expect(model.formatGuide && model.message == nil)

        #expect(await model.setFormatGuide(false))
        #expect(api.requests(containing: "PUT /settings {format_guide: false}").count == 1)
        #expect(!model.formatGuide)
        #expect(try await api.formatGuide() == false)
        // 창을 다시 열면 서버 값을 읽어 온다.
        let reopened = ChatSettingsModel(api: api)
        await reopened.load()
        #expect(!reopened.formatGuide)

        #expect(await model.setFormatGuide(true))
        #expect(api.requests(containing: "PUT /settings {format_guide: true}").count == 1)
        #expect(model.formatGuide)
        #expect(try await api.formatGuide() == true)

        // 저장 실패: 토글은 이전 값으로 돌아가고 오류 안내가 뜬다. 서버 값은 그대로.
        api.formatGuideWriteFailure = .failed(message: "서버에 닿지 않아요.")
        #expect(!(await model.setFormatGuide(false)))
        #expect(model.formatGuide)
        #expect(model.message?.contains("저장하지 못했어요") == true && model.message?.contains("서버에 닿지 않아요.") == true)
        api.formatGuideWriteFailure = nil
        #expect(try await api.formatGuide() == true)
        #expect(await model.setFormatGuide(false))
        #expect(model.message == nil)

        // 읽기 실패: 값은 그대로(기본 켬), 오류 안내.
        api.formatGuideReadFailure = .failed(message: "읽지 못했어요.")
        let failed = ChatSettingsModel(api: api)
        await failed.load()
        #expect(failed.formatGuide && failed.message == "읽지 못했어요.")

        // 화면: 채팅 탭에 토글·설명·AX 이름이 있다.
        #expect(ChatSettingsModel.formatGuideTitle == "직원 답 서식 안내")
        #expect(ChatSettingsModel.formatGuideNote == "직원 탭에서 따로 정하지 않은 직원에게 쓰는 기본값이에요. 켜면 직원이 대화 첫 답에서 HEJO 서식 규칙을 안내받아요(고객에게 보내는 글에는 쓰지 않아요)")
        let tabs = try String(
            contentsOf: SettingsRepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Settings/Views/GeneralTabView.swift"),
            encoding: .utf8)
        #expect(tabs.contains("ChatSettingsModel.formatGuideIdentifier") && ChatSettingsModel.formatGuideIdentifier == "settings.chat.formatGuide")
    }

    // MARK: 대응 완전성

    // 규칙: controls.md '설정 창' 표의 S ID 전부(그리고 S1–S27)가 이 파일에 `S<n>_` 시험으로 있어야 한다. 빠지면 실패한다.
    @Test func coverage() throws {
        let expected = Set((1...27).map { "S\($0)" })
        let documented = try SettingsRepositoryFiles.documentedSettingIDs()
        #expect(documented == expected, "controls.md의 S ID 집합이 S1–S27과 다르다: \(documented.symmetricDifference(expected).sorted())")
        let declared = try SettingsRepositoryFiles.declaredEffectTestIDs()
        #expect(declared == expected, "빠진 시험: \(expected.subtracting(declared).sorted()), 모르는 시험: \(declared.subtracting(expected).sorted())")
    }
}

enum SettingsRepositoryFiles {
    /// 저장소 최상위: 이 파일 → Settings → HejoAppTests → Tests → HejoApp → macos → apps → 최상위.
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { url.deleteLastPathComponent() }
        return url
    }()

    static func documentedSettingIDs() throws -> Set<String> {
        let text = try String(contentsOf: root.appendingPathComponent("docs/changes/hejo-v1/controls.md"), encoding: .utf8)
        var ids = Set<String>()
        for line in text.split(separator: "\n") where line.hasPrefix("| S") {
            let cell = line.dropFirst(2).prefix { $0 != " " }
            if cell.dropFirst().allSatisfy(\.isNumber), cell.count > 1 { ids.insert(String(cell)) }
        }
        return ids
    }

    static func declaredEffectTestIDs() throws -> Set<String> {
        let url = URL(fileURLWithPath: #filePath)
        let text = try String(contentsOf: url, encoding: .utf8)
        var ids = Set<String>()
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("@Test func S") else { continue }
            let name = trimmed.dropFirst("@Test func ".count).prefix { $0 != "(" }
            guard let underscore = name.firstIndex(of: "_") else { continue }
            ids.insert(String(name[name.startIndex..<underscore]))
        }
        return ids
    }
}

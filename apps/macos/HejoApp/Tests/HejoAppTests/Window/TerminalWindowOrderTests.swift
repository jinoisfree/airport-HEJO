// 터미널 창이 다른 앱 창처럼 가려지고, 최소화되고, 다시 앞으로 오는지 진짜 `TerminalWindowController`로 단정한다.
// 가림은 시험이 정한다(`coverage`). 화면에 떠 있는 다른 앱에 결과가 흔들리지 않는다. 올린 뒤의 유지 시간도 시험이 시계를 넘겨 기다리지 않는다.
// 창의 앞뒤 순서만은 실제 창 목록으로 본다. 연결은 시작하지 않는다(연결을 부르면 시험이 멈춘다).
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor private final class OrderRig {
    let suite = TestDefaults.name("terminal-order")
    let settings: PetSettings
    let controller: TerminalWindowController
    /// 다른 앱 창이 가리고 있는가.
    var covered = false
    /// 가림을 조회한 횟수.
    private(set) var asked = 0
    var now: TimeInterval = 100
    /// 예약된 확인. 시험이 직접 부른다.
    var checks: [(delay: TimeInterval, run: @MainActor () -> Void)] = []
    private(set) var states: [TerminalWindowState] = []
    private(set) var willShows = 0
    private(set) var hides = 0

    var panel: TerminalPanel { controller.panel }

    init(_ prepare: (PetSettings) -> Void = { _ in }) throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let visible = try #require(NSScreen.main?.visibleFrame)
        let minimum = TerminalWindowPolicy.minimumContentSize()
        settings = PetSettings(defaults: UserDefaults(suiteName: suite)!)
        prepare(settings)
        let dependencies = TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") })
        controller = TerminalWindowController(
            dependencies: dependencies.memoryPhotos(),
            frame: CGRect(x: visible.minX + 10, y: visible.maxY - minimum.height - 50, width: minimum.width + 40, height: minimum.height + 30),
            sizeSettings: settings, startsModel: false)
        controller.coverage = { [weak self] _ in
            guard let self else { return false }
            self.asked += 1
            return self.covered
        }
        controller.raiseClock = { [weak self] in self?.now ?? 0 }
        controller.scheduleRaiseCheck = { [weak self] delay, check in self?.checks.append((delay: delay, run: check)) }
        controller.onWindowStateChanged = { [weak self] in
            guard let self else { return }
            self.states.append(self.controller.windowState)
        }
        let presentation = controller.model.presentation
        let willShow = presentation.onWillShow, onHide = presentation.onHide
        presentation.onWillShow = { [weak self] in self?.willShows += 1; willShow?() }
        presentation.onHide = { [weak self] in self?.hides += 1; onHide?() }
    }

    func cleanUp() {
        controller.hide()
        panel.close()
        TestDefaults.remove(suite)
    }

    /// 유지 시간이 지나 예약된 확인이 불린다.
    func finishHold() {
        now += TerminalWindowController.raiseHold
        checks.removeLast().run()
    }

    /// 올렸는데도 다른 앱 창이 계속 가리는 상태로 만든다.
    func failRaise() {
        controller.show()
        covered = true
        finishHold()
    }

    /// 다른 앱(또는 우리 앱)이 활성화됐다는 시스템 알림을 넣고 처리될 틈을 준다.
    func activate(_ app: NSRunningApplication) async {
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: app])
        try? await Task.sleep(for: .milliseconds(20))
    }

    /// 창의 왼쪽 누름. 내용 밖을 눌러 화면의 단추가 반응하지 않게 한다.
    func click() throws {
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: -50, y: -50), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        panel.sendEvent(event)
    }

    /// 활성인 다른 앱의 일반 창이 화면에 있는가.
    nonisolated static var anotherAppHasAWindow: Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return false }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
    }

    /// 창 위에 겹쳐 놓은 다른 일반 창.
    func windowOnTop() -> NSPanel {
        let other = NSPanel(contentRect: controller.frame.insetBy(dx: 100, dy: 100), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.hidesOnDeactivate = false
        other.level = .normal
        other.orderFrontRegardless()
        return other
    }

    /// 조건이 참이 될 때까지 앱 이벤트를 처리하며 기다린다(최소화가 끝났다는 알림은 이벤트로 온다). 한도를 넘으면 거짓.
    func becomes(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            while let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// 실제 창 목록에서 `upper`가 `lower`보다 위에 있는가.
    func isAbove(_ upper: NSWindow, _ lower: NSWindow) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(lower.windowNumber)) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowNumber as String] as? Int == upper.windowNumber }
    }
}

/// 처리하지 않은 명령이 AppKit 기본 동작으로 넘어갔는지 기록하는 패널.
private final class CommandRecordingPanel: TerminalPanel {
    var commands: [Selector] = []
    override func doCommand(by selector: Selector) { commands.append(selector) }
}

@Suite(.serialized, .oneWindow) @MainActor struct TerminalWindowOrderTests {
    // 규칙: ⌃⌘F는 F 키(키 코드 3)이거나 글자가 f면 받는다(두벌식·드보락). 보조키가 다르거나 다른 키면 받지 않는다.
    @Test func t6_shortcutWorksOnAnyKeyboardLayoutWithExactModifiers() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        var toggles = 0
        rig.panel.onToggleFullScreen = { toggles += 1 }
        func press(_ character: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, again: Bool = false) throws -> Bool {
            let before = toggles
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: rig.panel.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: again, keyCode: code))
            _ = rig.panel.performKeyEquivalent(with: event)
            return toggles == before + 1
        }
        #expect(try press("f", 3, [.control, .command]))
        #expect(try press("ㄹ", 3, [.control, .command]))
        #expect(try press("F", 3, [.control, .command, .capsLock]))
        #expect(try press("f", 16, [.control, .command]))
        #expect(try !press("ㄹ", 3, [.control, .command], again: true))
        #expect(try !press("ㅎ", 5, [.control, .command]))
        for flags: NSEvent.ModifierFlags in [[], .command, .control, [.control, .command, .shift], [.control, .command, .option]] {
            #expect(try !press("ㄹ", 3, flags), "보조키 \(flags.rawValue)")
            #expect(try !press("f", 3, flags), "보조키 \(flags.rawValue)")
        }
    }

    // 규칙: 전체 화면에 들어가면 바로 단축키를 받게 키 창으로 만든다. 평소 열 때, 곧 나올 닫기·최소화, 나온 뒤에는 포커스를 건드리지 않는다.
    @Test func t6_enteringFullScreenTakesKeyOnlyWhenItStays() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = rig.panel
        var requests = 0, keyRequests = 0
        controller.requestKey = { window in
            #expect(window === panel)
            keyRequests += 1
        }
        controller.requestFullScreenToggle = { _ in requests += 1 }
        let entered = Notification(name: NSWindow.didEnterFullScreenNotification, object: panel)
        let exited = Notification(name: NSWindow.didExitFullScreenNotification, object: panel)

        controller.show()
        await controller.model.perform(.toggleFullScreen)
        #expect(keyRequests == 0)
        controller.windowDidEnterFullScreen(entered)
        #expect(keyRequests == 1)
        await controller.model.perform(.toggleFullScreen)
        controller.windowDidExitFullScreen(exited)
        #expect(keyRequests == 1 && requests == 2)

        for action in [TerminalAction.closeTerminal, .minimizeTerminal] {
            requests = 0
            controller.show()
            await controller.model.perform(.toggleFullScreen)
            await controller.model.perform(action)
            controller.windowDidEnterFullScreen(entered)
            #expect(keyRequests == 1, "\(action.name)")
            #expect(await waitUntil { requests == 2 }, "\(action.name)")
            controller.show()       // 나온 뒤의 닫기·최소화는 이 시험의 대상이 아니라 취소한다
            controller.windowDidExitFullScreen(exited)
            #expect(keyRequests == 1 && controller.isVisible, "\(action.name)")
        }
    }

    // 규칙: 아무도 처리하지 않은 Esc는 전체 화면에서 AppKit에 넘기지 않는다(넘기면 전체 화면이 풀린다). 일반 창에서는 그대로 넘긴다.
    @Test func t6_escapeReachesAppKitOnlyOutsideFullScreen() throws {
        let panel = CommandRecordingPanel(
            contentRect: CGRect(x: 100, y: 100, width: 400, height: 300), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.collectionBehavior = TerminalWindowPolicy.collectionBehavior
        panel.orderFrontRegardless()
        panel.cancelOperation(nil)
        try #require(!panel.commands.isEmpty)
        panel.commands = []
        panel.collectionBehavior = TerminalWindowPolicy.fullScreenBehavior
        panel.cancelOperation(nil)
        #expect(panel.commands.isEmpty)
    }

    // 규칙: 초록 단추는 누른 순간 Option이 눌려 있으면 가득 채우기, 아니면 전체 화면이다.
    @Test func t6_greenButtonPicksTheActionByOption() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let model = rig.controller.model
        var actions: [String] = []
        model.fullScreenHandler = { actions.append("전체 화면") }
        model.maximizeHandler = { actions.append("가득 채우기") }
        var flags: NSEvent.ModifierFlags = []
        let window = RowInteraction.show(TopBarView(model: model, modifierFlags: { flags }), size: CGSize(width: 1280, height: 60))
        defer { RowInteraction.close(window) }
        func green() -> AXNode? { RowInteraction.nodes(window).first { $0.label == "전체 화면 시작" } }
        try #require(await waitUntil(timeout: .seconds(10)) { green() != nil })
        await RowInteraction.click(window, try #require(green()))
        #expect(await waitUntil { actions == ["전체 화면"] })
        flags = .option
        await RowInteraction.click(window, try #require(green()))
        #expect(await waitUntil { actions == ["전체 화면", "가득 채우기"] })
    }

    // 규칙: 전체 화면에서는 펫 붙이기 같은 앱의 프레임 쓰기를 무시한다. 나오면 다시 받는다.
    @Test func t6_fullScreenIgnoresFrameWrites() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = rig.panel
        controller.requestFullScreenToggle = { _ in }
        controller.show()
        let windowed = controller.frame, moved = windowed.offsetBy(dx: 30, dy: -20)
        await controller.model.perform(.toggleFullScreen)
        let screen = try #require(panel.screen).frame
        panel.setFrame(screen, display: false)
        controller.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: panel))
        controller.frame = moved
        #expect(panel.frame == screen)
        await controller.model.perform(.toggleFullScreen)
        controller.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: panel))
        #expect(controller.frame == windowed)
        controller.frame = moved
        #expect(controller.frame == moved)
    }

    // 규칙: 미뤄 둔 닫기는 다시 열면 취소된다. 들어가는 중이면 전체 화면에 남고, 나오는 중이면 나온 뒤 열려 있다.
    @Test func t6_showCancelsADeferredClose() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = rig.panel
        var requests = 0
        controller.requestFullScreenToggle = { _ in requests += 1 }
        controller.show()
        await controller.model.perform(.toggleFullScreen)
        controller.hide()
        controller.show()
        controller.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: panel))
        try await Task.sleep(for: .milliseconds(100))       // 미뤄 둔 닫기가 남았다면 다음 차례에 나오기를 부른다
        #expect(requests == 1 && controller.isFullScreen && controller.isVisible)
        controller.hide()
        #expect(requests == 2)
        controller.show()
        controller.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: panel))
        #expect(controller.isVisible && !controller.isFullScreen && rig.hides == 0 && rig.willShows == 1)
    }

    @Test func t6_greenThenShortcutRestoresWindowAndOptionFillHistory() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = rig.panel
        var requests = 0
        controller.requestFullScreenToggle = { window in
            #expect(window === panel)
            #expect(window.collectionBehavior.contains(.fullScreenPrimary))
            requests += 1
        }
        controller.show()
        let saved = rig.settings.terminalFrame(for: .full)
        await controller.model.perform(.maximizeTerminal)
        let filled = panel.frame, beforeFill = controller.preMaximizeFrame
        #expect(requests == 0)
        await controller.model.perform(.toggleFullScreen)
        await controller.model.perform(.toggleFullScreen)
        #expect(requests == 1)
        #expect(controller.isFullScreen && controller.maximumSize.height > filled.height)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(rig.hides == 0 && rig.willShows == 1)
        let screen = try #require(panel.screen)
        #expect(panel.constrainFrameRect(screen.frame, to: screen) == screen.frame)
        panel.setFrame(screen.frame, display: false)
        controller.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: panel))
        #expect(controller.standardButtonsHidden)
        #expect(controller.model.presentation.fullScreenTopInset != nil)
        panel.cancelOperation(nil)
        #expect(requests == 1)
        let shortcut = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .command], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f",
            isARepeat: false, keyCode: 3))
        #expect(panel.performKeyEquivalent(with: shortcut))
        #expect(requests == 2)
        controller.windowDidFailToExitFullScreen(panel)
        #expect(panel.collectionBehavior.contains(.fullScreenPrimary))
        await controller.model.perform(.toggleFullScreen)
        #expect(requests == 3)
        controller.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: panel))
        #expect(panel.collectionBehavior == TerminalWindowPolicy.collectionBehavior)
        #expect(controller.model.presentation.fullScreenTopInset == nil)
        #expect(controller.frame == filled && controller.preMaximizeFrame == beforeFill)
        #expect(rig.settings.terminalFrame(for: .full) == saved)
        #expect(rig.hides == 0 && rig.willShows == 1)
    }

    @Test func t6_closeDuringEntryWaitsForExitEvenAfterDisconnect() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = rig.panel
        var requests = 0
        controller.requestFullScreenToggle = { _ in requests += 1 }
        controller.show()
        let before = controller.frame
        await controller.model.perform(.toggleFullScreen)
        let server = MockHejoServer()
        server.route("GET", "/api/status", .ok(#"{"version":"1.0.2","auth_required":false,"profiles":[]}"#))
        let connector = HejoConnector(transport: server, credentialStore: InMemoryCredentialStore(nil))
        controller.model.adopt(await connector.connect())
        #expect(controller.model.phase == .disconnected(.passwordLoginRequired))
        await controller.model.perform(.closeTerminal)
        #expect(requests == 1 && rig.hides == 0)
        controller.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: panel))
        try #require(await rig.becomes { requests == 2 })
        controller.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: panel))
        #expect(rig.hides == 1 && !controller.isOpen)
        #expect(panel.collectionBehavior == TerminalWindowPolicy.collectionBehavior)
        #expect(controller.frame == before)
        controller.show()
        #expect(controller.isVisible && rig.willShows == 2 && requests == 2)
    }

    // MARK: 올린 뒤의 상태

    // 규칙: 올린 뒤 0.25초 동안은 창 목록이 낡아 가림을 조회하지 않고 맨 앞으로 본다. 숨김은 그 안에서도 바로 반영한다.
    @Test func raisedWindowStaysFrontDuringTheHold() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        #expect(rig.controller.windowState == .closed)
        rig.covered = true
        rig.controller.show(makeKey: true)
        #expect(rig.controller.windowState == .front)
        #expect(rig.checks.count == 1 && rig.checks[0].delay == 0.25)
        rig.now += 0.24
        rig.controller.refreshWindowState()
        #expect(rig.controller.windowState == .front && rig.asked == 0)
        #expect(rig.controller.model.presentation.windowSeen())
        rig.controller.hide()
        #expect(rig.controller.windowState == .closed)
        #expect(!rig.controller.model.presentation.windowSeen())
        #expect(rig.states == [.front, .closed])
    }

    // 규칙: 유지 시간이 끝난 확인에서도 가려져 있으면 올리기가 실패한 것이다. 다음 토글은 창을 닫는다.
    @Test func windowThatCannotComeForwardIsClosedByTheNextToggle() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.failRaise()
        #expect(rig.controller.windowState == .covered && rig.controller.raiseFailed)
        #expect(!rig.controller.model.presentation.windowSeen())
        rig.controller.toggle()
        #expect(!rig.controller.isVisible && rig.controller.windowState == .closed)
        #expect(!rig.controller.raiseFailed)
        #expect(rig.states == [.front, .covered, .closed])
    }

    // 규칙: 확인 때 가려져 있지 않으면 맨 앞 그대로이고, 나중에 다른 앱이 가려도 실패로 보지 않는다.
    @Test func laterCoverIsNotAFailedRaise() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.finishHold()
        #expect(rig.controller.windowState == .front && !rig.controller.raiseFailed)
        rig.covered = true
        rig.controller.refreshWindowState()
        #expect(rig.controller.windowState == .covered && !rig.controller.raiseFailed)
    }

    // 규칙: 새로 올리면 앞서 예약한 확인은 무효다. 새 유지 시간이 다시 처음부터 간다.
    @Test func newRaiseCancelsTheEarlierCheck() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.now += 0.2
        rig.controller.show(makeKey: true)
        rig.covered = true
        rig.now += 0.05
        rig.checks.removeFirst().run()
        #expect(rig.controller.windowState == .front && !rig.controller.raiseFailed && rig.asked == 0)
        rig.finishHold()
        #expect(rig.controller.windowState == .covered && rig.controller.raiseFailed)
    }

    // 규칙: 실패 표시는 가림이 풀리거나 다른 앱이 활성화되면 지운다. 우리 앱이 활성화된 것은 상관없다.
    @Test func failedRaiseIsForgottenWhenTheSituationChanges() async throws {
        let other = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier != getpid() })
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.failRaise()
        rig.covered = false
        rig.controller.refreshWindowState()
        #expect(rig.controller.windowState == .front && !rig.controller.raiseFailed)

        rig.failRaise()
        await rig.activate(.current)
        #expect(rig.controller.raiseFailed)
        await rig.activate(other)
        #expect(!rig.controller.raiseFailed && rig.controller.windowState == .covered)
        rig.controller.toggle()         // 다시 앞으로 가져온다
        #expect(rig.controller.isVisible && rig.controller.windowState == .front)
    }

    // 규칙: 올린 뒤 확인하기 전에 사용자가 다른 앱으로 옮겨 가 가려진 것은 올리기 실패가 아니다.
    @Test func switchingAppsDuringTheHoldIsNotAFailedRaise() async throws {
        let other = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier != getpid() })
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show()
        await rig.activate(other)
        rig.covered = true
        rig.finishHold()
        #expect(rig.controller.windowState == .covered && !rig.controller.raiseFailed)
    }

    // 규칙: 다른 앱으로 옮겨 가면 가려졌는지 잠시 뒤 다시 본다(그 순간의 창 목록은 아직 이전 순서일 수 있다).
    @Test func activatingAnotherAppRechecksTheState() async throws {
        let other = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier != getpid() })
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.finishHold()
        await rig.activate(other)
        rig.covered = true
        #expect(await rig.becomes { rig.controller.windowState == .covered })
        #expect(!rig.controller.raiseFailed)
    }

    // 규칙: 이미 활성인 앱의 창을 누르면 앱 활성화 알림이 없다. 키 창을 잃은 것만으로도 가려졌는지 다시 본다.
    @Test func losingTheKeyWindowRechecksTheState() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show(makeKey: true)
        rig.finishHold()
        rig.covered = true
        rig.controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: rig.panel))
        #expect(rig.controller.windowState == .front)       // 창 목록이 새 순서를 담을 때까지 기다린다
        #expect(await rig.becomes { rig.controller.windowState == .covered })
        #expect(!rig.controller.raiseFailed)
    }

    // MARK: 토글과 앞으로 가져오기

    // 규칙: 가려진 창은 토글 한 번에 앞으로 오고, 맨 앞에 있으면 닫힌다. 기억한 상태가 낡았어도 누른 순간의 상태를 따른다.
    @Test func toggleBringsACoveredWindowForwardBeforeClosing() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.toggle()
        #expect(rig.controller.isVisible && rig.controller.windowState == .front)
        rig.finishHold()
        rig.covered = true              // 상태를 다시 계산하기 전이라 기억한 값은 아직 맨 앞이다
        #expect(rig.controller.windowState == .front)
        rig.controller.toggle()
        #expect(rig.controller.isVisible && rig.controller.windowState == .front)
        rig.covered = false
        rig.finishHold()
        rig.controller.toggle()
        #expect(!rig.controller.isVisible)
    }

    // 규칙: 가려진 창을 앞으로 가져올 때는 자리와 모드를 다시 정하지 않고, 부르면 키 창이 된다.
    @Test func coveredWindowComesForwardInPlace() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.finishHold()
        let moved = rig.controller.frame.offsetBy(dx: 20, dy: -10)
        rig.controller.frame = moved
        rig.covered = true
        rig.controller.refreshWindowState()
        try #require(rig.controller.windowState == .covered)
        rig.controller.show(makeKey: true)
        #expect(rig.controller.isVisible && rig.controller.windowState == .front)
        #expect(rig.panel.isKeyWindow)
        #expect(rig.controller.frame == moved && rig.willShows == 1)
    }

    // 규칙: 다른 앱이 활성이어도(시험 실행기는 활성 앱이 아니다) 여는 창은 다른 일반 창보다 위에 온다. 동작 줄이기는 한 번에 키 창으로 보이고, 아니면 보인 다음 프레임에 키 창이 된다.
    // 활성 앱의 일반 창이 화면에 없으면 옛 방식으로도 통과하므로 건너뛴다.
    @Test(.enabled(if: OrderRig.anotherAppHasAWindow, "활성인 다른 앱의 일반 창이 화면에 있어야 한다"), arguments: [[true], [false, true]])
    func openingPutsTheWindowAboveOtherWindows(makeKeySteps: [Bool]) async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        let other = rig.windowOnTop()
        defer { other.orderOut(nil) }
        for makeKey in makeKeySteps { rig.controller.show(makeKey: makeKey) }
        #expect(rig.panel.level == .normal && rig.panel.isKeyWindow)
        #expect(await rig.becomes { rig.isAbove(rig.panel, other) && !rig.isAbove(other, rig.panel) })
        #expect(await rig.becomes { !WindowCoverage.isCovered(rig.panel) }, "화면에 떠 있는 다른 앱의 창보다도 위여야 한다")
    }

    // 규칙: 가려진 창의 아무 곳이나 누르면 앞으로 온다. 이미 맨 앞이면 다시 올리지 않는다.
    @Test func clickRaisesOnlyACoveredWindow() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.finishHold()
        try rig.click()
        #expect(rig.checks.isEmpty)

        let other = rig.windowOnTop()
        defer { other.orderOut(nil) }
        try #require(await rig.becomes { rig.isAbove(other, rig.panel) })
        rig.covered = true
        try rig.click()
        #expect(rig.controller.windowState == .front && rig.checks.count == 1)
        #expect(await rig.becomes { rig.isAbove(rig.panel, other) })
    }

    // 규칙: 고정한 라이트는 이미 다른 창 위에 있어 누름이 순서를 건드리지 않는다.
    @Test func clickLeavesAPinnedWindowAlone() throws {
        let rig = try OrderRig { $0.lastTerminalMode = .light; $0.lightPinned = true }
        defer { rig.cleanUp() }
        rig.controller.show()
        #expect(rig.panel.level != .normal && rig.panel.isFloatingPanel)
        rig.finishHold()
        rig.covered = true
        try rig.click()
        #expect(rig.checks.isEmpty)
    }

    // MARK: 최소화(T7)

    enum Placement: CaseIterable, Sendable { case normal, maximized, light, temporaryFull }

    // 규칙: 최소화하면 Dock으로 들어가고, 되살리면 최소화 직전의 자리·크기·모드 그대로 앞에 온다. 닫는 것이 아니라 통화를 끊는 `onHide`는 부르지 않는다.
    @Test(arguments: Placement.allCases) func t7_minimizeAndRestoreKeepFrameAndMode(placement: Placement) async throws {
        let rig = try OrderRig { settings in
            if placement == .light || placement == .temporaryFull { settings.lastTerminalMode = .light }
        }
        defer { rig.cleanUp() }
        let controller = rig.controller, model = controller.model
        controller.show()
        switch placement {
        case .normal, .light: break
        case .maximized: controller.maximize()
        case .temporaryFull: try #require(model.ensureFullMode())      // 다음에 열 모드는 라이트 그대로다
        }
        let frame = controller.frame, mode = model.presentation.mode
        #expect(mode == (placement == .light ? .light : .full))

        await model.perform(.minimizeTerminal)      // 화면 단추와 같은 길. 유지 시간 안이라도 바로 최소화로 바뀐다
        #expect(await rig.becomes { controller.windowState == .minimized })
        #expect(rig.panel.isMiniaturized && !controller.isVisible && controller.isOpen)
        #expect(!model.presentation.windowSeen() && !controller.raiseFailed)

        controller.show(makeKey: true)
        #expect(controller.isVisible && controller.windowState == .front)      // 돌아온 즉시 주제를 열 수 있다
        #expect(controller.frame == frame && model.presentation.mode == mode)
        #expect(await rig.becomes { !rig.panel.isMiniaturized && rig.panel.isKeyWindow })
        #expect(controller.frame == frame && controller.windowState == .front)
        #expect(rig.willShows == 1 && rig.hides == 0)
    }

    // 규칙: ⌘M 항목은 창이 보일 때만 켜지고 노란 단추와 같은 길로 최소화한다. 최소화된 창은 토글 한 번에 돌아온다.
    @Test func t7_commandMMinimizesAndToggleRestores() async throws {
        let item = NSMenuItem(title: "최소화", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        #expect(!rig.panel.validateMenuItem(item))
        rig.controller.minimize()                   // 닫힌 창은 최소화하지 않는다
        #expect(!rig.panel.isMiniaturized)
        rig.controller.show()
        #expect(rig.panel.validateMenuItem(item))
        rig.panel.performMiniaturize(nil)
        #expect(await rig.becomes { rig.controller.windowState == .minimized })
        #expect(!rig.panel.validateMenuItem(item))
        rig.controller.toggle()
        #expect(rig.controller.isVisible && rig.controller.windowState == .front)
        #expect(rig.states == [.front, .minimized, .front])
    }

    // 규칙: 올리기에 실패한 창도 최소화하면 실패 표시가 풀린다.
    @Test func t7_minimizingForgetsAFailedRaise() async throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        rig.failRaise()
        try #require(rig.controller.raiseFailed)
        rig.controller.minimize()
        #expect(await rig.becomes { rig.controller.windowState == .minimized })
        #expect(!rig.controller.raiseFailed)
    }

    // 규칙(순수): 최소화한 사이 화면 구성이 바뀌어 창이 어느 보이는 영역에도 없을 때만 자리를 다시 정한다.
    @Test func t7_onlyAStrandedWindowIsPlacedAgain() {
        let left = ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let right = ScreenGeometry(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
        let onRight = CGRect(x: 1500, y: 100, width: 1280, height: 800)
        let across = CGRect(x: 800, y: 50, width: 1280, height: 800)
        #expect(TerminalWindowSizing.isStranded(onRight, before: [left, right], now: [left]))
        #expect(!TerminalWindowSizing.isStranded(onRight, before: [left, right], now: [right]))
        #expect(!TerminalWindowSizing.isStranded(across, before: [left, right], now: [left, right]))   // 두 화면에 걸쳐 둔 창
        #expect(!TerminalWindowSizing.isStranded(left.visibleFrame, before: [left, right], now: [left]))
    }

    // 규칙: Dock과 Mission Control에 보일 이름이 있고, 창에는 보이지 않는다.
    @Test func windowHasANameForTheDock() throws {
        let rig = try OrderRig()
        defer { rig.cleanUp() }
        #expect(rig.panel.title == "HEJO" && rig.controller.hasInvisibleTitlebar)
    }
}

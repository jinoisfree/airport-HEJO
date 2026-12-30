// 10단계 추가 3(갈래 E) L1 보강: 터미널 창이 최소 크기(`TerminalWindowPolicy.minimumContentSize()`) 아래로 줄지 않는다.
// 실측: 내용 뷰 `NSHostingView`가 첫 배치 때 창의 `contentMinSize`를 0×0으로 덮어써, 접근성 크기 설정(AXSize 600×400)에 창이 600×400이 됐다.
// 진짜 `TerminalWindowController`로 배치 뒤에도 최소가 남는지, 최소보다 작은 프레임 설정이 최소로 맞춰지는지, 정상 크기는 그대로인지 단정한다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor private struct MinimumRig {
    let suite = TestDefaults.name("terminal-minimum")
    let settings: PetSettings
    let controller: TerminalWindowController

    init(frame: CGRect) {
        settings = PetSettings(defaults: UserDefaults(suiteName: suite)!)
        let dependencies = TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") })
        controller = TerminalWindowController(dependencies: dependencies.memoryPhotos(), frame: frame, sizeSettings: settings, startsModel: false)
        controller.coverage = { _ in false }
    }

    func cleanUp() {
        controller.hide()
        TestDefaults.remove(suite)
    }

    /// 내용 뷰가 배치·제약 갱신을 한 번 돌게 한다(여기서 `NSHostingView`가 창 크기 한계를 덮어쓴다).
    func layOut() {
        controller.panel.contentView?.needsUpdateConstraints = true
        controller.panel.contentView?.updateConstraintsForSubtreeIfNeeded()
        controller.panel.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))   // 미뤄진 배치·표시 주기(60Hz 3프레임)까지 돈다
    }

    static var minimum: CGSize { TerminalWindowPolicy.minimumContentSize() }
    static var visible: CGRect? { NSScreen.main?.visibleFrame }
    static func startFrame(in visible: CGRect) -> CGRect {
        CGRect(x: visible.minX + 10, y: visible.maxY - minimum.height - 50, width: minimum.width + 40, height: minimum.height + 30)
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct TerminalWindowMinimumTests {
    @Test func t6_failedFullScreenEntryRestoresPinnedPanelAndDoesNotSaveAnimation() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = controller.panel
        let saved = CGRect(x: visible.minX + 12, y: visible.minY + 8, width: 410, height: 625)
        rig.settings.setTerminalFrame(saved, for: .light)
        controller.show()
        try #require(controller.model.switchTerminalMode())
        controller.model.toggleLightPin()
        let before = panel.frame, limits = panel.sizeLimits, level = panel.level
        panel.delegate?.windowWillEnterFullScreen?(Notification(name: NSWindow.willEnterFullScreenNotification, object: panel))
        #expect(controller.isFullScreen)
        #expect(panel.collectionBehavior.contains(.fullScreenPrimary))
        #expect(!panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.level == .normal && !panel.isFloatingPanel)
        panel.setFrame(visible, display: false)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        panel.delegate?.windowDidFailToEnterFullScreen?(panel)
        #expect(!controller.isFullScreen)
        #expect(panel.frame == before)
        #expect(panel.sizeLimits == limits)
        #expect(panel.level == level && panel.isFloatingPanel)
        #expect(panel.collectionBehavior == TerminalWindowPolicy.collectionBehavior)
        #expect(controller.standardButtonsHidden && controller.hasInvisibleTitlebar)
        #expect(rig.settings.terminalFrame(for: .light) == saved)
    }

    @Test func lightSwitchAndPinPreservePanelFocusAndBothUserFrames() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = controller.panel
        let full = CGRect(origin: visible.origin, size: MinimumRig.minimum)
        let light = CGRect(x: visible.minX + 12, y: visible.minY + 8, width: 410, height: 625)
        rig.settings.setTerminalFrame(full, for: .full)
        rig.settings.setTerminalFrame(light, for: .light)
        controller.show()
        rig.layOut()
        func check(_ name: String, floating: Bool, level: NSWindow.Level) {
            print("WIN \(name) frame=\(panel.frame) floating=\(panel.isFloatingPanel) level=\(panel.level.rawValue)")
            #expect(panel.isVisible && controller.panel === panel)
            #expect(panel.isFloatingPanel == floating)
            #expect(panel.level == level)
        }
        check("full", floating: false, level: .normal)
        #expect(panel.frame == full)
        try #require(controller.model.switchTerminalMode())
        rig.layOut()
        check("light", floating: false, level: .normal)
        #expect(panel.frame == light)
        #expect(panel.minSize == CGSize(width: 380, height: 600))
        let active = NSApp.isActive, key = NSApp.keyWindow, responder = panel.firstResponder
        for pinned in [true, false, true] {
            controller.model.toggleLightPin()
            check("pin=\(pinned)", floating: pinned, level: pinned ? .floating : .normal)
            #expect(rig.settings.lightPinned == pinned)
            #expect(NSApp.isActive == active && NSApp.keyWindow === key && panel.firstResponder === responder)
        }
        controller.maximize()
        #expect(panel.frame == visible)
        controller.restoreUserSize()
        rig.layOut()
        #expect(panel.frame == light)
        #expect(rig.settings.terminalFrame(for: .light) == light)
        try #require(controller.model.switchTerminalMode())
        check("full-return", floating: false, level: .normal)      // 라이트의 고정이 남아 있어도 전체는 높이지 않는다
        #expect(panel.frame == full && panel.minSize == MinimumRig.minimum)
        #expect(rig.settings.lightPinned)
        try #require(controller.model.switchTerminalMode())
        check("light-return", floating: true, level: .floating)
        let user = CGRect(x: visible.minX + 32, y: visible.minY + 10, width: 390, height: 610)
        panel.setFrame(user, display: true)
        rig.layOut()
        #expect(rig.settings.terminalFrame(for: .light) == user)
        #expect(rig.settings.terminalFrame(for: .full) == full && rig.settings.terminalSize == full.size)
        controller.hide()
        controller.frame = light
        controller.show()
        check("light-reopen", floating: true, level: .floating)
        #expect(panel.frame == user)
    }

    @Test func switchRejectsMissingPanelRootAndInvalidOrInterruptedLayout() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        let controller = rig.controller, panel = controller.panel
        let model = controller.model
        #expect(!model.switchTerminalMode())
        #expect(!panel.isVisible && rig.settings.lastTerminalMode == .full)
        controller.show()
        let root = try #require(panel.contentView)
        panel.contentView = NSView()
        #expect(!model.switchTerminalMode())
        #expect(rig.settings.lastTerminalMode == .full)
        #expect(panel.contentView === root)
        try #require(model.switchTerminalMode())
        controller.maximize()
        let prior = controller.frame, previous = controller.preMaximizeFrame
        controller.fullDockFrame = { _, _ in .null }
        #expect(!model.switchTerminalMode())
        #expect(controller.frame == prior && controller.preMaximizeFrame == previous)
        #expect(rig.settings.lastTerminalMode == .light && panel.level == .normal)
        // 실제 배치 직전 루트가 바뀌면 프레임 적용 후 검증에서 실패하고 원래 루트를 다시 연결한다.
        controller.fullDockFrame = { _, _ in
            panel.contentView = NSView()
            return CGRect(origin: visible.origin, size: MinimumRig.minimum)
        }
        #expect(!model.switchTerminalMode())
        #expect(panel.contentView === root && panel.frame == prior)
        #expect(panel.minSize == CGSize(width: 380, height: 600))
        controller.fullDockFrame = nil
        let apply = try #require(model.presentation.onSwitch)
        model.presentation.onSwitch = { [weak controller] mode in
            guard let controller else { return false }
            #expect(!controller.model.switchTerminalMode())
            let placed = apply(mode)
            #expect(placed)
            controller.hide()
            return placed
        }
        #expect(!model.switchTerminalMode())
        rig.layOut()
        #expect(!panel.isVisible && model.presentation.mode == .light)
        #expect(controller.frame == prior && controller.preMaximizeFrame == previous)
        #expect(rig.settings.lastTerminalMode == .light && rig.settings.terminalFrame(for: .full) == nil)
        #expect(rig.settings.terminalFrame(for: .light) == nil)
    }

    // 규칙(순수): 최소보다 작으면 최소로 키우되 윗변·왼쪽 변은 그대로, 최소 이상이면 그대로.
    @Test func l1_clampedToMinimumKeepsTopLeftAndLeavesLargeFramesAlone() {
        let minimum = CGSize(width: 1228, height: 680)
        let small = CGRect(x: 100, y: 500, width: 600, height: 400)
        let clamped = TerminalWindowSizing.clampedToMinimum(small, minimum: minimum)
        #expect(clamped.size == minimum)
        #expect(clamped.minX == small.minX && clamped.maxY == small.maxY)
        let narrow = CGRect(x: 0, y: 0, width: 900, height: 900)
        #expect(TerminalWindowSizing.clampedToMinimum(narrow, minimum: minimum) == CGRect(x: 0, y: 0, width: 1228, height: 900))
        let normal = CGRect(x: 10, y: 20, width: 1300, height: 700)
        #expect(TerminalWindowSizing.clampedToMinimum(normal, minimum: minimum) == normal)
    }

    // 규칙: 창을 보이고 내용 뷰가 배치된 뒤에도 최소 크기가 남는다(`NSHostingView`가 0×0으로 덮어쓰지 못한다).
    @Test func l1_minimumSurvivesHostingViewLayout() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()
        let panel = rig.controller.panel
        #expect(panel.minSize == MinimumRig.minimum)
        #expect(panel.contentMinSize == MinimumRig.minimum)
        #expect(rig.controller.minimumSize == MinimumRig.minimum)
        #expect(panel.maxSize == rig.controller.maximumSize)
    }

    // 규칙: 누가 창 크기 한계를 바꿔도 최소 아래·최대 위로 넓히지 못한다.
    @Test func l1_limitWritesCannotWidenTheRange() throws {
        let visible = try #require(MinimumRig.visible)
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        rig.controller.show()
        let panel = rig.controller.panel
        let maximum = rig.controller.maximumSize
        panel.contentMinSize = .zero
        panel.minSize = CGSize(width: 10, height: 10)
        #expect(panel.minSize == MinimumRig.minimum && panel.contentMinSize == MinimumRig.minimum)
        panel.contentMaxSize = CGSize(width: 100_000, height: 100_000)
        #expect(panel.maxSize == maximum && panel.contentMaxSize == maximum)
    }

    // 규칙: 최소보다 작은 프레임 설정(접근성 크기 설정·`setFrame`·펫 붙이기의 `frame`)은 최소로 맞춰지고, 윗변·왼쪽 변은 그대로다.
    // 맞춰진 크기가 사용자 크기로 저장될 때도 최소 아래 값은 저장되지 않는다.
    @Test func l1_smallerFrameIsClampedToMinimum() throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 40, visible.height >= minimum.height + 80 else { return }   // 화면이 작은 환경은 건너뛴다
        let start = MinimumRig.startFrame(in: visible)
        let rig = MinimumRig(frame: start)
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()
        let panel = rig.controller.panel

        // 접근성 프레임 설정: 윗변·왼쪽 변은 두고 크기만 600×400으로. 같은 프로세스 안의 `setAccessibilityFrame`은 다른 시험과 동시에 돌 때
        // AppKit이 가끔 아무것도 하지 않는다(실측: 실패 때 프레임이 이전 그대로, 크기 한계는 최소 그대로). 그래서 여기서는 결과 크기 대신
        // '최소 아래로 내려가지 않는다'만 단정하고, 최소로 맞춰지는 것은 아래의 동기 `setFrame` 경로로 정확히 단정한다.
        let before = panel.frame
        panel.setAccessibilityFrame(CGRect(x: before.minX, y: before.maxY - 400, width: 600, height: 400))
        let afterAX = panel.frame
        #expect(afterAX.width >= minimum.width && afterAX.height >= minimum.height,
                "AX 뒤 크기 \(afterAX) 이전 \(before) minSize \(panel.minSize) contentMinSize \(panel.contentMinSize)")
        #expect(afterAX.size == minimum || afterAX == before, "AX 뒤 크기 \(afterAX): 최소로 맞춰지거나 무시돼야 한다(이전 \(before))")
        #expect(rig.settings.terminalSize.map { $0.width >= minimum.width && $0.height >= minimum.height } ?? true)

        let small = CGRect(x: start.minX, y: start.maxY - 400, width: 600, height: 400)
        panel.setFrame(small, display: true)
        #expect(panel.frame.size == minimum)
        #expect(panel.frame.minX == small.minX && panel.frame.maxY == small.maxY)
        #expect(rig.settings.terminalSize == minimum)           // 사용자 쪽 크기 변경이라 저장되지만 최소 아래 값은 아니다

        panel.setFrame(small, display: true, animate: false)
        #expect(panel.frame.size == minimum)
        rig.controller.frame = small                            // 펫 붙이기가 쓰는 길
        #expect(rig.controller.frame.size == minimum)
        rig.controller.setFrame(CGRect(x: start.minX, y: start.minY, width: minimum.width - 1, height: minimum.height + 20))
        #expect(rig.controller.frame.size == CGSize(width: minimum.width, height: minimum.height + 20))
    }

    // 규칙: 최소 이상 정상 크기 설정은 그대로 적용된다.
    @Test func l1_normalFrameIsKept() throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 40, visible.height >= minimum.height + 80 else { return }
        let start = MinimumRig.startFrame(in: visible)
        let rig = MinimumRig(frame: start)
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()
        let normal = CGRect(x: start.minX, y: start.minY, width: minimum.width + 20, height: minimum.height + 10)
        rig.controller.panel.setFrame(normal, display: true)
        #expect(rig.controller.frame == normal)
        let exact = CGRect(origin: start.origin, size: minimum)
        rig.controller.frame = exact
        #expect(rig.controller.frame == exact)
    }

    // T6: Option + 초록 점 → 창이 그 화면의 보이는 영역 전체가 되고, 사용자 저장 크기(`terminalSize`)는 그대로다.
    @Test func t6_maximizeFillsVisibleFrameAndKeepsSavedSize() async throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 80, visible.height >= minimum.height + 80 else { return }
        let start = MinimumRig.startFrame(in: visible)
        let rig = MinimumRig(frame: start)
        defer { rig.cleanUp() }
        let saved = CGSize(width: minimum.width + 60, height: minimum.height + 40)
        rig.settings.terminalSize = saved
        rig.controller.show()
        rig.layOut()
        let screenVisible = try #require((rig.controller.panel.screen ?? NSScreen.main)?.visibleFrame)

        await rig.controller.model.perform(.maximizeTerminal)   // 화면 버튼과 같은 길(모델 → 컨트롤러)
        #expect(rig.controller.frame == screenVisible)
        #expect(rig.settings.terminalSize == saved)
        #expect(rig.controller.preMaximizeFrame == start)

        // 이미 최대화된 상태에서 다시 눌러도 최대화 전 프레임을 덮어쓰지 않는다.
        rig.controller.maximize()
        #expect(rig.controller.preMaximizeFrame == start)
        #expect(rig.settings.terminalSize == saved)
    }

    // T6: Option + 초록 점을 두 번 → 사용자 저장 크기와 최대화 전 왼쪽 위 모서리로 돌아가고, 기억한 프레임은 비운다.
    @Test func t6_secondPressReturnsToSavedSizeAtPreMaximizeTopLeft() async throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 80, visible.height >= minimum.height + 80 else { return }
        let start = MinimumRig.startFrame(in: visible)
        let rig = MinimumRig(frame: start)
        defer { rig.cleanUp() }
        let saved = CGSize(width: minimum.width + 60, height: minimum.height + 40)
        rig.settings.terminalSize = saved
        rig.controller.show()
        rig.layOut()

        await rig.controller.model.perform(.maximizeTerminal)
        await rig.controller.model.perform(.maximizeTerminal)
        let frame = rig.controller.frame
        #expect(frame.size == saved)
        #expect(frame.minX == start.minX && frame.maxY == start.maxY)
        #expect(rig.settings.terminalSize == saved)
        #expect(rig.controller.preMaximizeFrame == nil)
    }

    // T6: 최대화한 뒤 창을 옮기거나 줄였으면 최대화 상태가 아니다. 다음 누름은 되돌리지 않고 다시 최대화하고, 그다음에 옮긴 자리로 돌아간다.
    @Test func t6_pressAfterMovingAMaximizedWindowMaximizesAgain() async throws {
        let visible = try #require(MinimumRig.visible)
        let minimum = MinimumRig.minimum
        guard visible.width >= minimum.width + 80, visible.height >= minimum.height + 80 else { return }
        let rig = MinimumRig(frame: MinimumRig.startFrame(in: visible))
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.layOut()

        await rig.controller.model.perform(.maximizeTerminal)
        let maximized = rig.controller.frame
        let moved = CGRect(x: visible.minX + 30, y: visible.maxY - minimum.height - 40, width: minimum.width + 20, height: minimum.height + 10)
        rig.controller.panel.setFrame(moved, display: true)     // 사용자가 끈 것과 같다
        #expect(rig.controller.preMaximizeFrame != nil)
        await rig.controller.model.perform(.maximizeTerminal)
        #expect(rig.controller.frame == maximized)
        #expect(rig.controller.preMaximizeFrame == moved)
        await rig.controller.model.perform(.maximizeTerminal)
        #expect(rig.controller.frame == moved)
    }

    // T6 계산(순수): 한 픽셀 안의 차이는 같은 프레임으로 본다.
    @Test func t6_framesWithinOnePixelMatch() {
        let frame = CGRect(x: 10, y: 20, width: 1300, height: 700)
        #expect(TerminalWindowSizing.matches(frame, frame, pixel: 0.5))
        #expect(TerminalWindowSizing.matches(frame, frame.offsetBy(dx: 0.4, dy: -0.4), pixel: 0.5))
        #expect(!TerminalWindowSizing.matches(frame, frame.offsetBy(dx: 0.5, dy: 0), pixel: 0.5))
        #expect(!TerminalWindowSizing.matches(frame, CGRect(x: 10, y: 20, width: 1300, height: 701), pixel: 0.5))
    }

    // T6 계산(순수): 최대화 전 프레임이 있으면 그 왼쪽 위 모서리, 없으면 지금 창 가운데. 최소 이상, 보이는 영역 안.
    @Test func t6_restoredFrameUsesPreviousTopLeftOrCurrentCenter() {
        let visible = CGRect(x: 0, y: 0, width: 2000, height: 1200)
        let minimum = CGSize(width: 1000, height: 600)
        let user = CGSize(width: 1300, height: 800)
        let previous = CGRect(x: 100, y: 200, width: 1100, height: 700)   // 왼쪽 위 (100, 900)
        let current = visible

        let withPrevious = TerminalWindowSizing.restoredFrame(
            userSize: user, previous: previous, current: current, minimum: minimum, visibleFrame: visible)
        #expect(withPrevious == CGRect(x: 100, y: 100, width: 1300, height: 800))

        let centered = TerminalWindowSizing.restoredFrame(
            userSize: user, previous: nil, current: current, minimum: minimum, visibleFrame: visible)
        #expect(centered == CGRect(x: 350, y: 200, width: 1300, height: 800))

        // 저장 크기가 최소보다 작으면 최소로 키운다.
        let tiny = TerminalWindowSizing.restoredFrame(
            userSize: CGSize(width: 10, height: 10), previous: previous, current: current, minimum: minimum, visibleFrame: visible)
        #expect(tiny == CGRect(x: 100, y: 300, width: 1000, height: 600))

        // 왼쪽 위 모서리를 지키면 영역 밖으로 나가는 경우 안으로 밀어 넣는다.
        let low = CGRect(x: 1500, y: 0, width: 1100, height: 300)          // 왼쪽 위 (1500, 300)
        let pushed = TerminalWindowSizing.restoredFrame(
            userSize: user, previous: low, current: current, minimum: minimum, visibleFrame: visible)
        #expect(pushed == CGRect(x: 700, y: 0, width: 1300, height: 800))
    }

    // T6 계산(순수): 저장 크기가 보이는 영역보다 크면 영역 크기로 줄여 영역 안에 둔다(저장 값은 계산이 바꾸지 않는다).
    @Test func t6_restoredFrameShrinksSavedSizeLargerThanVisibleFrame() {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let minimum = CGSize(width: 1000, height: 600)
        let huge = CGSize(width: 3000, height: 2000)
        let previous = CGRect(x: 200, y: 100, width: 1100, height: 700)
        let restored = TerminalWindowSizing.restoredFrame(
            userSize: huge, previous: previous, current: visible, minimum: minimum, visibleFrame: visible)
        #expect(restored == visible)
        let centered = TerminalWindowSizing.restoredFrame(
            userSize: huge, previous: nil, current: previous, minimum: minimum, visibleFrame: visible)
        #expect(centered == visible)
    }
}

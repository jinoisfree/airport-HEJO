// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
// 하나의 패널에 전체와 라이트를 번갈아 표시한다. 사용자가 정한 프레임만 모드별로 저장한다.
import AppKit
import HejoCore
import QuartzCore
import SwiftUI

/// 테두리 없는 터미널 패널. 다른 앱의 포커스를 빼앗지 않는다(`.nonactivatingPanel`).
/// 입력창을 누를 때만 키 창이 된다(`becomesKeyOnlyIfNeeded`).
class TerminalPanel: NSPanel, SettingsEscapeHost {
    /// 입력이 필요한 때만 키 창이 될 수 있게 하는 스위치. 끄면 항상 포커스를 받지 않는다.
    var allowsKeyInput = true

    weak var settingsEscape: SettingsEscapeView?
    /// 방금 누른 ESC와, 그 순간 입력칸이 글자를 조합 중이었는지. 입력기는 조합을 끝낸 뒤 같은 ESC를 `cancelOperation`으로 넘길 수 있다.
    private var escape: (event: NSEvent, composing: Bool)?
    var composingEscape: Bool { escape?.composing == true }
    /// 왼쪽 누름을 화면에 넘기기 직전에 부른다. 뒤에 있던 창을 앞으로 올리는 데 쓴다(누름과 포커스 규칙은 그대로다).
    var onLeftMouseDown: (() -> Void)?
    /// 최소화 요청(⌘M)을 노란 단추와 같은 길로 보낸다. 없으면 AppKit 기본 동작이다.
    var onMinimize: (() -> Void)?
    var onToggleFullScreen: (() -> Void)?

    /// 이 패널에 온 ⌃⌘F만 받는다. 편집기와 다른 창의 단축키는 그대로 통과시킨다.
    /// 두벌식에서는 F 키의 글자가 ㄹ이라 키 코드(3)로도 보고, 드보락처럼 자리가 다른 자판은 글자로 본다.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .control],
           event.keyCode == 3 || event.charactersIgnoringModifiers?.lowercased() == "f", let onToggleFullScreen {
            if !event.isARepeat { onToggleFullScreen() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where event.keyCode == 53:
            escape = (event, (firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false)
        case .keyDown, .keyUp: escape = nil
        case .leftMouseDown: onLeftMouseDown?()
        default: break
        }
        super.sendEvent(event)
    }

    /// 기본 동작은 신호등의 노란 단추를 누르는 것이라, 단추를 숨긴 이 창에서는 믿을 수 없다.
    override func performMiniaturize(_ sender: Any?) {
        if let onMinimize { onMinimize() } else { super.performMiniaturize(sender) }
    }

    /// 같은 이유로 최소화 항목을 켤지도 직접 정한다. 꺼진 항목은 ⌘M도 받지 않는다.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(NSWindow.performMiniaturize(_:)), onMinimize != nil else {
            return super.validateMenuItem(menuItem)
        }
        return isVisible && !isMiniaturized
    }

    /// 포커스가 있는 입력칸이 처리하지 않은 ESC가 마지막으로 오는 곳. 설정이 보이면 설정이 받고, 아니면 원래 동작을 한다.
    override func cancelOperation(_ sender: Any?) {
        let pressed = escape
        escape = nil
        if let settingsEscape, settingsEscape.handle(pressed?.event, composing: pressed?.composing ?? false) { return }
        // 입력기·편집기·설정을 거쳐 남은 Esc를 AppKit이 전체 화면 종료로 바꾸지 않게 한다.
        if ownsSpace { return }
        super.cancelOperation(sender)
    }

    override var canBecomeKey: Bool { allowsKeyInput }
    private var ownsSpace: Bool { collectionBehavior.contains(.fullScreenPrimary) }
    override var canBecomeMain: Bool { ownsSpace }

    /// AppKit이 창 자리를 화면에 맞출 때(보일 때·화면 구성 변경·사용자 이동) 창 전체를 그 화면의 보이는 영역(메뉴 막대·Dock 제외) 안에 둔다.
    /// 펫 붙이기와 같은 계산(`PetDockGeometry.contained`)이다. 영역보다 크면 영역 크기로 줄이되 최소 크기 아래로는 줄이지 않는다.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard !ownsSpace else { return frameRect }
        guard let visible = (screen ?? self.screen ?? NSScreen.main)?.visibleFrame else { return frameRect }
        return PetDockGeometry.contained(frameRect, minimum: sizeLimits.minimum, in: visible)
    }

    /// 창 크기 한계(프레임 크기 기준. `.fullSizeContentView`라 내용 크기와 같다). 컨트롤러가 정한다.
    /// 실측(AXSize 600×400 요청에 창이 600×400이 됨): 내용 뷰 `NSHostingView`가 첫 배치 때(`updateConstraints`) 창의 `contentMinSize`를
    /// 0×0으로 덮어써 `minSize`가 사라졌다(사용자 끌기·AXSize·`setFrame` 모두 최소 아래로 줄었다). 그래서 크기 한계를 여기 따로 들고,
    /// 누가 최소·최대(`contentMaxSize` 포함)를 바꿔도 이 범위 밖으로 넓히지 못하게 하며, `setFrame` 계열(앱 코드·펫 붙이기)도 최소 이상으로 맞춘다.
    var sizeLimits: (minimum: NSSize, maximum: NSSize) = (.zero, NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)) {
        didSet {
            super.minSize = sizeLimits.minimum
            super.maxSize = sizeLimits.maximum
        }
    }

    override var minSize: NSSize {
        get { super.minSize }
        set { super.minSize = TerminalWindowSizing.atLeast(newValue, sizeLimits.minimum) }
    }
    override var contentMinSize: NSSize {
        get { super.contentMinSize }
        set { super.contentMinSize = TerminalWindowSizing.atLeast(newValue, sizeLimits.minimum) }
    }
    override var maxSize: NSSize {
        get { super.maxSize }
        set { super.maxSize = TerminalWindowSizing.atMost(newValue, sizeLimits.maximum) }
    }
    override var contentMaxSize: NSSize {
        get { super.contentMaxSize }
        set { super.contentMaxSize = TerminalWindowSizing.atMost(newValue, sizeLimits.maximum) }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(TerminalWindowSizing.clampedToMinimum(frameRect, minimum: sizeLimits.minimum), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(TerminalWindowSizing.clampedToMinimum(frameRect, minimum: sizeLimits.minimum), display: displayFlag, animate: animateFlag)
    }
}

/// 터미널 창 크기 계산(AppKit 객체 없이 시험한다).
enum TerminalWindowSizing {
    /// 최대 크기: 창이 있는 화면의 보이는 영역. 영역이 최소보다 작으면 최소(창이 최소 밑으로 줄 수는 없다).
    static func maximumSize(visibleFrame: CGRect, minimum: CGSize) -> CGSize {
        CGSize(width: max(minimum.width, visibleFrame.width), height: max(minimum.height, visibleFrame.height))
    }

    /// 처음 열 프레임: 저장된 사용자 크기(없으면 `preferred`)를 최소 이상으로 맞추고 보이는 영역 가운데에 둔다(영역보다 크면 영역으로 줄인다. 줄인 값은 저장하지 않는다).
    static func initialFrame(saved: CGSize?, preferred: CGSize, minimum: CGSize, visibleFrame: CGRect) -> CGRect {
        let wanted = saved ?? preferred
        let size = CGSize(width: max(wanted.width, minimum.width), height: max(wanted.height, minimum.height))
        return TerminalWindowPolicy.defaultFrame(visibleFrame: visibleFrame, preferred: size)
    }

    /// 두 프레임이 화면 한 픽셀 안에서 같은가. AppKit은 소수점 위치와 다른 배율의 화면에서 저장한 좌표를 화면 픽셀로 반올림한다.
    static func matches(_ a: CGRect, _ b: CGRect, pixel: CGFloat) -> Bool {
        abs(a.minX - b.minX) < pixel && abs(a.minY - b.minY) < pixel && abs(a.width - b.width) < pixel && abs(a.height - b.height) < pixel
    }

    /// 최소화한 사이 화면 구성이 바뀌어 창이 어느 보이는 영역에도 들어 있지 않은가. 구성이 그대로면 사용자가 화면 밖에 걸쳐 둔 창도 건드리지 않는다.
    static func isStranded(_ frame: CGRect, before: [ScreenGeometry], now: [ScreenGeometry]) -> Bool {
        before != now && !now.contains { $0.visibleFrame.contains(frame) }
    }

    /// 이전 크기로(T6) 돌아갈 프레임: 크기는 사용자 저장 크기(최소 이상), 위치는 `previous`(최대화 전 프레임)가 있으면 그 왼쪽 위 모서리,
    /// 없으면 `current`(지금 창) 가운데에 맞춘다. 마지막으로 보이는 영역 안에 넣는다(영역보다 크면 영역으로 줄인다).
    static func restoredFrame(userSize: CGSize, previous: CGRect?, current: CGRect, minimum: CGSize, visibleFrame: CGRect) -> CGRect {
        let size = atLeast(userSize, minimum)
        let origin: CGPoint
        if let previous {
            origin = CGPoint(x: previous.minX, y: previous.maxY - size.height)
        } else {
            origin = CGPoint(x: current.midX - size.width / 2, y: current.midY - size.height / 2)
        }
        return PetDockGeometry.contained(CGRect(origin: origin, size: size), minimum: minimum, in: visibleFrame)
    }

    static func atLeast(_ size: CGSize, _ floor: CGSize) -> CGSize { CGSize(width: max(size.width, floor.width), height: max(size.height, floor.height)) }
    static func atMost(_ size: CGSize, _ ceiling: CGSize) -> CGSize { CGSize(width: min(size.width, ceiling.width), height: min(size.height, ceiling.height)) }

    /// 프레임을 최소 크기 이상으로 맞춘다. 늘릴 때는 윗변(`maxY`)과 왼쪽 변(`minX`)을 그대로 둔다(AXSize·오른쪽 아래 모서리 끌기와 같은 기준).
    /// 이미 최소 이상이면 그대로 돌려준다.
    static func clampedToMinimum(_ frame: CGRect, minimum: CGSize) -> CGRect {
        let width = max(frame.width, minimum.width), height = max(frame.height, minimum.height)
        guard width != frame.width || height != frame.height else { return frame }
        return CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
    }

    /// 사용자가 바꾼 크기로 저장할 값인가: 안 보이는 동안·전체 화면·우리가 직접 쓴 프레임(펫 붙이기가 화면에 맞추려 줄인 크기 포함)은 저장하지 않는다.
    static func shouldPersist(isVisible: Bool, isFullScreen: Bool, isProgrammatic: Bool) -> Bool {
        isVisible && !isFullScreen && !isProgrammatic
    }
}

/// 터미널 창(`NSPanel`) 컨트롤러. 앱 진입점이 만들어 펫과 연결한다.
///
/// 앱 진입점 사용 예:
/// ```swift
/// let terminal = TerminalWindowController(connector: HejoConnector(credentialStore: KeychainCredentialStore()))
/// terminal.onCloseRequested = { /* 펫 쪽으로 사라지는 효과 뒤 terminal.hide() */ }
/// terminal.show()
/// ```
/// 펫(E)은 `show`·`hide`·`frame`·`applyAppearance`와 읽기 전용 `model`(연결·대기·상태)만 쓴다.
@MainActor
final class TerminalWindowController: NSObject, NSWindowDelegate {
    /// 시안 v23 프레임 크기(저장된 사용자 크기가 없을 때 처음 크기).
    static let preferredSize = CGSize(width: 1280, height: 800)

    /// 화면 상태(펫이 연결·'내 답 필요'·이륙 상태를 읽을 때 쓴다).
    let model: TerminalModel
    /// 사용자가 창의 닫기 단추를 눌렀을 때 부르는 동작. 없으면 그냥 `hide()`한다(E가 닫기 효과를 여기에 건다).
    var onCloseRequested: (() -> Void)?
    /// 창이 옮겨지거나 크기가 바뀔 때마다 새 프레임으로 부른다(사용자가 끌 때도, `frame`을 설정할 때도). 펫이 따라 움직이는 데 쓴다.
    var onFrameChanged: ((CGRect) -> Void)?
    /// 펫이 있는 화면의 가용 영역과, 보이는 펫을 기준으로 계산한 전체 창의 첫 위치.
    var petScreen: (() -> CGRect?)?
    var fullDockFrame: ((CGSize, CGSize) -> CGRect?)?

    /// 창 본체. 시험이 사용자의 끌기·접근성 크기 변경처럼 직접 프레임을 쓸 수 있게 열어 둔다(앱 코드는 `frame`·`setFrame`을 쓴다).
    let panel: TerminalPanel
    /// 다른 앱 창이 이 창을 가리는지 묻는 길. 시험은 화면의 다른 앱에 흔들리지 않게 바꾼다.
    var coverage: @MainActor (NSWindow) -> Bool = { WindowCoverage.isCovered($0) }
    /// 사용자에게 창이 어떻게 놓여 있는가(마지막으로 계산한 값).
    private(set) var windowState: TerminalWindowState = .closed
    /// 앞으로 올렸는데 확인할 때도 가려져 있었다. 이때 토글은 창을 닫는다(그러지 않으면 닫을 길이 없다).
    private(set) var raiseFailed = false
    /// 창 상태가 바뀌었을 때만 부른다.
    var onWindowStateChanged: (() -> Void)?
    /// 올린 직후 창 목록이 아직 이전 순서인 동안(실측 최대 26ms)을 넉넉히 덮는 시간. 그동안은 가려졌다고 보지 않는다.
    static let raiseHold: TimeInterval = 0.25
    /// 유지 시간을 재는 시계와 확인 예약. 시험이 바꿔 실제로 기다리지 않는다.
    var raiseClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var scheduleRaiseCheck: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, check in
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            check()
        }
    }
    /// 이 시각까지는 가림을 조회하지 않는다.
    private var raiseHoldEnd: TimeInterval = 0
    /// 올린 횟수. 새로 올리면 앞서 예약한 확인은 무효다.
    private var raiseCount = 0
    /// 올린 뒤 다른 앱이 활성화됐다. 그 앱이 가린 것이므로 올리기가 실패했다고 보지 않는다.
    private var otherAppSinceRaise = false
    /// 최소화할 때의 화면 구성. 되살릴 때 그 사이 바뀌었는지 본다.
    private var minimizedScreens: [ScreenGeometry]?
    private lazy var root = makeContentView()
    private let sizeSettings: PetSettings
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    private var screens: [ScreenGeometry]
    private var preparedFrame: CGRect?
    private var applyingLayout = false
    private var lastFrame: CGRect?
    private var pendingMove: CGRect?
    /// 우리가 직접 프레임을 쓰거나 크기 한계를 바꾸는 동안(그때 오는 크기 변경 알림은 사용자가 한 일이 아니다).
    private var isProgrammatic = false
    /// 최대화(T6) 직전 프레임. 이전 크기로 돌아갈 위치에 쓰고, 돌아가면 비운다.
    private(set) var preMaximizeFrame: CGRect?
    /// 창 단추(T6)가 프레임을 바꾸는 중(펫 붙이기가 이 크기를 사용자 크기로 저장하지 않게 한다, `PetTerminalHost`).
    private(set) var isWindowCommandResize = false

    /// AppKit이 스타일을 바꾸기 전부터 복귀 알림이 끝날 때까지 프레임은 사용자 조작이 아니다.
    private struct FullScreenSession {
        enum Phase { case entering, active, exiting }
        enum AfterExit { case hide, minimize, maximize }
        let frame: CGRect
        let mode: TerminalMode
        var phase: Phase = .entering
        var afterExit: AfterExit?
    }
    private var fullScreen: FullScreenSession?
    /// 실제 Space 전환은 AppKit에 맡긴다. 창 시험에서는 알림의 순서와 실패를 직접 재현한다.
    var requestFullScreenToggle: @MainActor (NSWindow) -> Void = { $0.toggleFullScreen(nil) }
    /// 키 창으로 만드는 유일한 길. 시험 프로세스의 창은 화면 상황에 따라 키 창이 되지 못해, 시험은 요청한 횟수를 센다.
    var requestKey: @MainActor (NSWindow) -> Void = { $0.makeKey() }

    /// - Parameters:
    ///   - dependencies: 연결을 얻는 방법(`TerminalDependencies(connector:)`).
    ///   - frame: 처음 위치·크기. 없으면 저장된 사용자 크기(없으면 기본 크기)로 주 화면 가운데.
    ///   - sizeSettings: 모드별 사용자 프레임. 시험은 임시 `UserDefaults`를 넣는다.
    ///   - startsModel: `false`면 연결을 시작하지 않는다(시험용).
    init(dependencies: TerminalDependencies, frame: CGRect? = nil, sizeSettings: PetSettings = PetSettings(), startsModel: Bool = true) {
        let model = TerminalModel(dependencies: dependencies)
        self.model = model
        self.sizeSettings = sizeSettings
        model.installPresentation(settings: sizeSettings)
        preparedFrame = frame
        let mode = model.presentation.mode
        let screens = Self.currentScreens()
        self.screens = screens
        let initialFrame = frame ?? LightWindowLayout(
            mode: mode, saved: sizeSettings.terminalFrame(for: mode), preferredScreen: NSScreen.main?.visibleFrame,
            screens: screens, fullSize: sizeSettings.terminalSize ?? Self.preferredSize
        )?.frame ?? CGRect(origin: .zero, size: mode == .full ? Self.preferredSize : LightWindowLayout.preferredSize)
        panel = TerminalPanel(
            contentRect: initialFrame, styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        super.init()
        configurePanel()
        model.presentation.onSwitch = { [weak self] mode in self?.switchPanel(to: mode) ?? false }
        model.presentation.onPin = { [weak self] _ in self?.refreshLevel() }
        // 터미널 닫기(T2): 닫기 요청 동작이 있으면 그것을, 없으면 그냥 숨긴다.
        model.closeHandler = { [weak self] in
            guard let self else { return }
            if let onCloseRequested = self.onCloseRequested { onCloseRequested() } else { self.hide() }
        }
        // 초록 단추(T6)·최소화(T7, ⌘M).
        model.fullScreenHandler = { [weak self] in self?.toggleFullScreen() }
        panel.onToggleFullScreen = model.fullScreenHandler
        model.maximizeHandler = { [weak self] in self?.toggleMaximize() }
        model.minimizeHandler = { [weak self] in self?.minimize() }
        panel.onMinimize = { [weak self] in self?.minimize() }
        panel.onLeftMouseDown = { [weak self] in self?.raiseIfCovered() }
        model.presentation.windowSeen = { [weak self] in
            guard let self else { return false }
            self.refreshWindowState()
            return self.windowState == .front
        }
        panel.contentView = root
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateScreens() }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { self?.otherAppActivated() }
        }
        refreshLevel()
        refreshWindowState()
        if startsModel { model.start() }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    convenience init(connector: HejoConnector, frame: CGRect? = nil) {
        self.init(dependencies: TerminalDependencies(connector: connector), frame: frame)
    }

    // MARK: 공개 메서드(E의 여닫기 효과용)

    /// 메뉴 막대 '터미널 열기/닫기'(M1)의 창 쪽 동작: 맨 앞이면 숨기고, 아니면 앞에 보인다(포커스는 빼앗지 않는다).
    func toggle() {
        refreshWindowState()
        switch TerminalToggle.next(windowState, raiseFailed: raiseFailed) {
        case .show: show()
        case .hide: hide()
        }
    }

    var isVisible: Bool { panel.isVisible }
    /// 닫지 않은 창이다(가려졌거나 최소화돼 있어도 참).
    var isOpen: Bool { isVisible || panel.isMiniaturized }

    func bindSettings(_ context: SettingsContext, open: @escaping () -> Void) {
        model.navigation.context = context
        context.controlRoom.onMacPreviewEnabled = { [weak self] in self?.model.macMonitor.allowAfterSettingChange() }
        model.navigation.clearFocus = { [weak self] in self?.panel.makeFirstResponder(nil) }
        model.navigation.prepareSettings = { [weak self] in
            guard let self else { return false }
            open()
            NSApp.activate(ignoringOtherApps: true)
            show(makeKey: true)
            guard model.ensureFullMode() else { return false }
            // 확인 카드 또는 시트에서 진행 중인 작업을 덮지 않는다.
            return !model.isOverlayShown && panel.attachedSheet == nil
        }
        context.navigation.closeTerminal = { [weak self] in self?.model.closeHandler?() }
        context.navigation.openHeadMemory = { [weak self] in self?.model.openHeadMemory() }
        context.headMemoryPanel = { [model] in AnyView(HeadMemoryPanel(terminal: model)) }
        context.vaultApprovals = { [model] in AnyView(VaultApprovalLauncher(model: model)) }
    }
    /// 창이 줄어들 수 있는 최소 크기(`TerminalWindowPolicy.minimumContentSize()`). 제목 막대가 내용 위에 겹치므로(`fullSizeContentView`) 프레임 크기와 같다.
    var minimumSize: CGSize { panel.sizeLimits.minimum }
    var maximumSize: CGSize { panel.sizeLimits.maximum }
    /// 창 스타일(시험용 읽기).
    var styleMask: NSWindow.StyleMask { panel.styleMask }
    /// 제목 막대가 투명하고 제목 글자가 없다(시험용 읽기).
    var hasInvisibleTitlebar: Bool { panel.titlebarAppearsTransparent && panel.titleVisibility == .hidden }
    /// 표준 신호등 단추 3개가 모두 숨겨졌다(시험용 읽기).
    var standardButtonsHidden: Bool {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].allSatisfy { panel.standardWindowButton($0)?.isHidden ?? true }
    }
    var windowLevel: NSWindow.Level { panel.level }
    /// 펫 붙이기와 위치 저장은 전환 중에도 멈춘다. 화면을 덮는 일반 창에 대한 기존 판정도 유지한다.
    var isFullScreen: Bool {
        fullScreen != nil || panel.styleMask.contains(.fullScreen)
            || NSScreen.screens.contains { $0.frame.width <= panel.frame.width && $0.frame.height <= panel.frame.height && panel.frame.intersects($0.frame) }
    }

    /// 창을 앞에 보인다. 다른 앱의 포커스를 빼앗지 않는다(`makeKey`가 `true`일 때만 키 창으로 만든다).
    /// 닫혀 있을 때만 모드와 자리를 새로 정한다. 최소화됐거나 가려진 창은 그대로 앞에 온다.
    func show(makeKey: Bool = false) {
        if fullScreen != nil {
            fullScreen?.afterExit = nil
            if fullScreen?.phase == .active { raise(makeKey: makeKey) }
            return
        }
        let prepared = preparedFrame
        let wasProgrammatic = isProgrammatic
        isProgrammatic = true
        defer { isProgrammatic = wasProgrammatic }
        if !isOpen {
            model.presentation.onWillShow?()
            let mode = model.presentation.mode
            guard let layout = openingLayout(for: mode, prepared: preparedFrame) else { return }
            preparedFrame = nil
            apply(layout)
        }
        raise(makeKey: makeKey)
        if let prepared, prepared != panel.frame { onFrameChanged?(panel.frame) }
    }

    func hide() {
        if deferUntilWindowed(.hide) { return }
        model.presentation.onHide?()
        panel.orderOut(nil)
        refreshWindowState()
    }

    /// Dock으로 최소화한다(T7). 닫는 것이 아니라서 `hide()`와 `onHide`를 거치지 않는다(음성 통화가 이어진다).
    /// 이 호출이 돌아온 직후에는 창이 아직 보이는 것으로 나온다. 상태는 `windowDidMiniaturize`에서 정한다.
    func minimize() {
        guard panel.isVisible, !panel.isMiniaturized else { return }
        if deferUntilWindowed(.minimize) { return }
        model.presentation.cancelSwitch()
        panel.miniaturize(nil)
    }

    // MARK: 창 상태

    /// 창 상태를 지금 다시 계산한다. 올린 직후의 유지 시간 안에는 창 목록이 낡아 가림을 조회하지 않는다(닫힘·최소화는 바로 반영한다).
    func refreshWindowState() {
        record(currentState())
    }

    private func currentState() -> TerminalWindowState {
        .of(isVisible: panel.isVisible, isMiniaturized: panel.isMiniaturized,
            isCovered: raiseClock() >= raiseHoldEnd && coverage(panel))
    }

    private func record(_ state: TerminalWindowState) {
        if state != .covered { raiseFailed = false }
        guard state != windowState else { return }
        windowState = state
        onWindowStateChanged?()
    }

    /// 창을 앞으로 올리는 유일한 길. `.normal` 높이에서 `makeKeyAndOrderFront`는 활성 앱의 창 뒤에 놓이므로 쓰지 않는다.
    /// 최소화된 창도 이 호출로 되살아난다(`deminiaturize`는 돌아온 직후 아직 보이지 않는 것으로 나온다).
    private func raise(makeKey: Bool) {
        // 올리는 도중에 오는 창 알림(키 창·복원)도 낡은 목록을 읽지 않게 끝날 때까지 막아 둔다. 최소화 복원은 0.5초쯤 걸린다.
        raiseHoldEnd = .infinity
        otherAppSinceRaise = false
        // 올리면서 AppKit이 창을 화면에 맞춰도 사용자가 옮긴 것이 아니다.
        let wasProgrammatic = isProgrammatic
        isProgrammatic = true
        defer { isProgrammatic = wasProgrammatic }
        panel.orderFrontRegardless()
        lastFrame = panel.frame
        refreshLevel()
        if makeKey { requestKey(panel) }
        placeAfterMinimize()
        raiseHoldEnd = raiseClock() + Self.raiseHold
        raiseCount += 1
        let turn = raiseCount
        scheduleRaiseCheck(Self.raiseHold) { [weak self] in
            guard let self, self.raiseCount == turn else { return }
            self.checkRaise()
        }
        record(.front)
    }

    /// 올린 뒤 한 번, 정말 앞에 왔는지 본다. 다른 앱의 전체 화면처럼 올려도 앞에 오지 못하는 창을 다음 토글로 닫을 수 있게 한다.
    private func checkRaise() {
        raiseHoldEnd = 0
        let state = currentState()
        raiseFailed = state == .covered && !otherAppSinceRaise
        record(state)
    }

    /// 다른 앱으로 옮겨 갔다. 그 뒤에 가려진 것은 올리기가 실패한 것이 아니므로 다음 토글은 다시 앞으로 가져온다.
    private func otherAppActivated() {
        otherAppSinceRaise = true
        raiseFailed = false
        recheckSoon()
    }

    /// 가려진 창의 아무 곳이나 누르면 앞으로 온다. 기억한 상태는 최대 1초 낡을 수 있어 새로 계산한다.
    private func raiseIfCovered() {
        guard panel.level == .normal else { return }
        refreshWindowState()
        if windowState == .covered { raise(makeKey: false) }
    }

    /// 최소화한 사이 화면이 바뀌어 창이 화면 밖에 남았으면 보이는 화면으로 옮긴다.
    private func placeAfterMinimize() {
        guard let before = minimizedScreens, panel.isVisible, !panel.isMiniaturized else { return }
        minimizedScreens = nil
        if TerminalWindowSizing.isStranded(panel.frame, before: before, now: Self.currentScreens()) { updateScreens() }
    }

    /// 창 프레임(화면 좌표). 설정하면 위치·크기가 바뀌고 높이(메뉴 막대 위 여부)도 다시 계산한다.
    var frame: CGRect {
        get { panel.frame }
        set { setFrame(newValue) }
    }

    func setFrame(_ frame: CGRect, animate: Bool = false) {
        guard fullScreen == nil else { return }
        // 우리가 쓰는 프레임은 사용자가 바꾼 크기가 아니다(화면에 맞추려 줄인 크기 포함). 저장하지 않는다.
        let wasProgrammatic = isProgrammatic
        isProgrammatic = true
        panel.setFrame(frame, display: true, animate: animate)
        if !isOpen { preparedFrame = panel.frame }
        frameChanged()
        isProgrammatic = wasProgrammatic
        refreshLevel()
    }

    /// Option + 초록 단추(T6): 최대화돼 있으면 이전 크기로, 아니면 최대화한다.
    /// 지금 프레임으로 판단한다. `preMaximizeFrame`은 최대화한 뒤 창을 끌어도 남아 있어 기준이 되지 못한다.
    func toggleMaximize() {
        if deferUntilWindowed(.maximize) { return }
        if isMaximized { restoreUserSize() } else { maximize() }
    }

    /// 최대화한 프레임: 창이 있는 화면의 보이는 영역. 영역이 최소 크기보다 작으면 최소 크기로 맞춘다(`TerminalPanel.setFrame`과 같은 계산).
    private var maximizedFrame: CGRect? {
        (panel.screen ?? NSScreen.main).map {
            TerminalWindowSizing.clampedToMinimum($0.visibleFrame, minimum: panel.sizeLimits.minimum)
        }
    }

    private var isMaximized: Bool {
        maximizedFrame.map { TerminalWindowSizing.matches(panel.frame, $0, pixel: 1 / panel.backingScaleFactor) } ?? false
    }

    /// 창 최대화: 아직 최대화 상태가 아니면 지금 프레임을 기억한다.
    /// 직접 쓰는 프레임이라 사용자 크기(`terminalSize`)로 저장되지 않는다. 펫 붙이기는 `windowDidResize` → `onFrameChanged`로 따라온다.
    func maximize() {
        guard let target = maximizedFrame else { return }
        if !isMaximized { preMaximizeFrame = panel.frame }
        commandSetFrame(target)
    }

    /// 창 단추가 쓰는 프레임. 그동안 `isWindowCommandResize`를 켜 둔다.
    private func commandSetFrame(_ target: CGRect) {
        isWindowCommandResize = true
        defer { isWindowCommandResize = false }
        setFrame(target, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// 이전 크기로(T6): 사용자 저장 크기(없으면 기본 크기)와 최대화 전 왼쪽 위 모서리(없으면 지금 창 가운데)로 돌아간다.
    func restoreUserSize() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = TerminalWindowSizing.restoredFrame(
            userSize: sizeSettings.terminalFrame(for: model.presentation.mode)?.size
                ?? (model.presentation.mode == .light ? LightWindowLayout.preferredSize : sizeSettings.terminalSize ?? Self.preferredSize),
            previous: preMaximizeFrame, current: panel.frame,
            minimum: panel.sizeLimits.minimum, visibleFrame: visible)
        preMaximizeFrame = nil
        commandSetFrame(target)
    }

    /// 펫에서 나타나고 펫 쪽으로 사라지는 한 장면을 창에 입힌다. 그림을 찍지 않고 창 불투명도와
    /// 내용 층의 크기 배율만 바꾼다(창 프레임·배치는 그대로라 SwiftUI가 다시 배치하지 않는다). 기준점은 화면 좌표이며 창 안으로 제한한다.
    func applyAppearance(_ appearance: PetWindowAppearance) {
        panel.alphaValue = appearance.opacity
        guard let layer = panel.contentView?.layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if appearance.scale == 1 {
            layer.sublayerTransform = CATransform3DIdentity
        } else {
            let bounds = layer.bounds
            let local = appearance.anchor.map { CGPoint(x: $0.x - panel.frame.minX, y: $0.y - panel.frame.minY) }
                ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let x = min(max(local.x, bounds.minX), bounds.maxX)
            let unflipped = min(max(local.y, bounds.minY), bounds.maxY)
            // 내용 층은 위가 원점인 좌표(geometryFlipped)일 수 있다.
            let y = layer.isGeometryFlipped ? bounds.height - unflipped : unflipped
            var transform = CATransform3DMakeTranslation(x, y, 0)
            transform = CATransform3DScale(transform, appearance.scale, appearance.scale, 1)
            layer.sublayerTransform = CATransform3DTranslate(transform, -x, -y, 0)
        }
        CATransaction.commit()
    }

    /// 지금 입혀진 나타남 모양(시험용 읽기): 창 불투명도와 내용 층 배율.
    var appearanceState: (opacity: CGFloat, scale: CGFloat) {
        (panel.alphaValue, panel.contentView?.layer?.sublayerTransform.m11 ?? 1)
    }

    /// 입력창을 쓸 수 있게 키 창이 되는 것을 허락하거나 막는다(기본 허락).
    func setKeyInputAllowed(_ allowed: Bool) {
        panel.allowsKeyInput = allowed
    }

    private static func currentScreens() -> [ScreenGeometry] {
        NSScreen.screens.map { ScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    private var expectedLevel: TerminalWindowLevel {
        guard fullScreen == nil else { return .normal }
        return TerminalWindowPolicy.level(windowFrame: panel.frame, screens: Self.currentScreens(),
                                          mode: model.presentation.mode, pinned: model.presentation.pinned)
    }

    /// isFloatingPanel 변경으로 AppKit이 높이를 바꿀 수 있으므로 level은 마지막에 쓴다.
    func refreshLevel() {
        let level = expectedLevel
        let floating = level != .normal
        if panel.isFloatingPanel != floating { panel.isFloatingPanel = floating }
        if panel.level != level.nsLevel { panel.level = level.nsLevel }
    }

    private func openingLayout(for mode: TerminalMode, prepared: CGRect? = nil) -> LightWindowLayout? {
        screens = Self.currentScreens()
        let current = (panel.screen ?? NSScreen.main)?.visibleFrame
        return LightWindowLayout(
            mode: mode, saved: sizeSettings.terminalFrame(for: mode) ?? prepared,
            preferredScreen: mode == .light ? petScreen?() ?? current : current,
            screens: screens, fullSize: sizeSettings.terminalSize ?? Self.preferredSize, dock: fullDockFrame)
    }

    /// 열기와 전환 중 좌표 변경은 펫 끌기나 사용자 조작이 아니다. 최종 위치에 펫을 앉히는 일은 펫 쪽이 맡는다.
    private func apply(_ layout: LightWindowLayout) {
        applyingLayout = true
        pendingMove = nil
        preMaximizeFrame = nil
        panel.sizeLimits = (layout.minimum, TerminalWindowSizing.maximumSize(visibleFrame: layout.visible, minimum: layout.minimum))
        panel.setFrame(layout.frame, display: false)
        refreshLevel()
        lastFrame = panel.frame
        applyingLayout = false
    }

    private func switchPanel(to mode: TerminalMode) -> Bool {
        guard panel.isVisible else { return false }
        // 같은 패널의 내용만 바꾼다. 새 모드의 창 위치는 Space에서 나올 때 적용한다.
        if fullScreen != nil { return panel.contentView === root && root.window === panel && !root.isHidden }
        let previous = panel.frame, limits = panel.sizeLimits, beforeMaximize = preMaximizeFrame
        model.presentation.onRollback = { [weak self] in
            guard let self else { return }
            applyingLayout = true
            if panel.contentView !== root { panel.contentView = root }
            panel.sizeLimits = limits
            panel.setFrame(previous, display: false)
            preMaximizeFrame = beforeMaximize
            refreshLevel()
            panel.layoutIfNeeded()
            lastFrame = panel.frame
            applyingLayout = false
        }
        guard panel.contentView === root, let layout = openingLayout(for: mode) else { return false }
        apply(layout)
        root.needsLayout = true
        panel.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
        let level = expectedLevel
        let actual = panel.frame
        return panel.isVisible && panel.contentView === root && root.window === panel && !root.isHidden
            && root.bounds.size == actual.size && model.presentation.mode == mode
            && TerminalWindowSizing.matches(actual, layout.frame, pixel: 1 / panel.backingScaleFactor)
            && panel.isFloatingPanel == (level != .normal) && panel.level == level.nsLevel
    }

    private func updateScreens() {
        screens = Self.currentScreens()
        if fullScreen != nil { updateFullScreenInset(); return }
        let mode = model.presentation.mode
        guard panel.isVisible, !model.presentation.switching,
              let layout = LightWindowLayout(mode: mode, saved: sizeSettings.terminalFrame(for: mode) ?? frame,
                                             preferredScreen: nil, screens: screens, fullSize: Self.preferredSize) else {
            refreshLevel()
            return
        }
        let previous = preMaximizeFrame
        apply(layout)
        preMaximizeFrame = previous
        onFrameChanged?(frame)
    }

    // MARK: macOS 전체 화면

    private func toggleFullScreen() {
        guard panel.isVisible, !panel.isMiniaturized, panel.attachedSheet == nil, !model.presentation.switching else { return }
        switch fullScreen?.phase {
        case nil: prepareFullScreen()
        case .active: fullScreen?.phase = .exiting
        case .entering, .exiting: return
        }
        requestFullScreenToggle(panel)
    }

    private func prepareFullScreen() {
        guard fullScreen == nil else { return }
        fullScreen = FullScreenSession(frame: panel.frame, mode: model.presentation.mode)
        pendingMove = nil
        refreshLevel()
        panel.collectionBehavior = TerminalWindowPolicy.fullScreenBehavior
        // 화면 아래의 Dock과 위의 메뉴 막대를 뺀 크기 제한은 일반 창에서만 쓴다.
        panel.sizeLimits = (.zero, NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        updateFullScreenInset()
    }

    private func updateFullScreenInset() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let inset = TerminalWindowPolicy.fullScreenTopInset(
            frame: panel.frame, screen: screen.frame, safeTop: screen.safeAreaInsets.top,
            menuHeight: NSApp.mainMenu?.menuBarHeight ?? 0)
        if model.presentation.fullScreenTopInset != inset { model.presentation.fullScreenTopInset = inset }
    }

    /// AppKit이 Space를 만드는 도중에 창을 내리거나 다시 전환하면 복귀 알림이 유실될 수 있다.
    private func deferUntilWindowed(_ action: FullScreenSession.AfterExit) -> Bool {
        guard fullScreen != nil else { return false }
        if fullScreen?.afterExit != .hide { fullScreen?.afterExit = action }
        if fullScreen?.phase == .active { toggleFullScreen() }
        return true
    }

    func windowWillEnterFullScreen(_ notification: Notification) { prepareFullScreen() }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard fullScreen?.phase == .entering else { return }
        fullScreen?.phase = .active
        hideStandardButtons()
        updateFullScreenInset()
        if fullScreen?.afterExit != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, fullScreen?.phase == .active, fullScreen?.afterExit != nil else { return }
                toggleFullScreen()
            }
        } else {
            // 초록 단추만 눌러 들어오면 키 창이 아니어서 ⌃⌘F가 닿지 않는다. 자기 Space를 쓰는 동안이라 빼앗을 다른 앱의 포커스가 없다.
            requestKey(panel)
        }
    }

    func windowWillExitFullScreen(_ notification: Notification) { fullScreen?.phase = .exiting }
    func windowDidExitFullScreen(_ notification: Notification) { restoreWindowedPanel() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { restoreWindowedPanel() }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        fullScreen?.phase = .active
        fullScreen?.afterExit = nil
        hideStandardButtons()
        updateFullScreenInset()
    }

    private func restoreWindowedPanel() {
        guard let session = fullScreen else { return }
        panel.collectionBehavior = TerminalWindowPolicy.collectionBehavior
        hideStandardButtons()
        model.presentation.fullScreenTopInset = nil
        let mode = model.presentation.mode
        let previous = mode == session.mode ? preMaximizeFrame : nil
        screens = Self.currentScreens()
        let layout = LightWindowLayout(
            mode: mode, saved: mode == session.mode ? session.frame : sizeSettings.terminalFrame(for: mode),
            preferredScreen: panel.screen?.visibleFrame, screens: screens, fullSize: sizeSettings.terminalSize ?? Self.preferredSize)
        fullScreen = nil
        if let layout {
            apply(layout)
            preMaximizeFrame = previous
        } else {
            updateSizeLimits()
            refreshLevel()
        }
        if session.afterExit != .hide { onFrameChanged?(panel.frame) }
        switch session.afterExit {
        case .hide: hide()
        case .minimize: minimize()
        case .maximize: toggleMaximize()
        case nil: break
        }
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) { frameChanged() }
    func windowDidResize(_ notification: Notification) { frameChanged() }
    func windowDidBecomeKey(_ notification: Notification) { refreshWindowState() }
    func windowDidChangeOcclusionState(_ notification: Notification) { refreshWindowState() }

    /// 이미 활성인 앱의 창을 눌러 이 창이 가려지면 앱 활성화 알림이 없어 이것이 유일한 신호다.
    func windowDidResignKey(_ notification: Notification) { recheckSoon() }

    /// 다른 창이 막 앞으로 왔다. 그 순간의 창 목록은 아직 이전 순서일 수 있어 잠시 뒤에 본다. 컴퓨터가 바빠 목록이 늦으면 한 번 더 본다.
    private func recheckSoon() {
        Task { @MainActor [weak self] in
            for delay in [50, 250] {
                try? await Task.sleep(for: .milliseconds(delay))
                self?.refreshWindowState()
            }
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        minimizedScreens = Self.currentScreens()
        refreshWindowState()
    }

    /// Dock에서 눌러 되살린 경우도 여기로 온다.
    func windowDidDeminiaturize(_ notification: Notification) {
        placeAfterMinimize()
        refreshWindowState()
    }

    private func frameChanged() {
        if fullScreen != nil { updateFullScreenInset(); return }
        guard !applyingLayout, panel.frame != lastFrame else { return }
        lastFrame = panel.frame
        updateSizeLimits()
        refreshLevel()
        onFrameChanged?(panel.frame)
        // 프레임을 직접 설정한 뒤 늦게 오는 알림, 화면 구성 변경 직전 AppKit이 옮긴 좌표는 제외한다.
        guard !isProgrammatic, !panel.inLiveResize, !model.presentation.switching, screens == Self.currentScreens() else { return }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            saveUserFrame()
        } else {
            // 창 제목줄과 그림을 끄는 동안에는 마지막 위치만 유지하고 추적 루프가 끝났을 때 확정한다.
            if pendingMove == nil {
                RunLoop.main.perform(inModes: [.default]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let pending = self.pendingMove else { return }
                        self.pendingMove = nil
                        if self.frame == pending { self.saveUserFrame() }
                    }
                }
            }
            pendingMove = panel.frame
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) { saveUserFrame() }

    /// 붙은 전체 창이 실제로 움직였을 때 펫 쪽에서 한 번만 부른다.
    func commitPetDrag() {
        if model.presentation.mode == .full { saveUserFrame() }
    }

    private func saveUserFrame() {
        let mode = model.presentation.mode
        guard TerminalWindowSizing.shouldPersist(isVisible: isVisible, isFullScreen: isFullScreen, isProgrammatic: isProgrammatic),
              !applyingLayout, !model.presentation.switching, sizeSettings.terminalFrame(for: mode) != panel.frame else { return }
        sizeSettings.setTerminalFrame(panel.frame, for: mode)
    }

    /// 확대(두 번 눌러 키우기)는 하지 않는다. 신호등 단추가 없는 창이고 크기는 끌어서만 바꾼다.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }

    // MARK: 내부

    private func configurePanel() {
        panel.collectionBehavior = TerminalWindowPolicy.collectionBehavior
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        // 10단계 추가 3: 제목 막대는 있되 안 보이고(투명·제목 숨김·신호등 숨김) 내용이 그 아래까지 채운다(`fullSizeContentView`). 닫기는 화면의 빨간 점이 맡는다.
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        // 창에는 보이지 않고 Dock과 Mission Control이 최소화한 창의 이름으로 쓴다.
        panel.title = "HEJO"
        hideStandardButtons()
        updateSizeLimits()
        panel.delegate = self
    }

    private func hideStandardButtons() {
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(type)?.isHidden = true
        }
    }

    /// 최대 크기를 창이 있는 화면의 보이는 영역으로 맞춘다. 이때 AppKit이 창을 줄여도 사용자가 바꾼 크기가 아니므로 저장하지 않는다.
    private func updateSizeLimits() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let minimum = LightWindowLayout.minimum(for: model.presentation.mode, in: visible)
        let maximum = TerminalWindowSizing.maximumSize(visibleFrame: visible, minimum: minimum)
        guard maximum != panel.sizeLimits.maximum || minimum != panel.sizeLimits.minimum else { return }
        let wasProgrammatic = isProgrammatic
        isProgrammatic = true
        panel.sizeLimits = (minimum, maximum)
        isProgrammatic = wasProgrammatic
    }

    private func makeContentView() -> NSHostingView<TerminalRootView> {
        let root = TerminalRootView(model: model)
        let hosting = NSHostingView(rootView: root)
        // 나타남·사라짐 배율(`applyAppearance`)을 내용 층에 입힌다.
        hosting.wantsLayer = true
        hosting.sizingOptions = []
        // 제목 막대가 내용 위를 덮는 창이라 SwiftUI가 그만큼 안쪽으로 밀지 않게 한다(기존 레이아웃 그대로).
        hosting.safeAreaRegions = []
        return hosting
    }
}

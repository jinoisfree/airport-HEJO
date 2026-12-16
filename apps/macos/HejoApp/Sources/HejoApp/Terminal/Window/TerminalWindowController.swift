// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
// 10단계 추가 2(갈래 E): 펫에 붙어 다니기 위해 `PetTerminalHost`에 필요한 `onFrameChanged`(창 이동·크기 변경 알림)·`minimumSize`·`windowLevel`·
// `isFullScreen`을 더했다(창 프레임 설정은 기존 `frame` 설정자를 쓴다). 화면 구성·동작은 그대로다.
// 10단계 추가 3(갈래 E): 창 크기 조절. 패널을 `.titled`+`.fullSizeContentView`+`.resizable`로 만들되 제목 막대는 투명·제목 숨김·신호등 3개 숨김이라
// 모양은 그대로다. 최소 크기는 `TerminalWindowPolicy.minimumContentSize()`(D), 최대는 창이 있는 화면의 보이는 영역이다.
// 사용자가 바꾼 크기는 `PetSettings.terminalSize`에 저장하고(펫 붙이기와 같은 값) 다음에 열 때 쓴다. 화면에 맞추려 줄어든 크기는 저장하지 않는다.
// 펫 여닫기는 창 그림을 찍지 않고 창 자체의 나타남 모양(`applyAppearance`)으로 한다. 창은 화면의 보이는 영역(메뉴 막대·Dock 제외) 밖으로 나가지 않는다
// (`constrainFrameRect`와 펫 붙이기가 같은 계산 `PetDockGeometry.contained`를 쓴다).
// 창 최대화(T6)·이전 크기로(T7): 위쪽 막대의 초록·노란 점이 `maximize()`·`restoreUserSize()`를 부른다. 최대화는 직접 쓰는 프레임이라
// 사용자 크기(`terminalSize`)로 저장되지 않고, 이전 크기는 저장 크기와 최대화 전 왼쪽 위 모서리로 돌아간다(`TerminalWindowSizing.restoredFrame`).
import AppKit
import HejoCore
import QuartzCore
import SwiftUI

/// 테두리 없는 터미널 패널. 다른 앱의 포커스를 빼앗지 않는다(`.nonactivatingPanel`).
/// 입력창을 누를 때만 키 창이 된다(`becomesKeyOnlyIfNeeded`).
final class TerminalPanel: NSPanel {
    /// 입력이 필요한 때만 키 창이 될 수 있게 하는 스위치. 끄면 항상 포커스를 받지 않는다.
    var allowsKeyInput = true

    override var canBecomeKey: Bool { allowsKeyInput }
    override var canBecomeMain: Bool { false }

    /// AppKit이 창 자리를 화면에 맞출 때(보일 때·화면 구성 변경·사용자 이동) 창 전체를 그 화면의 보이는 영역(메뉴 막대·Dock 제외) 안에 둔다.
    /// 펫 붙이기와 같은 계산(`PetDockGeometry.contained`)이다. 영역보다 크면 영역 크기로 줄이되 최소 크기 아래로는 줄이지 않는다.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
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

    /// 이전 크기로(T7) 돌아갈 프레임: 크기는 사용자 저장 크기(최소 이상), 위치는 `previous`(최대화 전 프레임)가 있으면 그 왼쪽 위 모서리,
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

    /// 창 본체. 시험이 사용자의 끌기·접근성 크기 변경처럼 직접 프레임을 쓸 수 있게 열어 둔다(앱 코드는 `frame`·`setFrame`을 쓴다).
    let panel: TerminalPanel
    private let sizeSettings: PetSettings
    private var screenObserver: NSObjectProtocol?
    /// 우리가 직접 프레임을 쓰거나 크기 한계를 바꾸는 동안(그때 오는 크기 변경 알림은 사용자가 한 일이 아니다).
    private var isProgrammatic = false
    /// 최대화(T6) 직전 프레임. 이전 크기로(T7) 돌아갈 위치에 쓰고, 돌아가면 비운다.
    private(set) var preMaximizeFrame: CGRect?
    /// 창 단추(T6·T7)가 프레임을 바꾸는 중(펫 붙이기가 이 크기를 사용자 크기로 저장하지 않게 한다, `PetTerminalHost`).
    private(set) var isWindowCommandResize = false

    /// - Parameters:
    ///   - dependencies: 연결을 얻는 방법(`TerminalDependencies(connector:)`).
    ///   - frame: 처음 위치·크기. 없으면 저장된 사용자 크기(없으면 기본 크기)로 주 화면 가운데.
    ///   - sizeSettings: 사용자 창 크기를 저장하는 곳(펫 붙이기와 같은 `PetSettings.terminalSize`). 시험은 임시 `UserDefaults`를 넣는다.
    ///   - startsModel: `false`면 연결을 시작하지 않는다(시험용).
    init(dependencies: TerminalDependencies, frame: CGRect? = nil, sizeSettings: PetSettings = PetSettings(), startsModel: Bool = true) {
        model = TerminalModel(dependencies: dependencies)
        self.sizeSettings = sizeSettings
        let initialFrame = frame ?? Self.defaultFrame(saved: sizeSettings.terminalSize)
        panel = TerminalPanel(
            contentRect: initialFrame, styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        super.init()
        configurePanel()
        // 터미널 닫기(T2): 닫기 요청 동작이 있으면 그것을, 없으면 그냥 숨긴다.
        model.closeHandler = { [weak self] in
            guard let self else { return }
            if let onCloseRequested = self.onCloseRequested { onCloseRequested() } else { self.hide() }
        }
        // 창 최대화(T6)·이전 크기로(T7).
        model.maximizeHandler = { [weak self] in self?.maximize() }
        model.restoreSizeHandler = { [weak self] in self?.restoreUserSize() }
        panel.contentView = makeContentView()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLevel() }
        }
        refreshLevel()
        if startsModel { model.start() }
    }

    convenience init(connector: HejoConnector, frame: CGRect? = nil) {
        self.init(dependencies: TerminalDependencies(connector: connector), frame: frame)
    }

    // MARK: 공개 메서드(E의 여닫기 효과용)

    /// 메뉴 막대 '터미널 열기/닫기'(M1)의 창 쪽 동작: 보이면 숨기고, 숨었으면 보인다(포커스는 빼앗지 않는다).
    func toggle() {
        switch TerminalToggle.next(isVisible: isVisible) {
        case .show: show()
        case .hide: hide()
        }
    }

    var isVisible: Bool { panel.isVisible }

    func bindSettings(_ context: SettingsContext, open: @escaping () -> Void) {
        model.navigation.context = context
        model.navigation.clearFocus = { [weak self] in self?.panel.makeFirstResponder(nil) }
        model.navigation.prepareSettings = { [weak self] in
            guard let self else { return false }
            open()
            NSApp.activate(ignoringOtherApps: true)
            show(makeKey: true)
            // 확인 카드 또는 시트에서 진행 중인 작업을 덮지 않는다.
            return model.overlay == nil && panel.attachedSheet == nil
        }
        context.navigation.closeTerminal = { [weak self] in self?.model.closeHandler?() }
        context.navigation.openHeadMemory = { [weak self] in self?.model.openHeadMemory() }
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
    /// 전체 화면 창(전체 화면 스타일이거나 화면 전체를 덮는다).
    var isFullScreen: Bool {
        panel.styleMask.contains(.fullScreen)
            || NSScreen.screens.contains { $0.frame.width <= panel.frame.width && $0.frame.height <= panel.frame.height && panel.frame.intersects($0.frame) }
    }

    /// 창을 보인다. 다른 앱의 포커스를 빼앗지 않는다(`makeKey`가 `true`일 때만 키 창으로 만든다).
    func show(makeKey: Bool = false) {
        updateSizeLimits()
        refreshLevel()
        if makeKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// 창 프레임(화면 좌표). 설정하면 위치·크기가 바뀌고 높이(메뉴 막대 위 여부)도 다시 계산한다.
    var frame: CGRect {
        get { panel.frame }
        set { setFrame(newValue) }
    }

    func setFrame(_ frame: CGRect, animate: Bool = false) {
        // 우리가 쓰는 프레임은 사용자가 바꾼 크기가 아니다(화면에 맞추려 줄인 크기 포함). 저장하지 않는다.
        let wasProgrammatic = isProgrammatic
        isProgrammatic = true
        panel.setFrame(frame, display: true, animate: animate)
        isProgrammatic = wasProgrammatic
        refreshLevel()
    }

    /// 창 최대화(T6): 창이 있는 화면의 보이는 영역 전체로 키운다. 아직 최대화 상태가 아니면 지금 프레임을 기억한다.
    /// 직접 쓰는 프레임이라 사용자 크기(`terminalSize`)로 저장되지 않는다. 펫 붙이기는 `windowDidResize` → `onFrameChanged`로 따라온다.
    func maximize() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        if panel.frame != visible { preMaximizeFrame = panel.frame }
        commandSetFrame(visible)
    }

    /// 창 단추가 쓰는 프레임. 그동안 `isWindowCommandResize`를 켜 둔다.
    private func commandSetFrame(_ target: CGRect) {
        isWindowCommandResize = true
        defer { isWindowCommandResize = false }
        setFrame(target, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// 이전 크기로(T7): 사용자 저장 크기(없으면 기본 크기)와 최대화 전 왼쪽 위 모서리(없으면 지금 창 가운데)로 돌아간다.
    func restoreUserSize() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = TerminalWindowSizing.restoredFrame(
            userSize: sizeSettings.terminalSize ?? Self.preferredSize, previous: preMaximizeFrame, current: panel.frame,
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

    /// 창이 메뉴 막대 영역에 닿는지에 따라 높이를 다시 정한다.
    func refreshLevel() {
        let screens = NSScreen.screens.map { ScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        panel.level = TerminalWindowPolicy.level(windowFrame: panel.frame, screens: screens).nsLevel
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        updateSizeLimits()
        refreshLevel()
        onFrameChanged?(panel.frame)
    }

    func windowDidResize(_ notification: Notification) {
        refreshLevel()
        // 사용자가 끌어서(또는 접근성으로) 바꾼 크기만 저장한다. 펫 붙이기도 같은 값을 쓴다(`PetTerminalDocking`).
        if TerminalWindowSizing.shouldPersist(isVisible: panel.isVisible, isFullScreen: isFullScreen, isProgrammatic: isProgrammatic) {
            sizeSettings.terminalSize = panel.frame.size
        }
        onFrameChanged?(panel.frame)
    }

    /// 확대(두 번 눌러 키우기)는 하지 않는다. 신호등 단추가 없는 창이고 크기는 끌어서만 바꾼다.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }

    // MARK: 내부

    private func configurePanel() {
        panel.collectionBehavior = TerminalWindowPolicy.collectionBehavior
        panel.isFloatingPanel = true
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
        hideStandardButtons()
        panel.sizeLimits.minimum = TerminalWindowPolicy.minimumContentSize()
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
        let maximum = TerminalWindowSizing.maximumSize(visibleFrame: visible, minimum: panel.sizeLimits.minimum)
        guard maximum != panel.sizeLimits.maximum else { return }
        let wasProgrammatic = isProgrammatic
        isProgrammatic = true
        panel.sizeLimits.maximum = maximum
        isProgrammatic = wasProgrammatic
    }

    private func makeContentView() -> NSView {
        let root = TerminalRootView(model: model)
        let hosting = NSHostingView(rootView: root)
        // 나타남·사라짐 배율(`applyAppearance`)을 내용 층에 입힌다.
        hosting.wantsLayer = true
        hosting.sizingOptions = []
        // 제목 막대가 내용 위를 덮는 창이라 SwiftUI가 그만큼 안쪽으로 밀지 않게 한다(기존 레이아웃 그대로).
        hosting.safeAreaRegions = []
        return hosting
    }

    private static func defaultFrame(saved: CGSize?) -> CGRect {
        let visible = NSScreen.main?.visibleFrame ?? CGRect(origin: .zero, size: preferredSize)
        return TerminalWindowSizing.initialFrame(
            saved: saved, preferred: preferredSize, minimum: TerminalWindowPolicy.minimumContentSize(), visibleFrame: visible)
    }
}

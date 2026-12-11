// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import HejoCore
import SwiftUI

/// 테두리 없는 터미널 패널. 다른 앱의 포커스를 빼앗지 않는다(`.nonactivatingPanel`).
/// 입력창을 누를 때만 키 창이 된다(`becomesKeyOnlyIfNeeded`).
final class TerminalPanel: NSPanel {
    /// 입력이 필요한 때만 키 창이 될 수 있게 하는 스위치. 끄면 항상 포커스를 받지 않는다.
    var allowsKeyInput = true

    override var canBecomeKey: Bool { allowsKeyInput }
    override var canBecomeMain: Bool { false }
}

/// 터미널 창(`NSPanel`) 컨트롤러. 앱 진입점이 만들어 펫과 연결한다.
///
/// 앱 진입점 사용 예:
/// ```swift
/// let terminal = TerminalWindowController(connector: HejoConnector(credentialStore: KeychainCredentialStore()))
/// terminal.onCloseRequested = { /* 펫으로 빨려 들어가는 효과 뒤 terminal.hide() */ }
/// terminal.show()
/// ```
/// 펫(E)은 `show`·`hide`·`frame`·`captureImage`와 읽기 전용 `model`(연결·대기·상태)만 쓴다.
@MainActor
final class TerminalWindowController: NSObject, NSWindowDelegate {
    /// 시안 v23 프레임 크기.
    static let preferredSize = CGSize(width: 1280, height: 800)
    static let minimumSize = CGSize(width: 1080, height: 680)

    /// 화면 상태(펫이 연결·'내 답 필요'·이륙 상태를 읽을 때 쓴다).
    let model: TerminalModel
    /// 사용자가 창의 닫기 단추를 눌렀을 때 부르는 동작. 없으면 그냥 `hide()`한다(E가 닫기 효과를 여기에 건다).
    var onCloseRequested: (() -> Void)?

    private let panel: TerminalPanel
    private var screenObserver: NSObjectProtocol?

    /// - Parameters:
    ///   - dependencies: 연결을 얻는 방법(`TerminalDependencies(connector:)`).
    ///   - frame: 처음 위치·크기. 없으면 주 화면 가운데.
    init(dependencies: TerminalDependencies, frame: CGRect? = nil) {
        model = TerminalModel(dependencies: dependencies)
        let initialFrame = frame ?? Self.defaultFrame()
        panel = TerminalPanel(
            contentRect: initialFrame, styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        super.init()
        configurePanel()
        // 터미널 닫기(T2): 닫기 요청 동작이 있으면 그것을, 없으면 그냥 숨긴다.
        model.closeHandler = { [weak self] in
            guard let self else { return }
            if let onCloseRequested = self.onCloseRequested { onCloseRequested() } else { self.hide() }
        }
        panel.contentView = makeContentView()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLevel() }
        }
        refreshLevel()
        model.start()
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

    /// 창을 보인다. 다른 앱의 포커스를 빼앗지 않는다(`makeKey`가 `true`일 때만 키 창으로 만든다).
    func show(makeKey: Bool = false) {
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
        panel.setFrame(frame, display: true, animate: animate)
        refreshLevel()
    }

    /// 지금 창 내용을 그림으로 찍는다(펫에서 펼쳐지고 빨려 들어가는 효과용). 화면 권한이 필요 없는 자기 뷰 렌더링이다.
    /// 창 크기가 0이면 `nil`.
    func captureImage() -> NSImage? {
        guard let view = panel.contentView, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: representation)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(representation)
        return image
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

    func windowDidMove(_ notification: Notification) { refreshLevel() }
    func windowDidResize(_ notification: Notification) { refreshLevel() }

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
        panel.minSize = Self.minimumSize
        panel.delegate = self
    }

    private func makeContentView() -> NSView {
        let root = TerminalRootView(model: model)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        return hosting
    }

    private static func defaultFrame() -> CGRect {
        let visible = NSScreen.main?.visibleFrame ?? CGRect(origin: .zero, size: preferredSize)
        return TerminalWindowPolicy.defaultFrame(visibleFrame: visible, preferred: preferredSize)
    }
}

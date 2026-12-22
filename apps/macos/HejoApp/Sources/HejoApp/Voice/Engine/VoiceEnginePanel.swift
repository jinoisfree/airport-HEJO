// 통화용 웹 보기를 담는 1×1 패널. WebKit은 화면 안에 보이는 창에서만 마이크를 열어 주므로
// 거의 투명한 점 하나를 모든 Space와 전체 화면 위에 둔다. 누름과 포커스는 받지 않는다.
import AppKit

class VoiceEnginePanel: NSPanel {
    static let side: CGFloat = 1
    /// 화면 모서리에서 띄우는 거리.
    static let inset: CGFloat = 4

    private let center: NotificationCenter
    private let screenFrames: () -> [CGRect]

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(
        content: NSView, center: NotificationCenter = .default,
        screenFrames: @escaping () -> [CGRect] = { NSScreen.screens.map(\.frame) }
    ) {
        self.center = center
        self.screenFrames = screenFrames
        let rect = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 0.01
        hasShadow = false
        hidesOnDeactivate = false
        canHide = false
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        setAccessibilityElement(false)
        content.frame = rect
        contentView = content
        center.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// 지금 자리가 어느 화면 안이면 그대로, 아니면 주 화면의 왼쪽 아래. 화면이 하나도 없으면 `nil`.
    static func origin(keeping frame: CGRect?, screens: [CGRect]) -> CGPoint? {
        if let frame, screens.contains(where: { $0.contains(frame) }) { return frame.origin }
        return screens.first.map { CGPoint(x: $0.minX + inset, y: $0.minY + inset) }
    }

    func show() {
        place(keeping: nil)
        orderFrontRegardless()
    }

    /// 마이크를 열 수 있는 상태인가. 다른 창에 가려졌거나 화면 밖이면 거짓이다.
    var isShowing: Bool {
        isVisible && occlusionState.contains(.visible) && screenFrames().contains { $0.contains(frame) }
    }

    @objc private func screensChanged() {
        guard isVisible else { return }
        place(keeping: frame)
        orderFrontRegardless()
    }

    private func place(keeping current: CGRect?) {
        guard let origin = Self.origin(keeping: current, screens: screenFrames()) else { return }
        setFrameOrigin(origin)
    }

    override func close() {
        center.removeObserver(self)
        contentView = nil
        super.close()
    }
}

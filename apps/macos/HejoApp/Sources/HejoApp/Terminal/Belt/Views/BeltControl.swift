// 벨트 위에 얹는 투명한 AppKit 뷰: 누르기(2배 확대), 손 모양 커서, 확대 중의 Esc·바깥 누르기, 창이 보이는지 알리기.
import AppKit
import SwiftUI

/// 벨트를 누르고 닫는 동작과 창 상태를 SwiftUI 벨트 화면에 이어 준다.
struct BeltControl: NSViewRepresentable {
    var zoomed: Bool
    /// 이 벨트의 계산(시험이 창 안의 벨트에서 장면을 읽는 데 쓴다).
    var runtime: BeltRuntime
    /// 벨트를 눌렀다(확대 상태를 뒤집는다).
    var onPress: @MainActor () -> Void
    /// 확대 중에 Esc를 눌렀거나 창 안 어디든 눌렀다(원래 크기로).
    var onDismiss: @MainActor () -> Void
    /// 창이 화면에 보이는지(앞에 나와 있고 가려지지 않음), 창이 열려 있는지(닫으면 거짓).
    var onWindowState: @MainActor (_ visible: Bool, _ shown: Bool) -> Void

    func makeNSView(context: Context) -> BeltControlView {
        let view = BeltControlView()
        update(view)
        return view
    }

    func updateNSView(_ view: BeltControlView, context: Context) { update(view) }

    static func dismantleNSView(_ view: BeltControlView, coordinator: ()) { view.tearDown() }

    private func update(_ view: BeltControlView) {
        view.onPress = onPress
        view.onDismiss = onDismiss
        view.onWindowState = onWindowState
        view.runtime = runtime
        view.zoomed = zoomed
    }
}

final class BeltControlView: NSView {
    var onPress: (@MainActor () -> Void)?
    var onDismiss: (@MainActor () -> Void)?
    var onWindowState: (@MainActor (_ visible: Bool, _ shown: Bool) -> Void)?
    weak var runtime: BeltRuntime?
    /// 확대 중이면 이 창의 누르기·Esc를 먼저 받아 닫는 데만 쓴다(아래 버튼이 눌리지 않는다).
    var zoomed = false {
        didSet { if zoomed != oldValue { updateMonitor() } }
    }

    private var monitor: Any?
    private var visibilityObservation: NSKeyValueObservation?
    private var occlusionObserver: NSObjectProtocol?
    private(set) var reportedState: (visible: Bool, shown: Bool)?

    static let escapeKeyCode: UInt16 = 53

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        // 보이는 영역을 따라가는 추적 영역(크기가 바뀌어도 다시 만들 필요가 없다). 앱이 뒤에 있어도 커서가 바뀌도록 `.activeAlways`.
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: 누르기·커서

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // 확대 중의 누르기는 감시자가 먼저 받는다. 여기 오는 것은 실제 크기 벨트를 누른 것이다.
        MainActor.assumeIsolated { onPress?() }
    }

    override func mouseUp(with event: NSEvent) {}

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }


    // MARK: 접근성: 장식이라 보조 기술에 나타나지 않는다.

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    // MARK: 확대 중 닫기(Esc·바깥 누르기)

    private func updateMonitor() {
        if zoomed, monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
                let type = event.type, windowNumber = event.windowNumber
                let keyCode = type == .keyDown ? event.keyCode : 0
                let swallow = MainActor.assumeIsolated { self?.shouldSwallow(type: type, keyCode: keyCode, windowNumber: windowNumber) ?? false }
                return swallow ? nil : event
            }
        } else if !zoomed, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// 확대 중에 이 창으로 온 누르기·Esc면 닫고 참(삼킨다)을 돌려준다. 그 밖의 이벤트는 그대로 보낸다.
    func shouldSwallow(type: NSEvent.EventType, keyCode: UInt16, windowNumber: Int) -> Bool {
        guard zoomed, let window, windowNumber == window.windowNumber else { return false }
        switch type {
        case .keyDown where keyCode == Self.escapeKeyCode:
            onDismiss?()
            return true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onDismiss?()
            return true
        default:
            return false
        }
    }

    // MARK: 창 상태

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityObservation = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window else {
            report()
            return
        }
        visibilityObservation = window.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.report() }
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.report() }
        }
        report()
    }

    /// 지금 창 상태를 알린다(바뀌었을 때만).
    func report() {
        let shown = window?.isVisible ?? false
        let visible = shown && (window?.occlusionState.contains(.visible) ?? false)
        if let reportedState, reportedState.visible == visible, reportedState.shown == shown { return }
        reportedState = (visible, shown)
        let callback = onWindowState
        // SwiftUI 갱신 도중에 상태를 바꾸지 않도록 다음 차례로 미룬다.
        DispatchQueue.main.async { MainActor.assumeIsolated { callback?(visible, shown) } }
    }

    func tearDown() {
        zoomed = false
        visibilityObservation = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
    }
}

// 창의 SwiftUI 배치를 갱신하지 않고 장면 하나의 레이어만 그린다.
import AppKit
import SwiftUI

struct SceneCanvas: NSViewRepresentable {
    typealias Paint = @MainActor (CALayer, Date, CGSize, CGFloat) -> Void
    let running: Bool
    let interval: TimeInterval?
    let paint: Paint

    init(running: Bool, interval: TimeInterval, paint: @escaping Paint) {
        self.running = running
        self.interval = interval
        self.paint = paint
    }

    init(running: Bool = true, interval: TimeInterval? = nil, frame: @escaping @MainActor (Date, CGSize) -> Canvas<EmptyView>) {
        self.running = running
        self.interval = interval
        paint = { layer, date, size, scale in
            layer.contents = Self.image(frame(date, size), size: size, scale: scale)
        }
    }

    static func image(_ content: some View, size: CGSize, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        return renderer.cgImage
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.configure(self)
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.configure(nil) }

    final class Surface: NSView {
        private var scene: SceneCanvas?
        private var link: CADisplayLink?
        private var timer: Timer?

        private var isVisible: Bool {
            window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        }

        var isClockRunning: Bool { link != nil || timer != nil }

        func configure(_ next: SceneCanvas?) {
            let clockChanged = scene?.running != next?.running || scene?.interval != next?.interval
            scene = next
            if clockChanged {
                stopClock()
                refreshClock()
            } else if isClockRunning {
                needsDisplay = true
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            let name = NSWindow.didChangeOcclusionStateNotification
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(refreshClock), name: name, object: window) }
            stopClock()
            refreshClock()
        }

        override func viewDidHide() {
            super.viewDidHide()
            refreshClock()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            refreshClock()
        }

        private func stopClock() {
            link?.invalidate()
            link = nil
            timer?.invalidate()
            timer = nil
        }

        @objc private func refreshClock() {
            guard let scene, scene.running, isVisible else {
                stopClock()
                return
            }
            guard !isClockRunning else { return }
            if let interval = scene.interval, interval >= 0.5 {
                let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            } else {
                // 뷰가 놓인 화면을 따라간다. 앱 활성 여부나 고정 프레임 수로 제한하지 않는다.
                let link = displayLink(target: self, selector: #selector(tick))
                if let interval = scene.interval {
                    let rate = Float(1 / interval)
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
                }
                self.link = link
                link.add(to: .main, forMode: .common)
            }
            needsDisplay = true
        }

        @objc private func tick() { needsDisplay = true }
        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            guard let scene, scene.running, let layer, let window, isVisible, !bounds.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            scene.paint(layer, Date(), bounds.size, window.backingScaleFactor)
            CATransaction.commit()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// 활주로 장면 화면: 시계(`TimelineView`)로 장면 계산을 한 걸음씩 돌리고 `Canvas` 하나에 그린다.
// 창이 보일 때만 돈다. 창이 보이는지는 장면 쪽(`RunwayStage`)에도 알린다(오래 보이지 않으면 쉬는 상태). 다크 모드는 저녁, 동작 줄이기는 장면 계산에 넘긴다. 너비는 칸 너비를 그대로 쓴다.
import AppKit
import SwiftUI

struct RunwaySceneView: View {
    let stage: RunwayStage
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Local private var visible = false

    /// 동작 줄이기일 때의 시계 간격(장면은 멈춰 있고 명령만 반영하면 된다).
    static let reducedInterval: Double = 0.5

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? Self.reducedInterval : nil, paused: !visible)) { timeline in
            GeometryReader { proxy in
                let scene = Self.frame(
                    stage: stage, date: timeline.date, width: proxy.size.width, visible: visible, reduceMotion: reduceMotion)
                let night = colorScheme == .dark
                Canvas { context, size in
                    Self.paint(scene: scene, in: &context, size: size, night: night)
                }
            }
        }
        .background(WindowVisibilityReader { shown in
            visible = shown
            stage.windowVisibilityChanged(shown)
        })
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 칸 바탕(시안의 저녁·낮 색)을 칠하고 장면을 그린다. 그림 쪽은 바탕을 칠하지 않는다.
    static func paint(scene: RunwayScene, in context: inout GraphicsContext, size: CGSize, night: Bool) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(RunwayPainter.background(night: night)))
        RunwayPainter.draw(scene: scene, in: &context, size: size, night: night)
    }

    /// 한 프레임: 보이면 장면을 한 걸음 돌리고 그릴 장면을 돌려준다.
    static func frame(stage: RunwayStage, date: Date, width: CGFloat, visible: Bool, reduceMotion: Bool) -> RunwayScene {
        stage.advance(to: date, width: width, visible: visible, reduceMotion: reduceMotion)
        return stage.scene
    }
}

/// 이 뷰가 놓인 창이 화면에 보이는지 알려 준다(가려짐·최소화·숨김·닫힘이면 `false`).
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onChange = onChange
    }

    final class VisibilityView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var observers: [any NSObjectProtocol] = []
        private var reported: Bool?

        /// 창에서 빠질 때(`window == nil`)도 불리므로 여기서 관찰을 정리한다.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            if let window {
                let names: [Notification.Name] = [
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                ]
                for name in names {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                        let closing = note.name == NSWindow.willCloseNotification
                        MainActor.assumeIsolated { self?.report(closing: closing) }
                    })
                }
            }
            report(closing: false)
        }

        override func viewDidHide() { super.viewDidHide(); report(closing: false) }
        override func viewDidUnhide() { super.viewDidUnhide(); report(closing: false) }

        private func report(closing: Bool) {
            let visible = !closing && !isHiddenOrHasHiddenAncestor && (window.map { $0.occlusionState.contains(.visible) && !$0.isMiniaturized } ?? false)
            guard visible != reported else { return }
            reported = visible
            // 화면을 고치는 중에 상태를 바꾸지 않도록 다음 차례로 넘긴다. 창에서 빠지며 뷰가 사라져도 마지막 알림은 전한다.
            let onChange = onChange
            DispatchQueue.main.async { onChange?(visible) }
        }
    }
}

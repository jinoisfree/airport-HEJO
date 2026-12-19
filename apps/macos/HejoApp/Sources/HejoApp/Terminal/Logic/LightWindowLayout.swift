import Foundation

/// 저장 프레임의 화면을 먼저 찾고, 화면이 사라졌을 때만 가장 가까운 화면에 임시로 맞춘다.
struct LightWindowLayout {
    static let preferredSize = CGSize(width: 420, height: 800)
    static let minimumSize = CGSize(width: 380, height: 600)

    let frame: CGRect
    let minimum: CGSize
    let visible: CGRect

    static func minimum(for mode: TerminalMode, in visible: CGRect) -> CGSize {
        mode == .full ? TerminalWindowPolicy.minimumContentSize() : TerminalWindowSizing.atMost(minimumSize, visible.size)
    }

    /// preferredScreen은 저장 위치가 없을 때 펫이나 현재 창이 있는 화면이다.
    init?(mode: TerminalMode, saved: CGRect?, preferredScreen: CGRect?, screens: [ScreenGeometry],
          fullSize: CGSize, dock: ((CGSize, CGSize) -> CGRect?)? = nil) {
        let available = screens.filter { Self.valid($0.visibleFrame) }
        guard let first = available.first else { return nil }
        let preferred = mode == .light ? Self.preferredSize : fullSize
        let requested = saved ?? (mode == .full ? dock?(preferred, TerminalWindowPolicy.minimumContentSize()) : nil)
        if let requested {
            guard Self.valid(requested) else { return nil }
            let center = CGPoint(x: requested.midX, y: requested.midY)
            visible = TerminalWindowPolicy.screen(for: requested, in: available)?.visibleFrame
                ?? PetDisplay.nearest(to: center, in: available.map { PetDisplay(frame: $0.frame, visible: $0.visibleFrame) }).visible
        } else {
            visible = available.first { $0.visibleFrame == preferredScreen }?.visibleFrame ?? first.visibleFrame
        }
        minimum = Self.minimum(for: mode, in: visible)
        let target = requested ?? TerminalWindowSizing.initialFrame(saved: nil, preferred: preferred, minimum: minimum, visibleFrame: visible)
        guard Self.valid(target) else { return nil }
        frame = PetDockGeometry.contained(target, minimum: minimum, in: visible)
    }

    private static func valid(_ rect: CGRect) -> Bool {
        !rect.isInfinite && !rect.isEmpty && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }
}

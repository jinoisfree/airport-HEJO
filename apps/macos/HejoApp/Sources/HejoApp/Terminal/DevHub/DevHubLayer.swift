import AppKit
import SwiftUI

/// 화면 밖에서는 레이어의 반복 애니메이션 자체를 제거한다.
struct DevHubLayer: NSViewRepresentable {
    var motion: OfficeMotion?
    var reduced: Bool
    var selected = false
    func makeNSView(context: Context) -> HubSurface { HubSurface() }
    func updateNSView(_ view: HubSurface, context: Context) {
        view.configure(motion, reduced, selected)
    }
}

final class HubSurface: NSView {
    private var motion: OfficeMotion?
    private var reduced = false
    private var selected = false
    private var drawn: CGSize?
    private var playing = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(self, selector: #selector(refresh), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        refresh()
    }

    func configure(_ picture: OfficeMotion?, _ still: Bool, _ picked: Bool) {
        wantsLayer = true
        if motion != picture || reduced != still || selected != picked { drawn = nil }
        motion = picture
        reduced = still
        selected = picked
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    @objc private func refresh() {
        guard let layer else { return }
        let active = window?.occlusionState.contains(.visible) == true && !visibleRect.isEmpty && !isHiddenOrHasHiddenAncestor
        guard drawn != bounds.size || playing != active else { return }
        drawn = bounds.size
        playing = active
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.sublayers = nil
        guard active else { return }
        if let motion, let atlas = OfficeAtlas.shared {
            let art = CALayer()
            art.frame = bounds
            art.contentsGravity = .resizeAspectFill
            let times = motion.durationsMilliseconds
            let frames = (0..<(reduced ? 1 : times.count)).compactMap {
                atlas.image(motion, frame: $0).cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            art.contents = frames.first
            layer.addSublayer(art)
            guard !reduced, frames.count == times.count else { return }
            let animation = CAKeyframeAnimation(keyPath: "contents")
            animation.values = frames
            let total = Double(times.reduce(0,+))
            animation.keyTimes = times.indices.map { NSNumber(value: Double(times.prefix($0).reduce(0,+)) / total) }
            animation.duration = total / 1000
            animation.calculationMode = .discrete
            animation.repeatCount = .infinity
            art.add(animation, forKey: "tower")
        } else if motion == nil {
            let r: CGFloat = selected ? 15 : 11
            let rect = bounds.insetBy(dx: 2, dy: 2)
            let length = 2 * (rect.width + rect.height - 4*r) + 2 * .pi * r
            guard length > 0 else { return }
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
            let green = NSColor(srgbRed: 31/255, green: 1, blue: 146/255, alpha: 1).cgColor
            for i in 0..<(reduced ? 1 : 10) {
                let line = CAShapeLayer()
                line.frame = bounds
                line.path = path
                line.fillColor = nil
                line.strokeColor = green
                line.lineWidth = 3
                layer.addSublayer(line)
                guard !reduced else { break }
                let span = length * 0.6 * CGFloat(10-i) / 10
                line.lineDashPattern = [NSNumber(value: Double(span)), NSNumber(value: Double(length-span))]
                line.opacity = 1 / Float(10-i)
                if i == 7 {
                    line.shadowOpacity = 0.45
                    line.shadowColor = green
                    line.shadowRadius = 3
                    line.shadowOffset = .zero
                }
                let lap = CABasicAnimation(keyPath: "lineDashPhase")
                lap.fromValue = span
                lap.toValue = span - length
                lap.duration = 3.6
                lap.repeatCount = .infinity
                line.add(lap, forKey: "lap")
            }
        }
    }
}

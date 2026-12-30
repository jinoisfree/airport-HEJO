import AppKit
import SwiftUI

/// 움직임은 합성기에 맡기고, 줄이 이미 아는 가시성과 상태가 바뀔 때만 다시 설정한다.
struct DevelopmentBlocks: NSViewRepresentable {
    let id: String
    let kind: BoardDisplayKind
    let visible: Bool
    let reduce: Bool

    func makeNSView(context: Context) -> DevelopmentBlockView { DevelopmentBlockView(frame: .zero) }

    func updateNSView(_ view: DevelopmentBlockView, context: Context) {
        view.display(id: id, kind: kind, visible: visible, reduce: reduce)
    }

    static func dismantleNSView(_ view: DevelopmentBlockView, coordinator: ()) { view.stop() }
}

final class DevelopmentBlockView: NSView {
    private let cells = (0..<4).map { _ in CALayer() }
    private let fills = (0..<4).map { _ in CALayer() }
    private var previous: (id: String, kind: BoardDisplayKind, moving: Bool)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for i in cells.indices {
            layer?.addSublayer(cells[i])
            cells[i].addSublayer(fills[i])
        }
    }

    required init?(coder: NSCoder) { nil }

    var motionCount: Int {
        (cells + fills).reduce(0) { $0 + ($1.animationKeys()?.count ?? 0) }
    }

    func stop() {
        previous = nil
        for cell in cells + fills { cell.removeAllAnimations() }
    }

    func display(id: String, kind: BoardDisplayKind, visible: Bool, reduce: Bool) {
        let moving = visible && !reduce
        if let previous, previous == (id, kind, moving) { return }
        let finish = moving && previous?.moving == true && previous?.id == id && previous?.kind != .departed
        stop()
        previous = (id, kind, moving)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let ink = NSColor(kind.boardInk).cgColor
        for i in cells.indices {
            let cell = cells[i], fill = fills[i]
            let slot = kind == .paging && i == 3
            let outline = slot || kind == .departed
            let side: CGFloat = slot ? 6.3 : 6.5
            let origin = CGPoint(x: i.isMultiple(of: 2) ? 2 : 9.7, y: i < 2 ? 9.7 : 2)
            let pivot: CGPoint = kind == .error && i == 2 ? CGPoint(x: 0, y: 1) : CGPoint(x: 0.5, y: 0.5)
            cell.anchorPoint = pivot
            cell.position = CGPoint(x: origin.x + 6.5 * pivot.x, y: origin.y + 6.5 * pivot.y)
            cell.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            cell.cornerRadius = slot ? 1.6 : 1.4
            cell.borderWidth = outline ? 1.2 : 0
            cell.borderColor = ink
            cell.opacity = kind == .arrived && i != 3 ? 0.34 : 1
            cell.transform = kind == .departed ? CATransform3DMakeScale(0.86, 0.86, 1) : CATransform3DIdentity
            fill.frame = cell.bounds
            fill.cornerRadius = cell.cornerRadius
            fill.backgroundColor = ink
            fill.opacity = outline ? 0 : 1
        }
        if kind == .error {
            cells[2].setAffineTransform(.init(rotationAngle: -.pi / 20))
            cells[3].setAffineTransform(.init(translationX: 2.1, y: 0.3).rotated(by: 27 * .pi / 180))
        }
        if kind == .boarding && !moving { cells[3].setAffineTransform(.init(translationX: 0, y: -3)) }
        guard moving else { return }
        switch kind {
        case .boarding:
            for i in 0...1 {
                animate(cells[i], "transform.scale", 2.8, [0,60,66,76,100], [1,1,1.12,0.2,0.2])
                animate(cells[i], "opacity", 2.8, [0,66,76,100], [1,1,0,0])
            }
            for i in 2...3 {
                let start = i == 2 ? 0 : 24
                let times = [start,start+14,start+18,start+22,78,90,100]
                animate(cells[i], "transform.translation.y", 2.8, times, [-8,0,-0.9,0,0,7.7,7.7], falls: [start,78])
                animate(cells[i], "opacity", 2.8, [start,start+14,100], [0,1,1], falls: [start])
            }
        case .paging:
            animate(fills[3], "opacity", 1.3, [0,50,100], [0,1,0])
        case .arrived:
            animate(cells[3], "transform.translation.y", 2, [0,40,54,66,74,82,100], [0,0,-5,0,-2,0,0])
            animate(cells[1], "transform.translation.y", 2, [0,64,69,76,100], [0,0,0.8,0,0])
        case .error:
            let times = [0,72,77,82,87,100]
            animate(cells[3], "transform.translation.x", 3.4, times, [2.1,2.1,2.7,1.7,2.4,2.1])
            animate(cells[3], "transform.translation.y", 3.4, times, [0.3,0.3,0.7,0,0.5,0.3])
            animate(cells[3], "transform.rotation.z", 3.4, times, [27.0,27,36,20,31,27].map { $0 * .pi / 180 })
        case .departed:
            if finish {
                for (index, i) in [2,3,1,0].enumerated() {
                    animate(fills[i], "opacity", 4, [0,18,26,100], [1,1,0,0], delay: 0.16 * Double(index))
                }
            }
        }
    }

    private func animate(_ layer: CALayer, _ key: String, _ seconds: Double, _ times: [Int], _ values: [Double],
                         falls: Set<Int> = [], delay: Double? = nil) {
        let track = CAKeyframeAnimation(keyPath: key)
        let lead = times[0] == 0 ? [] : [0]
        track.keyTimes = (lead + times).map { NSNumber(value: Double($0) / 100) }
        track.values = (lead.isEmpty ? [] : [values[0]]) + values
        track.timingFunctions = (lead + times).dropLast().map { t in
            if falls.contains(t) { return CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.6) }
            if seconds == 2 && (t == 40 || t == 66) { return CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.4, 1) }
            if seconds == 2 && (t == 54 || t == 74) { return CAMediaTimingFunction(controlPoints: 0.6, 0, 0.9, 0.5) }
            return seconds == 1.3 ? CAMediaTimingFunction(name: .easeInEaseOut) : CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        }
        track.duration = seconds
        if let delay {
            track.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            track.fillMode = .backwards
        } else {
            track.repeatCount = .infinity
        }
        layer.add(track, forKey: key)
    }
}

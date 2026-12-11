// 장면의 말풍선(시안의 `sayBubble`): 흰 풍선과 꼬리, 굵은 글자. 나타날 때와 사라질 때 크기(`scale`)가 바뀐다.
import SwiftUI

enum RunwayBubbleArt {
    /// 풍선 너비(시안: 글자 수 × 3.7 + 6).
    static func width(_ text: String) -> CGFloat { CGFloat(text.utf16.count) * 3.7 + 6 }

    static func record(_ bubble: RunwayBubble, into r: inout RunwayRecorder) {
        let k = CGFloat(max(0, min(1, bubble.scale)))
        guard k > 0, !bubble.text.isEmpty else { return }
        let w = width(bubble.text)
        let x = max(w / 2 + 2, bubble.anchor.x)
        r.with(RunwayRecorder.chain(RunwayRecorder.translate(x, bubble.anchor.y), RunwayRecorder.scale(k, k))) { r in
            r.fill(shape(w), 0xFFFFFF)
            r.text(
                bubble.text, x: 0, y: -3.1, size: 4.6, weight: .heavy, face: .system, color: 0x1B2130, centered: true)
        }
    }

    /// 둥근 네모와 아래 가운데의 꼬리(꼬리 끝이 원점 바로 아래).
    private static func shape(_ w: CGFloat) -> Path {
        var p = Path()
        let left = -w / 2
        p.move(to: CGPoint(x: left, y: -9.5))
        p.addLine(to: CGPoint(x: left + w, y: -9.5))
        RunwaySVGPath.addArc(&p, from: CGPoint(x: left + w, y: -9.5), to: CGPoint(x: left + w + 2, y: -7.5), rx: 2, ry: 2, rotation: 0, large: false, sweep: true)
        p.addLine(to: CGPoint(x: left + w + 2, y: -3.1))
        RunwaySVGPath.addArc(&p, from: CGPoint(x: left + w + 2, y: -3.1), to: CGPoint(x: left + w, y: -1.1), rx: 2, ry: 2, rotation: 0, large: false, sweep: true)
        var x = left + w - (w / 2 - 2)
        p.addLine(to: CGPoint(x: x, y: -1.1))
        x -= 1.6
        p.addLine(to: CGPoint(x: x, y: 0.9))
        x -= 1.6
        p.addLine(to: CGPoint(x: x, y: -1.1))
        x -= w / 2 - 1.2
        p.addLine(to: CGPoint(x: x, y: -1.1))
        RunwaySVGPath.addArc(&p, from: CGPoint(x: x, y: -1.1), to: CGPoint(x: x - 2, y: -3.1), rx: 2, ry: 2, rotation: 0, large: false, sweep: true)
        p.addLine(to: CGPoint(x: x - 2, y: -7.5))
        RunwaySVGPath.addArc(&p, from: CGPoint(x: x - 2, y: -7.5), to: CGPoint(x: x, y: -9.5), rx: 2, ry: 2, rotation: 0, large: false, sweep: true)
        p.closeSubpath()
        return p
    }
}

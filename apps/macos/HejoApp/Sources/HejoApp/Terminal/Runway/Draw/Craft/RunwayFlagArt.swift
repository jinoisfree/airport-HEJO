// 꼬리날개 끝에서 뒤로 나부끼는 띠와 주제 이름(시안의 `planeSvg` 깃발 부분).
import SwiftUI

enum RunwayFlagArt {
    /// `anchor`는 깃대 자리(기체 좌표). 이륙 중(`flying`)이면 꼬리 뒤로 길게 펄럭인다.
    static func record(_ flag: RunwayFlag, anchor: CGPoint, time t: Double, into r: inout RunwayRecorder) {
        let unfurl = CGFloat(min(1, max(0, flag.unfurl)))
        let fly = flag.flying
        let length = (fly ? 118 : 62) * unfurl
        let amplitude: CGFloat = fly ? 5.5 : 3
        let speed = fly ? 11.0 : 4.5
        let count = 16
        var top: [CGPoint] = [], bottom: [CGPoint] = [], middle: [CGPoint] = []
        top.reserveCapacity(count + 1)
        bottom.reserveCapacity(count + 1)
        middle.reserveCapacity(count + 1)
        for i in 0...count {
            let u = CGFloat(i) / CGFloat(count)
            let x = anchor.x - u * length
            let y = anchor.y + (fly ? 0 : u * u * 14) + CGFloat(sin(Double(u) * 7 - t * speed)) * amplitude * u
            top.append(CGPoint(x: x, y: y - 7))
            bottom.append(CGPoint(x: x, y: y + 7))
            middle.append(CGPoint(x: x, y: y + 3))
        }
        var ribbon = Path()
        ribbon.addLines(top + bottom.reversed())
        ribbon.closeSubpath()
        r.fill(ribbon, 0xF2B01E)
        var edge = Path()
        edge.addLines(top)
        r.stroke(edge, 0xFFD772, width: 1)
        if flag.unfurl > 0.6 {
            r.pathText(
                flag.title, points: middle.reversed(), startOffset: 6, size: fly ? 8.5 : 7, color: 0x1A1400)
        }
        r.stroke(
            .runwayLine(anchor.x, anchor.y - 10, anchor.x, anchor.y + 10), 0xDFE6F0, width: 1.4, cap: .round)
    }
}

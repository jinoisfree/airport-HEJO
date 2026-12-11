// 계단차(시안의 `stairsSvg`). 뒤판(계단·차체·바퀴)은 오르는 사람 뒤에, 난간은 그 앞에 그린다. UFO는 계단이 없다.
import SwiftUI

enum RunwayStairsArt {
    /// 계단 꼭대기(문 아래)와 바닥.
    static let topX = RunwayMetrics.planeX + 62
    static let topY = RunwayMetrics.ground - 22
    static let bottomX = RunwayMetrics.planeX + 100
    static let bottomY = RunwayMetrics.ground

    /// 문턱을 넘는 사람을 자르는 문 안쪽.
    static var doorClip: Path {
        .runwayRect(RunwayMetrics.planeX + 57.5, RunwayMetrics.ground - 36.5, 8, 14.5, r: 1)
    }

    static func isVisible(_ scene: RunwayScene) -> Bool {
        scene.plane.craft != .ufo && scene.ground.stairsAway < 1
    }

    static func back(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        guard isVisible(scene) else { return }
        let away = CGFloat(max(0, scene.ground.stairsAway))
        r.group(opacity: Double(1 - away)) { r in
            r.with(RunwayRecorder.translate(away * 150, 0)) { r in
                var frame = Path()
                frame.move(to: CGPoint(x: topX - 6, y: topY))
                frame.addLine(to: CGPoint(x: topX + 6, y: topY))
                frame.addLine(to: CGPoint(x: bottomX + 6, y: bottomY))
                frame.addLine(to: CGPoint(x: topX + 16, y: bottomY))
                frame.addLine(to: CGPoint(x: topX + 16, y: bottomY - 5))
                frame.addLine(to: CGPoint(x: topX + 2, y: bottomY - 5))
                frame.closeSubpath()
                r.fill(frame, 0xDCE3EE)
                r.fill(.runwayRect(topX + 2, bottomY - 5, bottomX + 14 - topX - 2, 5), 0x7C8BB5)
                var steps = Path()
                for i in 1..<8 {
                    let u = CGFloat(i) / 8
                    let x = topX + (bottomX - topX) * u, y = topY + (bottomY - topY) * u
                    steps.move(to: CGPoint(x: x - 4, y: y))
                    steps.addLine(to: CGPoint(x: x + 3, y: y))
                }
                r.stroke(steps, 0x9AA8BD, width: 0.9)
                r.fill(.runwayCircle(topX + 8, bottomY, 3), 0x1B1F2A)
                r.fill(.runwayCircle(bottomX + 8, bottomY, 3), 0x1B1F2A)
            }
        }
    }

    static func front(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        guard isVisible(scene) else { return }
        let away = CGFloat(max(0, scene.ground.stairsAway))
        r.group(opacity: Double(1 - away)) { r in
            r.with(RunwayRecorder.translate(away * 150, 0)) { r in
                var rail = Path()
                rail.move(to: CGPoint(x: topX - 5, y: topY - 9))
                rail.addLine(to: CGPoint(x: topX + 3, y: topY - 9))
                rail.addLine(to: CGPoint(x: bottomX + 5, y: bottomY - 9))
                r.stroke(rail, 0x2F4A8A, width: 1.6, cap: .round)
                var posts = Path.runwayLine(topX - 5, topY - 9, topX - 5, topY)
                let mx = (topX + bottomX) / 2 + 4, my = (topY + bottomY) / 2 - 9
                posts.addPath(.runwayLine(mx, my, mx, my + 9))
                posts.addPath(.runwayLine(bottomX + 5, bottomY - 9, bottomX + 5, bottomY))
                r.stroke(posts, 0x2F4A8A, width: 1.1)
            }
        }
    }
}

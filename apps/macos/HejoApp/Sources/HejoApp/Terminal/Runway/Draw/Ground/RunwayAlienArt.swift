// 외계인(시안의 `alienSvg`): 큰 머리에 까만 눈, 더듬이. 폴짝거리며 두 팔을 번갈아 흔든다.
// 빛기둥으로 올라탈 때는 몸 둘레에 빛이 감돈다.
import SwiftUI

enum RunwayAlienArt {
    private static let colors: [UInt32] = [0x7BE06B, 0x63E6C8, 0xB6F06A, 0x7BE06B]

    static func record(_ alien: RunwayAlien, time t: Double, into r: inout RunwayRecorder) {
        let i = ((alien.index % 4) + 4) % 4
        let phase = t * 6 + Double(i) * 1.3
        let b = CGFloat(abs(sin(phase)) * 2.6)
        let w = CGFloat(sin(phase))
        let sway = CGFloat(sin(t * 3 + Double(i)) * 1.2)
        let sc = alien.scale
        let c = colors[i]
        let d = RunwayColor.shade(c, -0.28)
        let x = alien.position.x, y = alien.position.y
        r.group(opacity: alien.opacity) { r in
            r.with(RunwayRecorder.chain(RunwayRecorder.translate(x + sway * sc, y - b * sc), RunwayRecorder.scale(sc, sc))) { r in
                r.fill(.runwayEllipse(-sway, b + 0.3, 3, 1), 0x000000, 0.3)
                r.stroke("M-1.2,-4.6 L-1.6,-.4 M1.2,-4.6 L1.6,-.4", d, width: 1.2, cap: .round)
                r.fill(.runwayEllipse(0, -5.6, 2, 2.6), c)
                var arms = Path.runwayLine(-1.8, -6.6, -4.4, -8.2 - w * 2.2)
                arms.addPath(.runwayLine(1.8, -6.6, 4.4, -8.2 + w * 2.2))
                r.stroke(arms, c, width: 1, cap: .round)
                r.fill(.runwayEllipse(0, -10.6, 3.3, 2.9), c)
                r.with(RunwayRecorder.rotate(-18, -1.3, -10.4)) { r in
                    r.fill(.runwayEllipse(-1.3, -10.4, 0.85, 1.25), 0x10141C)
                }
                r.with(RunwayRecorder.rotate(18, 1.3, -10.4)) { r in
                    r.fill(.runwayEllipse(1.3, -10.4, 0.85, 1.25), 0x10141C)
                }
                r.stroke("M-1,-13.2 L-1.8,-15.4 M1,-13.2 L1.8,-15.4", d, width: 0.5)
                r.fill(.runwayCircle(-1.8, -15.6, 0.6), 0xFFE27A)
                r.fill(.runwayCircle(1.8, -15.6, 0.6), 0xFFE27A)
            }
        }
        if alien.boardingGlow > 0 {
            r.fill(.runwayEllipse(x, y - 8, 4, 8), 0xC6FFF3, 0.22 * alien.boardingGlow)
        }
    }
}

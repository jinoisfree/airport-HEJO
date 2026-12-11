// 화성과 별(시안의 `sceneSvg` 화성 부분). 화성 자리는 칸 오른쪽 끝에서 잡는다. 화성에는 글자를 넣지 않는다.
import SwiftUI

enum RunwaySkyArt {
    static let marsRadius: CGFloat = 15

    /// 화성의 가운데(시안: 너비 - 74, 36).
    static func marsCenter(width: CGFloat) -> CGPoint { CGPoint(x: width - 74, y: 36) }

    /// `visibility`는 `scene.mars`(0…1).
    static func record(width: CGFloat, visibility: Double, time t: Double, into r: inout RunwayRecorder) {
        let o = min(1, max(0, visibility))
        guard o > 0 else { return }
        r.tagged(.mars) { r in
            for i in 0..<14 {
                let cx = 280 + CGFloat((i * 97) % 540)
                let cy = 8 + CGFloat((i * 37) % 58)
                r.fill(
                    .runwayCircle(cx, cy, i % 3 != 0 ? 0.6 : 0.9), 0xDFE6F0, o * (0.35 + 0.35 * sin(t * 4 + Double(i))))
            }
            let m = marsCenter(width: width)
            r.group(opacity: o) { r in
                r.with(RunwayRecorder.translate(m.x, m.y)) { r in
                    r.fill(.runwayCircle(0, 0, marsRadius + 5), 0xE0613C, 0.14)
                    r.fill(.runwayCircle(0, 0, marsRadius), 0xD9573A)
                    r.fill("M-13,-6 Q-2,-12 11,-9 Q4,-4 -12,-1 Z", 0xB8432B, 0.75)
                    r.fill("M-10,6 Q2,3 13,6 Q4,12 -6,11 Z", 0xB8432B, 0.6)
                    r.fill(.runwayCircle(5, 1, 2.2), 0xC24A30)
                    r.fill(.runwayCircle(-6, 3, 1.4), 0xC24A30)
                    r.fill("M-5,-14 Q0,-16.5 5,-14 Q0,-12.5 -5,-14 Z", 0xF4E9E2, 0.85)
                    r.stroke("M-6,-13 A15,15 0 0 1 14,5", 0xF2A07E, width: 1.2, opacity: 0.6)
                }
            }
        }
    }
}

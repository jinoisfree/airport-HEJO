// 활주로 바닥·중앙선·09/27 번호·편명 빛·가장자리 등(시안의 `sceneSvg` 바닥 부분). 오른쪽 끝의 것은 칸 너비에서 잡는다.
// 유도로 선·대기 비행기·안내 글자는 없다.
import SwiftUI

enum RunwayFloorArt {
    /// 바닥(편명 빛과 가장자리 등 포함).
    static func record(_ scene: RunwayScene, night: Bool, into r: inout RunwayRecorder) {
        let w = scene.width
        let t = scene.time
        r.fill(.runwayRect(16, 94, w - 32, 26, r: 4), night ? 0x1A2638 : 0xB9C4D4)
        var x: CGFloat = 44
        var dashes = Path()
        while x < w - 70 {
            dashes.addRect(CGRect(x: x, y: 106, width: 14, height: 2))
            x += 28
        }
        r.fill(dashes, 0xDFE6F0, 0.32)
        r.text("09", x: 26, y: 111, size: 9, weight: .regular, face: .mono, color: 0xDFE6F0, opacity: 0.5, centered: false)
        r.text("27", x: w - 40, y: 111, size: 9, weight: .regular, face: .mono, color: 0xDFE6F0, opacity: 0.5, centered: false)
        flightGlow(scene, night: night, into: &r)
        edgeLights(width: w, time: t, into: &r)
    }

    /// 바닥에 은은하게 비친 편명(흐린 글자 위에 또렷한 글자). 밝기는 `scene.flightGlow`.
    static func flightGlow(_ scene: RunwayScene, night: Bool, into r: inout RunwayRecorder) {
        guard let code = scene.flightCode, !code.isEmpty, scene.flightGlow > 0.01 else { return }
        let g = scene.flightGlow * (0.82 + 0.18 * sin(scene.time * 1.6))
        let color: UInt32 = night ? 0xFFD772 : 0x7A5A12
        let x = scene.width / 2 + 150
        r.tagged(.flightGlow) { r in
            r.group(blur: 2.4) { r in
                r.text(
                    code, x: x, y: 112.5, size: 15, weight: .bold, face: .mono, color: color, opacity: 0.42 * g,
                    centered: true, tracking: 7)
            }
            r.text(
                code, x: x, y: 112.5, size: 15, weight: .bold, face: .mono, color: color, opacity: 0.3 * g,
                centered: true, tracking: 7)
        }
    }

    /// 가장자리 등의 밝기: 왼쪽에서 오른쪽으로 차례로 깜박인다(`index`는 왼쪽부터의 차례).
    static func edgeBrightness(index: Int, time t: Double) -> Double {
        0.25 + 0.75 * pow(max(0, sin(t * 3.2 - Double(index) * 0.55)), 3)
    }

    static func edgeLights(width w: CGFloat, time t: Double, into r: inout RunwayRecorder) {
        var x: CGFloat = 24
        var i = 0
        while x < w - 20 {
            let b = edgeBrightness(index: i, time: t)
            for y in [CGFloat(122.5), 92.5] {
                r.fill(.runwayCircle(x, y, 1.3), 0xF2B01E, b)
                r.fill(.runwayCircle(x, y, 3.2), 0xF2B01E, b * 0.18)
            }
            x += 24
            i += 1
        }
    }
}

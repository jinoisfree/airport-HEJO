// 금빛 머리 무술가. 시안의 `fighter()`를 옮겼다: 위로 솟은 금빛 머리, 소매 없는 주황 도복, 파란 속옷·허리띠·손목 보호대·장화,
// 몸 둘레에 피어오르는 금빛 기운과 위로 떠오르는 불티.
import Foundation
import SwiftUI

enum FighterPainter {
    static func draw(_ p: BeltFigure, time t: Double?, into s: inout BeltSketch) {
        let GI: UInt32 = 0xF28A1E, GID: UInt32 = 0xC8650F, GIL: UInt32 = 0xFFB25A, UN: UInt32 = 0x2459C0, UND: UInt32 = 0x1A418F
        let SASH: UInt32 = 0x2459C0, SASHD: UInt32 = 0x1A418F, BAND: UInt32 = 0x2459C0, BOOT: UInt32 = 0x2459C0, BOOTD: UInt32 = 0x1A418F
        let TRIM: UInt32 = 0xF0C04A
        let skin = p.skin, skinD = BeltColor.shade(skin, -0.17), skinL = BeltColor.shade(skin, 0.14)
        let HAIR: UInt32 = 0xFFDC3F, HAIRD: UInt32 = 0xE9A81C, HAIRG: UInt32 = 0xFFF6B0
        let moving = p.moving, run = p.running, tt = t ?? p.phase * 9
        let sw: CGFloat = moving && t != nil ? CGFloat(sin(t! * (run ? 11.5 : 5.6) + p.phase * 6.28)) : (moving ? 0.82 : 0)
        let stride: CGFloat = run ? 2.9 : 1.4, lift: CGFloat = run ? 2.1 : 0.65
        let bob: CGFloat = moving ? -abs(sw) * (run ? 0.6 : 0.22) : CGFloat(sin(tt * 2.2)) * 0.12
        let lean: CGFloat = run ? 14 : moving ? 4 : 0
        func sn(_ x: Double) -> CGFloat { CGFloat(sin(x)) }

        s.ellipse(-0.2, 0.35, 3.6, 1.2, 0x000000, opacity: 0.34)
        // 기운: 은은한 빛무리 위로 불꽃 혀가 번갈아 솟고, 작은 불티가 위로 떠오른다.
        for i in 0..<4 {
            let fi = CGFloat(i)
            s.ellipse(0, -8, 3 + fi * 1.05, 8.2 + fi * 0.95, BeltColor.hsl(44 + Double(i) * 5 + sin(tt * 2 + Double(i)) * 6, 1, 0.64), opacity: 0.085)
        }
        for i in 0..<7 {
            let d = Double(i), fi = CGFloat(i)
            let x = -4.4 + fi * 1.45, h = 7.5 + 3.2 * sn(tt * 5.5 + d * 1.9) + CGFloat(i % 2) * 2.2
            let wv = 1.15 + 0.25 * sn(tt * 7 + d), y0 = -1.5 - CGFloat(i % 3) * 0.8, bend = sn(tt * 4 + d * 2.3) * 1.1 - 1.2
            s.fill(BeltColor.hsl(42 + d * 3, 1, i % 2 == 1 ? 0.8 : 0.66), opacity: i % 2 == 1 ? 0.13 : 0.17) {
                $0.M(x - wv, y0); $0.Q(x - wv * 1.1, y0 - h * 0.55, x + bend, y0 - h); $0.Q(x + wv * 1.1, y0 - h * 0.5, x + wv, y0); $0.Z()
            }
        }
        for i in 0..<6 {
            let d = Double(i)
            var u = (tt * 0.9 + d * 0.37 + p.phase).truncatingRemainder(dividingBy: 1)
            if u < 0 { u += 1 }
            s.circle(
                -4.5 + CGFloat(i) * 1.8 + sn(tt * 3 + d) * 0.6, -3 - CGFloat(u) * 14, CGFloat(0.28 * (1 - u) + 0.08),
                i % 2 == 1 ? 0xFFFBE0 : 0xFFE27A, opacity: 0.85 * (1 - u))
        }
        let g = s.push(SVG.chain(SVG.translate(0, bob), SVG.rotate(lean, 0, -5)))
        // 다리: 통 넓은 바지가 장화 위에서 모인다. 달릴 때 무릎을 높이 든다.
        let fA = CGPoint(x: 0.7 + sw * stride, y: -max(0, -sw) * lift), fB = CGPoint(x: -0.6 - sw * stride, y: -max(0, sw) * lift)
        func leg(_ hx: CGFloat, _ f: CGPoint, _ c: UInt32, _ cb: UInt32) {
            let kx = hx * 0.4 + f.x * 0.6 + (run ? 1.15 : 0.4), ky = -3.6 + f.y * 0.55 - (run ? 0.5 : 0), ax = f.x, ay = f.y - 2.05
            s.seg(hx, -6.9, kx, ky, 2.1, 1.85, c)
            s.seg(kx, ky, ax + 0.05, ay + 0.2, 1.85, 1.6, c)
            s.seg(ax, ay + 0.25, ax + 0.05, f.y - 0.55, 1.2, 1.1, cb)
            s.fill(cb) {
                $0.M(ax - 0.55, f.y - 0.8); $0.L(ax + 0.7, f.y - 0.85); $0.L(ax + 1.95, f.y - 0.25)
                $0.Q(ax + 2.05, f.y + 0.1, ax + 1.5, f.y + 0.1); $0.L(ax - 0.55, f.y + 0.05); $0.Z()
            }
            s.stroke(TRIM, width: 0.42, cap: .round) { $0.M(ax - 0.62, ay + 0.35); $0.L(ax + 0.7, ay + 0.3) }
            s.stroke(0xD8452F, width: 0.2) { $0.M(ax + 0.15, f.y - 0.7); $0.L(ax + 1.5, f.y - 0.2) }
        }
        leg(-0.6, fB, GID, BOOTD)
        leg(0.65, fA, GI, BOOT)
        let tied = p.tied
        func armPose(_ front: Bool) -> (e: CGPoint, h: CGPoint) {
            if tied {
                return front ? (CGPoint(x: 2.3, y: -9.3), CGPoint(x: 1.95, y: -7.5)) : (CGPoint(x: -2.2, y: -9.3), CGPoint(x: -1.9, y: -7.5))
            }
            if run {
                return front
                    ? (CGPoint(x: 2.2 - sw * 0.9, y: -8.9), CGPoint(x: 3.5 - sw * 1.9, y: -10.1 + abs(sw) * 0.4))
                    : (CGPoint(x: -2.5 + sw * 0.9, y: -8.8), CGPoint(x: -3.3 + sw * 1.9, y: -7.3 - sw * 0.6))
            }
            if moving {
                return front
                    ? (CGPoint(x: 2.3 - sw * 0.3, y: -8.9), CGPoint(x: 2.6 - sw * 0.9, y: -7))
                    : (CGPoint(x: -2.2 + sw * 0.3, y: -8.9), CGPoint(x: -2.3 + sw * 0.9, y: -7))
            }
            // 서 있을 때는 주먹을 허리춤에 쥔다.
            return front ? (CGPoint(x: 2.6, y: -9.2), CGPoint(x: 2.2, y: -7.6)) : (CGPoint(x: -2.5, y: -9.2), CGPoint(x: -2.1, y: -7.6))
        }
        // 팔: 맨팔에 근육 결, 손목 보호대와 주먹.
        func arm(_ front: Bool) {
            let (e, h) = armPose(front)
            let sx: CGFloat = front ? 1.75 : -1.6, c = front ? skin : skinD
            let wx = e.x + (h.x - e.x) * 0.68, wy = e.y + (h.y - e.y) * 0.68
            s.seg(sx, -11, e.x, e.y, 1.5, 1.25, c)
            s.seg(e.x, e.y, h.x, h.y, 1.2, 0.95, c)
            if front {
                s.stroke(skinL, width: 0.28, cap: .round, opacity: 0.8) {
                    $0.M(sx + 0.25, -10.6); $0.Q((sx + e.x) / 2 + 0.45, (-11 + e.y) / 2, e.x + 0.2, e.y - 0.3)
                }
            }
            s.seg(wx, wy, h.x - (h.x - e.x) * 0.08, h.y - (h.y - e.y) * 0.08, 1.18, 1.08, BAND)
            s.circle(h.x, h.y, 0.68, c)
            s.stroke(BeltColor.shade(c, -0.22), width: 0.14) { $0.M(h.x - 0.3, h.y - 0.1); $0.h(0.62) }
            s.circle(sx, -11.05, 0.78, front ? UN : UND)
        }
        arm(false)
        // 허리띠 끝: 달리면 뒤로 길게 날린다.
        let fl: CGFloat = run ? 1.1 : moving ? 0.6 : 0.25, wv2 = sn(tt * 9 + p.phase * 6) * 0.5
        s.fill(SASHD) {
            $0.M(-1.3, -7.1); $0.Q(-2.4 - fl, -7.6 + wv2, -2.9 - fl * 1.5, -6.2 + wv2 * 1.4); $0.L(-2.5 - fl * 1.4, -5.6 + wv2 * 1.2)
            $0.Q(-2 - fl, -6.7 + wv2, -1.2, -6.5); $0.Z()
        }
        s.fill(SASH) {
            $0.M(-1.3, -6.9); $0.Q(-2.2 - fl * 0.8, -6.4 - wv2, -2.6 - fl * 1.1, -4.9 - wv2); $0.L(-2.1 - fl, -4.6 - wv2)
            $0.Q(-1.7 - fl * 0.6, -5.9 - wv2, -1.1, -6.3); $0.Z()
        }
        // 몸통: 어깨가 넓은 소매 없는 도복. 깊게 파인 깃 사이로 남색 속옷이 보이고, 등 쪽은 어둡게, 가슴에 밝은 결.
        s.fill(GI) {
            $0.M(-1.95, -11.2); $0.Q(-1.6, -12, -0.5, -12.05); $0.L(1.1, -12.1); $0.Q(2.15, -12, 2.3, -11.2); $0.L(2, -6.8); $0.L(-1.75, -6.7); $0.Z()
        }
        s.fill(GID) { $0.M(-1.95, -11.2); $0.Q(-1.6, -12, -0.5, -12.05); $0.L(-0.45, -6.75); $0.L(-1.75, -6.7); $0.Z() }
        s.fill(UN) { $0.M(-0.35, -12.05); $0.L(0.75, -9.3); $0.L(1.75, -12.08); $0.Z() }
        s.stroke(GIL, width: 0.28, cap: .round) { $0.M(-0.35, -12.05); $0.L(0.75, -9.3) }
        s.stroke(GID, width: 0.28, cap: .round) { $0.M(1.75, -12.08); $0.L(0.75, -9.3) }
        s.stroke(GIL, width: 0.3, cap: .round, opacity: 0.7) { $0.M(1.35, -10.6); $0.Q(2.15, -9.6, 1.95, -7.9) }
        s.fill(SASH) { $0.M(-1.8, -7.55); $0.L(2.05, -7.7); $0.L(2, -6.75); $0.L(-1.75, -6.65); $0.Z() }
        s.fill(SASHD) { $0.M(-1.8, -7.55); $0.L(-0.45, -7.6); $0.L(-0.45, -6.7); $0.L(-1.75, -6.65); $0.Z() }
        s.rect(0.55, -7.85, 0.95, 1.25, rx: 0.25, SASH)
        s.strokeRect(0.55, -7.85, 0.95, 1.25, rx: 0.25, SASHD, width: 0.14)
        arm(true)
        if tied {
            s.stroke(0xE2BF7E, width: 0.42, cap: .round) {
                $0.M(-2.9, -10.3); $0.L(3, -10.45); $0.M(-2.95, -9.6); $0.L(3.05, -9.75); $0.M(-2.95, -8.9); $0.L(3.05, -9.05)
            }
            s.stroke(0xA9823F, width: 0.16) { $0.M(-2.9, -9.95); $0.L(3, -10.1); $0.M(-2.95, -9.25); $0.L(3.05, -9.4) }
            s.circle(-2.75, -9.6, 0.42, 0xC99F58)
        }
        // 머리: 굳게 다문 얼굴(눈썹·눈·귀)과 위로 솟은 금빛 머리 갈래. 갈래 끝이 바람에 흔들린다.
        let hx: CGFloat = 0.5, hy: CGFloat = -13.6
        s.fill(skinD) { $0.M(0, -11.9); $0.L(0.15, -12.9); $0.H(1.05); $0.L(1.15, -11.9); $0.Z() }
        s.ellipse(hx, hy, 1.28, 1.42, skin)
        s.ellipse(hx - 0.75, hy + 0.15, 0.3, 0.42, skinD)
        s.stroke(0x2A2F3D, width: 0.22, cap: .round) { $0.M(hx + 0.25, hy - 0.32); $0.L(hx + 1.1, hy - 0.12) }
        s.ellipse(hx + 0.72, hy + 0.17, 0.22, 0.17, 0x1E8F86)
        s.stroke(BeltColor.shade(skin, -0.35), width: 0.14, cap: .round) { $0.M(hx + 0.55, hy + 0.82); $0.h(0.5) }
        let sway = sn(tt * (run ? 10 : 3.5) + p.phase * 6) * (run ? 0.55 : 0.25) - (run ? 0.9 : moving ? 0.35 : 0)
        let spikes: [(CGFloat, CGFloat, CGFloat, CGFloat, Bool)] = [
            (-1.3, 0.35, -2.5, -1.2, false), (-1.2, -0.55, -2.5, -3.1, true), (-0.75, -1.2, -1.5, -4.6, false),
            (-0.1, -1.42, -0.15, -5.4, true), (0.5, -1.25, 1.05, -4.5, false), (1.0, -0.7, 1.95, -2.9, true),
        ]
        s.fill(HAIRD) {
            $0.M(hx + 1.25, hy - 0.3); $0.Q(hx + 1.1, hy - 1.55, hx, hy - 1.5); $0.Q(hx - 1.4, hy - 1.5, hx - 1.35, hy + 0.7)
            $0.Q(hx - 0.8, hy + 0.2, hx - 0.55, hy - 0.45); $0.Q(hx + 0.4, hy - 0.95, hx + 1.25, hy - 0.3); $0.Z()
        }
        for (i, spike) in spikes.enumerated() {
            let (bx, by, tx, ty, lit) = spike
            let k = 1 + 0.06 * sn(tt * 8 + Double(i) * 1.7)
            let ex = hx + tx * k + sway * (abs(ty) / 4.6), ey = hy + ty * k
            let nx = -(ty - by), ny = tx - bx
            var len = (nx * nx + ny * ny).squareRoot()
            if len == 0 { len = 1 }
            let w: CGFloat = 0.82, ux = nx / len, uy = ny / len
            s.fill(lit ? HAIR : HAIRD) {
                $0.M(hx + bx - ux * w, hy + by - uy * w)
                $0.Q(hx + (bx + tx) / 2 - ux * w * 1.25, hy + (by + ty) / 2 - uy * w * 1.25, ex, ey)
                $0.Q(hx + (bx + tx) / 2 + ux * w * 0.9, hy + (by + ty) / 2 + uy * w * 0.9, hx + bx + ux * w, hy + by + uy * w)
                $0.Z()
            }
            if lit {
                s.stroke(HAIRG, width: 0.18, cap: .round, opacity: 0.8) {
                    $0.M(hx + bx, hy + by); $0.L(hx + (bx + ex - hx) / 2, hy + (by + ey - hy) / 2)
                }
            }
        }
        s.fill(HAIR) {
            $0.M(hx + 0.1, hy - 1.2); $0.Q(hx + 0.9, hy - 1.3, hx + 1.5 + sway * 0.2, hy - 0.2); $0.Q(hx + 0.85, hy - 0.75, hx + 0.35, hy - 0.7); $0.Z()
        }
        s.pop(g)
    }
}

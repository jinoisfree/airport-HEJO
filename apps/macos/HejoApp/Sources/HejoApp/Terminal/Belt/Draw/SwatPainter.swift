// 경찰특공대 그림. 시안의 `swat()`(굽은 어깨형, 방패)와 `swat2()`·`BUILDS`(둥근·호리호리·어깨 벌어진 체형)를 옮겼다.
import Foundation
import SwiftUI

enum SwatPainter {
    /// 시안의 `swat(p, t)`: 어깨와 윗팔이 크고 등이 굽은 남색 대원. `classicShield`면 방패와 POLICE 글자.
    static func drawClassic(_ p: BeltFigure, time t: Double?, into s: inout BeltSketch) {
        let body: UInt32 = 0x51648A, bodyD: UInt32 = 0x3E4F72, bodyL: UInt32 = 0x7286AD, K: UInt32 = 0x11141C
        let pouch: UInt32 = 0x6679A0, skin = p.skin
        let moving = p.moving, run = p.running
        let sw: CGFloat = moving && t != nil ? CGFloat(sin(t! * (run ? 10 : 5) + p.phase * 6.28)) : (moving ? 0.7 : 0)
        let stride: CGFloat = run ? 2 : 1.1, lift: CGFloat = run ? 1.3 : 0.5
        let bob: CGFloat = moving ? -abs(sw) * (run ? 0.45 : 0.2) : 0
        let shield = p.prop == .shield
        // 참고 그림의 키와 너비 비율에 맞춘다.
        let outer = s.push(SVG.scale(0.76, 1.06))
        s.ellipse(0, 0.4, 5.4, 1.5, 0x000000, opacity: 0.36)
        if shield {
            // 방패: 몸 옆 뒤쪽에 세운 큰 판(창, 손잡이, 둘레 못).
            s.fill(0xB3BDCB) { $0.M(3, -14.2); $0.Q(6, -14.9, 8.7, -13.9); $0.L(8.8, -0.3); $0.Q(6, -1, 3, -0.5); $0.Z() }
            s.fill(0x8C97A9) { $0.M(8.1, -14.1); $0.L(8.7, -13.9); $0.L(8.8, -0.3); $0.L(8.2, -0.45); $0.Z() }
            s.rect(5, -12.7, 2.9, 1.1, rx: 0.25, 0x8A95A8)
            s.rect(5.35, -12.45, 2.2, 0.6, rx: 0.15, 0xF1F4F9)
            for i in 0..<7 {
                let fi = CGFloat(i)
                s.circle(8.45, -13.2 + fi * 2, 0.13, 0x7C8799)
                s.circle(3.6 + fi * 0.75, -14.25 - CGFloat(sin(Double(i) / 6 * 3.14)) * 0.3, 0.13, 0x7C8799)
            }
        }
        let inner = s.push(run ? SVG.chain(SVG.translate(0, bob), SVG.rotate(7, 0, -5)) : SVG.translate(0, bob))
        // 다리: 벌려 선 굵은 허벅지가 발목으로 가늘어진다.
        func leg(_ side: CGFloat, _ f: CGPoint, _ col: UInt32) {
            let hx = side * 1.55, kx = side * 1.75 + f.x * 0.5, ky = -3.3 + f.y * 0.4, ax = side * 1.85 + f.x, ay = f.y - 1.7, fy = f.y
            s.seg(hx, -6.2, kx, ky, 2, 1.6, col)
            s.seg(kx, ky, ax, ay, 1.5, 0.95, col)
            s.rect((hx + kx) / 2 + side * 0.55 - 0.6, -5.6, 0.95, 1.3, rx: 0.3, pouch)
            s.stroke(K, width: 0.45) { $0.M(kx - 0.85, ky - 0.15); $0.H(kx + 0.85) }
            s.ellipse(kx + side * 0.15, ky - 0.1, 0.7, 0.65, K)
            s.seg(ax, ay, ax, fy - 0.45, 0.95, 0.9, K)
            s.fill(K) {
                $0.M(ax - 0.55, fy - 0.75); $0.L(ax + side * 1.55, fy - 0.55); $0.Q(ax + side * 1.9, fy, ax + side * 1.4, fy)
                $0.L(ax - side * 0.55, fy); $0.Z()
            }
            s.stroke(0xDDE3EE, width: 0.1) {
                for dy in [0.3, 0.65, 1] as [CGFloat] { $0.M(ax - 0.3, ay + dy); $0.h(0.6) }
            }
        }
        leg(-1, CGPoint(x: -sw * stride, y: -max(0, sw) * lift), bodyD)
        leg(1, CGPoint(x: sw * stride, y: -max(0, -sw) * lift), body)
        s.fill(bodyD) { $0.M(-2.9, -6.9); $0.Q(0, -5.3, 2.9, -6.9); $0.L(2.6, -5.5); $0.Q(0, -4.6, -2.6, -5.5); $0.Z() }
        // 팔: 큰 윗팔과 어깨 덧댐, 윗팔 띠, 길게 내린 손.
        func arm(_ side: CGFloat, _ col: UInt32, _ hand: CGPoint?) {
            let sx = side * 4.15, ex = side * 4.75 - side * sw * 0.25, ey: CGFloat = -7.6
            let hx = hand?.x ?? side * 4.45 - sw * side * 0.5, hy = hand?.y ?? -4.5
            s.seg(sx, -10.7, ex, ey, 2, 1.6, col)
            s.seg(ex, ey, hx, hy, 1.45, 1.05, col)
            s.ellipse(sx + side * 0.35, -10.6, 0.7, 1, bodyL)
            s.stroke(K, width: 0.55) { $0.M(ex - 0.9, ey - 0.8); $0.Q(ex, ey - 0.45, ex + 0.9, ey - 0.8) }
            s.circle(hx, hy + 0.45, 0.75, skin)
        }
        // 곤봉: 왼손에 비스듬히 든 검은 막대와 옆 손잡이.
        let lh = CGPoint(x: -4.45 + sw * 0.5, y: -4.5)
        arm(-1, bodyD, lh)
        s.stroke(K, width: 0.55, cap: .round) { $0.M(lh.x - 1.5, lh.y - 0.1); $0.L(lh.x + 4.4, lh.y + 1.75) }
        s.stroke(K, width: 0.45, cap: .round) { $0.M(lh.x + 0.2, lh.y + 0.5); $0.l(-0.35, 1.3) }
        s.circle(lh.x, lh.y + 0.45, 0.75, skin)
        // 몸통: 둥글게 굽은 큰 윗몸, 검은 조끼, 가슴 띠, 주머니 셋.
        s.fill(body) {
            $0.M(-2.9, -6.1); $0.Q(-4.9, -8.6, -4.5, -11); $0.Q(-3.8, -13.5, 0, -13.6); $0.Q(3.8, -13.5, 4.5, -11)
            $0.Q(4.9, -8.6, 2.9, -6.1); $0.Q(0, -5.4, -2.9, -6.1); $0.Z()
        }
        s.fill(K) { $0.M(-2.7, -12.9); $0.Q(0, -13.9, 2.7, -12.9); $0.L(3.15, -6.75); $0.Q(0, -6, -3.15, -6.75); $0.Z() }
        if shield {
            s.fill(0x1B2030) { $0.M(-2.3, -10.6); $0.Q(0, -10.95, 2.6, -10.7); $0.L(2.7, -9.3); $0.Q(0, -9.5, -2.35, -9.2); $0.Z() }
            let at = p.flip ? SVG.chain(SVG.translate(0.15, -9.62), SVG.scale(-1, 1)) : SVG.translate(0.15, -9.62)
            s.text("POLICE", size: 1.05, font: .helveticaBold, at: at, 0xFFFFFF)
        } else {
            s.fill(bodyL) { $0.M(-3, -10.6); $0.Q(0, -11.1, 3, -10.6); $0.L(3.1, -9.2); $0.Q(0, -9.7, -3.1, -9.2); $0.Z() }
        }
        for x in [-2.55, -0.8, 0.95] as [CGFloat] {
            s.rect(x, -8.7, 1.6, 1.9, rx: 0.45, pouch)
            s.circle(x + 0.8, -8.3, 0.12, K)
        }
        arm(1, body, shield ? CGPoint(x: 5.6, y: -8.2) : nil)
        // 머리: 어깨 사이로 숙인 머리. 격자무늬 검은 헬멧, 검은 보안경, 턱을 가린 검은 복면.
        let hx: CGFloat = 0.55, hy: CGFloat = -12.6
        s.ellipse(hx, hy + 0.9, 1.35, 1.45, skin)
        s.fill(K) {
            $0.M(hx - 1.3, hy + 1.2); $0.Q(hx, hy + 0.75, hx + 1.3, hy + 1.2); $0.Q(hx + 1.1, hy + 2.9, hx, hy + 3)
            $0.Q(hx - 1.1, hy + 2.9, hx - 1.3, hy + 1.2); $0.Z()
        }
        s.fill(0x05070C) {
            $0.M(hx - 0.95, hy + 0.25); $0.Q(hx, hy + 0.05, hx + 1.3, hy + 0.3); $0.L(hx + 1.1, hy + 1); $0.Q(hx, hy + 0.8, hx - 0.8, hy + 1); $0.Z()
        }
        s.fill(K) {
            $0.M(hx - 1.75, hy + 0.35); $0.Q(hx - 1.9, hy - 1.75, hx, hy - 1.8); $0.Q(hx + 1.9, hy - 1.75, hx + 1.75, hy + 0.35)
            $0.Q(hx, hy - 0.15, hx - 1.75, hy + 0.35); $0.Z()
        }
        s.stroke(0x4A5470, width: 0.11) {
            $0.M(hx - 1.6, hy - 0.45); $0.Q(hx, hy - 0.9, hx + 1.6, hy - 0.45)
            $0.M(hx - 1.35, hy - 1.15); $0.Q(hx, hy - 1.5, hx + 1.35, hy - 1.15)
            $0.M(hx - 0.9, hy - 1.6); $0.V(hy)
            $0.M(hx, hy - 1.8); $0.V(hy - 0.15)
            $0.M(hx + 0.9, hy - 1.6); $0.V(hy)
        }
        s.pop(inner)
        s.pop(outer)
    }

    /// 시안의 `BUILDS`.
    private struct Build {
        let top, sh, bulge, waist, hip, arm, thigh, hr, v1, v2, foot: CGFloat
    }

    private static func build(_ b: SwatBuild) -> Build {
        switch b {
        case .round:
            Build(top: -9.1, sh: 3.2, bulge: 4.6, waist: 2.5, hip: -4.5, arm: 1.9, thigh: 1.15, hr: 1.6, v1: 1.75, v2: 2.75, foot: 0.8)
        case .slim:
            Build(top: -12.9, sh: 2.15, bulge: 2.1, waist: 1.8, hip: -8, arm: 0.95, thigh: 1.05, hr: 1.35, v1: 1.4, v2: 1.75, foot: 0.75)
        default:
            Build(top: -11.5, sh: 4.1, bulge: 3.5, waist: 1.9, hip: -6.2, arm: 2.3, thigh: 1.9, hr: 1.4, v1: 1.65, v2: 2.3, foot: 1.6)
        }
    }

    /// 시안의 `swat2(p, t)`: 정면 모습의 다른 체형 셋. 검은 옷, 걷어 올린 소매와 맨팔, 조끼, 수갑, 곤봉.
    static func drawBuild(_ p: BeltFigure, build kind: SwatBuild, time t: Double?, into s: inout BeltSketch) {
        let B = build(kind), round = kind == .round, slim = kind == .slim, buff = kind == .buff
        let C: UInt32 = 0x3F4352, CD: UInt32 = 0x2F323F, V: UInt32 = 0x1B1D26, VL: UInt32 = 0x555A6B, K: UInt32 = 0x12141B
        let CUFF: UInt32 = 0x8A8F9C, skin = p.skin, skinD = BeltColor.shade(skin, -0.18)
        let moving = p.moving, run = p.running
        let sw: CGFloat = moving && t != nil ? CGFloat(sin(t! * (run ? 10.5 : 5.2) + p.phase * 6.28)) : (moving ? 0.7 : 0)
        let lift: CGFloat = run ? 1.5 : 0.55, bob: CGFloat = moving ? -abs(sw) * (run ? 0.45 : 0.2) : 0
        let mid = (B.top + B.hip) / 2 + 0.5, wide = max(B.sh, B.bulge)
        s.ellipse(0, 0.35, wide + 1.3, 1.15, 0x000000, opacity: 0.36)
        let g = s.push(run ? SVG.chain(SVG.translate(0, bob), SVG.rotate(6, 0, -5)) : SVG.translate(0, bob))
        // 다리: 몸 아래에서 시작해 발목으로 가늘어지고 발은 작다. 어깨 벌어진 체형만 허벅지가 굵고 발을 벌린다.
        func leg(_ side: CGFloat, _ up: CGFloat, _ col: UInt32) {
            let hx = side * B.waist * 0.42, fx = side * B.foot, fy = -up - 0.4
            let kx = (hx + fx) / 2 + side * (buff ? 0.5 : 0.05), ky = (B.hip + fy) / 2 + (buff ? -0.3 : 0.2)
            s.seg(hx, B.hip + 0.1, kx, ky, B.thigh * 1.3, B.thigh * 0.8, col)
            s.seg(kx, ky, fx, fy, B.thigh * 0.8, 0.42, col)
            s.fill(K) { $0.M(fx - 0.35, fy + 0.1); $0.L(fx + side * 0.95, fy + 0.4); $0.L(fx - side * 0.35, fy + 0.45); $0.Z() }
        }
        leg(-1, max(0, sw) * lift, CD)
        leg(1, max(0, -sw) * lift, C)
        // 팔: 몸 바깥에 곧게 늘어뜨린다. 둥근 어깨와 짧은 소매(회색 접단), 그 아래는 굵은 맨팔과 주먹.
        func armHand(_ side: CGFloat, _ swing: CGFloat) -> CGPoint {
            let ax = side * (wide + B.arm * 0.28)
            return CGPoint(x: ax - side * (round ? 0.5 : 0.15), y: B.hip + (slim ? 1.2 : 1) + swing)
        }
        func arm(_ side: CGFloat, _ swing: CGFloat) {
            let ax = side * (wide + B.arm * 0.28), sy = B.top + 1.3, cy = B.top + (slim ? 4.4 : 3.5)
            let hand = armHand(side, swing), hx = hand.x, hy = hand.y
            let c = side < 0 ? skinD : skin, cl = side < 0 ? CD : C
            let mx = (ax + hx) / 2 + side * B.arm * 0.12, my = (cy + hy) / 2
            s.seg(ax, cy, mx, my, B.arm * 1.08, B.arm * 0.95, c)
            s.seg(mx, my, hx, hy, B.arm * 0.95, B.arm * 0.62, c)
            s.ellipse(hx, hy + 0.3, max(0.5, B.arm * 0.4), max(0.55, B.arm * 0.45), c)
            s.seg(side * (B.sh - 0.2), sy, ax, cy - 0.2, B.arm * 1.5, B.arm * 1.22, cl)
            s.rect(ax - B.arm * 0.68, cy - 0.35, B.arm * 1.36, 0.62, rx: 0.3, CUFF)
        }
        // 몸통: 체형마다 다른 윤곽(둥근 배 · 좁고 곧은 몸 · 어깨에서 허리로 좁아지는 몸).
        let rb: CGFloat = round ? 0.9 : 0, rm: CGFloat = round ? 0.6 : 0
        s.fill(C) {
            $0.M(-B.sh * 0.75, B.top); $0.Q(-B.sh - 0.5, B.top + 0.1, -B.sh - 0.1, B.top + 1.7)
            $0.Q(-B.bulge - rb, mid + rm, -B.waist, B.hip); $0.Q(0, B.hip + 0.8, B.waist, B.hip)
            $0.Q(B.bulge + rb, mid + rm, B.sh + 0.1, B.top + 1.7); $0.Q(B.sh + 0.5, B.top + 0.1, B.sh * 0.75, B.top); $0.Z()
        }
        arm(-1, sw * 0.5)
        arm(1, -sw * 0.5)
        // 조끼: 어깨끈 달린 윗판(둥근 표식)과 주머니 칸이 있는 큰 아랫판(옆 고리), 허리띠 쇠, 수갑.
        let u0 = B.top + 0.15, l0 = mid - 0.1, l1 = B.hip - (round ? 0.35 : 0.15)
        s.fill(V) {
            $0.M(-B.v1, u0 - 0.5); $0.h(0.85); $0.v(0.9); $0.H(B.v1 - 0.85); $0.v(-0.9); $0.h(0.85)
            $0.L(B.v1 + 0.1, l0 + 0.3); $0.H(-B.v1 - 0.1); $0.Z()
        }
        s.stroke(VL, width: 0.2) { $0.M(-B.v1 + 0.12, u0 - 0.2); $0.h(0.6); $0.M(B.v1 - 0.72, u0 - 0.2); $0.h(0.6) }
        s.circle(0, (u0 + l0) / 2 + 0.45, 0.55, VL)
        s.circle(0, (u0 + l0) / 2 + 0.45, 0.3, V)
        s.rect(-B.v2, l0, B.v2 * 2, l1 - l0, rx: 0.45, V)
        s.rect(-B.v2 * 0.45, l0 - 0.3, 0.4, 0.5, VL)
        s.rect(B.v2 * 0.45 - 0.4, l0 - 0.3, 0.4, 0.5, VL)
        s.stroke(VL, width: 0.15) {
            $0.M(-B.v2 + 0.25, l0 + (l1 - l0) * 0.36); $0.H(B.v2 - 0.25)
            $0.M(-B.v2 + 0.25, l0 + (l1 - l0) * 0.7); $0.H(B.v2 - 0.25)
            $0.M(-B.v2 * 0.34, l0 + (l1 - l0) * 0.36); $0.V(l1 - 0.25)
            $0.M(B.v2 * 0.34, l0 + (l1 - l0) * 0.36); $0.V(l1 - 0.25)
        }
        if !slim {
            for i in 0..<3 {
                let y = l0 + 0.5 + CGFloat(i) * (l1 - l0 - 1) / 3
                s.rect(-B.v2 - 0.45, y, 0.55, 0.4, rx: 0.1, V)
                s.rect(B.v2 - 0.1, y, 0.55, 0.4, rx: 0.1, V)
            }
        }
        s.stroke(K, width: 0.42) { $0.M(-B.waist * 0.95, B.hip + 0.05); $0.Q(0, B.hip + 0.75, B.waist * 0.95, B.hip + 0.05) }
        s.rect(-0.32, B.hip + 0.22, 0.64, 0.3, 0xD8C39A)
        s.strokeCircle(B.waist * 0.6, B.hip + 1, 0.42, 0xD5DCE8, width: 0.2)
        s.strokeCircle(B.waist * 0.6 + 0.45, B.hip + 1.35, 0.42, 0xD5DCE8, width: 0.2)
        // 곤봉: 한 손에 비스듬히 든 검은 막대(어두운 바탕에서 보이게 밝은 테).
        let hand = armHand(-1, sw * 0.5), bx = hand.x, by = hand.y + 0.3
        s.stroke(0x666C7D, width: 0.78, cap: .round) { $0.M(bx - 1.1, by - 0.45); $0.L(bx + 4.6, by + 1.9) }
        s.stroke(K, width: 0.48, cap: .round) { $0.M(bx - 1.1, by - 0.45); $0.L(bx + 4.6, by + 1.9) }
        s.ellipse(bx, by, max(0.5, B.arm * 0.4), max(0.55, B.arm * 0.45), skinD)
        // 머리: 검은 복면과 눈가만 보이는 고글, 그 위에 체형마다 다른 장비.
        let r0 = B.hr, cy = B.top - r0 + (round ? 0.75 : 0.2)
        s.fill(K) {
            $0.M(-r0 * 0.8, B.top + 0.7); $0.L(-r0 * 0.72, cy); $0.H(r0 * 0.72); $0.L(r0 * 0.8, B.top + 0.7)
            $0.Q(0, B.top + 1.3, -r0 * 0.8, B.top + 0.7); $0.Z()
        }
        s.circle(0, cy, r0, K)
        s.fill(BeltColor.shade(skin, -0.3)) {
            $0.M(-r0 * 0.74, cy - 0.5); $0.Q(0, cy - 0.8, r0 * 0.74, cy - 0.5); $0.L(r0 * 0.7, cy + 0.28)
            $0.Q(r0 * 0.3, cy + 0.55, 0, cy + 0.22); $0.Q(-r0 * 0.3, cy + 0.55, -r0 * 0.7, cy + 0.28); $0.Z()
        }
        if !buff {
            s.fill(V) {
                $0.M(-r0 - 0.15, cy - 0.45); $0.Q(-r0 - 0.2, cy - r0 - 0.6, 0, cy - r0 - 0.6); $0.Q(r0 + 0.2, cy - r0 - 0.6, r0 + 0.15, cy - 0.45)
                $0.Q(0, cy - 0.95, -r0 - 0.15, cy - 0.45); $0.Z()
            }
            s.stroke(VL, width: 0.36, cap: .round) { $0.M(-r0 - 0.4, cy - 0.5); $0.Q(0, cy - 1.02, r0 + 0.4, cy - 0.5) }
            s.rect(-0.28, cy - r0 - 0.42, 0.56, 0.3, rx: 0.1, VL)
        }
        if slim {
            s.fill(0xD6E0F0, opacity: 0.34) {
                $0.M(-r0 - 0.25, cy - 0.5); $0.Q(0, cy - 0.95, r0 + 0.25, cy - 0.5); $0.L(r0 + 0.05, cy + r0 + 0.75)
                $0.Q(0, cy + r0 + 1.1, -r0 - 0.05, cy + r0 + 0.75); $0.Z()
            }
            s.stroke(0xAEB8C8, width: 0.14) {
                $0.M(-r0 - 0.25, cy - 0.5); $0.L(-r0 - 0.05, cy + r0 + 0.75); $0.Q(0, cy + r0 + 1.1, r0 + 0.05, cy + r0 + 0.75)
                $0.L(r0 + 0.25, cy - 0.5)
            }
        }
        if buff {
            s.fill(0x2C2F3A) { $0.M(-r0 * 0.8, cy + 0.35); $0.Q(0, cy + 0.15, r0 * 0.8, cy + 0.35); $0.L(r0 * 0.55, cy + r0 + 0.5); $0.H(-r0 * 0.55); $0.Z() }
            for x in [0, -r0 * 0.95, r0 * 0.95] {
                let y = cy + (x == 0 ? r0 * 0.78 : r0 * 0.7)
                s.circle(x, y, x == 0 ? 0.7 : 0.58, 0x474C5B)
                s.circle(x, y, x == 0 ? 0.4 : 0.28, K)
            }
        }
        s.pop(g)
    }
}

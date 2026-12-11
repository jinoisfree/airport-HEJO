// 승객·직원·재미있는 손님(무술가 제외)의 몸 그림. 시안의 `person()`을 한 줄씩 옮겼다.
// 발밑 가운데가 (0,0)이고 어른 키는 약 15, 대각선 앞쪽(오른쪽 아래)을 본다.
import Foundation
import SwiftUI

enum PersonFigurePainter {
    private static let black: UInt32 = 0x000000
    private static let shoe: UInt32 = 0x1B1F2A

    /// 시안의 `person(p, style, t)`. `t`가 `nil`이면 멈춘 한 장면(시안의 `t === null`).
    static func draw(_ p: BeltFigure, time t: Double?, into s: inout BeltSketch) {
        if p.fun == .fighter { FighterPainter.draw(p, time: t, into: &s); return }
        if let build = p.swat {
            if build == .classic || build == .classicShield {
                SwatPainter.drawClassic(p, time: t, into: &s)
            } else {
                SwatPainter.drawBuild(p, build: build, time: t, into: &s)
            }
            return
        }
        let shirt = p.shirt, shirtD = BeltColor.shade(shirt, -0.26), shirtL = BeltColor.shade(shirt, 0.12)
        let pants = p.pants, pantsD = BeltColor.shade(pants, -0.22)
        let skin = p.skin, skinD = BeltColor.shade(skin, -0.16), hair = p.hair
        let moving = p.moving, run = p.running
        let sw: CGFloat = moving && t != nil ? CGFloat(sin(t! * (run ? 11 : 5.6) + p.phase * 6.28)) : (moving ? 0.8 : 0)
        let stride: CGFloat = run ? 2.5 : 1.3, lift: CGFloat = run ? 1.6 : 0.65
        let bob: CGFloat = moving ? -abs(sw) * (run ? 0.5 : 0.22) : 0

        s.ellipse(-0.2, 0.3, 3.5, 1.2, black, opacity: 0.34)
        if p.fun != nil {
            // 몸 둘레의 빛: 겹마다 빛깔이 다르고 천천히 돌며 숨 쉬듯 커졌다 작아진다.
            let tt = t ?? p.phase * 9
            let k = CGFloat(1 + 0.07 * sin(tt * 2.4 + p.phase * 6.28))
            let h0 = (p.phase * 360 + tt * 45).truncatingRemainder(dividingBy: 360)
            for i in 0..<5 {
                let fi = CGFloat(i)
                s.ellipse(
                    0, -7.7, (2.9 + fi * 1.05) * k, (8 + fi * 0.95) * k,
                    BeltColor.hsl((h0 + Double(i) * 52).truncatingRemainder(dividingBy: 360), 0.95, 0.68), opacity: 0.085)
            }
        }
        let glove = p.gloves, gloveD = glove.map { BeltColor.shade($0, -0.25) }
        let pulls = p.bag == .carrier
        if pulls {
            // 끄는 캐리어: 세워서 살짝 기울인 상자(앞면·옆면·윗면), 길게 뽑은 손잡이를 뒷손이 잡는다.
            let c = p.bagColor, cD = BeltColor.shade(c, -0.28), cL = BeltColor.shade(c, 0.18)
            s.ellipse(-3.9, 0.35, 2.2, 0.8, black, opacity: 0.3)
            let g = s.push(SVG.chain(SVG.translate(-4, -0.15), SVG.rotate(5)))
            s.stroke(0xD5DCE8, width: 0.34, join: .round) { $0.M(-0.6, -5); $0.V(-6.75); $0.H(0.75); $0.V(-5) }
            s.fill(cD) { $0.M(1.3, -5); $0.l(0.8, -0.4); $0.v(4.5); $0.l(-0.8, 0.4); $0.Z() }
            s.fill(cL) { $0.M(-1.3, -5); $0.l(0.8, -0.4); $0.h(2.6); $0.l(-0.8, 0.4); $0.Z() }
            s.rect(-1.3, -5, 2.6, 4.5, rx: 0.4, c)
            s.stroke(cD, width: 0.2) { for x in [-0.65, 0, 0.65] as [CGFloat] { $0.M(x, -4.6); $0.V(-0.9) } }
            s.circle(-0.9, -0.2, 0.36, shoe)
            s.circle(1.1, -0.3, 0.36, shoe)
            s.pop(g)
        }
        if p.prop == .trolley {
            // 수하물 카트: 앞에서 밀고 간다(짐 세 개).
            let a: UInt32 = 0xF2B01E, b: UInt32 = 0x5B8DEF, c: UInt32 = 0xFF7B72
            s.ellipse(6.2, 0.45, 3.6, 1.1, black, opacity: 0.3)
            s.stroke(0xD5DCE8, width: 0.42, cap: .round) { $0.M(3.3, -0.9); $0.V(-7.3) }
            s.fill(0x9AA5B8) { $0.M(3.1, -1.05); $0.H(8.7); $0.L(9.4, -0.45); $0.H(3.8); $0.Z() }
            s.circle(4.1, 0, 0.45, shoe)
            s.circle(8.9, 0, 0.45, shoe)
            s.fill(BeltColor.shade(a, -0.28)) { $0.M(6.3, -4.7); $0.l(0.6, -0.3); $0.v(3.6); $0.l(-0.6, 0.3); $0.Z() }
            s.rect(3.9, -4.7, 2.4, 3.6, rx: 0.3, a)
            s.fill(BeltColor.shade(b, -0.28)) { $0.M(8.8, -3.5); $0.l(0.5, -0.25); $0.v(2.4); $0.l(-0.5, 0.25); $0.Z() }
            s.rect(6.7, -3.5, 2.1, 2.4, rx: 0.3, b)
            s.fill(BeltColor.shade(c, -0.28)) { $0.M(7, -6.3); $0.l(0.5, -0.25); $0.v(1.6); $0.l(-0.5, 0.25); $0.Z() }
            s.rect(4.4, -6.3, 2.6, 1.6, rx: 0.3, c)
        }
        let body = s.push(run ? SVG.chain(SVG.translate(0, bob), SVG.rotate(11, 0, -6)) : SVG.translate(0, bob))

        // 다리: 통이 있는 바지(치마면 맨다리), 무릎에서 한 번 꺾이고 신발은 앞을 향한 쐐기.
        let fA = CGPoint(x: 0.6 + sw * stride, y: -max(0, -sw) * lift)
        let fB = CGPoint(x: -0.55 - sw * stride, y: -max(0, sw) * lift)
        let lw: [CGFloat] = p.skirt ? [0.82, 0.72, 0.6] : [1.22, 1.02, 0.82]
        let aw: [CGFloat] = [1.1, 0.92, 0.78]
        func leg(_ hx: CGFloat, _ f: CGPoint, _ col: UInt32, front: Bool) {
            let kx = hx * 0.45 + f.x * 0.55 + (run ? 0.7 : 0.18), ky = -3.6 + f.y * 0.45, ax = f.x, ay = f.y - 0.5
            s.seg(hx, -7, kx, ky, lw[0], lw[1], col)
            let shin = p.boots.map { front && !p.skirt ? $0 : BeltColor.shade($0, -0.22) } ?? col
            s.seg(kx, ky, ax, ay, lw[1], lw[2], shin)
            s.fill(p.boots ?? shoe) {
                $0.M(ax - 0.5, ay + 0.05); $0.L(ax + 0.45, ay - 0.05); $0.L(ax + 1.35, ay + 0.35)
                $0.Q(ax + 1.45, ay + 0.68, ax + 1, ay + 0.68); $0.L(ax - 0.5, ay + 0.6); $0.Z()
            }
        }
        // 윗몸: 조금 올리고 좁혀 날씬하게.
        let up = SVG.chain(SVG.translate(0, -0.7), SVG.scale(0.86, 1))
        var g = s.push(up)
        if p.hero {
            let cape = p.cape
            s.fill(cape) {
                $0.M(-1.75, -11.3); $0.Q(-4.4 - sw * 0.8, -8.2, -3.8 - sw * 1.3, -3.4); $0.L(-1.6 - sw * 0.6, -4.2)
                $0.L(-0.4, -4.9); $0.L(1, -11.4); $0.Z()
            }
            s.fill(BeltColor.shade(cape, -0.22)) {
                $0.M(-1.75, -11.3); $0.Q(-4.4 - sw * 0.8, -8.2, -3.8 - sw * 1.3, -3.4); $0.L(-2.6 - sw * 0.9, -3.8)
                $0.Q(-2.9, -8, -1, -11.3); $0.Z()
            }
        }
        if p.fun == .dino {
            s.fill(shirtD) { $0.M(-1.2, -7.6); $0.Q(-4.8, -6.8, -5.5, -3.7); $0.Q(-2.9, -5, -0.7, -5.5); $0.Z() }
        }
        s.pop(g)
        leg(-0.5, fB, p.skirt ? skinD : pantsD, front: false)
        leg(0.55, fA, p.skirt ? skin : pants, front: true)
        g = s.push(up)
        if p.skirt {
            s.fill(pants) { $0.M(-1.75, -7); $0.L(1.85, -7.15); $0.L(2.3, -3.7); $0.L(-0.2, -3.35); $0.L(-2.1, -3.75); $0.Z() }
            s.fill(pantsD) { $0.M(-1.75, -7); $0.L(-0.55, -7.05); $0.L(-0.2, -3.35); $0.L(-2.1, -3.75); $0.Z() }
        } else {
            if let trunks = p.trunks {
                s.fill(trunks) {
                    $0.M(-1.6, -7); $0.L(1.7, -7.15); $0.L(1.65, -6.3); $0.L(0.25, -5.5); $0.L(-0.25, -5.5); $0.L(-1.55, -6.2); $0.Z()
                }
            } else {
                s.fill(pants) { $0.M(-1.6, -7); $0.L(1.7, -7.15); $0.L(1.6, -5.9); $0.L(-1.5, -5.8); $0.Z() }
            }
            s.fill(pantsD) { $0.M(-1.6, -7); $0.L(-0.5, -7.05); $0.L(-0.45, -5.85); $0.L(-1.5, -5.8); $0.Z() }
        }
        // 뒤쪽 팔(몸 뒤에 그린다): 캐리어를 끌면 뒤로 뻗어 손잡이를 잡는다.
        var hB =
            pulls
            ? CGPoint(x: -4.35, y: -6.25) : run ? CGPoint(x: -2.7 + sw * 1.5, y: -8.4) : CGPoint(x: -2.15 + sw * stride * 0.5, y: -6.55)
        var eB = pulls ? CGPoint(x: -2.9, y: -8.5) : run ? CGPoint(x: -2.6 + sw * 0.6, y: -9) : CGPoint(x: -2.1 + sw * 0.2, y: -8.5)
        if p.tied { hB = CGPoint(x: -1.95, y: -7.3); eB = CGPoint(x: -2.25, y: -9) }
        if p.prop == .trolley { hB = CGPoint(x: 3.75, y: -6.6); eB = CGPoint(x: 1, y: -8.2) }
        if p.prop == .baton {
            hB = CGPoint(x: -3.1, y: -7.6); eB = CGPoint(x: -2.5, y: -9)
            s.stroke(0xFF7A1A, width: 0.6, cap: .round) { $0.M(-3.1, -7.6); $0.L(-4.9, -6.1) }
        }
        s.seg(-1.6, -10.8, eB.x, eB.y, aw[0], aw[1], shirtD)
        s.seg(eB.x, eB.y, hB.x, hB.y, aw[1], aw[2], gloveD ?? shirtD)
        s.circle(hB.x, hB.y, 0.55, gloveD ?? skinD)
        if p.bag == .backpack {
            let c = p.bagColor
            s.fill(BeltColor.shade(c, -0.25)) {
                $0.M(-3.45, -10.3); $0.q(0, -0.8, 0.8, -0.8); $0.h(1.1); $0.v(4.3); $0.h(-1.1); $0.q(-0.8, 0, -0.8, -0.8); $0.Z()
            }
            s.fill(c) { $0.M(-2.75, -11.1); $0.h(0.9); $0.q(0.7, 0, 0.7, 0.7); $0.v(3); $0.q(0, 0.6, -0.7, 0.6); $0.h(-0.9); $0.Z() }
        }
        // 몸통: 어깨가 넓고 아래로 살짝 좁아지는 윗옷. 왼쪽(뒤·옆면)은 어둡게, 가슴 쪽에 밝은 면 한 줄.
        s.fill(shirt) {
            $0.M(-1.95, -10.9); $0.Q(-1.7, -11.55, -0.6, -11.6); $0.L(0.9, -11.65); $0.Q(1.95, -11.6, 2.1, -10.9)
            $0.L(1.9, -6.15); $0.L(-1.75, -6); $0.Z()
        }
        s.fill(shirtD) { $0.M(-1.95, -10.9); $0.Q(-1.7, -11.55, -0.6, -11.6); $0.L(-0.55, -6.05); $0.L(-1.75, -6); $0.Z() }
        s.fill(shirtL, opacity: 0.55) { $0.M(1.2, -11.6); $0.Q(1.95, -11.5, 2.1, -10.9); $0.L(1.95, -7.5); $0.L(1.3, -7.5); $0.Z() }
        if p.suit {
            s.fill(0xF4F1EA) { $0.M(-0.1, -11.6); $0.L(0.7, -8.6); $0.L(1.45, -11.62); $0.Z() }
            s.fill(0xC0392B) { $0.M(0.68, -11.3); $0.L(0.45, -9.4); $0.L(0.7, -8.9); $0.L(0.95, -9.4); $0.Z() }
        } else {
            s.fill(skinD) { $0.M(-0.15, -11.6); $0.L(0.65, -10.75); $0.L(1.4, -11.62); $0.Z() }
        }
        if p.fun == .dino { s.ellipse(0.75, -8.6, 0.95, 1.9, 0xDDF3B8) }
        if p.hero {
            s.stroke(p.beltColor, width: 0.55) { $0.M(-1.72, -6.75); $0.L(1.85, -6.9) }
            if p.emblemH {
                s.fill(0xE5383B) { $0.M(-0.15, -10.55); $0.H(1.6); $0.L(1.75, -9.9); $0.L(0.72, -8.6); $0.L(-0.3, -9.9); $0.Z() }
                s.stroke(0xFFFFFF, width: 0.3, cap: .round) {
                    $0.M(0.3, -10.25); $0.V(-9.35); $0.M(1.15, -10.25); $0.V(-9.35); $0.M(0.3, -9.8); $0.H(1.15)
                }
            }
            if p.collar {
                s.fill(p.cape) {
                    $0.M(-1.6, -11.5); $0.L(-0.2, -11.62); $0.L(0.65, -10.6); $0.L(1.45, -11.64); $0.L(2, -11.2); $0.L(0.7, -9.9); $0.Z()
                }
            }
        }
        if let vest = p.vest {
            s.fill(vest) {
                $0.M(-1.5, -11.45); $0.L(-0.3, -11.6); $0.L(0.65, -10.1); $0.L(1.5, -11.62); $0.L(1.98, -11); $0.L(1.87, -6.5)
                $0.L(-1.68, -6.35); $0.Z()
            }
            s.fill(BeltColor.shade(vest, -0.25)) { $0.M(-1.5, -11.45); $0.L(-0.55, -11.57); $0.L(-0.55, -6.4); $0.L(-1.68, -6.35); $0.Z() }
            s.stroke(0xEEF2F8, width: 0.42) { $0.M(-1.62, -8.9); $0.L(1.92, -9.05); $0.M(-1.64, -7.6); $0.L(1.9, -7.75) }
        }
        if let scarf = p.scarf { s.fill(scarf) { $0.M(0, -11.55); $0.L(1.55, -11.4); $0.L(1, -10.2); $0.L(0.55, -10.9); $0.Z() } }
        if p.badge { s.circle(1.3, -10.2, 0.32, 0xF2C94C) }
        if p.epaulet { s.stroke(0xF2C94C, width: 0.42, cap: .round) { $0.M(1.3, -11.6); $0.L(2.05, -11.15) } }
        if p.belt { s.stroke(0x111418, width: 0.5) { $0.M(-1.72, -6.75); $0.L(1.85, -6.9) } }
        if p.bag == .backpack {
            s.stroke(BeltColor.shade(p.bagColor, -0.3), width: 0.5, cap: .round) { $0.M(-0.75, -11.55); $0.L(-0.35, -8.2) }
        }
        // 앞쪽 팔.
        var hA = run ? CGPoint(x: 2.75 - sw * 1.5, y: -8.6) : CGPoint(x: 2.3 - sw * stride * 0.5, y: -6.5)
        var eA = run ? CGPoint(x: 2.7 - sw * 0.6, y: -8.9) : CGPoint(x: 2.35 - sw * 0.2, y: -8.5)
        if p.act == .phone { hA = CGPoint(x: 1.2, y: -10.1); eA = CGPoint(x: 2.75, y: -8.5) }
        if p.act == .chat { hA = CGPoint(x: 3.5, y: -9.6); eA = CGPoint(x: 2.75, y: -8.4) }
        if p.prop == .trolley { hA = CGPoint(x: 3.9, y: -6.4); eA = CGPoint(x: 2.7, y: -8.4) }
        if p.prop == .baton { hA = CGPoint(x: 3.4, y: -12); eA = CGPoint(x: 3.1, y: -9.9) }
        if p.tied { hA = CGPoint(x: 2, y: -7.3); eA = CGPoint(x: 2.35, y: -9) }
        let busyHands = p.act == .chat || p.act == .phone
        if p.bag == .handbag && !busyHands {
            // 손가방: 손 아래로 든 납작한 상자.
            let c = p.bagColor
            s.stroke(BeltColor.shade(c, -0.35), width: 0.3) { $0.M(hA.x - 0.55, hA.y + 0.3); $0.q(0.55, -1, 1.1, 0) }
            s.fill(BeltColor.shade(c, -0.28)) { $0.M(hA.x + 1.3, hA.y + 0.45); $0.l(0.5, -0.25); $0.v(2.1); $0.l(-0.5, 0.25); $0.Z() }
            s.rect(hA.x - 1.3, hA.y + 0.45, 2.6, 2.1, rx: 0.3, c)
        }
        s.seg(1.8, -10.8, eA.x, eA.y, aw[0], aw[1], shirt)
        s.seg(eA.x, eA.y, hA.x, hA.y, aw[1], aw[2], glove ?? shirt)
        s.circle(hA.x, hA.y, 0.58, glove ?? skin)
        if p.tied {
            // 포승줄: 팔째로 몸통을 세 번 감고 옆구리에 매듭.
            s.stroke(0xE2BF7E, width: 0.42, cap: .round) {
                $0.M(-2.75, -9.9); $0.L(2.85, -10.05); $0.M(-2.8, -9.2); $0.L(2.9, -9.35); $0.M(-2.8, -8.5); $0.L(2.9, -8.65)
            }
            s.stroke(0xA9823F, width: 0.16) { $0.M(-2.75, -9.55); $0.L(2.85, -9.7); $0.M(-2.8, -8.85); $0.L(2.9, -9) }
            s.circle(-2.6, -9.2, 0.42, 0xC99F58)
        }
        if p.cuffs {
            let cx = eA.x + (hA.x - eA.x) * 0.7, cy = eA.y + (hA.y - eA.y) * 0.7
            s.circle(cx, cy, 0.5, 0xF2C94C)
            s.circle(hA.x, hA.y, 0.58, skin)
        }
        if p.prop == .baton {
            s.stroke(0xFF7A1A, width: 0.6, cap: .round) { $0.M(hA.x, hA.y); $0.L(hA.x + 0.45, hA.y - 2.7) }
            s.circle(hA.x + 0.45, hA.y - 2.7, 0.42, 0xFFD9A8)
        }
        if p.bag == .handbag && busyHands {
            // 손이 바쁘면 어깨에 멘다.
            let c = p.bagColor
            s.stroke(BeltColor.shade(c, -0.35), width: 0.32) { $0.M(1.6, -11.4); $0.L(2.3, -7.6) }
            s.rect(1.35, -7.7, 2.2, 1.9, rx: 0.35, c)
        }
        if p.act == .phone {
            s.rect(0.55, -11.5, 1, 1.7, rx: 0.22, 0xE8EEF9)
            s.strokeRect(0.55, -11.5, 1, 1.7, rx: 0.22, 0x1B2130, width: 0.2)
        }
        // 머리: 작은 달걀 모양. 머리카락은 정수리와 뒤통수(왼쪽)를 덮는다.
        let hy: CGFloat = p.act == .phone ? 0.3 : 0, hx: CGFloat = 0.35, cy: CGFloat = -13.45 + hy
        let head = s.push(SVG.chain(SVG.translate(0.05, -1.8), SVG.scale(0.85, 0.85)))
        s.fill(skinD) { $0.M(-0.05, -11.3); $0.L(0.1, -12.6); $0.H(1); $0.L(1.05, -11.3); $0.Z() }
        s.ellipse(hx, cy, 1.3, 1.5, skin)
        if p.longHair {
            s.fill(hair) {
                $0.M(hx + 1.3, cy - 0.35); $0.Q(hx + 1.1, cy - 1.65, hx, cy - 1.6); $0.Q(hx - 1.5, cy - 1.6, hx - 1.5, cy)
                $0.Q(hx - 1.7, cy + 1.9, hx - 1.2, cy + 2.9); $0.L(hx - 0.3, cy + 2.6); $0.Q(hx - 0.75, cy + 1, hx - 0.3, cy - 0.2)
                $0.Q(hx + 0.5, cy - 0.85, hx + 1.3, cy - 0.35); $0.Z()
            }
        } else {
            s.fill(hair) {
                $0.M(hx + 1.3, cy - 0.3); $0.Q(hx + 1.1, cy - 1.65, hx, cy - 1.6); $0.Q(hx - 1.45, cy - 1.6, hx - 1.4, cy + 0.5)
                $0.Q(hx - 0.9, cy + 0.3, hx - 0.6, cy - 0.4); $0.Q(hx + 0.4, cy - 0.9, hx + 1.3, cy - 0.3); $0.Z()
            }
        }
        let hc = p.capColor
        if p.bun { s.circle(hx - 1.35, cy + 0.35, 0.62, hair) }
        switch p.hat {
        case .cap:
            s.fill(hc) {
                $0.M(hx - 1.4, cy - 0.45); $0.Q(hx - 1.3, cy - 1.75, hx, cy - 1.75); $0.Q(hx + 1.3, cy - 1.75, hx + 1.35, cy - 0.55); $0.Z()
            }
            s.fill(BeltColor.shade(hc, -0.28)) { $0.M(hx + 0.2, cy - 0.6); $0.L(hx + 2.2, cy - 0.35); $0.L(hx + 1.35, cy - 0.05); $0.Z() }
        case .pilot:
            s.fill(hc) {
                $0.M(hx - 1.5, cy - 0.7); $0.Q(hx - 1.9, cy - 2.1, hx, cy - 2.15); $0.Q(hx + 1.9, cy - 2.1, hx + 1.5, cy - 0.75); $0.Z()
            }
            s.stroke(0xF2C94C, width: 0.34) { $0.M(hx - 1.45, cy - 0.85); $0.L(hx + 1.5, cy - 0.9) }
            s.fill(0x0E1320) { $0.M(hx + 0.2, cy - 0.7); $0.L(hx + 2.15, cy - 0.4); $0.L(hx + 1.3, cy - 0.12); $0.Z() }
        case .hard:
            s.fill(hc) {
                $0.M(hx - 1.5, cy - 0.5); $0.Q(hx - 1.5, cy - 2.05, hx, cy - 2.05); $0.Q(hx + 1.5, cy - 2.05, hx + 1.5, cy - 0.55); $0.Z()
            }
            s.stroke(BeltColor.shade(hc, -0.25), width: 0.45, cap: .round) { $0.M(hx - 1.7, cy - 0.5); $0.L(hx + 2.05, cy - 0.42) }
        case .pill:
            s.ellipse(hx - 0.15, cy - 1.5, 1, 0.55, hc)
        case nil:
            break
        }
        if p.cowl {
            s.fill(0x1B1F2A) {
                $0.M(hx - 1.35, cy - 0.9); $0.L(hx - 1.25, cy - 2.7); $0.L(hx - 0.45, cy - 1.7); $0.L(hx + 0.55, cy - 1.7)
                $0.L(hx + 1.2, cy - 2.7); $0.L(hx + 1.4, cy - 0.8); $0.L(hx + 1.35, cy + 0.25); $0.Q(hx + 0.4, cy + 0.05, hx - 0.2, cy + 0.5)
                $0.L(hx - 0.6, cy + 1.5); $0.L(hx - 1.45, cy + 1.2); $0.Z()
            }
            s.fill(0xFFFFFF) {
                $0.M(hx + 0.15, cy - 0.55); $0.l(0.5, 0.12); $0.l(-0.5, 0.22); $0.Z()
                $0.M(hx + 0.9, cy - 0.5); $0.l(0.42, 0.08); $0.l(-0.42, 0.24); $0.Z()
            }
        }
        if p.fun == .astronaut {
            s.circle(hx, cy, 2.05, 0xEEF2F8)
            s.ellipse(hx + 0.55, cy + 0.1, 1.2, 1.25, 0x22304F)
            s.stroke(0x8FB7FF, width: 0.3, cap: .round) { $0.M(hx + 0.2, cy - 0.6); $0.q(0.6, -0.3, 1, 0.1) }
        }
        if p.fun == .dino {
            s.fill(shirt) {
                $0.M(hx + 1.4, cy - 0.2); $0.Q(hx + 1.3, cy - 1.95, hx, cy - 1.95); $0.Q(hx - 1.75, cy - 1.95, hx - 1.65, cy + 0.9)
                $0.L(hx - 0.9, cy + 1.45); $0.Q(hx - 1, cy - 0.3, hx - 0.3, cy - 0.6); $0.Q(hx + 0.6, cy - 0.95, hx + 1.4, cy - 0.2); $0.Z()
            }
            s.fill(0xF2C94C) {
                $0.M(hx - 0.2, cy - 1.9); $0.l(0.3, -0.85); $0.l(0.45, 0.8); $0.Z()
                $0.M(hx - 1.15, cy - 1.6); $0.l(-0.25, -0.9); $0.l(0.75, 0.45); $0.Z()
                $0.M(hx - 1.7, cy - 0.5); $0.l(-0.75, -0.5); $0.l(0.75, -0.35); $0.Z()
            }
            s.circle(hx + 0.75, cy - 1.15, 0.28, 0xFFFFFF)
        }
        s.pop(head)
        s.pop(g)
        s.pop(body)
    }
}

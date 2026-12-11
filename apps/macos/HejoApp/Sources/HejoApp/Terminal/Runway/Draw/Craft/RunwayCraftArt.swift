// 기체 다섯 가지의 몸체(시안의 `planeArt`). 원점은 주 바퀴가 닿는 땅이고 기수는 오른쪽이다.
// 문(x 57, 너비 9)과 바퀴 자리는 다섯 기체가 같아서 계단차가 그대로 맞는다.
import SwiftUI

/// 기체 한 대를 그리는 데 필요한 값.
struct RunwayCraftLook {
    var craft: RunwayCraft
    var night: Bool
    var engines: Bool
    var time: Double
    var door: Double
    var gearUp: Double
    var fire: Double
    var beam: Double
}

enum RunwayCraftArt {
    static let white: UInt32 = 0xF4F7FB
    static let belly: UInt32 = 0xD2DBE8
    static let glass: UInt32 = 0x22304F
    static let lit: UInt32 = 0xFFE7A3

    /// 꼬리날개(우주선은 보조 로켓 옆, UFO는 테두리)의 깃발 기준점.
    static func flagAnchor(_ craft: RunwayCraft) -> CGPoint {
        switch craft {
        case .jet: CGPoint(x: -110, y: -62)
        case .jumbo: CGPoint(x: -114, y: -68)
        case .prop: CGPoint(x: -104, y: -60)
        case .rocket: CGPoint(x: 22, y: -66)
        case .ufo: CGPoint(x: 35, y: -40)
        }
    }

    /// 표시등 자리.
    static func beaconPoint(_ craft: RunwayCraft) -> CGPoint {
        switch craft {
        case .jet: CGPoint(x: -18, y: -42)
        case .jumbo: CGPoint(x: -18, y: -45)
        case .prop: CGPoint(x: -18, y: -43)
        case .rocket: CGPoint(x: 48, y: -98)
        case .ufo: CGPoint(x: 70, y: -63)
        }
    }

    static func record(_ look: RunwayCraftLook, into r: inout RunwayRecorder) {
        let kind = look.craft
        let n = look.night
        if kind.rawValue < 3 && look.gearUp < 1 {
            r.group(opacity: 1 - look.gearUp) { g in
                g.stroke("M-8,-14 V-4 M66,-16 V-4", 0x8D99AD, width: 2)
                g.fill(.runwayCircle(-11.5, -3.5, 3.5), 0x1B1F2A)
                g.fill(.runwayCircle(-4.5, -3.5, 3.5), 0x1B1F2A)
                g.fill(.runwayCircle(66, -3, 3), 0x1B1F2A)
            }
        }
        switch kind {
        case .jet: jet(look, &r)
        case .jumbo: jumbo(look, &r)
        case .prop: prop(look, &r)
        case .rocket: rocket(look, &r)
        case .ufo: ufo(look, &r)
        }
        if n && kind.rawValue < 3 {
            r.fill(.runwayCircle(68, -10, 1.5), 0xFFF7D6)
            r.fill(.runwayCircle(32, -18.5, 1.2), 0xFFF7D6)
        }
    }

    // MARK: 부품

    private static func window(_ x: CGFloat, _ y: CGFloat, _ i: Int, _ night: Bool, _ r: inout RunwayRecorder) {
        let color: UInt32 = night ? (i % 5 == 3 ? 0x3A4868 : lit) : glass
        r.fill(.runwayRect(x, y, 3.4, 4, r: 1.4), color)
    }

    private static func door(_ y: CGFloat, _ open: Double, _ r: inout RunwayRecorder) {
        let rect = Path.runwayRect(57, y, 9, 15, r: 1.5)
        r.fill(rect, open > 0.05 ? 0x1D4B45 : white)
        r.stroke(rect, 0x9AA8BD, width: 0.8)
        if open > 0.05 && open < 1 {
            r.fill(.runwayRect(57, y, 9 * (1 - open), 15, r: 1.5), 0xE6ECF5)
        }
    }

    /// 엔진 뒤로 흘러가는 김(엔진이 돌 때).
    private static func blast(_ x: CGFloat, _ y: CGFloat, _ look: RunwayCraftLook, _ r: inout RunwayRecorder) {
        guard look.engines else { return }
        for i in 0..<4 {
            let u = (look.time * 2.2 + Double(i) * 0.25).truncatingRemainder(dividingBy: 1)
            let uu = CGFloat(u)
            r.fill(.runwayEllipse(x - 8 - uu * 46, y, 5 + uu * 9, 2 + uu * 1.8), 0xDFE6F0, 0.16 * (1 - u))
        }
    }

    private static func engine(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ r: inout RunwayRecorder) {
        r.fill(.runwayRect(x, y, w, 9.5, r: 4.5), 0xB7C2D2)
        r.fill(.runwayEllipse(x + w - 1, y + 4.7, 2.6, 4.2), glass)
        r.stroke(.runwayLine(x + 2, y + 7, x + w - 2, y + 7), 0x8D99AD, width: 1)
    }

    // MARK: 1. 파란 꼬리 제트기

    private static func jet(_ look: RunwayCraftLook, _ r: inout RunwayRecorder) {
        let c: UInt32 = 0x3B7BE0
        r.fill("M-100,-34 L-116,-70 L-96,-70 L-66,-37 Z", c)
        r.fill("M-106,-58 L-90,-58 L-84,-50 L-103,-50 Z", 0x8FB7FF, 0.55)
        r.fill("M-102,-30 L-128,-36 L-122,-28 L-92,-25 Z", 0xC9D3E2)
        r.fill("M-104,-33 Q-70,-41 36,-41 Q78,-41 93,-29 Q98,-24 91,-20 Q72,-14 30,-14 L-66,-14 Q-94,-18 -110,-31 Z", white)
        r.fill(
            "M-98,-22 Q-80,-16 -66,-14 L30,-14 Q72,-14 91,-20 Q95,-22 95,-24 Q60,-19 20,-19 L-60,-19 Q-84,-19 -98,-22 Z",
            belly)
        r.stroke("M-96,-25 Q-40,-22 30,-22 Q70,-22 94,-27", c, width: 2.2)
        r.fill("M76,-36 L88,-30 L80,-30 L72,-35 Z", 0x1B2A44)
        for i in 0..<17 {
            let x = -78 + CGFloat(i) * 8.2
            if x > 54 && x < 68 { continue }
            window(x, -33, i, look.night, &r)
        }
        door(-37, look.door, &r)
        blast(-14, -10.5, look, &r)
        r.fill("M24,-21 L-52,-3 L-32,-3 L44,-21 Z", 0xC9D3E2)
        r.fill("M24,-21 L-52,-3 L-46,-3 L28,-21 Z", 0xAEB9CA)
        engine(-14, -15, 26, &r)
    }

    // MARK: 2. 빨간 꼬리 2층 대형기

    private static func jumbo(_ look: RunwayCraftLook, _ r: inout RunwayRecorder) {
        let c: UInt32 = 0xE5484D
        r.fill("M-98,-36 L-122,-78 L-98,-78 L-60,-39 Z", c)
        r.fill("M-110,-64 L-93,-64 L-86,-55 L-106,-55 Z", 0xFFB1A8, 0.5)
        r.fill("M-102,-31 L-132,-38 L-125,-29 L-92,-26 Z", 0xC9D3E2)
        r.fill(
            "M-106,-34 Q-70,-43 6,-43 Q26,-52 60,-51 Q86,-48 96,-30 Q99,-24 92,-20 Q72,-14 30,-14 L-66,-14 Q-94,-18 -114,-32 Z",
            white)
        r.fill(
            "M-100,-22 Q-80,-16 -66,-14 L30,-14 Q72,-14 92,-20 Q96,-22 96,-24 Q60,-19 20,-19 L-60,-19 Q-86,-19 -100,-22 Z",
            belly)
        r.stroke("M-100,-26 Q-40,-23 30,-23 Q72,-23 96,-28", c, width: 2.6)
        r.stroke("M-98,-21.5 Q-40,-19.5 30,-19.5 Q70,-19.5 94,-23", 0xF2B01E, width: 1)
        r.fill("M78,-44 L90,-36 L82,-36 L73,-43 Z", 0x1B2A44)
        for i in 0..<19 {
            let x = -84 + CGFloat(i) * 7.8
            if x > 54 && x < 68 { continue }
            window(x, -34, i, look.night, &r)
        }
        for i in 0..<5 { window(24 + CGFloat(i) * 7.4, -47, i + 1, look.night, &r) }
        door(-38, look.door, &r)
        blast(-14, -9, look, &r)
        blast(-46, -6.5, look, &r)
        r.fill("M28,-21 L-62,-2 L-40,-2 L50,-21 Z", 0xC9D3E2)
        r.fill("M28,-21 L-62,-2 L-55,-2 L33,-21 Z", 0xAEB9CA)
        engine(-44, -12.5, 22, &r)
        engine(-14, -15, 26, &r)
    }

    // MARK: 3. 초록 꼬리 프로펠러기

    private static func prop(_ look: RunwayCraftLook, _ r: inout RunwayRecorder) {
        let c: UInt32 = 0x27AE60
        r.fill("M-88,-31 L-104,-64 L-88,-64 L-58,-34 Z", c)
        r.fill("M-118,-67 L-80,-67 L-76,-62.5 L-112,-62.5 Z", 0xC9D3E2)
        r.fill("M-92,-30 Q-60,-37 40,-37 Q76,-37 90,-28 Q95,-24 88,-20 Q70,-15 30,-15 L-56,-15 Q-80,-18 -100,-28 Z", white)
        r.fill(
            "M-90,-22 Q-72,-16 -56,-15 L30,-15 Q70,-15 88,-20 Q92,-22 92,-24 Q60,-19.5 20,-19.5 L-54,-19.5 Q-76,-19.5 -90,-22 Z",
            belly)
        r.stroke("M-90,-25 Q-40,-22.5 30,-22.5 Q68,-22.5 90,-27", c, width: 2.2)
        r.fill("M74,-33 L86,-28 L78,-28 L70,-32.5 Z", 0x1B2A44)
        for i in 0..<11 {
            let x = -62 + CGFloat(i) * 10.6
            if x > 52 && x < 68 { continue }
            window(x, -31.5, i, look.night, &r)
        }
        door(-36, look.door, &r)
        r.fill("M-40,-41 L34,-41 L28,-36.5 L-34,-36.5 Z", 0xC9D3E2)
        r.fill("M-40,-41 L34,-41 L33,-39.6 L-39,-39.6 Z", 0xE6ECF5)
        r.fill(.runwayRect(-10, -38, 30, 8.5, r: 4), 0xB7C2D2)
        r.fill(.runwayCircle(21.5, -33.7, 1.6), 0x5F6B80)
        if look.engines {
            r.fill(.runwayEllipse(22, -33.7, 1.8, 12), 0xDFE6F0, 0.3)
        } else {
            r.stroke("M22,-45 V-22.5", 0x3A4258, width: 1.5, cap: .round)
        }
    }

    // MARK: 4. 우주선

    private static func rocket(_ look: RunwayCraftLook, _ r: inout RunwayRecorder) {
        let fire = CGFloat(look.fire)
        let t = look.time
        if fire > 0 {
            for (x, w, big) in [(CGFloat(26), CGFloat(4.2), CGFloat(0.62)), (70, 4.2, 0.62), (48, 7, 1)] {
                let length = (16 + 62 * fire) * big * CGFloat(0.86 + 0.14 * sin(t * 31 + Double(x)))
                let wv = w * (1 + fire * 0.9)
                let tip = x + CGFloat(sin(t * 23 + Double(x))) * 1.6
                r.fill(flame(x, wv, wv * 1.5, length * 0.45, tip, length), 0xFF6A1A, 0.92)
                r.fill(flame(x, wv * 0.62, wv * 0.9, length * 0.36, x, length * 0.72), 0xFFC53A)
                r.fill(flame(x, wv * 0.3, wv * 0.4, length * 0.22, x, length * 0.42), 0xFFF6C8)
            }
        }
        r.fill("M36,-14 V-74 Q36,-91 48,-96 Q60,-91 60,-74 V-14 Z", 0xA9C4E8)
        r.fill("M48,-96 Q60,-91 60,-74 V-14 H52 V-80 Q52,-90 48,-96 Z", 0x8FAEDB)
        for bx in [CGFloat(22), 66] {
            r.fill(.runwayRect(bx, -70, 8, 58), 0xCFDDF3)
            r.fill(triangle(bx, -70, bx + 4, -83, bx + 8, -70), 0xDCE7F7)
            r.fill(.runwayRect(bx + 5, -70, 3, 58), 0xB4C8E6)
            var bands = Path.runwayLine(bx, -52, bx + 8, -52)
            bands.addPath(.runwayLine(bx, -34, bx + 8, -34))
            r.stroke(bands, 0x9FB6DA, width: 0.7)
            var nozzle = Path()
            nozzle.move(to: CGPoint(x: bx + 1, y: -12))
            nozzle.addLine(to: CGPoint(x: bx + 7, y: -12))
            nozzle.addLine(to: CGPoint(x: bx + 8.5, y: -7))
            nozzle.addLine(to: CGPoint(x: bx - 0.5, y: -7))
            nozzle.closeSubpath()
            r.fill(nozzle, 0x5F6B80)
        }
        r.fill("M40,-46 Q30,-30 19,-22 L19,-15 L77,-15 L77,-22 Q66,-30 56,-46 Z", white)
        r.fill("M19,-19 H77 V-15 H19 Z", belly)
        r.fill("M40,-15 V-64 Q40,-78 48,-85 Q56,-78 56,-64 V-15 Z", white)
        r.fill("M51,-82 Q56,-76 56,-64 V-15 H52 V-70 Q52,-78 51,-82 Z", 0xE1E8F2)
        r.stroke("M44.5,-72 Q48,-75.5 51.5,-72", 0x3A5A9A, width: 1.5, cap: .round)
        r.stroke("M40.5,-58 h15 M40.5,-40 h15", 0xC9D3E2, width: 0.7)
        r.fill("M43.5,-15 h9 l2,6 h-13 Z", 0x5F6B80)
        door(-37, look.door, &r)
    }

    /// 불꽃 혀 하나(밑변 -9에서 아래로 뻗는다).
    private static func flame(
        _ x: CGFloat, _ half: CGFloat, _ bulge: CGFloat, _ bulgeY: CGFloat, _ tipX: CGFloat, _ tipY: CGFloat
    ) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: x - half, y: -9))
        p.addQuadCurve(to: CGPoint(x: tipX, y: -9 + tipY), control: CGPoint(x: x - bulge, y: -9 + bulgeY))
        p.addQuadCurve(to: CGPoint(x: x + half, y: -9), control: CGPoint(x: x + bulge, y: -9 + bulgeY))
        p.closeSubpath()
        return p
    }

    private static func triangle(
        _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x3: CGFloat, _ y3: CGFloat
    ) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: x1, y: y1))
        p.addLine(to: CGPoint(x: x2, y: y2))
        p.addLine(to: CGPoint(x: x3, y: y3))
        p.closeSubpath()
        return p
    }

    // MARK: 5. UFO

    private static func ufo(_ look: RunwayCraftLook, _ r: inout RunwayRecorder) {
        let t = look.time
        let pulse = CGFloat(0.5 + 0.5 * sin(t * 5))
        let beam = look.beam
        r.with(RunwayRecorder.translate(0, 14)) { r in
            if look.engines {
                r.fill(.runwayEllipse(70, -55, 56 + pulse * 10, 24 + pulse * 5), 0x7FF0D8, Double(0.1 + pulse * 0.06))
                r.fill(.runwayEllipse(70, -55, 44, 15), 0xB8FFF0, 0.14)
            }
            if beam > 0 {
                r.fill("M61,-47 L79,-47 L97,-11 L43,-11 Z", 0x7FF0D8, 0.2 * beam)
                r.fill("M65,-47 L75,-47 L85,-11 L55,-11 Z", 0xC6FFF3, 0.16 * beam)
                r.fill(.runwayEllipse(70, -11, 27, 4), 0x9CF7E2, 0.32 * beam)
            }
            r.fill("M54,-57 Q54,-75 70,-75 Q86,-75 86,-57 Z", 0x63E6C8)
            r.stroke("M59,-62 Q61,-71 69,-72", 0xD9FFF6, width: 1.6, cap: .round)
            r.fill(.runwayEllipse(70, -54, 36, 6.2), 0x4C7BE8)
            r.fill(.runwayEllipse(70, -56.5, 27, 4.2), 0x74A3FF)
            r.fill(.runwayEllipse(70, -49.5, 17, 3.6), 0x3257C4)
            r.fill(.runwayEllipse(70, -47.6, 9.5, 2.1), 0xB8FFF0)
            for i in 0..<7 {
                let on = Int(floor(t * 6 + Double(i))) % 3 == 0
                let cy = -54 + CGFloat(abs(i - 3)) * -0.5 + 1.2
                r.fill(.runwayCircle(40 + CGFloat(i) * 10, cy, 1.5), on ? 0xFFF6C8 : 0xC6FFF3, on ? 1 : 0.75)
            }
        }
    }
}

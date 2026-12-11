// 장면 속 기체(시안의 `planeSvg`): 자리·기울기, 우주선 연기, 멀리 간 모습, 저녁 전조등, 깃발, 그림자, 표시등.
import SwiftUI

enum RunwayCraftLayer {
    /// 시안의 `ease`.
    static func ease(_ k: Double) -> Double { k < 0 ? 0 : k > 1 ? 1 : k * k * (3 - 2 * k) }

    /// 기체를 그린다. `scene.width`는 화성 자리(멀리 간 모습의 끝)에 쓴다.
    static func record(_ scene: RunwayScene, night: Bool, into r: inout RunwayRecorder) {
        let plane = scene.plane
        let kind = plane.craft
        let px = RunwayMetrics.planeX
        let g = RunwayMetrics.ground
        if kind == .rocket && plane.fire > 0.3 && scene.ground.smoke > 0 {
            smoke(scene, into: &r)
        }
        let local: CGAffineTransform
        if let far = plane.far {
            let mars = RunwaySkyArt.marsCenter(width: scene.width)
            let e = CGFloat(ease(far))
            let x = px + 70 + (mars.x - 16 - px - 70) * e
            let y = 46 + (mars.y + 2 - 46) * e - CGFloat(sin(far * .pi)) * 9
            let sc = 0.4 - 0.33 * e
            let tail =
                kind == .rocket
                ? RunwayRecorder.chain(RunwayRecorder.rotate(90), RunwayRecorder.translate(-48, 50))
                : RunwayRecorder.chain(RunwayRecorder.rotate(-8), RunwayRecorder.translate(-70, 42))
            local = RunwayRecorder.chain(RunwayRecorder.translate(x, y), RunwayRecorder.scale(sc, sc), tail)
            let opacity = min(1, far * 6, (1 - far) * 5 + 0.15)
            r.group(opacity: opacity) { r in
                r.with(local) { r in body(scene, night: night, far: true, into: &r) }
            }
        } else {
            local = RunwayRecorder.chain(
                RunwayRecorder.translate(px + plane.x, g + plane.y + plane.hover),
                RunwayRecorder.rotate(plane.rotation, -8, -14))
            r.with(local) { r in body(scene, night: night, far: false, into: &r) }
        }
    }

    /// 땅을 덮는 연기(우주선). `ground.smoke`는 시안의 연기 진하기(이륙 중 1 → 0)이고, 이륙 중에는 연기가 퍼진 정도도 이 값에서 잡는다.
    private static func smoke(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        let t = scene.time
        let fade = min(1, max(0, scene.ground.smoke))
        let spread: Double = scene.phase == .takeoff ? min(1, (1 - fade) * 5 / 2.2) : 0.4
        let px = RunwayMetrics.planeX, g = RunwayMetrics.ground
        for i in 0..<9 {
            let side: Double = i % 2 == 1 ? 1 : -1
            let u = Double(i + 1) / 9
            let cx = px + 48 + CGFloat(side * u * spread * 110)
            let cy = g - 3 - CGFloat(sin(Double(i) * 1.7 + t * 1.5) * 2) - CGFloat((1 - u) * spread * 10)
            let radius = CGFloat(5 + spread * (13 - u * 6))
            r.fill(.runwayCircle(cx, cy, radius), 0xDCE3EE, 0.42 * fade * (1 - u * 0.5))
        }
    }

    private static func body(_ scene: RunwayScene, night: Bool, far: Bool, into r: inout RunwayRecorder) {
        let plane = scene.plane
        let kind = plane.craft
        let eng = plane.engines
        if night && kind.rawValue < 3 {
            let k = eng ? 1.0 : 0.55
            let reach: CGFloat = eng ? 250 : 190
            let mid: CGFloat = eng ? 190 : 150
            let wing: CGFloat = eng ? 150 : 110
            r.tagged(.headlight) { r in
                r.fill(quad(70, -9, reach, -26, reach, 4), 0xFFF1B0, 0.11 * k)
                r.fill(quad(70, -9, mid, -18, mid, 1), 0xFFF7D6, 0.17 * k)
                r.fill(quad(30, -18, wing, -24, wing, -8), 0xFFF7D6, 0.1 * k)
            }
        }
        if let flag = scene.flag, flag.unfurl > 0 {
            let anchor = RunwayCraftArt.flagAnchor(kind)
            let turn = kind == .rocket && far
            r.tagged(.flag) { r in
                r.with(turn ? RunwayRecorder.rotate(-90, anchor.x, anchor.y) : .identity) { r in
                    RunwayFlagArt.record(flag, anchor: anchor, time: scene.time, into: &r)
                }
            }
        }
        if !far {
            let y = plane.y
            let cx: CGFloat = kind == .rocket ? 48 : kind == .ufo ? 70 : -6
            let base: CGFloat = kind == .rocket ? 34 : kind == .ufo ? 30 : 96
            let opacity = max(0, (kind == .ufo ? 0.22 : 0.35) + Double(y) / 400)
            let shadow = RunwayRecorder.chain(
                RunwayRecorder.translate(0, -y - plane.hover), RunwayRecorder.rotate(-plane.rotation, -8, -14))
            r.with(shadow) { r in
                r.fill(.runwayEllipse(cx, 2, max(4, base + y * 0.2), 3.2), 0x000000, opacity)
            }
        }
        RunwayCraftArt.record(
            RunwayCraftLook(
                craft: kind, night: night, engines: eng, time: scene.time, door: plane.door, gearUp: plane.gearUp,
                fire: plane.fire, beam: plane.beam),
            into: &r)
        if plane.beacon {
            let b = RunwayCraftArt.beaconPoint(kind)
            r.fill(.runwayCircle(b.x, b.y, 2), 0xFF5A4E)
            r.fill(.runwayCircle(b.x, b.y, 5), 0xFF5A4E, 0.25)
        }
    }

    private static func quad(
        _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x3: CGFloat, _ y3: CGFloat
    ) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: x1, y: y1))
        p.addLine(to: CGPoint(x: x2, y: y2))
        p.addLine(to: CGPoint(x: x3, y: y3))
        p.closeSubpath()
        return p
    }
}

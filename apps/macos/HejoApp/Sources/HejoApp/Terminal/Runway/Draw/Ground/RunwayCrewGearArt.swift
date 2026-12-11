// 정비 무리의 장비(시안의 `sceneSvg` 정비·발사 준비 부분): 꼬리날개 정비사의 작업대, 공구 상자,
// 우주선의 발사대·발사탑·연결 다리·연료 호스와 흰 김. 정비사·요원 자신은 장면의 사람으로 따로 그린다.
import SwiftUI

enum RunwayCrewGearArt {
    private static let px = RunwayMetrics.planeX
    private static let g = RunwayMetrics.ground

    /// 꼬리날개 작업대의 가로 자리와 올린 높이(정비 무리가 물러난 정도 `away`).
    static func lift(away: Double) -> (x: CGFloat, height: CGFloat) {
        (px - 126 - CGFloat(away) * 190, 30 * CGFloat(1 - away))
    }

    private static func hasMechanics(_ scene: RunwayScene) -> Bool {
        scene.plane.craft.rawValue < 3 && scene.ground.crewAway < 1
    }

    /// 작업대 아래쪽(바퀴·가위 다리·발판). 위에 선 정비사보다 먼저 그린다.
    static func liftBase(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        guard hasMechanics(scene) else { return }
        let away = scene.ground.crewAway
        let (x, h) = lift(away: away)
        r.group(opacity: 1 - away) { r in
            r.fill(.runwayRect(x - 13, g - 4, 26, 5, r: 1.5), 0x6B7A90)
            r.fill(.runwayCircle(x - 8, g + 1.5, 2.4), 0x1B1F2A)
            r.fill(.runwayCircle(x + 8, g + 1.5, 2.4), 0x1B1F2A)
            var scissor = Path.runwayLine(x - 9, g - 4, x + 9, g - 4 - h)
            scissor.addPath(.runwayLine(x + 9, g - 4, x - 9, g - 4 - h))
            r.stroke(scissor, 0x8D99AD, width: 1.4)
            r.fill(.runwayRect(x - 12, g - 6 - h, 24, 3), 0xC9A23A)
        }
    }

    /// 작업대 난간과 정비사가 든 공구(정비 중일 때). 위에 선 정비사보다 나중에 그린다.
    static func liftRail(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        guard hasMechanics(scene) else { return }
        let away = scene.ground.crewAway
        let (x, h) = lift(away: away)
        r.group(opacity: 1 - away) { r in
            var rail = Path()
            rail.move(to: CGPoint(x: x - 12, y: g - 6 - h))
            rail.addLine(to: CGPoint(x: x - 12, y: g - 15 - h))
            rail.addLine(to: CGPoint(x: x + 12, y: g - 15 - h))
            rail.addLine(to: CGPoint(x: x + 12, y: g - 6 - h))
            r.stroke(rail, 0xC9A23A, width: 1.2)
        }
        if away == 0 {
            let wob = CGFloat(sin(scene.time * 3 + 2) * 0.5)
            r.stroke(
                .runwayLine(x + 5, g - 17 - h + wob * 3, x + 12, g - 26 - h + wob * 5), 0xD9734E, width: 1.1, cap: .round)
            r.stroke(
                .runwayLine(x + 9.5, g - 27 - h + wob * 5, x + 14.5, g - 27 - h + wob * 5), 0x8FB7FF, width: 1.6,
                cap: .round)
        }
    }

    /// 앞바퀴 옆 공구 상자와 엔진 옆 공구함.
    static func props(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        guard hasMechanics(scene) else { return }
        let away = CGFloat(scene.ground.crewAway)
        r.group(opacity: Double(1 - away)) { r in
            r.fill(.runwayRect(px + 96 + away * 170, g - 3, 7, 5, r: 1), 0xD9734E)
            r.fill(.runwayRect(px - 40 - away * 190, g - 6, 12, 7, r: 1.5), 0xD9412F)
            var handle = Path()
            handle.move(to: CGPoint(x: px - 38 - away * 190, y: g - 6))
            handle.addQuadCurve(to: CGPoint(x: px - 30 - away * 190, y: g - 6), control: CGPoint(x: px - 34 - away * 190, y: g - 11))
            r.stroke(handle, 0x8D99AD, width: 1)
        }
    }

    /// 발사대와 발사탑(땅에 남는다), 연결 다리, 연료 호스와 흰 김.
    static func launchPad(_ scene: RunwayScene, into r: inout RunwayRecorder) {
        guard scene.ground.launchPad else { return }
        let t = scene.time
        let tx = px + 2
        let op = 1 - min(1, max(0, scene.ground.crewAway))
        r.fill(.runwayRect(px + 12, g - 6, 72, 6, r: 1.5), 0x56627A)
        var legs = Path.runwayLine(px + 20, g - 6, px + 24, g - 11)
        legs.addPath(.runwayLine(px + 76, g - 6, px + 72, g - 11))
        r.stroke(legs, 0x56627A, width: 2)
        var rails = Path.runwayLine(tx, g, tx, g - 94)
        rails.addPath(.runwayLine(tx + 11, g, tx + 11, g - 94))
        r.stroke(rails, 0x7C8BB5, width: 1.6)
        var lattice = Path()
        var y: CGFloat = 0
        while y < 90 {
            lattice.move(to: CGPoint(x: tx, y: g - y))
            lattice.addLine(to: CGPoint(x: tx + 11, y: g - y - 12))
            lattice.move(to: CGPoint(x: tx + 11, y: g - y))
            lattice.addLine(to: CGPoint(x: tx, y: g - y - 12))
            lattice.move(to: CGPoint(x: tx, y: g - y - 12))
            lattice.addLine(to: CGPoint(x: tx + 11, y: g - y - 12))
            y += 12
        }
        r.stroke(lattice, 0x5F6E96, width: 0.8)
        r.fill(.runwayRect(tx - 3, g - 97, 17, 3), 0x7C8BB5)
        r.fill(.runwayCircle(tx + 5.5, g - 100, 1.6), Int(floor(t * 2)) % 2 != 0 ? 0xFF5A4E : 0x7A2A26)
        r.fill(.runwayRect(tx + 11, g - 74, 23 * CGFloat(op), 2.4), 0x9AA8BD)
        r.fill(.runwayRect(tx - 2, g - 50, 15, 2.2), 0xC9A23A)
        let fuel = min(1, max(0, scene.ground.fueling))
        if fuel > 0 {
            var hose = Path()
            hose.move(to: CGPoint(x: tx + 11, y: g - 36))
            hose.addQuadCurve(to: CGPoint(x: tx + 34, y: g - 38), control: CGPoint(x: tx + 20, y: g - 30))
            r.stroke(hose, 0xD9734E, width: 1.6, opacity: fuel)
            for i in 0..<4 {
                let u = (t * 0.7 + Double(i) * 0.25).truncatingRemainder(dividingBy: 1)
                let uu = CGFloat(u)
                r.fill(.runwayCircle(tx + 36 + uu * 8, g - 40 - uu * 16, 2 + uu * 4), 0xEEF2F8, 0.3 * (1 - u) * fuel)
            }
        }
    }
}

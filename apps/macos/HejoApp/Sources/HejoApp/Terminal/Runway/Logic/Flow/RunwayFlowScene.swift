// 흐름 상태를 그릴 장면 값으로 옮긴다(시안 `planeSvg`·`sceneSvg`의 자리 계산 부분). 그림은 그리지 않는다.
import CoreGraphics
import Foundation

extension RunwayFlow {
    /// 기체·깃발·편명 빛·땅 장비·버스를 채운다.
    func fillCraft(_ scene: inout RunwayScene, time t: Double) {
        let engines = phase == .ready || phase == .takeoff
        var plane = RunwayPlane()
        plane.craft = craft
        plane.x = planeX - RunwayTuning.planeX
        plane.y = planeY
        plane.rotation = rot
        plane.door = door
        plane.gearUp = phase == .takeoff ? RunwayTuning.ease(planeY < -30 ? (-planeY - 30) / 40 : 0) : 0
        plane.engines = engines
        plane.beacon = engines && Int(floor(t * 2.5)) % 2 == 0
        plane.fire = fire
        plane.beam = beam
        plane.hover = craft == .ufo ? sin(t * 2.1) * 1.6 : 0
        plane.far = far
        scene.plane = plane

        if flag > 0, let title = topic?.title { scene.flag = RunwayFlag(title: title, unfurl: flag, flying: phase == .takeoff) }
        if glow > 0.01, let code = glowCode { scene.flightCode = code; scene.flightGlow = glow }

        var ground = RunwayGround()
        ground.stairsAway = stairs
        ground.crewAway = crew
        ground.launchPad = craft == .rocket
        ground.fueling = craft == .rocket ? 1 - crew : 0
        ground.smoke = smoke
        scene.ground = ground

        if craft.isOdd && phase == .takeoff, let far {
            scene.mars = min(1, far * 3.5, (1 - far) * 6 + 0.25)
        }

        if bus.stage != .gone || bus.fade > 0 {
            let a = Self.busAt(bus.d)
            let dir = bus.stage == .back ? -a.dir : a.dir
            scene.bus = RunwayBus(
                position: CGPoint(x: a.x, y: a.y),
                facing: bus.stage == .unload ? -1 : dir,
                opacity: bus.stage == .gone || bus.stage == .wait ? bus.fade : min(1, bus.d / 14 + 0.25),
                doorOpen: bus.stage == .unload || bus.stage == .wait,
                moving: bus.stage == .go || bus.stage == .back)
        }
    }

    /// 우주선 불꽃(시안 `fx.fire`).
    var fire: Double {
        guard craft == .rocket else { return 0 }
        switch phase {
        case .takeoff: return far != nil ? 0.55 : min(1, 0.35 + tm / 1.2)
        case .ready: return 0.12
        case .arrive: return tm < RunwayTuning.arriveTime ? 0.55 : 0
        default: return 0
        }
    }

    /// UFO 빛기둥(시안 `fx.beam`). 출발 때는 외계인이 다 올라탈 때까지 켜 둔다.
    var beam: Double {
        guard craft == .ufo else { return 0 }
        switch phase {
        case .closing: return min(1, (1 - crew) * 8)
        case .idle, .arrive, .cancel: return 1 - stairs
        default: return 0
        }
    }

    /// 땅을 덮는 연기의 짙기(우주선). 이륙 중에는 `1 - 경과/5`로 옅어지고(퍼짐은 `min(1, 경과/2.2)`),
    /// 내려앉을 때는 0.7(퍼짐 0.4)이다. 그리기는 단계가 이륙이면 `경과 = 5 × (1 - smoke)`로 퍼짐을 되찾는다.
    var smoke: Double {
        guard craft == .rocket, fire > 0.3 else { return 0 }
        return phase == .takeoff ? max(0, 1 - tm / 5) : 0.7
    }

    /// 정비사·발사 요원(뒤쪽과 땅 위)과 외계인, 그 대사.
    func fillCrew(_ scene: inout RunwayScene, time t: Double) {
        let g = RunwayTuning.ground, px = RunwayTuning.planeX, away = crew, op = 1 - away
        if craft.rawValue < RunwayCraft.rocket.rawValue && op > 0 {
            for (i, home) in RunwayTuning.mechanicHomes.enumerated() {
                let off = away * home.away
                let act: PersonAct = away > 0 ? .walk : (i == 2 ? .phone : .chat)
                if home.lift {
                    let h = RunwayTuning.liftHeight * (1 - away)
                    scene.figures.append(RunwayFigure(look: RunwayCast.mechanics[i], pose: PersonPose(act: act, flip: away > 0, size: RunwayCast.mechanicSize),
                                                      foot: CGPoint(x: home.x + off, y: g - 6 - h), opacity: op, layer: .behind))
                } else {
                    scene.figures.append(RunwayFigure(look: RunwayCast.mechanics[i], pose: PersonPose(act: act, flip: away > 0 ? i != 2 : home.flip, size: RunwayCast.mechanicSize),
                                                      foot: CGPoint(x: home.x + off, y: home.y), opacity: op))
                }
            }
        }
        if craft == .rocket {
            let lines = RunwayTuning.padCrewLines
            if away == 0 { RunwayIncident.say(&scene, px - 16, g - 15, lines[0], t.truncatingRemainder(dividingBy: 9), 1, 3.2) }
            if away > 0 && away < 0.6 { RunwayIncident.say(&scene, px - 16 - away * 120, g - 15, lines[1], away, 0.03, 0.5) }
            if op > 0 {
                let feet = [(RunwayTuning.towerX + 5, g - 50, false), (px - 16 - away * 120, g + 2, away > 0), (px + 124 + away * 150, g + 4, away == 0)]
                for i in 0..<3 {
                    scene.figures.append(RunwayFigure(
                        look: RunwayCast.padCrew[i], pose: PersonPose(act: RunwayCast.padCrewActs[i], flip: feet[i].2, size: RunwayCast.padCrewSizes[i]),
                        foot: CGPoint(x: feet[i].0, y: feet[i].1), opacity: op, layer: i == 0 ? .behind : .ground))
                }
            }
        }
        if craft == .ufo && away < 1 {
            let lines = RunwayTuning.alienLines
            for (i, x0) in RunwayTuning.alienHomes.enumerated() {
                let mv = min(1, away / 0.45), u = min(1, max(0, (away - 0.45 - Double(i) * 0.03) / 0.43))
                let x = x0 + (px + 70 + (Double(i) - 1.5) * 3.5 - x0) * RunwayTuning.ease(mv), y = g + 3 - u * u * 31
                if u < 1 {
                    scene.aliens.append(RunwayAlien(index: i, position: CGPoint(x: x, y: y), opacity: 1 - u * u * 0.9, scale: 1 - u * 0.4, boardingGlow: u))
                }
                if away == 0 && i == 2 { RunwayIncident.say(&scene, x, y - 19, lines[0], t.truncatingRemainder(dividingBy: 7), 0.5, 2.4) }
                if away == 0 && i == 0 { RunwayIncident.say(&scene, x, y - 19, lines[1], t.truncatingRemainder(dividingBy: 7), 3.8, 5.4) }
                if away > 0 && i == 3 { RunwayIncident.say(&scene, x, y - 19, lines[2], away, 0.05, 0.5) }
            }
        }
    }

    /// 지상 유도원과 승객(땅 위는 y 순서, 계단·빛기둥, 문 안쪽).
    func fillPeople(_ scene: inout RunwayScene, time t: Double) {
        let g = RunwayTuning.ground, px = RunwayTuning.planeX
        if phase == .ready || phase == .closing || (phase == .takeoff && tm < RunwayTuning.marshalFade) {
            let o = phase == .closing ? min(1, tm) : phase == .takeoff ? 1 - tm / RunwayTuning.marshalFade : 1
            scene.figures.append(RunwayFigure(look: RunwayCast.marshal, pose: PersonPose(act: .stand, flip: true, size: RunwayCast.marshalSize),
                                              foot: CGPoint(x: RunwayTuning.marshal.x, y: RunwayTuning.marshal.y), opacity: o))
        }
        let len = Self.pathLength, stl = Self.stairLength, top = RunwayTuning.stairTop, bot = RunwayTuning.stairBottom
        var ground: [RunwayFigure] = [], climb: [RunwayFigure] = [], enter: [RunwayFigure] = []
        for q in walkers {
            let mv = q.moving || q.back
            var pose = PersonPose(act: q.pause > 0 ? .phone : !mv ? .stand : (q.run && q.s < len - 30 ? .run : .walk), flip: true, size: CGFloat(q.size))
            if q.s < len || q.back {
                let a = Self.along(q.s), k = min(1, (len - q.s) / 60)
                pose.flip = (a.dx < 0) != q.back
                ground.append(RunwayFigure(look: q.look, pose: pose, foot: CGPoint(x: a.x + a.nx * q.off * k, y: a.y + a.ny * q.off * k),
                                           opacity: q.fade * min(1, q.s / 8 + 0.2)))
            } else if craft == .ufo && q.s < len + stl {                          // 빛기둥 안으로 걸어 들어가 둥실 떠올라 빨려 들어간다
                let u = (q.s - len) / stl, wk = min(1, u / 0.3), up = max(0, (u - 0.3) / 0.7)
                let cx = px + 70 + sin(t * 2.6 + q.look.phase * 6) * 2.2 * up
                pose.act = up > 0 ? .stand : .walk
                pose.size = CGFloat(q.size * (1 - up * 0.35))
                climb.append(RunwayFigure(look: q.look, pose: pose, foot: CGPoint(x: bot.x + 1 + (cx - bot.x - 1) * wk, y: g + 3 - up * up * 31),
                                          opacity: 1 - up * up * 0.8, layer: .stairs, tilt: sin(t * 3 + q.look.phase * 9) * 9 * up, levitationGlow: up))
            } else if craft == .ufo {                                             // 다 올라가면 사라진다
            } else if q.s < len + stl {                                           // 계단: 한 칸씩 디디며 오른다
                let steps = Double(RunwayTuning.stairSteps)
                let u = (q.s - len) / stl, st = floor(u * steps), f = u * steps - st
                let uu = (st + min(1, f * 1.6)) / steps, hop = sin(min(1, f * 1.6) * .pi) * 1.2
                climb.append(RunwayFigure(look: q.look, pose: pose, foot: CGPoint(x: bot.x + 1 + (top.x - bot.x) * uu, y: bot.y + (top.y - bot.y) * uu - hop),
                                          layer: .stairs))
            } else {                                                              // 문턱을 넘어 기내로: 문 안쪽에서만 보인다
                let u = min(1, (q.s - len - stl) / RunwayTuning.enterDepth)
                enter.append(RunwayFigure(look: q.look, pose: pose, foot: CGPoint(x: top.x - u * 8, y: top.y), opacity: max(0, q.fade), layer: .enteringDoor))
            }
        }
        ground.sort { $0.foot.y < $1.foot.y }
        scene.figures += ground + climb + enter
    }
}

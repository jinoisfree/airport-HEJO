// 뒤늦은 경찰과 강도 소동. 시안의 `newHeist`·`stepHeist`와 `sceneSvg`의 경찰 블록을 옮겼다.
// 입력은 단계·단계 경과 시간·기체 종류·장면 시각뿐이다.
import CoreGraphics
import Foundation

/// 강도 한 명.
struct RunwayRobber: Equatable, Sendable {
    enum Escape: Equatable, Sendable { case bus, foot }
    var look: PersonLook
    var x: Double
    var y: Double
    /// 내린 뒤 달려가 서는 x.
    var targetX: Double
    var out = false
    var escape: Escape
    /// 스쿨버스에 다시 탔다.
    var gone = false
    var sack: Bool
    var cap: Bool
    var act: PersonAct = .run
}

/// 강도 소동 한 번.
struct RunwayHeist: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        /// 스쿨버스가 들어오는 중.
        case arriving
        /// 한 명씩 내려 기체 쪽으로 달려간다.
        case out
        /// 경찰을 보고 달아난다.
        case flee
    }
    var stage = Stage.arriving
    var busX = RunwayTuning.schoolBusFrom
    var tm = 0.0
    var fleeT = 0.0
    /// 스쿨버스가 떠난 뒤 지난 시간(0이면 아직 서 있다).
    var goT = 0.0
    var robbers: [RunwayRobber]
    /// 일이 이륙 없이 끝나 강도들이 그냥 버스로 돌아간다(경찰·대사 없음).
    var calledOff = false

    init(rng: inout SeededRandom, count: Int? = nil) {
        let drawn = RunwayTuning.robberCount.lowerBound + rng.index(RunwayTuning.robberCount.count)
        let n = count ?? drawn
        let g = RunwayTuning.ground, sbx = RunwayTuning.schoolBusStop
        robbers = (0..<n).map { i in
            let look = RunwayCast.robber(&rng)
            let escape: RunwayRobber.Escape = rng.next() < RunwayTuning.robberBusChance ? .bus : .foot
            let sack = rng.next() < 0.5, cap = rng.next() < 0.4
            return RunwayRobber(look: look, x: -99, y: g + 2 + Double(i % 3) * 1.4, targetX: sbx + 36 + Double(i) * 7.5,
                                escape: escape, sack: sack, cap: cap)
        }
        robbers[0].escape = .bus                                               // 버스 조와 도보 조가 적어도 한 명씩
        robbers[n - 1].escape = .foot
    }

    /// 강도들이 모두 내리고 조금 지났다(시안 `heistReady`). 이때부터 기억해 둔 끝 신호로 이륙한다.
    var allOutAndSettled: Bool {
        stage == .out
            && tm > RunwayTuning.alightFirst + Double(robbers.count) * RunwayTuning.alightEach + RunwayTuning.heistSettle
    }

    var alighted: Int { robbers.filter(\.out).count }

    mutating func step(dt: Double, phase: RunwayPhase, phaseTime: Double) {
        tm += dt
        let sbx = RunwayTuning.schoolBusStop
        switch stage {
        case .arriving:
            busX = min(sbx, busX + RunwayTuning.schoolBusSpeed * dt)
            if busX >= sbx { stage = .out; tm = 0 }
        case .out:
            for i in robbers.indices where tm > RunwayTuning.alightFirst + Double(i) * RunwayTuning.alightEach {
                if !robbers[i].out { robbers[i].out = true; robbers[i].x = sbx + 20 }
                robbers[i].x = min(robbers[i].targetX, robbers[i].x + RunwayTuning.robberSpeed * dt)
                robbers[i].act = robbers[i].x < robbers[i].targetX ? .run : .chat
            }
            if phase == .takeoff && phaseTime > RunwayTuning.fleeAt { stage = .flee; fleeT = 0 }   // 경찰을 봤다
        case .flee:
            fleeT += dt
            for i in robbers.indices where robbers[i].out && !robbers[i].gone {
                robbers[i].act = .run
                if robbers[i].escape == .bus && goT == 0 {                     // 버스로 되돌아가 탄다
                    robbers[i].x -= RunwayTuning.robberBackSpeed * dt
                    if robbers[i].x <= sbx + 20 { robbers[i].gone = true }
                } else {                                                       // 뛰어서 달아난다
                    robbers[i].x += RunwayTuning.robberFleeSpeed * dt
                }
            }
            let boarded = robbers.allSatisfy { $0.escape != .bus || $0.gone || !$0.out }
            if goT > 0 || fleeT > RunwayTuning.busLeavesAfter || boarded {
                goT += dt
                busX += min(104, 25 + 95 * goT) * dt
                for i in robbers.indices where robbers[i].escape == .bus && !robbers[i].gone { robbers[i].escape = .foot }
            }
        }
    }

    /// 이륙 없이 끝났다: 내린 강도는 모두 버스로 돌아가고 버스가 떠난다.
    mutating func callOff() {
        guard !calledOff else { return }
        calledOff = true
        for i in robbers.indices { robbers[i].escape = .bus }
        if stage != .flee { stage = .flee; fleeT = 0 }
    }
}

/// 소동과 뒤늦은 경찰의 상태.
struct RunwayIncident: Equatable, Sendable {
    var heist: RunwayHeist?
    /// 다음 기체가 들어올 때 경찰이 차로 돌아가 떠난다(소동이 없던 이륙 뒤).
    var copsLeave = false
    /// 시험용: 소동을 늘 일으키거나(`true`) 막는다(`false`). `nil`이면 확률대로.
    var forceHeist: Bool?
    /// 시험용: 강도 수를 정한다.
    var forceRobbers: Int?

    /// 소동이 없거나 강도들이 모두 내린 뒤다.
    var heistReady: Bool { heist?.allOutAndSettled ?? true }

    mutating func roll(_ rng: inout SeededRandom) -> Bool {
        let drawn = rng.next() < RunwayTuning.heistChance
        return forceHeist ?? drawn
    }

    mutating func begin(_ rng: inout SeededRandom) { heist = RunwayHeist(rng: &rng, count: forceRobbers) }

    mutating func step(dt: Double, phase: RunwayPhase, phaseTime: Double, width: Double) {
        guard var h = heist else { return }
        h.step(dt: dt, phase: phase, phaseTime: phaseTime)
        heist = h.calledOff && h.busX > width + 60 ? nil : h
    }

    // MARK: 장면

    /// 스쿨버스·강도·경찰 차량·특공대와 그 대사를 장면에 더한다.
    func fill(_ scene: inout RunwayScene, phase: RunwayPhase, phaseTime tk: Double, craft: RunwayCraft, time t: Double) {
        let g = RunwayTuning.ground, px = RunwayTuning.planeX, sbx = RunwayTuning.schoolBusStop
        let cars = RunwayTuning.copCars
        let shift = heist != nil ? RunwayTuning.heistCopShift : 0
        let door = cars[0].stop + shift + 10
        let targets = heist != nil ? [sbx + 30, sbx + 38, sbx + 46, sbx + 54, sbx + 62] : [px - 50, px - 39, px - 28, px - 17, px - 6]
        let endFade = phase == .takeoff ? min(1, (RunwayTuning.oddTakeoffTime - tk) * 2.5) : 1
        if let h = heist {
            let fade = max(0, endFade)
            scene.vehicles.append(RunwayVehicle(kind: .schoolBus, x: h.busX, opacity: fade * min(1, (h.busX + 70) / 30),
                                                moving: h.stage == .arriving || h.goT > 0, sirenPhase: false))
            let lines = !h.calledOff
            for (i, r) in h.robbers.enumerated() where r.out && !r.gone {
                let pose = PersonPose(act: r.act, flip: h.stage == .flee && r.escape == .bus && h.goT == 0, size: RunwayCast.robberSize)
                scene.figures.append(RunwayFigure(look: r.look, pose: pose, foot: CGPoint(x: r.x, y: r.y), opacity: fade,
                                                  robber: RobberGear(sack: r.sack, cap: r.cap, armUp: r.act == .chat)))
                guard lines else { continue }
                if h.stage == .flee && h.fleeT < 1.3 && i < 3 {
                    Self.bubble(&scene, r.x, r.y - 16 - Double(i % 2) * 8, RunwayTuning.robberFleeLines[i], min(h.fleeT * 8, (1.3 - h.fleeT) * 5))
                }
                if h.stage == .out {
                    let a = RunwayTuning.robberArrivalLines
                    if i == 0 { Self.say(&scene, r.x, r.y - 16, a[0], h.tm, 0.7, 2) }
                    if i == 2 { Self.say(&scene, r.x, r.y - 24, a[1], h.tm, 1.5, 2.9) }
                    if i == 1 { Self.say(&scene, r.x, r.y - 16, a[2], h.tm, 2.4, 4) }
                    if i == 0 { Self.say(&scene, r.x, r.y - 24, a[3], h.tm, 3.4, 4.8) }
                    if phase == .takeoff {
                        let b = RunwayTuning.robberTakeoffLines
                        if i == 1 { Self.say(&scene, r.x, r.y - 16, b[0], tk, 0.5, 1.6) }
                        if i == 2 { Self.say(&scene, r.x, r.y - 24, b[1], tk, 1, 2.3) }
                        if i == 0 { Self.say(&scene, r.x, r.y - 16, b[2], tk, 1.5, 2.4) }
                    }
                }
                if h.stage == .flee && r.escape == .foot && i == h.robbers.count - 1 {
                    Self.say(&scene, r.x, r.y - 16, RunwayTuning.robberLeftBehindLine, h.fleeT, 1.7, 3.2)
                }
            }
            if lines && h.goT > 0 { Self.say(&scene, h.busX + 4, g - 27, RunwayTuning.robberDriveLine, h.goT, 0.3, 1.7) }
        }
        if craft.isOdd && phase == .takeoff && tk > RunwayTuning.copsAppearAfter {
            let chase = heist.map { $0.goT > 0 } ?? false
            for n in cars.indices.reversed() where tk >= cars[n].at {
                let c = cars[n], a = RunwayTuning.ease(min(1, (tk - c.at) / 1.7))
                var x = -50 + (c.stop + shift + 50) * a
                if chase, let h = heist {                                       // 버스를 뒤쫓는다(따라잡지는 못한다)
                    x = max(x, min(h.busX - 48 - Double(n) * 42, c.stop + shift + 110 * pow(max(0, h.goT - 0.25 - Double(n) * 0.2), 1.4)))
                }
                scene.vehicles.append(RunwayVehicle(kind: c.kind, x: x, opacity: min(1, (tk - c.at) * 3) * max(0, endFade),
                                                    moving: a < 1 || chase, sirenPhase: Self.siren(t, c.kind)))
                if chase, let h = heist {
                    if n == 0 { Self.say(&scene, x, g - 22, RunwayTuning.copHeistLines[2], h.goT, 1, 2.5) }
                    if n == 2 { Self.say(&scene, x, g - 18, RunwayTuning.copHeistLines[3], h.goT, 2.2, 3.6) }
                }
            }
            for i in 0..<5 {
                let o = min(1, max(0, (tk - 2.5 - Double(i) * 0.2) / 0.9))
                guard o > 0 else { continue }
                let run = heist.map { $0.stage == .flee ? max(0, $0.fleeT - 0.5 - Double(i) * 0.08) : 0 } ?? 0
                let x = door + (targets[i] - door) * RunwayTuning.ease(o) + run * 41, y = g + 3 + Double(i % 3) * 1.3
                let pose = PersonPose(act: o < 1 || run > 0 ? .run : .stand, flip: false, size: RunwayCast.swatSize)
                scene.figures.append(RunwayFigure(look: RunwayCast.swat[i], pose: pose, foot: CGPoint(x: x, y: y),
                                                  opacity: max(0, endFade), tilt: o < 1 || heist != nil ? 0 : 7))
                if heist == nil {
                    let b = tk - 3.9 - Double(i) * 0.5
                    if b > 0 { Self.bubble(&scene, x + Double(i - 2) * 3, y - 16 - (i % 2 == 1 ? 9 : 0), RunwayTuning.sighs[i], min(b * 6, (RunwayTuning.oddTakeoffTime - tk) * 4)) }
                } else {
                    let lines = RunwayTuning.copHeistLines
                    if i == 0 { Self.say(&scene, x, y - 17, lines[0], tk, 2.9, 4.2) }
                    if i == 3 { Self.say(&scene, x, y - 25, lines[1], tk, 3.4, 4.7) }
                    if i == 2 { Self.say(&scene, x, y - 17, lines[4], tk, 5.6, 7.2) }
                }
            }
        } else if copsLeave && phase == .arrive {
            let back = RunwayTuning.ease(min(1, tk / 1.2))
            for n in cars.indices {
                let c = cars[n]
                let go = RunwayTuning.ease(min(1, max(0, (tk - 1.3 - Double(2 - n) * 0.25) / 1.7)))
                scene.vehicles.append(RunwayVehicle(kind: c.kind, x: c.stop - go * (c.stop + 60), opacity: 1 - go * go,
                                                    moving: go > 0, sirenPhase: Self.siren(t, c.kind)))
            }
            if back < 1 {
                for i in 0..<5 {
                    let x = targets[i] + (door - targets[i]) * back
                    scene.figures.append(RunwayFigure(look: RunwayCast.swat[i], pose: PersonPose(act: .walk, flip: true, size: RunwayCast.swatSize),
                                                      foot: CGPoint(x: x, y: g + 3 + Double(i % 3) * 1.3), opacity: 1 - back * back))
                }
            }
        }
    }

    static func siren(_ t: Double, _ kind: RunwayVehicle.Kind) -> Bool {
        Int(floor(t * 7 + (kind == .swatSUV ? 1 : 0))) % 2 == 1
    }

    /// 정해진 동안만 뜨는 말풍선(시안 `sayFor`).
    static func say(_ scene: inout RunwayScene, _ x: Double, _ y: Double, _ text: String, _ now: Double, _ t0: Double, _ t1: Double) {
        if now > t0 && now < t1 { bubble(&scene, x, y, text, min((now - t0) * 8, (t1 - now) * 5)) }
    }

    /// 말풍선 하나(시안 `sayBubble`). 크기는 0…1로 자르고, 0이면 넣지 않는다.
    static func bubble(_ scene: inout RunwayScene, _ x: Double, _ y: Double, _ text: String, _ k: Double) {
        let scale = max(0, min(1, k))
        guard scale > 0 else { return }
        scene.bubbles.append(RunwayBubble(text: text, anchor: CGPoint(x: x, y: y), scale: scale))
    }
}

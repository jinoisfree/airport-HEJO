// 활주로 단계 흐름과 기체·버스·승객·정비 계산. 시안의 `step`·`start`·`done`을 옮겼다.
import CoreGraphics
import Foundation

/// 승객 한 명(시안 `mkWalker`). `s`는 버스 문에서 계단 아래까지의 길과 계단을 이은 거리.
struct RunwayWalker: Equatable, Sendable {
    var id: Int
    var look: PersonLook
    var size: Double
    var s = 0.0
    var back = false
    var fade = 1.0
    var v: Double
    var off: Double
    var pause = 0.0
    var pauseAt: Double
    var run: Bool
    var moving = false
}

/// 버스(시안 `bus`): 없음 → 무빙워크 끝에서 태움 → 감 → 내려 줌 → 돌아감 → 없음.
struct RunwayBusState: Equatable, Sendable {
    enum Stage: Equatable, Sendable { case gone, wait, go, unload, back }
    var stage = Stage.gone
    var d = 0.0
    /// 아직 내리지 않은 손님 수.
    var n = 0
    var tm = RunwayTuning.busFirstWait
    var fade = 0.0
}

/// 맡은 주제.
struct RunwayTopic: Equatable, Sendable {
    var id: String
    var title: String
    var flightCode: String
}

struct RunwayFlow: Equatable, Sendable {
    var phase = RunwayPhase.idle
    /// 단계 경과 시간.
    var tm = 0.0
    var craft = RunwayCraft.jet
    /// 기체 주 바퀴의 x(칸 좌표)와 땅에서의 높이 변화(위가 음수).
    var planeX = RunwayTuning.planeX
    var planeY = 0.0
    var rot = 0.0
    var stairs = 0.0
    var door = 1.0
    var crew = 0.0
    var flag = 0.0
    var glow = 0.0
    var far: Double?
    /// 끝 신호를 받았지만 아직 이륙하지 못했다(한 번만 쓴다).
    var wantGo = false
    var heistRoll = false
    var topic: RunwayTopic?
    /// 편명 빛에 쓰는 편명(이륙이 끝난 뒤 꺼질 때까지 남는다).
    var glowCode: String?
    var bus = RunwayBusState()
    var walkers: [RunwayWalker] = []
    var spawnT = 0.0
    var nextWalkerID = 0
    /// 이륙을 시작한 횟수(시험에서 '정확히 한 번'을 본다).
    var takeoffs = 0

    // MARK: 길

    static let pathSegments: [Double] = segments(RunwayTuning.walkPath)
    static let pathLength = pathSegments.reduce(0, +)
    static let busSegments: [Double] = segments(RunwayTuning.busPath)
    static let busLength = busSegments.reduce(0, +)
    static let stairLength = hypot(RunwayTuning.stairBottom.x - RunwayTuning.stairTop.x, RunwayTuning.stairBottom.y - RunwayTuning.stairTop.y)

    private static func segments(_ p: [(x: Double, y: Double)]) -> [Double] {
        (1..<p.count).map { hypot(p[$0].x - p[$0 - 1].x, p[$0].y - p[$0 - 1].y) }
    }

    /// 걷는 길 위 `s`의 자리와 길의 법선(시안 `along`).
    static func along(_ s: Double) -> (x: Double, y: Double, nx: Double, ny: Double, dx: Double) {
        var r = max(0, min(pathLength, s))
        let p = RunwayTuning.walkPath
        for i in pathSegments.indices {
            if r <= pathSegments[i] || i == pathSegments.count - 1 {
                let u = r / pathSegments[i], a = p[i], b = p[i + 1]
                return (a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, -(b.y - a.y) / pathSegments[i], (b.x - a.x) / pathSegments[i], b.x - a.x)
            }
            r -= pathSegments[i]
        }
        return (p[0].x, p[0].y, 0, 0, 0)
    }

    /// 버스 길 위 `d`의 자리와 나아가는 방향(시안 `busAt`).
    static func busAt(_ d: Double) -> (x: Double, y: Double, dir: Double) {
        var r = max(0, min(busLength, d))
        let p = RunwayTuning.busPath
        for i in busSegments.indices {
            if r <= busSegments[i] || i == busSegments.count - 1 {
                let u = r / busSegments[i], a = p[i], b = p[i + 1]
                return (a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, b.x >= a.x ? 1 : -1)
            }
            r -= busSegments[i]
        }
        return (p[0].x, p[0].y, 1)
    }

    // MARK: 명령

    mutating func start(_ topic: RunwayTopic, rng: inout SeededRandom, incident: inout RunwayIncident) -> Bool {
        guard phase == .idle else { return false }
        phase = .closing; tm = 0; wantGo = false
        incident.heist = nil
        heistRoll = craft.isOdd ? incident.roll(&rng) : false
        self.topic = topic
        glowCode = topic.flightCode
        return true
    }

    /// 끝 신호(시안 `done`). 물러남 중이거나 강도들이 아직 다 내리지 않았으면 기억해 둔다.
    mutating func finish(incident: RunwayIncident) {
        if phase == .closing || (phase == .ready && !incident.heistReady) { wantGo = true; return }
        guard phase == .ready else { return }
        beginTakeoff()
    }

    /// 물러남을 건너뛰고 곧바로 이륙한다. 계단 위 승객은 그대로 기내로 사라지고 땅 위 승객은 버스로 돌아간다.
    mutating func startAndFinish(_ topic: RunwayTopic, rng: inout SeededRandom, incident: inout RunwayIncident) {
        guard start(topic, rng: &rng, incident: &incident) else { return }
        heistRoll = false
        door = 0; stairs = 1; crew = 1
        walkers.removeAll { $0.s >= Self.pathLength && !$0.back }
        beginTakeoff()
    }

    /// 이륙 없이 끝났다: 깃발을 내리고 문을 열고 계단차와 정비 무리가 돌아온다.
    mutating func cancel(incident: inout RunwayIncident) {
        guard (phase == .closing || phase == .ready) && !wantGo else { return }
        phase = .cancel; tm = 0; heistRoll = false
        incident.heist?.callOff()
    }

    mutating func beginTakeoff() {
        phase = .takeoff; tm = 0; wantGo = false; takeoffs += 1
    }

    // MARK: 한 걸음

    mutating func step(dt: Double, width: Double, rng: inout SeededRandom, incident: inout RunwayIncident) {
        tm += dt
        let working = phase == .closing || phase == .ready || phase == .takeoff
        glow += ((working ? 1 : 0) - glow) * min(1, dt * RunwayTuning.glowRate)   // 편명 빛: 서서히 켜지고 서서히 꺼진다
        let boarding = phase == .idle
        stepBus(dt: dt, boarding: boarding, rng: &rng)
        stepWalkers(dt: dt, boarding: boarding, rng: &rng)
        let onStairs = walkers.contains { !$0.back }
        switch phase {
        case .idle:
            break
        case .closing:
            if !onStairs {
                door = max(0, door - dt * RunwayTuning.doorCloseRate)
                stairs = min(1, stairs + dt * RunwayTuning.stairsAwayRate)
            }
            crew = min(1, crew + dt * RunwayTuning.crewAwayRate)
            if door <= 0 && stairs >= 1 && crew >= 1 {
                phase = .ready; tm = 0
                if heistRoll { incident.begin(&rng) }
                if wantGo && incident.heistReady { beginTakeoff() }
            }
        case .ready:
            flag = min(1, flag + dt * RunwayTuning.flagRate)
            if wantGo && incident.heistReady { beginTakeoff() }
        case .takeoff:
            stepTakeoff(width: width, rng: &rng, incident: &incident, dt: dt)
        case .arrive:
            let k = RunwayTuning.ease(min(1, tm / RunwayTuning.arriveTime))
            planeX = RunwayTuning.arriveFromX + (RunwayTuning.planeX - RunwayTuning.arriveFromX) * k
            if craft == .rocket { planeX = RunwayTuning.planeX; planeY = -(1 - k) * (RunwayTuning.height + 140) }   // 우주선: 위에서 곧게 내려앉는다
            if tm > RunwayTuning.arriveTime { returnCrew(dt) }
            if tm > RunwayTuning.arriveTime && stairs <= 0 && crew <= 0 && door >= 1 { becomeIdle() }
        case .cancel:
            flag = max(0, flag - dt * RunwayTuning.flagRate)
            returnCrew(dt)
            if stairs <= 0 && crew <= 0 && door >= 1 && flag <= 0 { becomeIdle() }
        }
        incident.step(dt: dt, phase: phase, phaseTime: tm, width: width)
    }

    private mutating func returnCrew(_ dt: Double) {
        stairs = max(0, stairs - dt * RunwayTuning.returnRate)
        crew = max(0, crew - dt * RunwayTuning.returnRate)
        if stairs <= 0 { door = min(1, door + dt * RunwayTuning.doorOpenRate) }
    }

    mutating func becomeIdle() {
        phase = .idle; tm = 0; planeX = RunwayTuning.planeX; planeY = 0; rot = 0; far = nil; flag = 0
        topic = nil; wantGo = false; heistRoll = false
    }

    /// 새 기체: 방금 떠난 종류를 뺀 넷 가운데 고르게 뽑는다(같은 종류가 연달아 들어오지 않는다).
    mutating func swapCraft(_ rng: inout SeededRandom) {
        craft = rng.pick(RunwayCraft.allCases.filter { $0 != craft })
    }

    private mutating func stepTakeoff(width: Double, rng: inout SeededRandom, incident: inout RunwayIncident, dt: Double) {
        flag = min(1, flag + dt * RunwayTuning.flagRate)
        let odd = craft.isOdd, ease = RunwayTuning.ease
        let k = min(1, tm / (odd ? RunwayTuning.oddTakeoffTime : RunwayTuning.takeoffTime))
        planeX = RunwayTuning.planeX + k * k * RunwayTuning.takeoffRun(width: width)   // 점점 빨라지며 달린다
        let up = max(0, (k - 0.58) / 0.42)
        rot = -13 * ease(min(1, (k - 0.5) / 0.2))
        planeY = -ease(up) * 150
        if odd {                                                               // ① 위로 솟아 화면 밖으로 → ② 멀리 작아진 모습으로 화성까지
            let a = min(1, k / 0.38), h = RunwayTuning.height
            rot = 0
            planeX = RunwayTuning.planeX + (craft == .ufo ? a * a * 26 : 0)
            planeY = craft == .rocket
                ? -pow(max(0, a - 0.1) / 0.9, 2.3) * (h + 150)
                : -(0.12 * ease(min(1, a * 3)) + 0.88 * a * a * a) * (h + 40)
            far = k > 0.38 ? (k - 0.38) / 0.62 : nil
        }
        if k >= 1 {
            incident.copsLeave = odd && incident.heist == nil
            incident.heist = nil
            far = nil; phase = .arrive; tm = 0; flag = 0; rot = 0; planeY = 0; planeX = RunwayTuning.arriveFromX
            swapCraft(&rng)
        }
    }

    // MARK: 버스와 승객

    private mutating func stepBus(dt: Double, boarding: Bool, rng: inout SeededRandom) {
        let len = Self.busLength
        func speed(_ d: Double) -> Double {
            RunwayTuning.busBaseSpeed + RunwayTuning.busExtraSpeed * sin(min(1, max(0.05, d / len)) * .pi)
        }
        bus.tm -= dt
        switch bus.stage {
        case .gone:
            bus.fade = max(0, bus.fade - dt * RunwayTuning.busFadeOut)
            if boarding && bus.tm <= 0 {
                bus.stage = .wait; bus.d = 0
                bus.n = RunwayTuning.busPassengers.lowerBound + Int(rng.next() * Double(RunwayTuning.busPassengers.count))
                bus.tm = RunwayTuning.busLoadTime.base + rng.next() * RunwayTuning.busLoadTime.spread
            }
        case .wait:
            bus.fade = min(1, bus.fade + dt * RunwayTuning.busFadeIn)
            if !boarding { bus.stage = .gone; bus.tm = 0 } else if bus.tm <= 0 { bus.stage = .go }
        case .go:
            bus.d += speed(bus.d) * dt
            if !boarding { bus.stage = .back } else if bus.d >= len { bus.d = len; bus.stage = .unload; spawnT = RunwayTuning.firstAlightDelay }
        case .unload:
            spawnT -= dt
            if boarding && bus.n > 0 && spawnT <= 0 {
                let a = makeWalker(pair: nil, rng: &rng)
                walkers.append(a); bus.n -= 1
                if bus.n > 0 && rng.next() < RunwayTuning.pairChance {           // 둘이 같이 내리기도 한다
                    walkers.append(makeWalker(pair: a, rng: &rng)); bus.n -= 1
                }
                spawnT = rng.next() < RunwayTuning.quickAlightChance                // 내리는 간격도 들쭉날쭉
                    ? RunwayTuning.quickAlight.base + rng.next() * RunwayTuning.quickAlight.spread
                    : RunwayTuning.slowAlight.base + rng.next() * RunwayTuning.slowAlight.spread
            }
            let near = walkers.contains { $0.s < RunwayTuning.busWaitsWhileNear || $0.back }
            if (bus.n <= 0 || !boarding) && !near { bus.stage = .back }
        case .back:
            bus.d -= speed(bus.d) * dt
            if bus.d <= 0 { bus.d = 0; bus.stage = .gone; bus.tm = RunwayTuning.busGap.base + rng.next() * RunwayTuning.busGap.spread }
        }
    }

    private mutating func makeWalker(pair: RunwayWalker?, rng: inout SeededRandom) -> RunwayWalker {
        let drawn = RunwayCast.passenger(&rng)
        var look = drawn.look
        let k = rng.next()
        let v = RunwayTuning.walkSpeed.base + rng.next() * RunwayTuning.walkSpeed.spread
        let off = (rng.next() - 0.5) * RunwayTuning.walkOffset
        let pauseAt = rng.next() < RunwayTuning.pauseChance ? RunwayTuning.pauseAt.base + rng.next() * RunwayTuning.pauseAt.spread : -1
        var run = false, speed = v
        if case .fun = look.role {} else if k < RunwayTuning.runChance {
            run = true; speed = RunwayTuning.runSpeed; look.bag = .backpack; look.skirt = false
        }
        var w = RunwayWalker(id: nextWalkerID, look: look, size: drawn.size, v: speed, off: off, pauseAt: pauseAt, run: run)
        nextWalkerID += 1
        if let pair {
            w.v = pair.v; w.off = pair.off + 7; w.pauseAt = -1; w.run = false; w.s = pair.s - 2
        }
        return w
    }

    private mutating func stepWalkers(dt: Double, boarding: Bool, rng: inout SeededRandom) {
        let len = Self.pathLength, stl = Self.stairLength
        walkers.sort { $0.s != $1.s ? $0.s > $1.s : $0.id < $1.id }          // 앞선 사람부터
        var ahead = Double.infinity
        for i in walkers.indices {
            var q = walkers[i]
            defer { walkers[i] = q }
            if q.back { q.s -= RunwayTuning.backSpeed * dt; q.fade = min(q.fade, max(0, q.s / 14)); continue }
            if !boarding && q.s < len { q.back = true; continue }              // 아직 계단에 못 오른 사람은 돌아간다
            q.moving = false
            if q.pause > 0 {
                q.pause -= dt
            } else if q.pauseAt > 0 && q.s >= q.pauseAt && q.s < len - 12 {
                q.pause = RunwayTuning.pauseTime.base + rng.next() * RunwayTuning.pauseTime.spread; q.pauseAt = -1
            } else {
                let v = q.s < len ? q.v : q.s < len + stl ? RunwayTuning.stairSpeed : RunwayTuning.doorSpeed
                let lim = ahead - (q.s < len ? RunwayTuning.gapOnGround : RunwayTuning.gapOnStairs)   // 앞사람과 붙지 않는다(줄이 생긴다)
                let ns = min(q.s + v * dt, lim)
                if ns > q.s { q.s = ns; q.moving = true }
            }
            if q.s >= len - 30 { q.run = false }
            if q.s > len + stl + RunwayTuning.enterDepth { q.fade -= dt * RunwayTuning.enterFade }   // 문 안으로 들어가 사라진다
            ahead = q.s
        }
        walkers.removeAll { $0.fade <= 0 || $0.s <= -5 }
    }
}

// 무빙워크 장면 계산(시안 people-mock.html의 `stepSim`·`stepArrest`). 화면·시계를 모르는 순수 계산이다.
// 좌표는 시안 단위(폭 28), y는 벨트 위쪽에서의 거리이고 사람들은 `길이 + 26`을 돌고 다시 위에서 나온다.
import CoreGraphics
import Foundation

/// 끝난 추격 한 번의 기록(시험과 집계용).
struct BeltChaseRecord: Equatable, Sendable {
    var character: FunCharacter
    var squad: Int
    var caught: Bool
    var fell: Bool
    /// 넘어진 뒤 잡히기까지의 시간(넘어지지 않았거나 놓쳤으면 `nil`).
    var fallToCatch: Double?
    /// 검거 지점(보이는 길이에 대한 비율, 놓쳤으면 `nil`).
    var catchFraction: Double?
    /// 추격이 있던 벨트 길이.
    var length: CGFloat
}

/// 둘레 사람이 놀란 일.
enum BeltReaction: Equatable, Sendable { case passBy, arrest }

struct BeltSimulation: Sendable {
    // MARK: 상태

    private(set) var riders: [BeltRider]
    private(set) var squad: [Trooper] = []
    private(set) var length: CGFloat
    /// 장면 시각(초). 걸음 위상과 이야기 말풍선에 쓴다.
    private(set) var time: Double = 0
    /// 지금까지 돈 계산 걸음 수.
    private(set) var steps = 0
    private var random: SeededRandom
    private var chase: Chase?
    private var nextTrooperID = 10_000
    /// 걸음마다 다시 쓰는 움직임 계산 칸.
    private var lanes: [Lane] = []

    /// 켜면 끝난 추격·놀람·캐릭터 차례를 모은다(시험용, 앱에서는 끈다).
    var recordsEvents = false
    private(set) var finishedChases: [BeltChaseRecord] = []
    private(set) var reactions: [BeltReaction] = []
    private(set) var appearances: [FunCharacter] = []
    /// 뛰는 사람이 스쳐 밀고 느낌표를 띄운 횟수.
    private(set) var brushes = 0

    struct Trooper: Equatable, Sendable {
        let id: Int
        var look: PersonLook
        var act: PersonAct
        var flip: Bool
        var size: CGFloat
        /// 캐릭터를 기준으로 한 자리(옆·앞뒤).
        var slot: CGPoint
        var speed: CGFloat
        var x: CGFloat
        var y: CGFloat
        var leaving = false
    }

    enum ChaseState: Equatable, Sendable { case free, chase, fallen, held, escort }

    /// 재미있는 캐릭터의 추격 상태(시안의 `fun.st` 등). 결과는 `plan`에서 미리 정한다.
    struct Chase: Sendable {
        var index: Int
        var character: FunCharacter
        var state: ChaseState = .free
        var squadSize = 2
        var willFall = false
        var catcher = false
        var fallAt = 0.0
        var trigger: CGFloat = 0
        var clock = 0.0
        var fell = false
        var fallStartedAt = 0.0
        var previousY: CGFloat?
    }

    var span: CGFloat { length + BeltTuning.spanMargin }
    var chaseState: ChaseState? { chase?.state }
    var funCharacter: FunCharacter? { chase?.character }

    // MARK: 만들기

    /// - Parameters:
    ///   - count: 사람 수(특공대 제외).
    ///   - length: 보이는 벨트 길이(시안 단위).
    ///   - seed: 구성 씨앗(`BeltSeed.make`).
    ///   - warmUp: 처음에 미리 돌릴 시간(자연스러운 장면에서 시작).
    init(count: Int, length: CGFloat, seed: UInt32, warmUp: Double = BeltTuning.warmUp, recordsEvents: Bool = false) {
        let cast = BeltCast.make(count: count, length: length, seed: seed)
        riders = cast.riders
        random = cast.random
        self.length = length
        self.recordsEvents = recordsEvents
        if let index = riders.firstIndex(where: { $0.fun != nil }), let character = riders[index].fun {
            chase = Chase(index: index, character: character)
            if recordsEvents { appearances.append(character) }
            plan()
        }
        var left = warmUp
        while left > 1e-9 {
            let dt = min(BeltTuning.warmUpStep, left)
            advance(dt)
            left -= dt
        }
    }

    /// 동작 줄이기의 멈춘 한 장면: 처음 자리 그대로, 추격 없이 캐릭터는 서 있고 한 사람이 느낌표를 띄운다(시안의 멈춤 보기).
    static func still(count: Int, length: CGFloat, seed: UInt32) -> BeltScene {
        var riders = BeltCast.make(count: count, length: length, seed: seed).riders
        for index in riders.indices where riders[index].fun != nil { riders[index].act = .stand }
        if let index = riders.firstIndex(where: { ($0.act == .stand || $0.act == .phone) && $0.fun == nil }) {
            riders[index].wow = 1
            riders[index].push = 2.2
        }
        return makeScene(riders: riders, squad: [], length: length, time: nil, chase: nil)
    }

    // MARK: 걸음

    /// `dt`초를 진행한다. 한 번에 받는 시간은 0.1초까지이고 안에서 1/30초 이하로 나눠 계산한다.
    mutating func step(dt: Double) {
        var left = min(max(dt, 0), BeltTuning.maximumFrame)
        while left > 1e-9 {
            let piece = min(BeltTuning.maximumStep, left)
            advance(piece)
            left -= piece
        }
    }

    /// 보이는 길이가 바뀌었다(2배 확대·창 크기). 사람들의 세로 위치를 같은 비율로 옮긴다. 장면은 이어진다.
    mutating func resize(length newLength: CGFloat) {
        guard newLength > 0, abs(newLength - length) > 1e-6 else { return }
        let ratio = newLength / length
        length = newLength
        for index in riders.indices {
            riders[index].y *= ratio
            riders[index].y0 *= ratio
        }
        for index in squad.indices { squad[index].y *= ratio }
        if var current = chase {
            current.trigger *= ratio
            current.previousY = current.previousY.map { $0 * ratio }
            chase = current
        }
    }

    /// 그릴 장면.
    var scene: BeltScene {
        Self.makeScene(riders: riders, squad: squad, length: length, time: time, chase: chase)
    }

    private mutating func advance(_ dt: Double) {
        steps += 1
        time += dt
        stepArrest(dt)
        moveRiders(dt)
    }

    // MARK: 움직임·피하기 (시안의 stepSim)

    /// 한 걸음 동안 쓰는 사람 한 명의 움직임 값. 사람 값 전체를 복사하지 않고 이것만 한 줄로 모아
    /// 걸음마다 같은 저장소를 다시 쓴다(디버그 빌드의 시험에서도 가볍게 돌도록 포인터로 훑는다).
    struct Lane {
        var y: CGFloat = 0, before: CGFloat = 0, x: CGFloat = 0, dx: CGFloat = 0, push: CGFloat = 0, speed: CGFloat = 0
        var wow: Double = 0
        var mover = false, running = false, flip = false

        var lane: CGFloat { x + dx + push }
    }

    private mutating func moveRiders(_ dt: Double) {
        let count = riders.count
        if lanes.count != count { lanes = Array(repeating: Lane(), count: count) }
        let s = span, half = span / 2
        let decay = CGFloat(pow(BeltTuning.pushDecay, dt))
        let move = CGFloat(dt)
        var brushed = 0
        riders.withUnsafeMutableBufferPointer { riderBuffer in
            lanes.withUnsafeMutableBufferPointer { laneBuffer in
                let r = riderBuffer.baseAddress!, l = laneBuffer.baseAddress!
                var i = 0
                while i < count {
                    let rider = r + i
                    let act = rider.pointee.act
                    (l + i).pointee = Lane(
                        y: rider.pointee.y, before: rider.pointee.y, x: rider.pointee.x, dx: rider.pointee.dx, push: rider.pointee.push,
                        speed: BeltTuning.speed(act), wow: rider.pointee.wow, mover: (act == .walk || act == .run) && !rider.pointee.tied,
                        running: act == .run, flip: rider.pointee.flip)
                    i += 1
                }
                brushed += Self.avoid(l, count: count, span: s, dt: dt, decay: decay, move: move)
                brushed += Self.keepApart(l, count: count, span: s, half: half)
                i = 0
                while i < count {
                    let rider = r + i, lane = l + i
                    rider.pointee.y = lane.pointee.y
                    rider.pointee.dx = lane.pointee.dx
                    rider.pointee.push = lane.pointee.push
                    rider.pointee.wow = lane.pointee.wow
                    i += 1
                }
            }
        }
        brushes += brushed
    }

    @inline(__always) private static func wrap(_ d: CGFloat, _ s: CGFloat) -> CGFloat {
        let r = d.truncatingRemainder(dividingBy: s)
        return r < 0 ? r + s : r
    }

    /// 벨트를 따라 움직이고, 걷는·뛰는 사람은 더 느린 앞사람을 옆으로 피한다(시안의 stepSim). 스친 횟수를 돌려준다.
    private static func avoid(_ l: UnsafeMutablePointer<Lane>, count: Int, span s: CGFloat, dt: Double, decay: CGFloat, move: CGFloat) -> Int {
        var brushed = 0
        var i = 0
        while i < count {
            let m = l + i
            m.pointee.y = wrap(m.pointee.y + m.pointee.speed * move, s)
            m.pointee.push *= decay
            m.pointee.wow = max(0, m.pointee.wow - dt)
            if !m.pointee.mover { i += 1; continue }
            let running = m.pointee.running
            let reach = running ? BeltTuning.runReach : BeltTuning.walkReach
            let mine = m.pointee.x + m.pointee.dx
            let myX = m.pointee.x, myDx = m.pointee.dx, myY = m.pointee.y, mySpeed = m.pointee.speed
            var want: CGFloat = 0
            var j = 0
            while j < count {
                let o = l + j
                if j == i || o.pointee.speed >= mySpeed { j += 1; continue }
                let ahead = wrap(o.pointee.y - myY, s)
                let gapX = o.pointee.lane - mine
                if !(ahead < reach && abs(gapX) < BeltTuning.avoidWidth) { j += 1; continue }
                let side: CGFloat = gapX == 0 ? (m.pointee.flip ? 1 : -1) : (gapX > 0 ? -1 : 1)   // 앞사람 반대쪽으로
                let room = side < 0 ? (myX - BeltTuning.laneMin) : (BeltTuning.laneMax - myX)   // 벨트 안에서 비킬 수 있는 만큼만
                want = side * min(BeltTuning.avoidWidth - abs(gapX) + abs(myDx), room)
                if running && ahead < BeltTuning.brushAhead && abs(gapX) < BeltTuning.brushSide && o.pointee.wow <= 0 {
                    // 다 못 피하고 스쳤다: 상대가 옆으로 밀리고 느낌표가 뜬다.
                    o.pointee.push = (gapX < 0 ? -1 : 1) * BeltTuning.brushPush
                    o.pointee.wow = BeltTuning.brushWow
                    brushed += 1
                }
                j += 1
            }
            let steer = running ? BeltTuning.runSteer : BeltTuning.walkSteer
            m.pointee.dx += (want - myDx) * CGFloat(min(1, dt * steer))
            i += 1
        }
        return brushed
    }

    /// 사람을 뚫고 지나가지 않게 한다: 걷는·뛰는 사람이 이번 걸음에 더 느린 앞사람과 몸이 겹치는 거리로 들어가거나
    /// 그 사람을 지나치려 하면, 뛰는 사람은 앞사람을 옆으로 밀어 내고(느낌표) 걷는 사람(또는 밀 자리가 없을 때)은 뒤에서 기다린다.
    private static func keepApart(_ l: UnsafeMutablePointer<Lane>, count: Int, span s: CGFloat, half: CGFloat) -> Int {
        var brushed = 0
        var i = 0
        while i < count {
            let m = l + i
            if !m.pointee.mover { i += 1; continue }
            var j = 0
            while j < count {
                let o = l + j
                if j == i || o.pointee.speed >= m.pointee.speed { j += 1; continue }
                let previous = wrap(o.pointee.before - m.pointee.before, s)
                if previous >= half { j += 1; continue }   // 이미 뒤에 있던 사람
                let gap = o.pointee.lane - m.pointee.lane
                if abs(gap) >= BeltTuning.bodyWidth { j += 1; continue }
                let limit = min(previous, BeltTuning.bodyDepth)
                let ahead = wrap(o.pointee.y - m.pointee.y, s)
                if ahead >= limit && ahead < half { j += 1; continue }
                if m.pointee.running {
                    let side: CGFloat = gap > 0 ? 1 : (gap < 0 ? -1 : (m.pointee.flip ? -1 : 1))
                    let target = m.pointee.lane + side * BeltTuning.bodyWidth
                    if target >= BeltTuning.shoveMin && target <= BeltTuning.shoveMax {
                        o.pointee.push += target - o.pointee.lane
                        if o.pointee.wow <= 0 {
                            o.pointee.wow = BeltTuning.brushWow
                            brushed += 1
                        }
                        j += 1
                        continue
                    }
                }
                m.pointee.y = wrap(o.pointee.y - limit, s)
                j += 1
            }
            i += 1
        }
        return brushed
    }

    private func wrap(_ d: CGFloat) -> CGFloat {
        let s = span
        let r = d.truncatingRemainder(dividingBy: s)
        return r < 0 ? r + s : r
    }

    // MARK: 추격과 검거 (시안의 plan·stepArrest)

    /// 다음 추격을 정한다: 인원, 결과(넘어짐 30%, 넘어지지 않으면 4/7이 검거), 시작 지점.
    private mutating func plan() {
        guard var c = chase else { return }
        let index = c.index
        riders[index].tied = false
        riders[index].act = .walk
        riders[index].fallen = false
        riders[index].fallAmount = 0
        riders[index].say = .none
        riders[index].sayTime = 0
        c.state = .free
        c.squadSize = BeltTuning.squadMinimum + Int(random.next() * Double(BeltTuning.squadExtra))
        c.willFall = random.next() < BeltTuning.fallChance
        c.catcher = c.willFall || random.next() < BeltTuning.fastSquadChance
        c.fallAt = BeltTuning.fallAtBase + random.next() * BeltTuning.fallAtRange
        let visible = length
        if c.catcher {
            let target = (BeltTuning.catchTargetLow + random.next() * BeltTuning.catchTargetRange) * visible
            let run = c.willFall ? BeltTuning.fallRunDistance : BeltTuning.catchRunDistance
            c.trigger = max(BeltTuning.earliestStart * visible, target - run)
        } else {
            c.trigger = (BeltTuning.escapeStartLow + random.next() * BeltTuning.escapeStartRange) * visible
        }
        chase = c
    }

    private mutating func stepArrest(_ dt: Double) {
        guard var c = chase else { return }
        let fi = c.index
        for k in squad.indices where squad[k].leaving { squad[k].y += BeltTuning.leaveSpeed * CGFloat(dt) }
        let gone = span + BeltTuning.leaveMargin
        squad.removeAll { $0.y >= gone }

        // 벨트 끝을 지났다(달아났거나 끌려갔다): 다음 캐릭터로.
        if let previous = c.previousY, riders[fi].y < previous - span / 2 {
            if c.state == .chase || c.state == .fallen { finish(c, caught: false, catchY: nil) }
            for k in squad.indices {
                squad[k].leaving = true
                squad[k].act = .walk
                if riders[fi].tied { squad[k].y = span + 99 }
            }
            let next = FunCharacter.allCases[(FunCharacter.allCases.firstIndex(of: c.character)! + 1) % FunCharacter.allCases.count]
            riders[fi].look.dress(as: next)
            riders[fi].x = 14
            c.character = next
            chase = c
            if recordsEvents { appearances.append(next) }
            plan()
            c = chase!
        }
        c.previousY = riders[fi].y
        let funY = riders[fi].y

        if c.state == .free && funY >= c.trigger && funY < c.trigger + BeltTuning.triggerWindow {
            startChase(&c)
        } else if c.state == .chase || c.state == .fallen {
            c.clock += dt
            if c.state == .chase && c.willFall && c.clock >= c.fallAt {
                c.state = .fallen
                c.willFall = false
                c.fell = true
                c.fallStartedAt = c.clock
                riders[fi].fallTime = 0
                riders[fi].act = .stand
                riders[fi].fallen = true
                riders[fi].say = .fall
                riders[fi].sayTime = BeltTuning.fallCryTime
            }
            if c.state == .fallen {
                riders[fi].fallTime += dt
                let t = riders[fi].fallTime
                riders[fi].fallAmount = min(1, t / BeltTuning.fallDown)
                    * (t > BeltTuning.fallRise ? max(0, (BeltTuning.fallDuration - t) / (BeltTuning.fallDuration - BeltTuning.fallRise)) : 1)
                if t >= BeltTuning.fallDuration {
                    c.state = .chase
                    riders[fi].fallen = false
                    riders[fi].fallAmount = 0
                    riders[fi].act = .run
                }
            }
            var lead = -CGFloat.greatestFiniteMagnitude
            let fun = riders[fi]
            let follow = CGFloat(min(1, dt * 4))
            for k in squad.indices where !squad[k].leaving {
                squad[k].y += squad[k].speed * CGFloat(dt)
                squad[k].x += (fun.x + fun.dx + squad[k].slot.x * 0.5 - squad[k].x) * follow
                squad[k].act = .run
                lead = max(lead, squad[k].y)
            }
            if lead >= funY - BeltTuning.catchReach { arrest(&c) }
        } else if c.state == .held {
            c.clock += dt
            if c.clock > BeltTuning.holdDuration { c.state = .escort; riders[fi].act = .walk }
        }
        if c.state == .held || c.state == .escort {
            riders[fi].x += (14 - riders[fi].x) * CGFloat(min(1, dt * 3))
            riders[fi].dx *= CGFloat(pow(0.05, dt))
            let fun = riders[fi]
            let sideFollow = CGFloat(min(1, dt * 5)), backFollow = CGFloat(min(1, dt * 6))
            for k in squad.indices where !squad[k].leaving {
                squad[k].x += (fun.x + fun.dx + squad[k].slot.x - squad[k].x) * sideFollow
                squad[k].y += (fun.y + squad[k].slot.y - squad[k].y) * backFollow
                squad[k].act = c.state == .held ? .stand : .walk
            }
        }
        riders[fi].sayTime = max(0, riders[fi].sayTime - dt)
        chase = c
        reactAround(dt, funIndex: fi)
    }

    private mutating func startChase(_ c: inout Chase) {
        let fi = c.index
        c.state = .chase
        c.clock = 0
        c.fell = false
        riders[fi].act = .run
        riders[fi].wow = 1
        let speed = c.catcher ? BeltTuning.squadRun + BeltTuning.squadFaster : BeltTuning.squadRun - BeltTuning.squadSlower
        for i in 0..<c.squadSize {
            let slot = BeltTuning.squadSlots[i]
            var look = PersonLook()
            look.bag = .none
            look.skin = random.pick(BeltColors.skin)
            look.hair = random.pick(BeltColors.hair)
            let size = 0.98 + CGFloat(random.next()) * 0.06
            look.phase = random.next()
            look.shirt = StaffOutfit.swatShirt
            look.pants = StaffOutfit.swatPants
            look.capColor = StaffOutfit.swatCap
            var build = [SwatBuild.classic, .round, .slim, .buff][random.index(4)]
            if i % 2 == 1 && build == .classic { build = .classicShield }
            look.role = .swat(build)
            let x: CGFloat = slot.x < 0 ? -6 : (slot.x > 0 ? 34 : 14)
            squad.append(Trooper(
                id: nextTrooperID, look: look, act: .run, flip: slot.x > 0, size: size, slot: slot,
                speed: speed - CGFloat(i) * BeltTuning.squadStagger, x: x,
                y: riders[fi].y - BeltTuning.squadStartGap - CGFloat(i) * BeltTuning.squadStartStep))
            nextTrooperID += 1
        }
    }

    private mutating func arrest(_ c: inout Chase) {
        let fi = c.index
        let fallToCatch = c.state == .fallen ? c.clock - c.fallStartedAt : nil
        c.state = .held
        c.clock = 0
        riders[fi].act = .stand
        riders[fi].fallen = false
        riders[fi].fallAmount = 0
        riders[fi].tied = true
        riders[fi].wow = 1
        riders[fi].sayTime = 0
        finish(c, caught: true, catchY: riders[fi].y, fallToCatch: fallToCatch)
        // 검거 순간 둘레 사람들이 놀란다.
        for j in riders.indices where j != fi && abs(riders[j].y - riders[fi].y) < BeltTuning.arrestReaction {
            riders[j].say = .arrest(random.index(BeltTuning.arrestWords.count))
            riders[j].sayTime = BeltTuning.reactionTime
            riders[j].reactCooldown = BeltTuning.arrestCooldown
            if recordsEvents { reactions.append(.arrest) }
        }
    }

    private mutating func finish(_ c: Chase, caught: Bool, catchY: CGFloat?, fallToCatch: Double? = nil) {
        guard recordsEvents else { return }
        finishedChases.append(BeltChaseRecord(
            character: c.character, squad: c.squadSize, caught: caught, fell: c.fell, fallToCatch: fallToCatch,
            catchFraction: catchY.map { Double($0 / length) }, length: length))
    }

    /// 둘레 사람들: 캐릭터가 지나가면 놀라고, 특공대 가까이에서는 옆으로 비킨다.
    private mutating func reactAround(_ dt: Double, funIndex fi: Int) {
        let funY = riders[fi].y
        let follow = CGFloat(min(1, dt * 4))
        let count = riders.count, squadCount = squad.count
        var random = self.random
        var passed = 0
        riders.withUnsafeMutableBufferPointer { riderBuffer in
            squad.withUnsafeBufferPointer { squadBuffer in
                let r = riderBuffer.baseAddress!
                var j = 0
                while j < count {
                    if j == fi { j += 1; continue }
                    let o = r + j
                    o.pointee.sayTime = max(0, o.pointee.sayTime - dt)
                    o.pointee.reactCooldown = max(0, o.pointee.reactCooldown - dt)
                    if abs(o.pointee.y - funY) < BeltTuning.passReaction && o.pointee.reactCooldown <= 0 {
                        o.pointee.say = .pass(random.index(BeltTuning.passWords.count))
                        o.pointee.sayTime = BeltTuning.reactionTime
                        o.pointee.reactCooldown = BeltTuning.passCooldownBase + random.next() * BeltTuning.passCooldownRange
                        passed += 1
                    }
                    var k = 0
                    while k < squadCount, let trooper = squadBuffer.baseAddress {
                        let m = trooper + k
                        let gap = (o.pointee.x + o.pointee.dx) - m.pointee.x
                        if abs(o.pointee.y - m.pointee.y) < BeltTuning.sideStepRange && abs(gap) < BeltTuning.sideStepWidth {
                            let side: CGFloat = gap < 0 ? -1 : 1
                            o.pointee.push += (side * BeltTuning.sideStepPush - o.pointee.push) * follow
                        }
                        k += 1
                    }
                    j += 1
                }
            }
        }
        self.random = random
        if recordsEvents { reactions.append(contentsOf: repeatElement(.passBy, count: passed)) }
    }

    // MARK: 장면 만들기

    private static func makeScene(riders: [BeltRider], squad: [Trooper], length: CGFloat, time: Double?, chase: Chase?) -> BeltScene {
        var placed: [(sortKey: CGFloat, person: BeltPerson)] = []
        placed.reserveCapacity(riders.count + squad.count)
        for p in riders {
            let isFun = p.fun != nil
            var hop: CGFloat = 0
            if p.sayTime > 0 && !isFun {
                hop = CGFloat(sin(min(1, (BeltTuning.reactionTime - p.sayTime) / BeltTuning.hopRise) * .pi)) * BeltTuning.hopHeight
            }
            var bubble: BeltBubble?
            if p.sayTime > 0 {
                let full = isFun ? BeltTuning.fallCryTime : BeltTuning.reactionTime
                let k = max(0, min(1, (full - p.sayTime) * 8, p.sayTime * 5))
                bubble = BeltBubble(style: .text(p.say.text, alert: isFun), scale: k)
            } else if p.wow > 0 {
                bubble = BeltBubble(style: .exclamation, scale: min(1, p.wow * 4))
            } else if p.pair, time.map({ Int(floor($0 * 1.2 + p.look.phase * 3)) % 3 != 0 }) ?? true {
                bubble = BeltBubble(style: .dots, scale: 1)
            }
            let pose = PersonPose(act: p.act, flip: p.flip, size: p.size, tied: p.tied, fallen: p.fallAmount)
            let foot = CGPoint(x: p.x + p.dx + p.push, y: p.y - BeltTuning.footLift)
            let dust = p.fallen && p.fallTime < BeltTuning.dustTime ? p.fallTime / BeltTuning.dustTime : nil
            placed.append((foot.y - hop, BeltPerson(id: p.id, look: p.look, pose: pose, position: foot, hop: hop, bubble: bubble, dust: dust)))
        }
        for m in squad {
            let pose = PersonPose(act: m.act, flip: m.flip, size: m.size)
            let foot = CGPoint(x: m.x, y: m.y - BeltTuning.footLift)
            placed.append((foot.y, BeltPerson(id: m.id, look: m.look, pose: pose, position: foot)))
        }
        placed.sort { $0.sortKey < $1.sortKey }
        var rope: (from: CGPoint, to: CGPoint)?
        if let chase, riders.indices.contains(chase.index), riders[chase.index].tied, let holder = squad.first(where: { !$0.leaving }) {
            // 포승줄 끝은 맨 앞 대원이 잡는다.
            let fun = riders[chase.index]
            rope = (
                CGPoint(x: fun.x + fun.dx + fun.push - 2.3 * fun.size, y: fun.y - BeltTuning.footLift - 9.9 * fun.size),
                CGPoint(x: holder.x + 2, y: holder.y - BeltTuning.footLift - 8 * holder.size))
        }
        return BeltScene(length: length, time: time, people: placed.map(\.person), rope: rope)
    }
}

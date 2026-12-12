// 평소 장면(21.AC-01–05·07): 버스와 승객, 정비 무리, 기체 바뀜.
import CoreGraphics
import Testing
@testable import HejoApp

@Suite struct RunwayBoardingTests {
    private typealias D = RunwayTestDriver

    // 21.AC-02·03: 씨앗을 고정해 평소 상태 120초.
    @Test func idleBoardingCycleFor120Seconds() {
        var e = D.engine(seed: 2024)
        let len = RunwayFlow.pathLength, stl = RunwayFlow.stairLength
        var stages: [RunwayBusState.Stage] = [e.flow.bus.stage]
        var loads: [Int] = []
        var spawnedThisTrip = 0, tripLoad = 0
        var unloadedPerTrip: [Int] = []
        var gapStarts: [Double] = [], busGaps: [Double] = []
        var spawnTimes: [Double] = []
        var lastID = e.flow.nextWalkerID
        var entered: [Int: Double] = [:]
        var t = 0.0
        D.run(&e, 120) { e in
            t += D.dt
            let f = e.flow
            if f.bus.stage != stages.last {
                let prev = stages.last!
                stages.append(f.bus.stage)
                if f.bus.stage == .wait { tripLoad = f.bus.n; loads.append(f.bus.n); spawnedThisTrip = 0 }
                if f.bus.stage == .back && prev == .unload { unloadedPerTrip.append(spawnedThisTrip); #expect(spawnedThisTrip == tripLoad) }
                if f.bus.stage == .gone { gapStarts.append(t) }
                if f.bus.stage == .wait, let g = gapStarts.last { busGaps.append(t - g) }
            }
            if f.nextWalkerID > lastID {
                spawnedThisTrip += f.nextWalkerID - lastID
                spawnTimes.append(t)
                lastID = f.nextWalkerID
            }
            // 앞사람과 정한 거리 안으로 들어가지 않는다.
            let line = f.walkers.filter { !$0.back }.sorted { $0.s > $1.s }
            for i in line.indices.dropFirst() where line[i].moving {
                let gap = line[i - 1].s - line[i].s
                #expect(gap >= RunwayTuning.gapOnStairs - 1e-6)
                if line[i].s < len { #expect(gap >= RunwayTuning.gapOnGround - 1e-6) }
            }
            // 계단을 다 오른 승객은 문 안으로 들어가 사라진다.
            for w in f.walkers where w.s > len + stl + RunwayTuning.enterDepth && entered[w.id] == nil { entered[w.id] = t }
            for (id, at) in entered where t - at > 0.5 { #expect(!f.walkers.contains { $0.id == id }) }
            // 특공대 차림의 승객은 없다.
            #expect(!f.walkers.contains { D.isSwat($0.look) })
            #expect(!e.scene.figures.contains { D.isSwat($0.look) })
        }
        // 가다 → 내려 줌 → 돌아감 → 없음을 되풀이한다.
        let cycle: [RunwayBusState.Stage] = [.gone, .wait, .go, .unload, .back]
        let full = stages.count / cycle.count
        #expect(full >= 3)
        for (i, s) in stages.enumerated() { #expect(s == cycle[i % cycle.count]) }
        #expect(unloadedPerTrip.count >= 3)
        #expect(loads.allSatisfy { (3...9).contains($0) })
        #expect(unloadedPerTrip.allSatisfy { (3...9).contains($0) })
        // 버스 사이 간격과 내리는 간격이 일정하지 않다(서로 다른 값 셋 이상).
        #expect(Set(busGaps.map { Int(($0 * 100).rounded()) }).count >= 3)
        let alightGaps = zip(spawnTimes.dropFirst(), spawnTimes).map { $0 - $1 }.filter { $0 < 3 }
        #expect(Set(alightGaps.map { Int(($0 * 100).rounded()) }).count >= 3)
        #expect(!entered.isEmpty)
    }

    // 21.AC-03: 걸음 빠르기가 다르고, 뛰는 사람·휴대폰 보는 사람·둘이 같이 내리는 사람이 섞인다. 재미있는 캐릭터는 가끔 탄다.
    @Test func passengersVaryAndFunCharactersSometimesBoard() {
        var e = D.engine(seed: 99)
        var speeds = Set<Int>(), runners = 0, phones = 0, fun = 0, pairs = 0
        var seen = Set<Int>()
        D.run(&e, 400) { e in
            for w in e.flow.walkers where !seen.contains(w.id) {
                seen.insert(w.id)
                speeds.insert(Int(w.v))
                if w.run { runners += 1 }
                if w.s < 0 { pairs += 1 }
                if case .fun = w.look.role { fun += 1 }
            }
            phones += e.scene.figures.filter { $0.pose.act == .phone && $0.layer == .ground && $0.look.role == .passenger }.isEmpty ? 0 : 1
        }
        #expect(speeds.count >= 5)
        #expect(runners >= 1)
        #expect(phones >= 1)
        #expect(pairs >= 1)
        #expect(fun >= 1)
        #expect(Double(fun) / Double(seen.count) < 0.2)
    }

    // 21.AC-04·05: 새 기체가 들어올 때마다 종류가 바뀌고(같은 종류가 연달아 오지 않는다) 종류마다 정비 무리가 맞다.
    @Test func craftsChangeWithMatchingCrew() {
        var e = D.engine(seed: 5, heist: false)
        var order: [RunwayCraft] = []
        for _ in 0..<8 {
            D.run(&e, 30)
            let craft = e.scene.plane.craft
            order.append(craft)
            let figures = e.scene.figures
            switch craft {
            case .jet, .jumbo, .prop:
                #expect(figures.filter { D.isMechanic($0.look) }.count == 3)
                #expect(e.scene.aliens.isEmpty)
                #expect(!e.scene.ground.launchPad)
                #expect(figures.contains { $0.layer == .behind })       // 꼬리날개 작업대 위 정비사
            case .rocket:
                let pad = figures.filter { D.isMechanic($0.look) && $0.look.shirt == 0xF4F7FB }
                #expect(pad.count == 3)
                #expect(e.scene.ground.launchPad)
                #expect(e.scene.ground.fueling == 1)
                #expect(e.scene.aliens.isEmpty)
            case .ufo:
                #expect(e.scene.aliens.count == 4)
                #expect(!figures.contains { D.isMechanic($0.look) })
                #expect(e.scene.plane.beam == 1)
            }
            D.start(&e)
            D.run(&e, until: { $0.scene.phase == .ready })
            e.apply(.finish(topicID: "top_a"))
            #expect(D.run(&e, until: { $0.scene.phase == .idle }, limit: 40))
        }
        #expect(order.first == .jet)
        #expect(zip(order.dropFirst(), order).allSatisfy { $0 != $1 })
        #expect(Set(order).count >= 3)
    }

    /// 엔진을 새로 만들어 `count`번 이륙시키며 기체 종류를 모은다(첫 기체 포함). 동작 줄이기로 곧바로 다음 기체가 선다.
    private func arrivals(seed: UInt32, count: Int) -> [RunwayCraft] {
        var e = RunwayEngine(seed: seed, width: 860, warmUp: 0)
        var order = [e.scene.plane.craft]
        for i in 0..<count {
            e.step(dt: D.dt, reduceMotion: true)
            e.apply(.start(topicID: "top_\(i)", title: "결제 오류 수정", flightCode: "HJ001"))
            e.apply(.finish(topicID: "top_\(i)"))
            order.append(e.scene.plane.craft)
        }
        #expect(e.flow.takeoffs == count)
        return order
    }

    // 21.AC-05: 씨앗을 고정해 새 기체 2,000번: 다섯 종류가 모두 나오고, 같은 종류가 연달아 나온 적이 없고,
    // 종류마다 비율이 15~25%다. 씨앗이 같으면 순서가 같고 다르면 다르다.
    @Test func craftsArriveInRandomOrderOver2000Arrivals() {
        let a = arrivals(seed: SeededRandom.seed("craft-a"), count: 2000)
        let b = arrivals(seed: SeededRandom.seed("craft-b"), count: 2000)
        for order in [a, b] {
            #expect(Set(order) == Set(RunwayCraft.allCases))
            #expect(zip(order.dropFirst(), order).allSatisfy { $0 != $1 })
            let arrived = order.dropFirst()
            for craft in RunwayCraft.allCases {
                let share = Double(arrived.filter { $0 == craft }.count) / Double(arrived.count)
                #expect(share >= 0.15 && share <= 0.25, "\(craft) 비율 \(share)")
            }
        }
        #expect(a != b)
        #expect(arrivals(seed: SeededRandom.seed("craft-a"), count: 2000) == a)
    }

    // 21.AC-05: 첫 기체도 다섯 가운데 무작위다(씨앗 200개에서 다섯 종류가 모두 첫 기체로 나온다).
    @Test func firstCraftVariesWithSeed() {
        let firsts = (0..<200).map { RunwayEngine(seed: SeededRandom.seed("first-\($0)"), width: 860, warmUp: 0).scene.plane.craft }
        #expect(Set(firsts) == Set(RunwayCraft.allCases))
        #expect(RunwayEngine(seed: 42, width: 860, warmUp: 0).scene.plane.craft == RunwayEngine(seed: 42, width: 860, warmUp: 0).scene.plane.craft)
    }

    // 21.AC-03·05: 비행기는 계단으로 올라 문 안으로 들어가고, UFO는 계단 없이 빛기둥 속에서 떠올라 탄다.
    @Test func planesUseStairsAndUfoLevitates() {
        var jet = D.engine(seed: 11)
        var climbing = 0, entering = 0
        D.run(&jet, 60) { e in
            climbing += e.scene.figures.filter { $0.layer == .stairs && $0.foot.y < RunwayTuning.ground - 2 }.count
            entering += e.scene.figures.filter { $0.layer == .enteringDoor }.count
            let levitating = e.scene.figures.filter { $0.levitationGlow > 0 }.count
            #expect(levitating == 0)
        }
        #expect(climbing > 0 && entering > 0)

        var ufo = D.engine(seed: 11, craft: .ufo)
        var floating = 0
        D.run(&ufo, 60) { e in
            let inDoor = e.scene.figures.filter { $0.layer == .enteringDoor }.count
            #expect(inDoor == 0)
            floating += e.scene.figures.filter { $0.levitationGlow > 0.5 && $0.foot.y < RunwayTuning.ground }.count
        }
        #expect(floating > 0)
    }

    // 21.AC-07, 22.AC-02: 장면 시각이 흐르고, 편명 빛이 일 시작 뒤 서서히 켜지고 이륙이 끝난 뒤 서서히 꺼진다.
    @Test func flightGlowFadesInAndOut() {
        var e = D.engine(seed: 3)
        #expect(e.scene.flightCode == nil)
        let t0 = e.scene.time
        D.start(&e)
        var last = 0.0
        D.run(&e, until: { $0.scene.phase == .ready }) { e in
            #expect(e.scene.flightGlow >= last)
            last = e.scene.flightGlow
        }
        #expect(e.scene.time > t0)
        D.run(&e, 3)
        #expect(e.scene.flightCode == "HJ001")
        #expect(e.scene.flightGlow > 0.9)
        e.apply(.finish(topicID: "top_a"))
        D.run(&e, until: { $0.scene.phase == .arrive })
        last = e.scene.flightGlow
        var fading: [Double] = []
        D.run(&e, until: { $0.scene.flightCode == nil }, limit: 10) { e in
            #expect(e.scene.flightGlow <= last + 1e-9)
            last = e.scene.flightGlow
            fading.append(last)
        }
        #expect(fading.count > 30)                                             // 한 번에 꺼지지 않고 1초 넘게 걸린다
        #expect(e.scene.flightCode == nil)
    }
}

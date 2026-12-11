// 뒤늦은 경찰과 강도 소동(23), 빠른 끝, 계산 한 걸음의 부담(24.AC-02 계산 쪽).
import CoreGraphics
import Foundation
import Testing
@testable import HejoApp

@Suite struct RunwayIncidentTests {
    private typealias D = RunwayTestDriver

    private func toReady(_ e: inout RunwayEngine) {
        D.start(&e)
        D.run(&e, until: { $0.scene.phase == .ready })
    }

    // 23.AC-01: 우주선·UFO의 이륙에서만 경찰 차량 셋이 시간차로 들어와 서고 특공대 다섯이 달려가다 멈춰 탄식, 다음 기체 도착 때 떠남.
    @Test func latePoliceOnlyForOddCrafts() {
        for craft in RunwayCraft.allCases {
            var e = D.engine(seed: 40, craft: craft, heist: false)
            toReady(&e)
            e.apply(.finish(topicID: "top_a"))
            var firstSeen: [Double] = [], tk = 0.0
            var swatSeen = 0, stood = false, sighs = Set<String>(), carStops: [CGFloat] = []
            var running = false
            D.run(&e, until: { $0.scene.phase != .takeoff }, limit: 20) { e in
                guard e.scene.phase == .takeoff else { return }
                tk = e.flow.tm
                let cars = e.scene.vehicles.filter { $0.kind != .schoolBus }
                while firstSeen.count < cars.count { firstSeen.append(tk) }
                let swat = e.scene.figures.filter { D.isSwat($0.look) }
                swatSeen = max(swatSeen, swat.count)
                if swat.contains(where: { $0.pose.act == .run }) { running = true }
                if swat.count == 5 && swat.allSatisfy({ $0.pose.act == .stand && $0.tilt == 7 }) { stood = true }
                for b in e.scene.bubbles where RunwayTuning.sighs.contains(b.text) { sighs.insert(b.text) }
                if abs(tk - 4) < D.dt / 2 { carStops = cars.map(\.x).sorted() }
            }
            if craft.isOdd {
                #expect(firstSeen.count == 3)
                #expect(abs(firstSeen[0] - 0.7) < 0.05 && abs(firstSeen[1] - 1.0) < 0.05 && abs(firstSeen[2] - 1.35) < 0.05)
                let expectedStops: [CGFloat] = [31, 73, 119]
                #expect(carStops == expectedStops)
                #expect(swatSeen == 5 && running && stood)
                #expect(sighs == Set(RunwayTuning.sighs))
                // 다음 기체가 들어올 때 차로 돌아가 떠난다.
                var leftX: [CGFloat] = []
                D.run(&e, until: { $0.scene.phase == .idle }, limit: 20) { e in
                    if let suv = e.scene.vehicles.first(where: { $0.kind == .swatSUV }) { leftX.append(suv.x) }
                }
                #expect(leftX.count > 10 && leftX.last! < leftX.first!)
                #expect(e.scene.vehicles.isEmpty && !e.scene.figures.contains { D.isSwat($0.look) })
            } else {
                #expect(firstSeen.isEmpty && swatSeen == 0 && sighs.isEmpty)
            }
        }
    }

    // 23.AC-02·04: 우주선·UFO의 일 시작 2,000번: 소동 비율 25~35%, 강도 3~7명이 모두 나오고 매번 버스 조와 도보 조가 한 명 이상.
    // 비행기 셋에서는 일어나지 않는다. 범위 안이면 통과이고 더 맞추려고 되풀이하지 않는다.
    @Test func heistRateAndRobberCountsOver2000Starts() {
        var heists = 0
        var counts = Set<Int>()
        for i in 0..<2000 {
            var e = D.engine(seed: SeededRandom.seed("heist-\(i)"), craft: i % 2 == 0 ? .rocket : .ufo)
            D.start(&e)
            guard e.flow.heistRoll else { continue }
            heists += 1
            D.run(&e, until: { $0.scene.phase == .ready })
            guard let h = e.incident.heist else { Issue.record("소동이 뽑혔는데 출발 대기에서 시작하지 않음"); continue }
            counts.insert(h.robbers.count)
            #expect(h.robbers.contains { $0.escape == .bus } && h.robbers.contains { $0.escape == .foot })
        }
        let rate = Double(heists) / 2000
        print("runway heist rate: \(heists)/2000 = \(rate)")
        #expect(rate >= 0.25 && rate <= 0.35)
        #expect(counts == Set(3...7))

        for i in 0..<300 {
            var e = D.engine(seed: SeededRandom.seed("plane-\(i)"), craft: [.jet, .jumbo, .prop][i % 3])
            D.start(&e)
            #expect(!e.flow.heistRoll)
            D.run(&e, until: { $0.scene.phase == .ready })
            #expect(e.incident.heist == nil)
        }
    }

    // 23.AC-02: 스쿨버스 도착 → 한 명씩 내림 → 경찰을 본 뒤 버스 조는 버스로, 도보 조는 오른쪽으로 →
    // 스쿨버스 출발 뒤 경찰 차량이 뒤쫓되 버스를 넘지 못함 → 이륙이 끝나면 모두 없음.
    @Test func heistFlow() {
        var e = D.engine(seed: 77, craft: .rocket, heist: true, robbers: 6)
        toReady(&e)
        var busXs: [CGFloat] = [], alightAt: [Int: Double] = [:], t = 0.0
        D.run(&e, until: { $0.incident.heist?.robbers.allSatisfy(\.out) == true }, limit: 10) { e in
            t += D.dt
            if let b = e.scene.vehicles.first(where: { $0.kind == .schoolBus }) { busXs.append(b.x) }
            for (i, r) in e.incident.heist!.robbers.enumerated() where r.out && alightAt[i] == nil { alightAt[i] = t }
            #expect(e.scene.heistHoldsTakeoff)
        }
        #expect(busXs.first! < 0 && busXs.last! == CGFloat(RunwayTuning.schoolBusStop))
        #expect(zip(busXs.dropFirst(), busXs).allSatisfy { $0 >= $1 })
        let times = (0..<6).map { alightAt[$0]! }
        #expect(zip(times.dropFirst(), times).allSatisfy { $0 - $1 > 0.15 })    // 한 명씩 내린다
        #expect(e.scene.figures.filter { $0.robber != nil }.count == 6)
        D.run(&e, 3)
        #expect(!e.scene.heistHoldsTakeoff)
        e.apply(.finish(topicID: "top_a"))
        #expect(e.scene.phase == .takeoff)

        let start = e.incident.heist!.robbers
        var reboarded = Set<Int>(), ranRight = Set<Int>(), chased = false
        D.run(&e, until: { $0.scene.phase != .takeoff }, limit: 20) { e in
            guard let h = e.incident.heist else { return }
            for (i, r) in h.robbers.enumerated() {
                if r.gone { reboarded.insert(i); #expect(start[i].escape == .bus) }
                if r.x > start[i].targetX + 60 { ranRight.insert(i) }
            }
            if h.goT > 0, let bus = e.scene.vehicles.first(where: { $0.kind == .schoolBus }) {
                for car in e.scene.vehicles where car.kind != .schoolBus {
                    chased = chased || car.moving
                    #expect(car.x < bus.x - 40)                                 // 따라잡지 못한다
                }
            }
            if h.stage != .flee { #expect(e.flow.tm <= RunwayTuning.fleeAt + D.dt) }
        }
        #expect(!reboarded.isEmpty && !ranRight.isEmpty && chased)
        #expect(e.scene.phase == .arrive)
        #expect(e.incident.heist == nil)
        #expect(e.scene.vehicles.isEmpty && !e.scene.figures.contains { $0.robber != nil || D.isSwat($0.look) })
        #expect(e.flow.takeoffs == 1)
    }

    // 22.AC-04와 소동: 이륙 없이 끝나면 강도들은 버스로 돌아가 떠나고 경찰은 오지 않는다.
    @Test func cancelledHeistLeavesQuietly() {
        var e = D.engine(seed: 78, craft: .ufo, heist: true, robbers: 4)
        toReady(&e)
        D.run(&e, 4)
        e.apply(.cancel(topicID: "top_a"))
        D.run(&e, until: { $0.incident.heist == nil && $0.scene.phase == .idle }, limit: 30) { e in
            #expect(!e.scene.figures.contains { D.isSwat($0.look) })
            #expect(!e.scene.vehicles.contains { $0.kind != .schoolBus })
            #expect(e.scene.bubbles.allSatisfy { !RunwayTuning.robberFleeLines.contains($0.text) && $0.text != RunwayTuning.robberDriveLine })
        }
        #expect(e.incident.heist == nil && e.scene.phase == .idle && e.flow.takeoffs == 0)
    }

    // 23.AC-02 (빠른 끝): 소동이 뽑힌 우주선에서 시작 직후 끝 신호 → 이륙 전에 강도 전원 하차, 버스 조 1명 이상 다시 탐,
    // 도보 조 1명 이상 달아남, 이륙은 정확히 한 번. 소동이 없으면 물러남이 끝나자마자 이륙.
    @Test func quickFinishStillShowsHeist() {
        for seed: UInt32 in 1...12 {
            var e = D.engine(seed: seed, craft: seed % 2 == 0 ? .rocket : .ufo, warmUp: 8, heist: true)
            D.start(&e)
            e.apply(.finish(topicID: "top_a"))
            var alightedAtTakeoff: Int?, robbers = 0, holds = false
            var reboard = 0, fled = 0
            var prev = e.scene.phase
            D.run(&e, until: { $0.scene.phase == .arrive }, limit: 40) { e in
                if e.scene.heistHoldsTakeoff { holds = true }
                if prev != .takeoff && e.scene.phase == .takeoff, let h = e.incident.heist {
                    alightedAtTakeoff = h.alighted; robbers = h.robbers.count
                }
                if let h = e.incident.heist {
                    reboard = h.robbers.filter(\.gone).count
                    fled = h.robbers.filter { $0.escape == .foot && $0.x > $0.targetX + 30 }.count
                }
                prev = e.scene.phase
            }
            #expect(holds)
            #expect(robbers >= 3 && alightedAtTakeoff == robbers)
            #expect(reboard >= 1 && fled >= 1)
            #expect(e.flow.takeoffs == 1)
        }

        var q = D.engine(seed: 3, craft: .rocket, warmUp: 8, heist: false)
        D.start(&q)
        q.apply(.finish(topicID: "top_a"))
        var phases: [RunwayPhase] = []
        D.run(&q, until: { $0.scene.phase == .takeoff }, limit: 20) { e in
            phases.append(e.scene.phase)
            #expect(!e.scene.heistHoldsTakeoff)
        }
        #expect(phases.dropLast().allSatisfy { $0 == .closing })                // 물러남이 끝난 그 걸음에 이륙
        #expect(q.flow.tm < D.dt && q.flow.takeoffs == 1)
    }

    // 23.AC-03: 대사 목록이 요구와 같고, 각 대사가 정해진 단계에서만 나온다.
    @Test func dialogueListAndTiming() {
        #expect(RunwayTuning.robberArrivalLines + RunwayTuning.robberTakeoffLines + RunwayTuning.robberFleeLines
            + [RunwayTuning.robberDriveLine, RunwayTuning.robberLeftBehindLine]
            == ["저거다!", "빨리 타!", "우리도 데려가!", "잠깐만요!", "어? 간다…", "늦었네…", "아깝다!", "경찰이다!", "튀어!", "으악!", "밟아!", "나도 태워 줘!"])
        #expect(RunwayTuning.copHeistLines == ["거기 서!", "꼼짝 마!", "멈춰라!", "지원 요청!", "헉헉…"])
        #expect(RunwayTuning.sighs == ["놓쳤다!", "아…", "하아…", "에휴…", "또야…"])
        #expect(RunwayTuning.alienLines == ["어서 와요!", "환영!", "출발이다!"])
        #expect(RunwayTuning.padCrewLines == ["연료 주입 중", "모두 물러나!"])

        var heard: [String: Set<RunwayPhase>] = [:]
        var heardInHeist = Set<String>(), heardWithoutHeist = Set<String>()
        func listen(_ e: RunwayEngine) {
            for b in e.scene.bubbles {
                heard[b.text, default: []].insert(e.scene.phase)
                if e.incident.heist != nil { heardInHeist.insert(b.text) } else { heardWithoutHeist.insert(b.text) }
                #expect(b.scale > 0 && b.scale <= 1)
            }
        }
        for craft in [RunwayCraft.rocket, .ufo] {
            for heist in [true, false] {
                var e = D.engine(seed: 50, craft: craft, heist: heist, robbers: 5)
                D.run(&e, 15, each: listen)
                D.start(&e)
                D.run(&e, until: { $0.scene.phase == .ready }, each: listen)
                D.run(&e, 6, each: listen)
                e.apply(.finish(topicID: "top_a"))
                D.run(&e, until: { $0.scene.phase == .idle }, limit: 30, each: listen)
            }
        }
        let robberLines = RunwayTuning.robberArrivalLines + RunwayTuning.robberTakeoffLines + RunwayTuning.robberFleeLines
            + [RunwayTuning.robberDriveLine, RunwayTuning.robberLeftBehindLine] + RunwayTuning.copHeistLines
        for line in robberLines + RunwayTuning.sighs + RunwayTuning.alienLines + RunwayTuning.padCrewLines {
            #expect(heard[line] != nil, "\(line) 이 나오지 않음")
        }
        for line in RunwayTuning.robberArrivalLines { #expect(heard[line, default: []].isSubset(of: [.ready, .takeoff])) }
        for line in RunwayTuning.robberTakeoffLines + RunwayTuning.robberFleeLines + RunwayTuning.copHeistLines + RunwayTuning.sighs {
            #expect(heard[line, default: []] == [.takeoff])
        }
        for line in robberLines { #expect(!heardWithoutHeist.contains(line)) }       // 강도·소동 대사는 소동이 있을 때만
        for line in RunwayTuning.sighs { #expect(!heardInHeist.contains(line)) }    // 탄식은 강도가 없을 때만
        // 평소(정비 무리가 다 돌아온 뒤 문이 열리는 짧은 동안 포함)에만.
        for line in ["어서 와요!", "환영!", "연료 주입 중"] { #expect(heard[line, default: []].isSubset(of: [.idle, .arrive]) && heard[line]?.contains(.idle) == true) }
        #expect(heard["출발이다!", default: []].isSubset(of: [.closing, .arrive]))
        #expect(heard["모두 물러나!", default: []].isSubset(of: [.closing, .arrive]))
    }

    // 24.AC-02(계산 쪽): 가장 붐비는 장면(강도 7, 특공대 5, 차량 넷, 승객 줄)에서 계산 한 걸음 200회의 중앙값 ≤ 4ms.
    @Test func busiestSceneStepMedianWithinBudget() {
        var e = D.engine(seed: 9, craft: .rocket, warmUp: 30, heist: true, robbers: 7)
        D.start(&e)
        D.run(&e, until: { $0.scene.phase == .ready })
        e.apply(.finish(topicID: "top_a"))
        D.run(&e, until: { $0.scene.phase == .takeoff && $0.flow.tm > 4.2 }, limit: 20)
        for i in 0..<14 {                                                       // 승객 줄
            var w = e.flow.walkers.first ?? RunwayWalker(id: 0, look: PersonLook(), size: 0.9, v: 20, off: 0, pauseAt: -1, run: false)
            w.id = 10_000 + i; w.s = Double(i) * 9; w.back = false; w.fade = 1
            e.flow.walkers.append(w)
        }
        if var h = e.incident.heist {                                            // 강도 일곱이 모두 땅 위에서 달리는 가장 붐비는 순간
            for i in h.robbers.indices { h.robbers[i].out = true; h.robbers[i].gone = false; h.robbers[i].escape = .foot }
            e.incident.heist = h
        }
        e.step(dt: 0, reduceMotion: false)
        #expect(e.scene.figures.filter { $0.robber != nil }.count == 7)
        #expect(e.scene.figures.filter { D.isSwat($0.look) }.count == 5)
        #expect(e.scene.vehicles.count == 4)
        let snapshot = e
        let clock = ContinuousClock()
        var samples: [Double] = []
        for _ in 0..<200 {
            var copy = snapshot
            let d = clock.measure { copy.step(dt: 1.0 / 60, reduceMotion: false) }
            samples.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
        }
        samples.sort()
        let median = samples[100]
        print("runway step median: \(median) ms (p90 \(samples[180]) ms)")
        #expect(median <= 4)
    }
}

// 일의 단계와 이륙(22 장면 쪽), 동작 줄이기(24.AC-01), 너비(24.AC-03의 계산 쪽).
import CoreGraphics
import Testing
@testable import HejoApp

@Suite struct RunwayPhaseTests {
    private typealias D = RunwayTestDriver

    // 22.AC-01: 땅 위 승객은 돌아가고 계단 위 승객은 탑승, 문 닫힘, 계단차·정비 무리 퇴장 → 출발 대기(깃발에 주제 이름).
    @Test func closingSendsGroundPassengersBackAndBoardsStairs() {
        var e = D.engine(seed: 21)
        let len = RunwayFlow.pathLength
        D.run(&e, until: { e in
            e.flow.walkers.contains { $0.s >= len && !$0.back } && e.flow.walkers.contains { $0.s < len - 10 }
        }, limit: 120)
        let onStairs = Set(e.flow.walkers.filter { $0.s >= len }.map(\.id))
        let onGround = Set(e.flow.walkers.filter { $0.s < len }.map(\.id))
        #expect(!onStairs.isEmpty && !onGround.isEmpty)
        D.start(&e)
        #expect(e.topicID == "top_a")
        D.run(&e, 0.1)
        #expect(e.flow.walkers.filter { onGround.contains($0.id) }.allSatisfy { $0.back })
        #expect(e.scene.plane.door == 1)                                       // 계단 위 승객이 다 탈 때까지 문은 열려 있다
        var sawMarshal = false
        D.run(&e, until: { $0.scene.phase == .ready }, limit: 30) { e in
            if !e.flow.walkers.filter({ onStairs.contains($0.id) }).isEmpty { #expect(e.flow.door == 1) }
            #expect(!e.flow.walkers.contains { $0.s >= len && $0.back })
            if e.scene.figures.contains(where: { $0.look.role == .staff(.marshal) }) { sawMarshal = true }
        }
        #expect(e.scene.phase == .ready)
        #expect(e.flow.walkers.allSatisfy { !onStairs.contains($0.id) })
        #expect(e.scene.plane.door == 0)
        #expect(e.scene.ground.stairsAway == 1 && e.scene.ground.crewAway == 1)
        #expect(!e.scene.figures.contains { D.isMechanic($0.look) })
        #expect(sawMarshal)
        D.run(&e, 2)
        #expect(e.scene.flag?.title == "결제 오류 수정")
        #expect(e.scene.flag?.flying == false)
        #expect(e.scene.plane.engines)
    }

    // 22.AC-01: UFO는 외계인이 다 올라탈 때까지 빛기둥이 켜져 있다.
    @Test func ufoBeamStaysUntilAliensBoard() {
        var e = D.engine(seed: 4, craft: .ufo)
        D.run(&e, 2)
        D.start(&e)
        var boarded = false
        D.run(&e, until: { $0.scene.phase == .ready }) { e in
            if !e.scene.aliens.isEmpty { #expect(e.scene.plane.beam > 0) }
            if e.scene.aliens.contains(where: { $0.boardingGlow > 0 }) { boarded = true }
        }
        #expect(boarded)
        #expect(e.scene.aliens.isEmpty)
        #expect(e.scene.plane.beam == 0)
    }

    private struct Track { var xs: [CGFloat] = []; var ys: [CGFloat] = []; var rots: [Double] = []; var fars: [Double] = []; var pad = true; var flying = false; var mars = 0.0 }

    private func takeoff(_ craft: RunwayCraft, width: CGFloat = 860) -> (RunwayEngine, Track) {
        var e = D.engine(seed: 8, width: width, craft: craft, heist: false)
        D.start(&e)
        D.run(&e, until: { $0.scene.phase == .ready })
        e.apply(.finish(topicID: "top_a"))
        var tr = Track()
        D.run(&e, until: { $0.scene.phase != .takeoff }, limit: 20) { e in
            guard e.scene.phase == .takeoff else { return }
            tr.xs.append(e.scene.plane.x); tr.ys.append(e.scene.plane.y); tr.rots.append(e.scene.plane.rotation)
            if let f = e.scene.plane.far { tr.fars.append(f) }
            if !e.scene.ground.launchPad { tr.pad = false }
            if e.scene.flag?.flying == true { tr.flying = true }
            tr.mars = max(tr.mars, e.scene.mars)
        }
        return (e, tr)
    }

    // 22.AC-03: 비행기는 오른쪽으로 달려 떠오르고 깃발이 꼬리 뒤로 펄럭인다.
    @Test func planeRunsRightAndLiftsOff() {
        let (e, tr) = takeoff(.jet)
        #expect(zip(tr.xs.dropFirst(), tr.xs).allSatisfy { $0 >= $1 })
        #expect(tr.xs.last! > 860)
        #expect(tr.ys.last! < -100)
        #expect(tr.rots.min()! < -10)
        #expect(tr.fars.isEmpty && tr.mars == 0)
        #expect(tr.flying)
        #expect(e.scene.phase == .arrive)
        #expect(e.scene.plane.craft != .jet)
        #expect(e.flow.takeoffs == 1)
    }

    // 22.AC-03: 우주선은 가로 자리가 그대로인 채 위로 나간 뒤 멀리 간 모습으로 화성까지, 발사대는 남는다.
    @Test func rocketRisesStraightThenFliesFarToMars() {
        let (_, tr) = takeoff(.rocket)
        #expect(tr.xs.allSatisfy { $0 == 0 })
        #expect(tr.ys.min()! < -RunwayMetrics.height)
        #expect(tr.rots.allSatisfy { $0 == 0 })
        #expect(tr.fars.count > 10 && tr.fars.last! > 0.95)
        #expect(zip(tr.fars.dropFirst(), tr.fars).allSatisfy { $0 >= $1 })
        #expect(tr.pad)
        #expect(tr.mars > 0.9)
    }

    // 22.AC-03: UFO는 위로 나간 뒤 화성까지.
    @Test func ufoRisesThenFliesFarToMars() {
        let (e, tr) = takeoff(.ufo)
        #expect(tr.xs.max()! <= 26 + 1e-6)
        #expect(tr.ys.min()! < -RunwayMetrics.height)
        #expect(tr.fars.last! > 0.95)
        #expect(tr.mars > 0.9)
        #expect(e.scene.plane.craft != .ufo)
    }

    // 22.AC-03: 새 기체가 시작점에 들어온다(우주선은 위에서 내려앉는다). 그 뒤 탑승과 정비가 다시 이어진다.
    @Test func newCraftArrivesThenBoardingResumes() {
        var (e, _) = takeoff(.jet)
        var xs: [CGFloat] = []
        D.run(&e, until: { $0.scene.phase == .idle }, limit: 20) { e in xs.append(e.scene.plane.x) }
        #expect(xs.first! < -300 && xs.last! == 0)
        #expect(e.scene.ground.stairsAway == 0 && e.scene.plane.door == 1)
        #expect(e.topicID == nil)
        let walkersBefore = e.flow.nextWalkerID
        D.run(&e, 20)
        #expect(e.flow.nextWalkerID > walkersBefore)                          // 새 승객이 버스에서 내렸다

        var (r, _) = takeoff(.prop)
        #expect(r.scene.phase == .arrive && r.flow.tm == 0)
        r.flow.craft = .rocket                                                // 들어오는 기체를 우주선으로 정한다
        var ys: [CGFloat] = []
        D.run(&r, until: { $0.scene.phase == .idle }, limit: 20) { e in
            #expect(e.scene.plane.x == 0)
            ys.append(e.scene.plane.y)
        }
        #expect(ys.first! < -200 && ys.last! == 0)
    }

    // 22.AC-04: 이륙 없이 끝나면 깃발을 내리고 문을 열고 계단차와 정비사가 돌아와 평소로(이륙하지 않는다).
    @Test func cancelReturnsToIdleWithoutTakeoff() {
        for cancelInReady in [true, false] {
            var e = D.engine(seed: 13)
            D.start(&e)
            if cancelInReady {
                D.run(&e, until: { $0.scene.phase == .ready })
                D.run(&e, 2)
                #expect(e.scene.flag != nil)
            } else {
                D.run(&e, 0.8)
                #expect(e.scene.phase == .closing)
            }
            e.apply(.cancel(topicID: "top_a"))
            #expect(e.scene.phase == .cancel)
            #expect(e.topicID == nil)
            var flags: [Double] = []
            D.run(&e, until: { $0.scene.phase == .idle }, limit: 20) { e in
                #expect(e.scene.phase != .takeoff)
                if let f = e.scene.flag { flags.append(f.unfurl) }
            }
            #expect(zip(flags.dropFirst(), flags).allSatisfy { $0 <= $1 })
            #expect(e.scene.phase == .idle && e.scene.flag == nil)
            #expect(e.scene.plane.door == 1 && e.scene.ground.stairsAway == 0 && e.scene.ground.crewAway == 0)
            #expect(e.scene.plane.craft == .jet && e.flow.takeoffs == 0)
            #expect(e.scene.figures.filter { D.isMechanic($0.look) }.count == 3)
            D.run(&e, 10)
            #expect(e.flow.takeoffs == 0)
        }
    }

    // 명령: 물러나는 중의 끝 신호는 기억해 두었다가 한 번만 쓴다. 다른 주제의 끝·시작은 무시한다.
    @Test func finishDuringClosingIsRememberedOnce() {
        var e = D.engine(seed: 17, heist: false)
        D.start(&e)
        e.apply(.finish(topicID: "other"))
        e.apply(.start(topicID: "top_b", title: "다른 일", flightCode: "HJ002"))
        #expect(e.topicID == "top_a")
        e.apply(.finish(topicID: "top_a"))
        e.apply(.finish(topicID: "top_a"))
        D.run(&e, until: { $0.scene.phase == .idle }, limit: 40)
        #expect(e.flow.takeoffs == 1)
        D.start(&e, id: "top_c")
        D.run(&e, 20)
        #expect(e.scene.phase == .ready)
        #expect(e.flow.takeoffs == 1)
        #expect(e.scene.flag?.title == "결제 오류 수정")
    }

    // 22.AC-06: 시작을 보지 못한 주제의 이륙은 물러남을 건너뛰고 곧바로 이륙한다.
    @Test func startAndFinishTakesOffImmediately() {
        var e = D.engine(seed: 23, warmUp: 10)
        e.apply(.startAndFinish(topicID: "top_z", title: "바로 끝난 일", flightCode: "HJ009"))
        #expect(e.scene.phase == .takeoff)
        #expect(e.topicID == "top_z")
        #expect(e.flow.takeoffs == 1)
        #expect(e.scene.ground.stairsAway == 1 && e.scene.plane.door == 0)
        var phases: [RunwayPhase] = []
        D.run(&e, until: { $0.scene.phase == .idle }, limit: 20) { e in phases.append(e.scene.phase) }
        #expect(!phases.contains(.ready) && !phases.contains(.closing))
        #expect(e.flow.takeoffs == 1 && e.scene.plane.craft != .jet)
    }

    // 24.AC-01: 동작 줄이기에서는 시간이 흘러도 장면이 같고, 일이 진행 중이면 깃발과 편명 빛이 보이며, 끝나면 움직임 없이 다음 기체.
    @Test func reduceMotionFreezesAndSwapsCraftWithoutMotion() {
        var e = D.engine(seed: 31, warmUp: 14)
        e.step(dt: 1 / 30, reduceMotion: true)
        let frozen = e.scene
        for _ in 0..<90 { e.step(dt: 1 / 30, reduceMotion: true) }
        #expect(e.scene == frozen)

        D.start(&e)
        #expect(e.scene.flag?.unfurl == 1 && e.scene.flag?.title == "결제 오류 수정")
        #expect(e.scene.flightGlow == 1 && e.scene.flightCode == "HJ001")
        let working = e.scene
        for _ in 0..<90 { e.step(dt: 1 / 30, reduceMotion: true) }
        #expect(e.scene == working)
        #expect(e.scene.time == frozen.time)

        e.apply(.finish(topicID: "top_a"))
        #expect(e.scene.phase == .idle)
        #expect(e.scene.plane.craft != .jet && e.scene.plane.x == 0 && e.scene.plane.y == 0)
        #expect(e.scene.flag == nil && e.scene.flightCode == nil)
        #expect(e.flow.takeoffs == 1)
        #expect(e.scene.vehicles.isEmpty)

        // 움직이던 중에 동작 줄이기로 바뀌어도 이륙은 움직임 없이 끝난다.
        var m = D.engine(seed: 31, heist: false)
        D.start(&m)
        D.run(&m, until: { $0.scene.phase == .ready })
        m.apply(.finish(topicID: "top_a"))
        D.run(&m, 1)
        #expect(m.scene.phase == .takeoff)
        m.step(dt: 1 / 30, reduceMotion: true)
        #expect(m.scene.phase == .idle && m.scene.plane.craft != .jet && m.flow.takeoffs == 1)
    }

    // 24.AC-03(계산 쪽): 왼쪽 기준 요소는 너비와 상관없이 같고, 이륙 활주·화성·편명 빛은 너비를 따른다.
    @Test func widthMovesOnlyRightSideThings() {
        #expect(RunwayEngine.walkEndX == TerminalColumnLayout.gatesWidth + TerminalColumnLayout.columnGap + TerminalColumnLayout.movingWalkWidth / 2)
        #expect(RunwayEngine.walkEndX == 238)
        var ends: [CGFloat] = []
        for w: CGFloat in [600, 860, 1200] {
            var e = D.engine(seed: 2, width: w, warmUp: 20)
            #expect(e.scene.width == w)
            #expect(e.scene.plane.x == 0)
            let mech = e.scene.figures.filter { D.isMechanic($0.look) }.map(\.foot)
            #expect(mech == [CGPoint(x: 195 - 14, y: 111), CGPoint(x: 195 - 126, y: 110 - 36), CGPoint(x: 195 + 84, y: 112)])
            #expect(RunwayEngine.mars(width: w).center.x == w - 74)
            #expect(RunwayEngine.flightGlowCenter(width: w).x == w / 2 + 150)
            D.start(&e)
            D.run(&e, until: { $0.scene.phase == .ready })
            e.apply(.finish(topicID: "top_a"))
            D.run(&e, 3)
            ends.append(e.scene.plane.x)
            e.resize(width: w + 100)
            #expect(e.scene.width == w + 100)
        }
        #expect(ends[0] < ends[1] && ends[1] < ends[2])
        let k = ends[1] / (860 + 260)
        #expect(abs(ends[0] / (600 + 260) - k) < 0.001 && abs(ends[2] / (1200 + 260) - k) < 0.001)
    }
}

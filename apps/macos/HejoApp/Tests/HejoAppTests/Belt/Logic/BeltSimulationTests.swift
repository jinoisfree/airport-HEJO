// 무빙워크 계산 시험: 움직임 규칙(60초), 추격 결과의 비율과 검거 위치, 사람 수, 구성 씨앗, 동작 줄이기, 확대 때 위치, 계산 부담.
// 모두 화면 없이 순수 계산(`BeltSimulation`)만 돌린다. 확률 시험은 씨앗을 고정해 결과가 실행마다 같다.
import CoreGraphics
import Foundation
import Testing

@testable import HejoApp

/// 계산이 많은 시험(추격 2,000번 두 벌)이 있어 한 번에 하나씩 돌린다: 전체 시험을 함께 돌릴 때 이 묶음이 쓰는 코어는 하나뿐이다.
@Suite(.serialized) struct BeltSimulationTests {
    // MARK: 18.AC-02 움직임

    /// 씨앗을 고정해 60초 동안 매 걸음: 걷는·뛰는 사람이 더 느린 앞사람과 겹치는 거리로 들어가거나 뚫고 지나가지 않고,
    /// 뛰는 사람은 한 명까지, 뛰는 사람이 있으면 걷는 사람도 있으며, 스치면 밀림과 느낌표가 생긴다.
    @Test func sixtySecondsOfMovementKeepTheRules() {
        var brushes = 0, exclamations = 0, checkedPairs = 0
        for (seed, count) in [(UInt32(11), 11), (23, 15), (37, 20), (41, 11), (59, 20)] {
            var sim = BeltSimulation(count: count, length: 480, seed: seed)
            var previous = sim.riders
            for _ in 0..<(60 * 30) {
                sim.step(dt: 1.0 / 30)
                let now = sim.riders
                let span = sim.span
                func wrap(_ d: CGFloat) -> CGFloat { let r = d.truncatingRemainder(dividingBy: span); return r < 0 ? r + span : r }
                func lane(_ r: BeltRider) -> CGFloat { r.x + r.dx + r.push }
                for i in now.indices where (now[i].act == .walk || now[i].act == .run) && !now[i].tied {
                    for j in now.indices where j != i && BeltTuning.speed(now[j].act) < BeltTuning.speed(now[i].act) {
                        let before = wrap(previous[j].y - previous[i].y)
                        guard before < span / 2 else { continue }
                        let gap = abs(lane(now[j]) - lane(now[i]))
                        guard gap < BeltTuning.bodyWidth - 1e-6 else { continue }
                        checkedPairs += 1
                        let ahead = wrap(now[j].y - now[i].y)
                        // 뚫고 지나가지 않음: 옆으로 몸 폭만큼 떨어지지 않았으면 여전히 앞에 있다.
                        #expect(ahead < span / 2, "사람 \(now[i].id)가 \(now[j].id)를 뚫고 지나감(씨앗 \(seed))")
                        // 겹치는 거리로 들어가지 않음: 전 걸음에 몸 깊이보다 멀었으면 지금도 그만큼은 떨어져 있다.
                        if before >= BeltTuning.bodyDepth {
                            #expect(ahead >= BeltTuning.bodyDepth - 1e-6 || ahead >= span / 2, "사람 \(now[i].id)가 \(now[j].id)와 겹침(씨앗 \(seed))")
                        }
                    }
                }
                let ordinary = now.filter { $0.fun == nil }
                let runners = ordinary.filter { $0.act == .run }.count
                #expect(runners <= 1)
                if runners > 0 { #expect(ordinary.contains { $0.act == .walk }) }
                exclamations += sim.scene.people.filter { person in
                    if case .fun = person.look.role { return false }
                    return person.bubble?.style == .exclamation
                }.count
                previous = now
            }
            brushes += sim.brushes
        }
        #expect(checkedPairs > 0)
        #expect(brushes > 0, "뛰는 사람이 스친 일이 없다")
        #expect(exclamations > 0, "스친 사람의 느낌표가 뜬 적이 없다")
    }

    /// 스치면 상대가 옆으로 밀리고 그 사람에게 느낌표가 뜬다(장면 값으로 확인).
    @Test func brushPushesAsideAndShowsExclamation() {
        var sim = BeltSimulation(count: 20, length: 480, seed: 37)
        var seen = false
        for _ in 0..<(60 * 30) where !seen {
            let before = sim.brushes
            sim.step(dt: 1.0 / 30)
            guard sim.brushes > before else { continue }
            let pushed = sim.riders.filter { $0.wow > 0 && abs($0.push) > 0.5 && $0.fun == nil }
            let bubbles = sim.scene.people.filter { $0.bubble?.style == .exclamation }.map(\.id)
            seen = pushed.contains { bubbles.contains($0.id) }
        }
        #expect(seen)
    }

    // MARK: 18.AC-03 추격과 검거

    /// 끝난 추격 2,000번(실제 크기 길이 480): 검거 70±2.5%, 넘어짐 30±2.5%, 넘어진 추격은 모두 2초 안에 검거,
    /// 검거+탈출 = 2,000, 검거 지점이 앞·가운데·뒤 세 구간 모두 5% 이상.
    @Test func chaseOutcomesAtRealSize() {
        checkChaseStatistics(length: 480, secondsPerSeed: 3_000)
    }

    /// 같은 시험을 2배 확대(보이는 길이 240)에서.
    @Test func chaseOutcomesWhenZoomed() {
        checkChaseStatistics(length: 240, secondsPerSeed: 1_700)
    }

    private func checkChaseStatistics(length: CGFloat, secondsPerSeed: Double) {
        let records = Array(Self.finishedChases(length: length, needed: 2_000, secondsPerSeed: secondsPerSeed).prefix(2_000))
        #expect(records.count == 2_000)
        let caught = records.filter(\.caught).count
        let escaped = records.filter { !$0.caught }.count
        let fell = records.filter(\.fell).count
        let catchPoints = records.compactMap(\.catchFraction)
        let zones = (0..<3).map { zone in catchPoints.filter { min(2, max(0, Int($0 * 3))) == zone }.count }
        let slowestFallCatch = records.compactMap(\.fallToCatch).max() ?? 0
        print("BeltChaseStats length=\(Int(length)) chases=\(records.count) caught=\(caught) escaped=\(escaped) fell=\(fell) zones(front,mid,back)=\(zones) slowestFallCatch=\(String(format: "%.2f", slowestFallCatch))s")

        #expect(caught + escaped == 2_000)
        let caughtRate = Double(caught) / 2_000, fallRate = Double(fell) / 2_000
        #expect(caughtRate >= 0.675 && caughtRate <= 0.725, "검거율 \(caughtRate)")
        #expect(fallRate >= 0.275 && fallRate <= 0.325, "넘어짐 비율 \(fallRate)")
        // 넘어진 추격은 모두 2초 안에 닿아 검거된다.
        for record in records where record.fell {
            #expect(record.caught)
            #expect((record.fallToCatch ?? .infinity) < BeltTuning.fallDuration)
        }
        // 벨트 끝을 지난 추격은 탈출로 기록되고 검거 지점이 없다.
        #expect(records.filter { !$0.caught }.allSatisfy { $0.catchFraction == nil && !$0.fell })
        for zone in zones { #expect(Double(zone) >= 0.05 * Double(caught), "검거 구간 \(zones)") }
        #expect(records.allSatisfy { $0.length == length })
    }

    /// 씨앗을 차례대로 하나씩(한 작업에서, 다른 시험의 CPU를 빼앗지 않게) 돌려 끝난 추격을 모으고, 필요한 수가 차면 바로 멈춘다.
    /// 씨앗마다 최대 `secondsPerSeed`초를 돌린다. 결과는 실행마다 같다.
    static func finishedChases(length: CGFloat, needed: Int, secondsPerSeed: Double) -> [BeltChaseRecord] {
        var collected: [BeltChaseRecord] = []
        let stepsPerSeed = Int(secondsPerSeed * 30)
        var index = 0
        while collected.count < needed && index < 64 {
            let count = [11, 15, 20][index % 3]
            var sim = BeltSimulation(count: count, length: length, seed: UInt32(1_000 + index * 7), recordsEvents: true)
            var steps = 0
            while steps < stepsPerSeed && collected.count + sim.finishedChases.count < needed {
                sim.step(dt: 1.0 / 30)
                steps += 1
            }
            collected += sim.finishedChases
            index += 1
        }
        return collected
    }

    /// 인원 2~5가 모두 나오고, 특공대 체형(굽은 어깨·방패·둥근·호리호리·어깨 벌어진)이 모두 나오고,
    /// 캐릭터 5종이 차례로 나오고, 지나감·검거 때 둘레 사람의 말풍선이 뜨고, 잡히면 포승줄로 묶인다.
    @Test func squadsCharactersReactionsAndRope() {
        var sim = BeltSimulation(count: 15, length: 480, seed: 2_024, recordsEvents: true)
        var builds = Set<String>()
        var sawRope = false, sawTied = false, sawFallen = false, sawCry = false, sawSideStep = false
        for _ in 0..<(1_200 * 30) {
            sim.step(dt: 1.0 / 30)
            let scene = sim.scene
            for person in scene.people {
                switch person.look.role {
                case .swat(let build): builds.insert(build.rawValue)
                case .fun:
                    if person.pose.tied { sawTied = true }
                    if person.pose.fallen > 0.5 { sawFallen = true }
                    if case .text(let word, alert: true)? = person.bubble?.style, word == BeltTuning.fallWord { sawCry = true }
                default: break
                }
            }
            if scene.rope != nil { sawRope = true }
            if !sim.squad.isEmpty, sim.riders.contains(where: { $0.fun == nil && abs($0.push) > 3 }) { sawSideStep = true }
        }
        let sizes = Set(sim.finishedChases.map(\.squad))
        #expect(sizes == [2, 3, 4, 5], "인원 \(sizes)")
        #expect(builds == Set(SwatBuild.allCases.map(\.rawValue)), "체형 \(builds)")
        #expect(sawRope && sawTied && sawFallen && sawCry && sawSideStep)
        // 캐릭터는 정해진 차례로 돈다.
        let order = FunCharacter.allCases
        let seen = sim.appearances
        #expect(seen.count >= 10)
        for (a, b) in zip(seen, seen.dropFirst()) {
            #expect(order[(order.firstIndex(of: a)! + 1) % order.count] == b)
        }
        #expect(Set(seen) == Set(order))
        #expect(sim.reactions.contains(.passBy))
        #expect(sim.reactions.contains(.arrest))
        // 놀란 사람은 말풍선 글을 띄우고 폴짝 뛴다.
        let words = Set(BeltTuning.passWords + BeltTuning.arrestWords)
        var reacted = false
        var probe = BeltSimulation(count: 15, length: 480, seed: 2_024)
        for _ in 0..<(300 * 30) where !reacted {
            probe.step(dt: 1.0 / 30)
            reacted = probe.scene.people.contains { person in
                if case .text(let word, alert: false)? = person.bubble?.style { return words.contains(word) && person.hop > 0 }
                return false
            }
        }
        #expect(reacted)
    }

    /// 재미있는 캐릭터는 벨트에 늘 한 명이고, 특공대는 사람 수에 들지 않는다.
    @Test func oneCharacterAlwaysAndSquadNotCounted() {
        var sim = BeltSimulation(count: 11, length: 480, seed: 99)
        var maximum = 0
        for _ in 0..<(300 * 30) {
            sim.step(dt: 1.0 / 30)
            #expect(sim.riders.count == 11)
            #expect(sim.riders.filter { $0.fun != nil }.count == 1)
            maximum = max(maximum, sim.scene.people.count)
        }
        #expect(maximum > 11)
    }

    // MARK: 18.AC-04 사람 수

    @Test func crowdSizeFollowsTodayTokens() {
        let cases: [(Int?, Int)] = [(0, 11), (299_999, 11), (300_000, 15), (999_999, 15), (1_000_000, 20), (nil, 11)]
        for (tokens, expected) in cases {
            #expect(BeltCrowd.count(forTokens: tokens) == expected)
            let sim = BeltSimulation(count: BeltCrowd.count(forTokens: tokens), length: 480, seed: 7, warmUp: 0)
            #expect(sim.riders.count == expected)
        }
    }

    // MARK: 18.AC-05 같은 날 같은 사람들

    @Test func sameProjectSameDayGivesSameCast() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0, minute: 5))!
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 23, minute: 55))!
        let nextDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 5))!
        let seed = BeltSeed.make(projectID: "proj_a", date: morning, calendar: calendar)
        #expect(seed == BeltSeed.make(projectID: "proj_a", date: evening, calendar: calendar))
        #expect(seed != BeltSeed.make(projectID: "proj_a", date: nextDay, calendar: calendar))
        #expect(seed != BeltSeed.make(projectID: "proj_b", date: morning, calendar: calendar))

        let first = BeltCast.make(count: 15, length: 480, seed: seed).riders
        let again = BeltCast.make(count: 15, length: 480, seed: BeltSeed.make(projectID: "proj_a", date: evening, calendar: calendar)).riders
        #expect(first == again)
        let otherDay = BeltCast.make(count: 15, length: 480, seed: BeltSeed.make(projectID: "proj_a", date: nextDay, calendar: calendar)).riders
        let otherProject = BeltCast.make(count: 15, length: 480, seed: BeltSeed.make(projectID: "proj_b", date: morning, calendar: calendar)).riders
        #expect(first != otherDay)
        #expect(first != otherProject)
        // 장면을 다시 만들어도(앱을 다시 켠 것과 같다) 같은 사람들이다.
        #expect(BeltSimulation(count: 15, length: 480, seed: seed).scene == BeltSimulation(count: 15, length: 480, seed: seed).scene)
    }

    /// 구성: 이야기 중·뛰는 사람을 뺀 승객 가운데 직원이 약 36%, 직원 8종과 승객 변형이 모두 나온다.
    @Test func castMixMatchesTheMock() {
        var staff = 0, eligible = 0
        var jobs = Set<String>(), bags = Set<String>()
        var kids = 0, suits = 0, caps = 0, elders = 0
        for seed in UInt32(1)...UInt32(400) {
            for rider in BeltCast.make(count: 20, length: 480, seed: seed &* 2_654_435_761).riders where rider.fun == nil {
                if case .staff(let job) = rider.look.role { jobs.insert(job.rawValue) }
                guard rider.act != .chat && rider.act != .run else { continue }
                eligible += 1
                if rider.isStaff { staff += 1; continue }
                bags.insert(rider.look.bag.rawValue)
                if rider.size < 0.8 { kids += 1 }
                if rider.look.suit { suits += 1 }
                if rider.look.cap { caps += 1 }
                if rider.look.hair == BeltColors.elderHair { elders += 1 }
            }
        }
        let share = Double(staff) / Double(eligible)
        #expect(share > 0.32 && share < 0.40, "직원 비율 \(share)")
        #expect(jobs == Set(StaffJob.allCases.map(\.rawValue)))
        #expect(bags.isSuperset(of: ["carrier", "backpack", "handbag"]))
        #expect(kids > 0 && suits > 0 && caps > 0 && elders > 0)
    }

    // MARK: 18.AC-06 동작 줄이기

    @Test func reducedMotionIsOneStillScene() {
        let a = BeltSimulation.still(count: 15, length: 480, seed: 5)
        let b = BeltSimulation.still(count: 15, length: 480, seed: 5)
        #expect(a == b)
        #expect(a.time == nil)
        #expect(a.rope == nil)
        #expect(a.people.count == 15)
        for person in a.people {
            if case .swat = person.look.role { Issue.record("멈춘 장면에 특공대가 있다") }
            if case .fun = person.look.role { #expect(person.pose.act == .stand) }
            if case .text? = person.bubble?.style { Issue.record("멈춘 장면에 놀람 글 말풍선이 있다") }
            #expect(person.dust == nil && person.pose.fallen == 0 && !person.pose.tied)
        }
    }

    // MARK: 20.AC-03 확대 때 위치 옮기기

    @Test func resizeKeepsPeopleAndScalesPositions() {
        var sim = BeltSimulation(count: 20, length: 480, seed: 77, recordsEvents: true)
        let before = sim.riders
        let chases = sim.finishedChases.count
        sim.resize(length: 240)
        #expect(sim.length == 240)
        #expect(sim.riders.map(\.id) == before.map(\.id))
        for (old, new) in zip(before, sim.riders) {
            #expect(abs(new.y - old.y * 0.5) < 1e-9)
            #expect(new.x == old.x && new.look == old.look && new.act == old.act)
        }
        // 다음 걸음에 벨트 끝을 지난 것으로 잘못 보지 않는다(장면이 이어진다).
        let character = sim.funCharacter
        sim.step(dt: 1.0 / 60)
        #expect(sim.finishedChases.count == chases)
        #expect(sim.funCharacter == character)
        sim.resize(length: 480)
        #expect(sim.riders.map(\.id) == before.map(\.id))
        for _ in 0..<600 { sim.step(dt: 1.0 / 60) }
        #expect(sim.riders.count == 20)
    }

    // MARK: 18.AC-07 부담(계산 몫)

    /// 20명과 특공대 5명(25명) 장면에서 계산 한 걸음 + 장면 만들기 200회의 중앙값이 4ms 이하.
    @Test func stepCostStaysSmallWithTwentyFivePeople() throws {
        var found: BeltSimulation?
        search: for seed in UInt32(1)...UInt32(200) {
            var sim = BeltSimulation(count: 20, length: 480, seed: seed, warmUp: 0)
            for _ in 0..<(120 * 30) {
                sim.step(dt: 1.0 / 30)
                if sim.squad.count == 5 && sim.chaseState == .chase { found = sim; break search }
            }
        }
        let base = try #require(found, "특공대 5명이 쫓는 장면을 찾지 못했다")
        #expect(base.scene.people.count == 25)
        var samples: [Double] = []
        for _ in 0..<200 {
            var sim = base
            let start = DispatchTime.now().uptimeNanoseconds
            sim.step(dt: 1.0 / 60)
            let scene = sim.scene
            let end = DispatchTime.now().uptimeNanoseconds
            #expect(scene.people.count >= 20)
            samples.append(Double(end - start) / 1_000_000)
        }
        samples.sort()
        let median = samples[samples.count / 2]
        print("BeltStepCost median=\(String(format: "%.3f", median))ms p90=\(String(format: "%.3f", samples[samples.count * 9 / 10]))ms")
        #expect(median <= 4)
    }
}

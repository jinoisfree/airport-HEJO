// 관제실 칸 펫의 동작 결정·평소 모습(무작위 행동)·타임라인·시선 방향 컷·동작 줄이기(순수 값, 화면 없음). 작업 head-control-room, 9차 계획.
import CoreGraphics
import Foundation
import Testing
@testable import HejoApp

@Suite struct OfficeMotionTests {
    private func signals(asked: Bool = false, failed: Bool = false, working: Bool = false, awaiting: Bool = false) -> PetSignals {
        var value = PetSignals()
        value.asked = asked
        value.failed = failed
        value.working = working
        value.awaitingReply = awaiting
        return value
    }

    /// 칸 216×138(화면 좌표, y 위로 +). 그림 높이는 216 / (1482/1062).
    private let box = CGRect(x: 100, y: 200, width: 216, height: 138)

    // 규칙(K1·8차·T-1): 컷 수·한 바퀴 길이가 원본 timing-ms.json(phone-hunt는 원본 렌더 실측)과 같다(바탕 413장).
    @Test func framesAndTimingMatchSource() {
        #expect(OfficeMotion.allCases.count == 9)
        #expect(OfficeMotion.allCases.last == .phoneHunt)
        #expect(OfficeMotion.allCases.map(\.frameCount).reduce(0, +) == 413)
        let table: [(OfficeMotion, Int, Int)] = [
            (.work, 16, 1150), (.glasses, 16, 1300), (.phone, 20, 3960), (.look, 32, 3990),
            (.scrollMusic, 10, 1440), (.scrollHeart, 10, 1440), (.sleep, 24, 6580), (.phoneDrop, 72, 7520),
            (.phoneHunt, 213, 9680),
        ]
        #expect(table.count == OfficeMotion.allCases.count)
        for (motion, frames, cycle) in table {
            #expect(motion.frameCount == frames && motion.cycleMilliseconds == cycle, "\(motion)")
            #expect(motion.durationsMilliseconds.allSatisfy { $0 > 0 }, "\(motion)")
        }
        for scroll in [OfficeMotion.scrollMusic, .scrollHeart] {
            #expect(scroll.durationsMilliseconds == [320, 120, 100, 80, 90, 170, 120, 130, 130, 180])
            #expect(scroll.statusText == "쉬는 중")
        }
        #expect(OfficeMotion.phone.durationsMilliseconds.first == 620 && OfficeMotion.phone.durationsMilliseconds.last == 530)
        #expect(OfficeMotion.sleep.durationsMilliseconds.first == 740 && OfficeMotion.sleep.durationsMilliseconds.last == 130)
        #expect(OfficeMotion.phoneDrop.durationsMilliseconds.first == 210 && OfficeMotion.phoneDrop.durationsMilliseconds.last == 220)
        #expect(OfficeMotion.scrollMusic.rawValue == "scroll-music" && OfficeMotion.scrollHeart.rawValue == "scroll-heart")
        #expect(OfficeMotion.phoneDrop.rawValue == "phone-drop")
        #expect(OfficeMotion.phoneDrop.statusText == "쉬는 중")
        #expect(OfficeMotion.sleep.statusText == "조는 중")
        #expect(OfficeMotion.scrollMusic.resourceName(frame: 0) == "scroll-music-01")
        #expect(OfficeMotion.scrollHeart.resourceName(frame: 9) == "scroll-heart-10")
        #expect(OfficeMotion.scrollHeart.resourceName(frame: 10) == "scroll-heart-01")
        #expect(OfficeMotion.phoneDrop.resourceName(frame: 0) == "phone-drop-01")
        #expect(OfficeMotion.phoneDrop.resourceName(frame: 71) == "phone-drop-72")
        #expect(OfficeMotion.phoneDrop.resourceName(frame: 72) == "phone-drop-01")
        #expect(OfficeIdle.scrollTotalMilliseconds == 4320)
        #expect(OfficeIdle.dropSleepMilliseconds == 5950)
        #expect(OfficeIdle.dropTotalMilliseconds == 13470)
        #expect(OfficeMotion.sleep.resourceName(frame: 0) == "sleep-01")
        #expect(OfficeMotion.sleep.resourceName(frame: 23) == "sleep-24")
        #expect(OfficeMotion.look.resourceName(frame: 31) == "look-32")
        #expect(OfficeMotion.look.resourceName(frame: 32) == "look-01")
        #expect(OfficeMotion.phone.resourceName(frame: 19) == "phone-20")
        #expect(OfficeMotion.work.resourceName(frame: 0) == "work-01" && OfficeMotion.glasses.resourceName(frame: 15) == "glasses-16")
    }

    // 규칙(T-1): phone-hunt 213컷·9680ms. 1번 컷 400ms, 144번·213번 컷 440ms, 나머지 40ms. 이름은 세 자리 번호이고
    // 앞 층 그림(`-fx-`)은 phone-hunt에만 있다. 글자는 '쉬는 중'.
    @Test func phoneHuntTimingAndNames() {
        let hunt = OfficeMotion.phoneHunt
        #expect(hunt.rawValue == "phone-hunt")
        #expect(hunt.frameCount == 213 && hunt.cycleMilliseconds == 9680)
        let durations = hunt.durationsMilliseconds
        #expect(durations[0] == 400 && durations[143] == 440 && durations[212] == 440)
        for (index, duration) in durations.enumerated() where ![0, 143, 212].contains(index) {
            #expect(duration == 40, "\(index + 1)번 컷")
        }
        #expect(hunt.statusText == "쉬는 중")
        // 이름: 세 자리 번호, 컷 수로 나눈 나머지.
        #expect(hunt.resourceName(frame: 0) == "phone-hunt-001")
        #expect(hunt.resourceName(frame: 9) == "phone-hunt-010")
        #expect(hunt.resourceName(frame: 99) == "phone-hunt-100")
        #expect(hunt.resourceName(frame: 212) == "phone-hunt-213")
        #expect(hunt.resourceName(frame: 213) == "phone-hunt-001")
        #expect(hunt.resourceName(frame: -1) == "phone-hunt-213")
        #expect(OfficeFrame(motion: .look, index: 143, picture: .phoneHunt).resourceName == "phone-hunt-144")
        // 앞 층 이름.
        #expect(hunt.foregroundResourceName(frame: 0) == "phone-hunt-fx-001")
        #expect(hunt.foregroundResourceName(frame: 212) == "phone-hunt-fx-213")
        #expect(hunt.foregroundResourceName(frame: 213) == "phone-hunt-fx-001")
        #expect(OfficeMotion.allCases.filter(\.hasForeground) == [.phoneHunt])
        // 기존 이름은 그대로 두 자리다(컷 100개 미만).
        for motion in OfficeMotion.allCases where motion != .phoneHunt {
            #expect(motion.frameCount < 100, "\(motion)")
            #expect(motion.resourceName(frame: 0) == motion.rawValue + "-01", "\(motion)")
        }
        // 타임라인: 1번 컷 0~0.4초, 144번 컷 6.08~6.52초, 213번 컷 9.24~9.68초, 9.68초에 처음으로.
        #expect(hunt.frame(at: 0.399) == 0)
        #expect(hunt.frame(at: 0.4) == 1)
        #expect(hunt.frame(at: 6.079) == 142)
        #expect(hunt.frame(at: 6.08) == 143)
        #expect(hunt.frame(at: 6.519) == 143)
        #expect(hunt.frame(at: 6.52) == 144)
        #expect(hunt.frame(at: 9.239) == 211)
        #expect(hunt.frame(at: 9.24) == 212)
        #expect(hunt.frame(at: 9.68) == 0)
        #expect(OfficeIdle.huntDuration == 9.68)
    }

    // 규칙: 바탕화면 펫과 같은 우선순위(허락 대기 → 답 대기 → 작업 중 → 쉬기). 오류는 무시한다.
    @Test func priority() {
        #expect(OfficeMotion.base(for: signals()) == .look)
        #expect(OfficeMotion.base(for: signals(failed: true)) == .look)
        #expect(OfficeMotion.base(for: signals(working: true)) == .work)
        #expect(OfficeMotion.base(for: signals(failed: true, working: true)) == .work)
        #expect(OfficeMotion.base(for: signals(working: true, awaiting: true)) == .glasses)
        #expect(OfficeMotion.base(for: signals(asked: true, working: true, awaiting: true)) == .phone)
        #expect(OfficeMotion.base(for: signals(asked: true, failed: true)) == .phone)
    }

    // 규칙: 흐른 시간 → 컷. 각 컷 경계에서 다음 컷으로 넘어가고, 마지막 컷 뒤에는 처음으로 돌아간다.
    @Test func timelineLoops() {
        let work = OfficeMotion.work
        #expect(work.frame(at: 0) == 0)
        #expect(work.frame(at: 0.099) == 0)
        #expect(work.frame(at: 0.100) == 1)
        #expect(work.frame(at: 0.169) == 1)
        #expect(work.frame(at: 0.170) == 2)
        #expect(work.frame(at: 1.039) == 14)
        #expect(work.frame(at: 1.040) == 15)
        #expect(work.frame(at: 1.149) == 15)
        #expect(work.frame(at: 1.150) == 0)
        #expect(work.frame(at: 1.150 * 3 + 0.13) == 1)
        #expect(work.frame(at: -1) == 0)
        let phone = OfficeMotion.phone
        #expect(phone.frame(at: 0.619) == 0)
        #expect(phone.frame(at: 0.620) == 1)
        #expect(phone.frame(at: 3.429) == 18)
        #expect(phone.frame(at: 3.430) == 19)
        #expect(phone.frame(at: 3.959) == 19)
        #expect(phone.frame(at: 3.960) == 0)
        let drop = OfficeMotion.phoneDrop
        #expect(drop.frame(at: 0.209) == 0)
        #expect(drop.frame(at: 0.210) == 1)
        #expect(drop.frame(at: 7.299) == 70)
        #expect(drop.frame(at: 7.300) == 71)
        #expect(drop.frame(at: 7.520) == 0)
    }

    // 규칙: 작업·안경으로 바뀌면 그 타임라인을 처음부터 시작하고, 거기서 허락 대기로 오면 평소 모습을 휴대폰 01부터 시작한다.
    @Test func motionChangeRestartsTimeline() {
        var playback = OfficePlayback(random: { 0.5 })
        _ = playback.update(now: 10, signals: signals(), pointer: nil, box: nil, reduceMotion: false)
        let started = playback.update(now: 10.5, signals: signals(working: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(started == OfficeFrame(motion: .work, index: 0))
        let later = playback.update(now: 10.5 + 0.25, signals: signals(working: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(later == OfficeFrame(motion: .work, index: 3))
        let glasses = playback.update(now: 10.8, signals: signals(working: true, awaiting: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(glasses == OfficeFrame(motion: .glasses, index: 0))
        let asked = playback.update(now: 11, signals: signals(asked: true, working: true), pointer: nil, box: nil, reduceMotion: false)
        #expect(asked == OfficeFrame(motion: .phone, index: 0, picture: .phone))
        #expect(playback.update(now: 11.7, signals: signals(asked: true, working: true), pointer: nil, box: nil, reduceMotion: false)
                == OfficeFrame(motion: .phone, index: 1, picture: .phone))
    }

    // 규칙(9차): 180초 넘게 조용해도 계속 졸지 않는다. 졸기 컷(motion .sleep)은 한 번에 sleep 한 바퀴(6.58초)를 넘겨
    // 이어지지 않고, 재생 상태 motion은 늘 .look이다(.sleep 동작은 없다).
    @Test func noContinuousSleepAfterLongQuiet() {
        for seed: UInt64 in [3, 77, 2026] {
            var playback = OfficePlayback(random: SeededRandom(seed: seed).next)
            var sleepStart: TimeInterval?
            var longest: TimeInterval = 0
            var sleptAfterQuiet = false
            var sawPictureAfterQuiet = Set<OfficeMotion>()
            for step in 0..<20_000 {
                let now = Double(step) * 0.05
                let frame = playback.update(now: now, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box,
                                            reduceMotion: false)
                #expect(playback.motion == .look)
                if frame.motion == .sleep {
                    if sleepStart == nil { sleepStart = now }
                    longest = max(longest, now - (sleepStart ?? now))
                    if now > 200 { sleptAfterQuiet = true }
                } else {
                    sleepStart = nil
                }
                if now > 200 { sawPictureAfterQuiet.insert(frame.picture) }
            }
            #expect(longest < OfficeIdle.dozeDuration, "seed \(seed): \(longest)초")
            #expect(sleptAfterQuiet, "seed \(seed)")
            // 오래 조용해도 휴대폰·스크롤로 돌아온다.
            #expect(sawPictureAfterQuiet.contains(.phone) && sawPictureAfterQuiet.contains(.scrollMusic), "seed \(seed)")
        }
    }

    // 규칙(9차·T-2, 사용자 확정): 행동 비율은 고르는 그 시각의 조용한 시간으로 정한다.
    // 60초 미만 0.20/0.30/0.85, 60초 이상 0.10/0.18/0.75(누적 경계: 스크롤 / 날파리 / 보통 졸기, 나머지 놓치기).
    @Test func choiceRatioDependsOnQuiet() {
        let short = OfficeIdle.ChoiceEdges(scroll: 0.20, hunt: 0.30, doze: 0.85)
        let long = OfficeIdle.ChoiceEdges(scroll: 0.10, hunt: 0.18, doze: 0.75)
        #expect(OfficeIdle.shortQuietEdges == short && OfficeIdle.longQuietEdges == long)
        #expect(OfficeIdle.choiceEdges(quiet: 0) == short)
        #expect(OfficeIdle.choiceEdges(quiet: 59.9) == short)
        #expect(OfficeIdle.choiceEdges(quiet: 60) == long)
        #expect(OfficeIdle.choiceEdges(quiet: 600) == long)

        /// 휴대폰 1바퀴(첫 수 0) 뒤 3.96초에 `draw`로 고른다. 그때 조용한 시간이 `quiet`이 되게 `quietSince`를 둔다.
        /// 4.5초 컷(스크롤이면 음표, 날파리면 phone-hunt 5번)과 10.0초 컷(보통 졸기면 sleep 22번, 놓치기면 phone-drop 01번)을 돌려준다.
        func pick(_ draw: Double, quiet: TimeInterval) -> (OfficeFrame, OfficeFrame) {
            let random = ScriptedRandom([0, draw, 0])
            var idle = OfficeIdle(start: 0, random: random.next)
            let since = OfficeIdle.phoneCycle - quiet
            let early = idle.frame(at: 4.5, quietSince: since, random: random.next)
            let late = idle.frame(at: 10.0, quietSince: since, random: random.next)
            return (early, late)
        }
        let scroll = OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: 0.54), picture: .scrollMusic)
        let hunt = OfficeFrame(motion: .look, index: OfficeMotion.phoneHunt.frame(at: 0.54), picture: .phoneHunt)
        #expect(hunt.index == 4)
        let doze = OfficeFrame(motion: .sleep, index: 21)
        let drop = OfficeFrame(motion: .look, index: 0, picture: .phoneDrop)
        // 59.9초: 스크롤 0.20, 날파리 0.10, 보통 졸기 0.55, 놓치기 0.15.
        #expect(pick(0, quiet: 59.9).0 == scroll)
        #expect(pick(0.199, quiet: 59.9).0 == scroll)
        #expect(pick(0.20, quiet: 59.9).0 == hunt)
        #expect(pick(0.299, quiet: 59.9).0 == hunt)
        #expect(pick(0.30, quiet: 59.9).1 == doze)
        #expect(pick(0.849, quiet: 59.9).1 == doze)
        #expect(pick(0.85, quiet: 59.9).1 == drop)
        #expect(pick(0.99, quiet: 59.9).1 == drop)
        // 60초: 스크롤 0.10, 날파리 0.08, 보통 졸기 0.57, 놓치기 0.25.
        #expect(pick(0.099, quiet: 60).0 == scroll)
        #expect(pick(0.10, quiet: 60).0 == hunt)
        #expect(pick(0.179, quiet: 60).0 == hunt)
        #expect(pick(0.18, quiet: 60).1 == doze)
        #expect(pick(0.25, quiet: 60).1 == doze)
        #expect(pick(0.749, quiet: 60).1 == doze)
        #expect(pick(0.75, quiet: 60).1 == drop)
        #expect(pick(0.849, quiet: 60).1 == drop)
        // 3분 넘게 조용해도 1분 이상과 같다.
        #expect(pick(0.099, quiet: 300).0 == scroll)
        #expect(pick(0.10, quiet: 300).0 == hunt)
        #expect(pick(0.749, quiet: 300).1 == doze)
        #expect(pick(0.75, quiet: 300).1 == drop)
        // 조용함이 고르는 시각보다 뒤에 시작했으면(음수) 0초로 본다.
        #expect(pick(0.199, quiet: -5).0 == scroll)
        #expect(pick(0.25, quiet: -5).0 == hunt)
    }

    // 규칙(T-2): 날파리 사냥은 phone-hunt 213컷 한 바퀴(9.68초)이고 컷은 motion .look, picture .phoneHunt('쉬는 중', 강조 없음)다.
    // 끝나면 phone 02부터 휴대폰 구간이다(phone 01 길이 0.62초만큼 앞당겨 시작, 바퀴 수 고르기는 같다).
    // 날파리는 수를 더 꺼내지 않는다: 순서는 바퀴 수 → 고르기 → 다음 바퀴 수 → 고르기 → (스크롤이면) 종류.
    @Test func huntShowsOneCycleThenPhoneFromSecondFrame() {
        // 수열: 1바퀴(0) → 날파리(0.25) → 2바퀴(0.5) → 스크롤(0.1) → 음표(0.3) → 1바퀴(0) → 보통 졸기(0.7).
        // 휴대폰 0~3.96, 날파리 3.96~13.64, 휴대폰 13.02~20.94(13.64부터 보임), 음표 20.94~25.26, 휴대폰 25.26~29.22, 졸기 29.22~.
        let random = ScriptedRandom([0, 0.25, 0.5, 0.1, 0.3, 0, 0.7])
        var idle = OfficeIdle(start: 0, random: random.next)
        #expect(random.drawn == 1)
        #expect(idle.frame(at: 3.95, quietSince: 0, random: random.next) == idlePhone(19))
        #expect(idle.lastHuntEnd == nil)
        let first = idle.frame(at: 3.96, quietSince: 0, random: random.next)
        #expect(first == OfficeFrame(motion: .look, index: 0, picture: .phoneHunt))
        #expect(first.resourceName == "phone-hunt-001" && first.motion.statusText == "쉬는 중" && !first.gazing)
        #expect(idle.activity == .hunt)
        #expect(random.drawn == 2)   // 날파리는 고르기 수 하나만
        #expect(abs((idle.lastHuntEnd ?? 0) - 13.64) < 1e-9)
        // 날파리 구간 전체에서 컷은 phone-hunt 타임라인 그대로이고 213컷이 모두 나온다.
        var seen = Set<Int>()
        for step in 0..<968 {
            let inHunt = Double(step) * 0.01
            let frame = idle.frame(at: 3.96 + inHunt, quietSince: 0, random: random.next)
            #expect(frame == OfficeFrame(motion: .look, index: OfficeMotion.phoneHunt.frame(at: inHunt), picture: .phoneHunt),
                    "\(3.96 + inHunt)초")
            seen.insert(frame.index)
        }
        #expect(seen == Set(0..<213))
        #expect(random.drawn == 2)
        #expect(idle.frame(at: 13.635, quietSince: 0, random: random.next)
                == OfficeFrame(motion: .look, index: 212, picture: .phoneHunt))
        // 끝나면 phone 02부터(phone 01 없음). 바퀴 수(0.5 → 2바퀴)는 그다음 수다.
        let firstPhone = idle.frame(at: 13.645, quietSince: 0, random: random.next)
        #expect(firstPhone == idlePhone(1) && firstPhone.resourceName == "phone-02")
        #expect(random.drawn == 3)
        #expect(idle.frame(at: 13.95, quietSince: 0, random: random.next) == idlePhone(1))   // phone 02는 13.64~13.96
        #expect(idle.frame(at: 13.97, quietSince: 0, random: random.next) == idlePhone(2))
        #expect(idle.frame(at: 16.99, quietSince: 0, random: random.next) == idlePhone(0))   // 둘째 바퀴(13.02 + 3.96)
        #expect(idle.frame(at: 20.93, quietSince: 0, random: random.next) == idlePhone(19))
        // 2바퀴 끝(13.02 + 7.92 = 20.94초)에 스크롤(0.1)·음표(0.3).
        #expect(idle.frame(at: 20.95, quietSince: 20, random: random.next)
                == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
        #expect(random.drawn == 5)
        #expect(idle.frame(at: 25.3, quietSince: 20, random: random.next) == idlePhone(0))
        #expect(idle.frame(at: 29.25, quietSince: 20, random: random.next) == OfficeFrame(motion: .sleep, index: 0))
        #expect(random.drawn == 7)

        // 재생 상태에서도 같다(쉬기, 포인터 없음).
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.25, 0]).next)
        #expect(idleFrame(&playback, 0) == idlePhone(0))
        #expect(idleFrame(&playback, 4.5) == OfficeFrame(motion: .look, index: 4, picture: .phoneHunt))
        #expect(playback.motion == .look)
        #expect(idleFrame(&playback, 13.7) == idlePhone(1))
    }

    /// 휴대폰 1바퀴(수 0)로 다시 시작해 그 구간이 `end`에서 정확히 `offset`초 뒤에 끝나게 하고(그 시각에 행동을 고른다)
    /// 고르는 시각을 돌려준다. 구현은 끝 시각을 `시작 + phoneCycle`로, 금지 판정을 `고르는 시각 − end`로 계산하므로
    /// 같은 부동소수 계산에서 차가 `offset` 이상이 되는 가장 작은 시작을 쓴다(소수 오차로 경계가 어긋나지 않게).
    private func restart(_ idle: inout OfficeIdle, choosingAt offset: TimeInterval, after end: TimeInterval,
                         random: ScriptedRandom) -> TimeInterval {
        let cycle = OfficeIdle.phoneCycle
        var start = end + offset - cycle
        while (start + cycle) - end < offset { start = start.nextUp }
        while (start.nextDown + cycle) - end >= offset { start = start.nextDown }
        idle.restart(at: start, random: random.next)
        return start + cycle
    }

    // 규칙(AC-1.3·T-2a): 날파리가 끝난 뒤(예정 끝 시각 E) 180초 안에는 날파리를 고르지 않고 그 몫이 스크롤이 된다(종류 수 하나를
    // 꺼낸다). 고르는 시각 − E < 180이면 금지, = 180이면 허용. 두 번째 날파리 뒤에는 새 끝 시각 E'로 다시 금지한다.
    @Test func huntCooldownBoundary() {
        #expect(OfficeIdle.huntCooldown == 180)
        // 수열: 1바퀴(0) → 날파리(0.25) → [다시 시작 1바퀴(0) → 고르기 0.25 → 종류(0.3)] → [1바퀴(0) → 0.25] → [1바퀴(0) → 0.25 → 종류(0.6)].
        let random = ScriptedRandom([0, 0.25, 0, 0.25, 0.3, 0, 0.25, 0, 0.25, 0.6])
        var idle = OfficeIdle(start: 0, random: random.next)
        #expect(idle.frame(at: 4, quietSince: 3.9, random: random.next).picture == .phoneHunt)
        guard let end = idle.lastHuntEnd else {
            Issue.record("날파리 끝 시각이 없다")
            return
        }
        #expect(random.drawn == 2)

        // (1) E + 179.99: 금지 → 스크롤(종류 수 0.3 → 첫 스크롤 음표). 수 3개(바퀴·고르기·종류).
        let blocked = restart(&idle, choosingAt: 179.99, after: end, random: random)
        #expect(blocked - end < 180 && blocked - end >= 179.99)
        let scroll = idle.frame(at: blocked, quietSince: blocked - 1, random: random.next)
        #expect(scroll == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
        #expect(idle.activity == .scroll(.scrollMusic) && idle.lastScroll == .scrollMusic)
        #expect(random.drawn == 5)
        #expect(idle.lastHuntEnd == end)   // 금지는 끝 시각을 바꾸지 않는다

        // (2) E + 180 정확히: 허용 → 날파리. 수 2개(바퀴·고르기).
        let allowed = restart(&idle, choosingAt: 180, after: end, random: random)
        #expect(allowed - end == 180)
        let hunt = idle.frame(at: allowed, quietSince: allowed - 1, random: random.next)
        #expect(hunt == OfficeFrame(motion: .look, index: 0, picture: .phoneHunt))
        #expect(random.drawn == 7)
        guard let secondEnd = idle.lastHuntEnd else {
            Issue.record("두 번째 날파리 끝 시각이 없다")
            return
        }
        #expect(abs(secondEnd - (allowed + OfficeIdle.huntDuration)) < 1e-9)

        // (3) 새 끝 시각 E' + 100: 첫 금지(E 기준)로는 280초 뒤라 허용이지만 E' 기준으로 다시 금지 → 스크롤(직전 음표, 0.6 → 다른 쪽 하트).
        let again = restart(&idle, choosingAt: 100, after: secondEnd, random: random)
        #expect(again - end > 180)
        let blockedAgain = idle.frame(at: again, quietSince: again - 1, random: random.next)
        #expect(blockedAgain == OfficeFrame(motion: .look, index: 0, picture: .scrollHeart))
        #expect(random.drawn == 10)
        #expect(idle.lastHuntEnd == secondEnd)
    }

    // 규칙(AC-1.3): 날파리 금지 중의 날파리 몫은 오래 조용할 때(60초 이상 경계 0.10/0.18)도 스크롤이다. 놓치기 금지(120초, 몫은 보통 졸기)는 그대로다.
    @Test func huntCooldownLongQuietAndDropCooldownUnchanged() {
        // 수열: 1바퀴(0) → 날파리(0.15, 60초 이상) → 1바퀴(0) → 0.15(금지 → 스크롤) → 종류(0.9, 하트).
        let random = ScriptedRandom([0, 0.15, 0, 0.15, 0.9])
        var idle = OfficeIdle(start: 0, random: random.next)
        #expect(idle.frame(at: 4, quietSince: -100, random: random.next).picture == .phoneHunt)
        // 날파리 끝(13.64) → phone 02부터 1바퀴(13.02~16.98) → 16.98초 고르기는 금지 중.
        #expect(idle.frame(at: 13.8, quietSince: -100, random: random.next) == idlePhone(1))
        #expect(idle.frame(at: 17, quietSince: -100, random: random.next).picture == .scrollHeart)
        #expect(random.drawn == 5)

        // 놓치기 금지 중에도 날파리 몫은 날파리다(두 금지는 서로 독립). 수열: 1바퀴(0) → 놓치기(0.9) → 1바퀴(0) → 날파리(0.25).
        let mixed = ScriptedRandom([0, 0.9, 0, 0.25, 0])
        var dropThenHunt = OfficeIdle(start: 0, random: mixed.next)
        #expect(dropThenHunt.frame(at: 12, quietSince: 11, random: mixed.next).picture == .phoneDrop)
        // 놓치기 끝 17.43 → 휴대폰 16.81~20.77 → 20.77초 고르기 0.25는 날파리.
        #expect(dropThenHunt.frame(at: 20.8, quietSince: 20, random: mixed.next).picture == .phoneHunt)
        #expect(dropThenHunt.lastDropEnd != nil)
    }

    // 규칙(9차): 신호가 바뀌거나 포인터가 움직이면 조용한 시간을 처음부터 센다. 작업 중에는 졸지 않는다.
    @Test func signalChangeOrPointerResetsQuiet() {
        // 수열 0.19 반복: 휴대폰 1바퀴, 고르기 0.19(60초 미만 스크롤, 60초 이상 보통 졸기), 스크롤 종류 0.19(음표).
        // 휴대폰 3.96초 + 스크롤 4.32초 = 8.28초씩 돌아 여덟째 고르기가 61.92초다(보통 졸기면 61.92~68.5초).
        var quiet = OfficePlayback(random: { 0.19 })
        _ = quiet.update(now: 0, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        _ = quiet.update(now: 30, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        let dozing = quiet.update(now: 65, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        #expect(dozing.motion == .sleep && dozing.picture == .sleep)
        #expect(quiet.motion == .look)
        // 30초에 신호가 바뀌면(쉬기 그대로) 61.92초의 조용한 시간은 31.92초라 스크롤이다.
        var changed = OfficePlayback(random: { 0.19 })
        _ = changed.update(now: 0, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        _ = changed.update(now: 30, signals: signals(failed: true), pointer: nil, box: box, reduceMotion: false)
        let scrolling = changed.update(now: 65, signals: signals(failed: true), pointer: nil, box: box, reduceMotion: false)
        #expect(scrolling.motion == .look && (scrolling.picture == .scrollMusic || scrolling.picture == .scrollHeart))
        // 칸에서 먼 포인터가 움직여도 같다(따라보지는 않는다).
        var moved = OfficePlayback(random: { 0.19 })
        _ = moved.update(now: 0, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false)
        _ = moved.update(now: 30, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        let movedFrame = moved.update(now: 65, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        #expect(!movedFrame.gazing && (movedFrame.picture == .scrollMusic || movedFrame.picture == .scrollHeart))
        // 작업 중에는 졸지 않는다.
        #expect(quiet.update(now: 71, signals: signals(working: true), pointer: nil, box: box, reduceMotion: false).motion == .work)
        #expect(quiet.update(now: 1000, signals: signals(working: true), pointer: nil, box: box, reduceMotion: false).motion == .work)
        #expect(quiet.update(now: 1001, signals: signals(), pointer: nil, box: box, reduceMotion: false) == idlePhone(0))
    }

    // 규칙(9차): 놓치기는 직전 놓치기가 끝난 뒤 120초 안에는 고르지 않고 보통 졸기가 된다. 120초 뒤에는 다시 놓치기다.
    @Test func dropCooldownTurnsIntoDoze() {
        #expect(OfficeIdle.dropCooldown == 120)
        // 수열 0, 0.9 반복: 휴대폰 1바퀴, 고르기 0.9(놓치기 몫). 조용한 시간은 늘 0초(60초 미만 비율).
        // 휴대폰 0~3.96, 놓치기 3.96~17.43, 휴대폰 16.81~20.77, 그 뒤로 보통 졸기(6.58) + 휴대폰(3.96) = 10.54초씩.
        // 고르기 20.77 + 10.54k: k = 11(136.71초)은 120초 안이라 보통 졸기, k = 12(147.25초)는 다시 놓치기다.
        let random = ScriptedRandom([0, 0.9])
        var idle = OfficeIdle(start: 0, random: random.next)
        let dropEnd = 3.96 + 13.47
        var dropFrames: [TimeInterval] = []
        var dozeTails = 0
        var previousIndex = -1
        for step in 0..<1_700 {
            let now = Double(step) * 0.1
            let frame = idle.frame(at: now, quietSince: .greatestFiniteMagnitude, random: random.next)
            if frame.picture == .phoneDrop { dropFrames.append(now) }
            // sleep 22~24번은 보통 졸기에만 나온다(한 번 졸 때 한 번 센다).
            if frame.picture == .sleep, frame.index == 22, previousIndex != 22 { dozeTails += 1 }
            previousIndex = frame.picture == .sleep ? frame.index : -1
        }
        #expect(abs((idle.lastDropEnd ?? 0) - (147.25 + 13.47)) < 0.01)
        let first = dropFrames.filter { $0 < dropEnd + 1 }
        let second = dropFrames.filter { $0 >= dropEnd + 1 }
        #expect(!first.isEmpty && first.allSatisfy { $0 >= 9.9 && $0 < dropEnd })
        #expect(!second.isEmpty && second.allSatisfy { $0 >= 147.25 + 5.95 - 0.01 })
        #expect(second.allSatisfy { $0 - dropEnd >= 120 })
        #expect(dozeTails == 12)   // 20.77~136.71초에 고른 열두 번은 모두 보통 졸기
    }

    // 규칙(9차): 스크롤 종류는 첫 번째는 반반, 그 뒤로는 직전과 다른 쪽 0.75(미만), 같은 쪽 0.25다.
    @Test func scrollAlternatesWithPrevious() {
        #expect(OfficeIdle.firstMusicChance == 0.5 && OfficeIdle.scrollSwitchChance == 0.75)
        // 수열: [휴대폰 1바퀴 0, 스크롤 0, 종류 k]를 반복한다. 한 번 돌 때 3.96 + 4.32 = 8.28초.
        func kinds(_ draws: [Double]) -> [OfficeMotion] {
            var values: [Double] = []
            for draw in draws { values += [0, 0, draw] }
            let random = ScriptedRandom(values)
            var idle = OfficeIdle(start: 0, random: random.next)
            var result: [OfficeMotion] = []
            for loop in draws.indices {
                let now = 3.96 + 8.28 * Double(loop) + 0.5
                let frame = idle.frame(at: now, quietSince: now, random: random.next)
                result.append(frame.picture)
                #expect(idle.lastScroll == frame.picture)
            }
            return result
        }
        #expect(kinds([0.49]) == [.scrollMusic])
        #expect(kinds([0.5]) == [.scrollHeart])
        // 음표(0.3) → 다른 쪽(0.74) 하트 → 같은 쪽(0.75) 하트 → 다른 쪽(0) 음표 → 같은 쪽(0.99) 음표 → 다른 쪽(0.5) 하트.
        #expect(kinds([0.3, 0.74, 0.75, 0, 0.99, 0.5]) == [.scrollMusic, .scrollHeart, .scrollHeart, .scrollMusic, .scrollMusic, .scrollHeart])
        // 하트로 시작해도 같다.
        #expect(kinds([0.9, 0.1, 0.8]) == [.scrollHeart, .scrollMusic, .scrollMusic])
    }

    // 규칙(AC1): 따라보기 범위는 칸을 사방 24pt 넓힌 사각형(264×186)을 칸 중심 기준으로 1.5배 키운 396×279다
    // (칸에서 가로 사방 90pt, 세로 사방 70.5pt). 경계선 위는 범위 안, 경계 바깥은 범위 밖이다.
    @Test func gazeRegionIncludesMargin() {
        #expect(OfficeLayout.gazeMargin == 24 && OfficeLayout.gazeRegionScale == 1.5)
        let region = OfficeLayout.gazeRegion(inBox: box)
        #expect(region == CGRect(x: 10, y: 129.5, width: 396, height: 279))
        #expect(region.midX == box.midX && region.midY == box.midY)
        // 칸 안.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX, y: box.minY), box: box))
        // 옛 범위 경계(사방 24pt)와 그 바깥 +30pt 지점은 이제 범위 안이다.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 24, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24, y: box.maxY + 24), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 30, y: box.midY), box: box))
        // 가로 사방 90pt, 세로 사방 70.5pt 경계.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 90, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 90, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.minY - 70.5), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.maxY + 70.5), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 90, y: box.maxY + 70.5), box: box))
        // 가로 90.5pt, 세로 71pt는 범위 밖.
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 90.5, y: box.midY), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 90.5, y: box.midY), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.minY - 71), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.maxY + 71), box: box))
    }

    // 규칙: 칸 밖이어도 범위 안에서 움직이면 따라보고(바로 표시 목표 방향), 범위 밖에서 움직이면 따라보지 않는다.
    @Test func gazeFollowsNearBox() {
        var near = OfficePlayback()
        let start = CGPoint(x: box.maxX + 10, y: box.midY + 30)
        let moved = CGPoint(x: box.maxX + 10, y: box.midY - 30)
        let target = OfficeLayout.gazeFrame(pointer: moved, box: box).map(OfficeLayout.visibleGazeDirection)
        #expect(target != nil)
        _ = near.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        let following = near.update(now: 1, signals: signals(), pointer: moved, box: box, reduceMotion: false)
        #expect(following.gazing && following.motion == .look && following.picture == .look)
        #expect(following.index == target)
        // 시간이 지나도 같은 표시 방향이다.
        #expect(near.update(now: 1.85, signals: signals(), pointer: moved, box: box, reduceMotion: false).index == target)

        // 범위 밖 움직임은 따라보지 않고 쉬기 무작위 행동(1초는 휴대폰 컷 2, 0.94~1.16초)을 그대로 보인다.
        var far = OfficePlayback(random: { 0.5 })
        _ = far.update(now: 0, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false)
        let ignored = far.update(now: 1, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        #expect(ignored == idlePhone(2))
    }

    // 규칙: 따라보던 중 포인터가 범위 밖으로 나가면 2.5초를 기다리지 않고 같은 갱신에서 바로 쉬기 무작위 행동으로 돌아간다.
    @Test func gazeStopsWhenPointerLeaves() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(7.92초). 1.5초는 휴대폰 컷 6(1.46~1.6초)이다.
        var playback = OfficePlayback(random: { 0.5 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        #expect(playback.update(now: 1, signals: signals(), pointer: CGPoint(x: anchor.x + 80, y: anchor.y), box: box, reduceMotion: false).gazing)
        let left = playback.update(now: 1.5, signals: signals(), pointer: CGPoint(x: box.maxX + 100, y: anchor.y), box: box, reduceMotion: false)
        #expect(!left.gazing)
        #expect(left == idlePhone(6))
        // 범위 밖에 머무는 동안에도 따라보지 않는다.
        #expect(!playback.update(now: 2, signals: signals(), pointer: CGPoint(x: box.maxX + 100, y: anchor.y), box: box, reduceMotion: false).gazing)
    }

    // 규칙(8차·AC2): 방향 컷은 32개, 0이 위쪽, 시계 방향 11.25도씩(dy는 화면 아래 +). 8 오른쪽, 16 아래, 24 왼쪽.
    // `gazeFrame`은 원래 번호(등 돌린 8~13도 그대로)를 돌려준다. 16pt 안은 무시한다.
    @Test func gazeDirectionBoundaries() {
        #expect(OfficeLayout.gazeDirections == 32)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: -100) == 0)
        #expect(OfficeLayout.gazeFrame(dx: 100, dy: 0) == 8)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 100) == 16)
        #expect(OfficeLayout.gazeFrame(dx: -100, dy: 0) == 24)
        #expect(OfficeLayout.gazeFrame(dx: 100, dy: -100) == 4)
        #expect(OfficeLayout.gazeFrame(dx: 100, dy: 100) == 12)
        #expect(OfficeLayout.gazeFrame(dx: -100, dy: 100) == 20)
        #expect(OfficeLayout.gazeFrame(dx: -100, dy: -100) == 28)
        // 각도: 0 이상 360 미만, 0이 위쪽, 시계 방향.
        func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-9 } ?? false }
        #expect(near(OfficeLayout.gazeAngle(dx: 0, dy: -100), 0))
        #expect(near(OfficeLayout.gazeAngle(dx: 100, dy: 0), 90))
        #expect(near(OfficeLayout.gazeAngle(dx: 0, dy: 100), 180))
        #expect(near(OfficeLayout.gazeAngle(dx: -100, dy: 0), 270))
        #expect(near(OfficeLayout.gazeAngle(dx: -100, dy: -100), 315))
        // 5.625도(반 칸) 양쪽.
        func at(_ degrees: Double) -> Int? {
            let radians = degrees * .pi / 180
            return OfficeLayout.gazeFrame(dx: CGFloat(sin(radians) * 100), dy: CGFloat(-cos(radians) * 100))
        }
        #expect(at(5.5) == 0)
        #expect(at(5.75) == 1)
        #expect(at(11.25) == 1)
        #expect(at(84.0) == 7)
        #expect(at(84.5) == 8)
        #expect(at(354.25) == 31)
        #expect(at(354.5) == 0)
        #expect(at(358.0) == 0)
        // 모든 방향의 가운데는 그 컷이다.
        for direction in 0..<32 {
            #expect(at(Double(direction) * 11.25) == direction, "\(direction)")
        }
        // 16pt 안은 무시, 16pt부터 쓴다.
        #expect(OfficeLayout.gazeDeadZone == 16)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 0) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 9, dy: 12) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 15.9, dy: 0) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 16, dy: 0) == 8)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 16) == 16)
        #expect(OfficeLayout.gazeAngle(dx: 15.9, dy: 0) == nil)
        #expect(near(OfficeLayout.gazeAngle(dx: 16, dy: 0), 90))
    }

    // 규칙(AC3): 등 돌린 컷(8~13)은 보이지 않는다. 8·9·10 → 7, 11·12·13 → 14, 나머지는 그대로다.
    @Test func visibleGazeDirectionSkipsBackFrames() {
        #expect(OfficeLayout.hiddenGazeDirections == 8...13)
        for direction in 0..<32 {
            let expected: Int
            switch direction {
            case 8, 9, 10: expected = 7
            case 11, 12, 13: expected = 14
            default: expected = direction
            }
            #expect(OfficeLayout.visibleGazeDirection(direction) == expected, "\(direction)")
            #expect(!OfficeLayout.hiddenGazeDirections.contains(OfficeLayout.visibleGazeDirection(direction)), "\(direction)")
        }
    }

    // 규칙: 기준점은 위쪽이 잘리기 전 원본 그림의 (폭 30%, 높이 62%) 지점이다. 그림은 폭에 맞추고 아래쪽에 붙는다.
    @Test func gazeAnchorUsesUncroppedImage() {
        let imageHeight = 216 / (1482.0 / 1062.0)
        let image = OfficeLayout.imageRect(inBox: box)
        #expect(OfficeLayout.gazeAnchorUnit == CGPoint(x: 0.30, y: 0.62))
        #expect(image.minY == box.minY && image.width == 216)
        #expect(abs(image.height - imageHeight) < 0.0001)
        #expect(image.height > ControlRoomBox.height)  // 위쪽만 잘린다
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        #expect(abs(anchor.x - (100 + 216 * 0.3)) < 0.0001)
        #expect(abs(anchor.y - (200 + imageHeight * 0.38)) < 0.0001)
        // 화면 좌표(y 위로 +)에서 기준점 바로 위·아래·오른쪽·왼쪽.
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x, y: anchor.y + 50), box: box) == 0)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x, y: anchor.y - 50), box: box) == 16)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x + 50, y: anchor.y), box: box) == 8)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x - 50, y: anchor.y), box: box) == 24)
        #expect(OfficeLayout.gazeFrame(pointer: CGPoint(x: anchor.x + 3, y: anchor.y), box: box) == nil)
    }

    /// 기준점에서 `degrees` 각도(0 위, 시계 방향)로 60pt 떨어진 화면 좌표(y 위로 +). 칸 근처 범위 안이다.
    private func pointer(atDegrees degrees: Double) -> CGPoint {
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        let radians = degrees * .pi / 180
        return CGPoint(x: anchor.x + CGFloat(sin(radians) * 60), y: anchor.y + CGFloat(cos(radians) * 60))
    }

    /// 기준점에서 `direction` 방향(원래 32방향 번호, 0 위, 시계 방향)으로 60pt 떨어진 화면 좌표(y 위로 +).
    private func pointer(toward direction: Int) -> CGPoint {
        pointer(atDegrees: Double(direction) * 11.25)
    }

    /// 따라보기 범위 밖의 포인터. 첫 갱신에 넣어 다음 갱신의 범위 안 포인터가 움직임으로 세어지게 한다.
    private var outside: CGPoint { CGPoint(x: 500, y: 500) }

    /// 쉬기의 따라보기 방향 컷.
    private func look(_ index: Int) -> OfficeFrame { OfficeFrame(motion: .look, index: index, gazing: true) }

    /// 범위 밖에서 시작해 `now`에 `direction` 쪽으로 움직여 따라보기를 시작한 재생 상태.
    private func gazing(toward direction: Int, at now: TimeInterval = 1) -> OfficePlayback {
        var playback = OfficePlayback(random: { 0.5 })
        _ = playback.update(now: 0, signals: signals(), pointer: outside, box: box, reduceMotion: false)
        _ = playback.update(now: now, signals: signals(), pointer: pointer(toward: direction), box: box, reduceMotion: false)
        return playback
    }

    /// 쉬기 신호로 한 번 갱신한다.
    private func step(_ playback: inout OfficePlayback, _ now: TimeInterval, _ pointer: CGPoint) -> OfficeFrame {
        playback.update(now: now, signals: signals(), pointer: pointer, box: box, reduceMotion: false)
    }

    // 규칙(AC4): 따라보기의 첫 컷은 바로 표시 목표 방향이다(16번에서 돌지 않는다). hold가 끝난 뒤 다시 움직여도 같다.
    @Test func gazeStartsAtVisibleTarget() {
        for direction in 0..<32 {
            #expect(OfficeLayout.gazeFrame(pointer: pointer(toward: direction), box: box) == direction, "\(direction)")
            var playback = OfficePlayback(random: { 0.5 })
            _ = step(&playback, 0, outside)
            #expect(step(&playback, 1, pointer(toward: direction)) == look(OfficeLayout.visibleGazeDirection(direction)), "\(direction)")
            // 1초 + 2.5초에 끝난 뒤 반대쪽으로 움직이면 그 표시 방향에서 바로 시작한다.
            #expect(!step(&playback, 3.5, pointer(toward: direction)).gazing, "\(direction)")
            let other = (direction + 16) % 32
            #expect(step(&playback, 4, pointer(toward: other)) == look(OfficeLayout.visibleGazeDirection(other)), "\(direction)")
        }
    }

    /// 따라보기 회전 시각: `base`에서 `steps`칸(`gazeStep`마다 한 칸) 뒤.
    private func turned(_ base: TimeInterval, _ steps: Int) -> TimeInterval {
        base + Double(steps) * OfficePlayback.gazeStep
    }

    /// 그 시각의 1ms 전.
    private func justBefore(_ time: TimeInterval) -> TimeInterval { time - 0.001 }

    // 규칙(AC5): 표시 7 → 14, 14 → 7은 한 칸(`gazeStep`)에 넘어간다. 모든 (시작 표시, 원래 목표) 조합에서 회전 중 0.005초 간격의
    // 표시 컷은 8~13에 들어가지 않고, 26칸 원의 이웃 칸으로만 움직여 표시 목표에 닿는다.
    @Test func gazeNeverShowsBackFrames() {
        // 원래 10(표시 7) → 원래 11(표시 14): 한 칸.
        var across = gazing(toward: 10)
        #expect(step(&across, 1.2, pointer(toward: 10)) == look(7))
        #expect(step(&across, 1.5, pointer(toward: 11)) == look(7))
        #expect(step(&across, justBefore(turned(1.5, 1)), pointer(toward: 11)) == look(7))
        #expect(step(&across, turned(1.5, 1), pointer(toward: 11)) == look(14))
        // 원래 9(표시 7)로 돌아오면 14 → 7도 한 칸.
        #expect(step(&across, 2, pointer(toward: 9)) == look(14))
        #expect(step(&across, justBefore(turned(2, 1)), pointer(toward: 9)) == look(14))
        #expect(step(&across, turned(2, 1), pointer(toward: 9)) == look(7))

        let ring = Array(0...7) + Array(14...31)
        #expect(ring.count == 26)
        for start in ring {
            for raw in 0..<32 {
                var playback = gazing(toward: start)
                var previous = step(&playback, 1.5, pointer(toward: raw)).index
                var ok = previous == start
                for tick in 1...120 {
                    let frame = step(&playback, 1.5 + Double(tick) * 0.005, pointer(toward: raw))
                    guard frame.gazing, !OfficeLayout.hiddenGazeDirections.contains(frame.index),
                          let from = ring.firstIndex(of: previous), let to = ring.firstIndex(of: frame.index) else {
                        ok = false
                        break
                    }
                    let moved = ((to - from) % 26 + 26) % 26
                    if moved != 0 && moved != 1 && moved != 25 { ok = false }
                    previous = frame.index
                }
                #expect(ok && previous == OfficeLayout.visibleGazeDirection(raw), "시작 \(start), 원래 목표 \(raw)")
            }
        }
    }

    // 규칙(AC6): 목표가 바뀌면 지금 표시 방향에서 `gazeStep`(0.025초)마다 한 칸씩, 등 돌린 컷을 뺀 26칸 원(0…7, 14…31)에서
    // 가까운 쪽으로 돈다(정반대 13칸이면 번호가 커지는 쪽). 띄엄띄엄 갱신해도 같고, 목표가 바뀌면 이어서 돈다.
    // 반 바퀴(13칸)가 0.4초 안에 끝나 포인터를 늦게 따라오지 않는다.
    @Test func gazeTurnsOneStepAtATime() {
        #expect(OfficePlayback.gazeStep == 0.025)
        #expect(Double(13) * OfficePlayback.gazeStep < 0.4)
        for direction in [0, 1, 2, 16, 19, 20, 24, 30] {
            #expect(OfficeLayout.gazeFrame(pointer: pointer(toward: direction), box: box) == direction, "\(direction)")
        }
        // 20 → 24: 시계 방향 4칸. 한 칸 직전은 그대로다.
        var playback = gazing(toward: 20)
        #expect(step(&playback, 1.2, pointer(toward: 20)) == look(20))
        let toward24 = pointer(toward: 24)
        #expect(step(&playback, 1.5, toward24) == look(20))
        #expect(step(&playback, justBefore(turned(1.5, 1)), toward24) == look(20))
        #expect(step(&playback, turned(1.5, 1), toward24) == look(21))
        #expect(step(&playback, turned(1.5, 2), toward24) == look(22))
        #expect(step(&playback, turned(1.5, 3), toward24) == look(23))
        #expect(step(&playback, turned(1.5, 4), toward24) == look(24))
        #expect(step(&playback, 2.2, toward24) == look(24))
        // 띄엄띄엄 갱신해도 같은 방향이다.
        var sparse = gazing(toward: 20)
        _ = step(&sparse, 1.5, toward24)
        #expect(step(&sparse, turned(1.5, 3), toward24) == look(23))
        #expect(step(&sparse, 3, toward24) == look(24))

        // 목표 변경: 22까지 돈 뒤 목표가 16으로 바뀌면 22에서 번호가 작아지는 쪽으로 6칸 이어서 돈다.
        var change = gazing(toward: 20)
        _ = step(&change, 1.5, toward24)
        let toward16 = pointer(toward: 16)
        let at22 = turned(1.5, 2)
        #expect(step(&change, at22, toward16) == look(22))
        #expect(step(&change, turned(at22, 1), toward16) == look(21))
        #expect(step(&change, turned(at22, 2), toward16) == look(20))
        #expect(step(&change, justBefore(turned(at22, 5)), toward16) == look(18))
        #expect(step(&change, turned(at22, 5), toward16) == look(17))
        #expect(step(&change, justBefore(turned(at22, 6)), toward16) == look(17))
        #expect(step(&change, turned(at22, 6), toward16) == look(16))

        // 정반대(26칸 원에서 13칸): 0 → 19는 번호가 커지는 쪽으로 7을 지나 14로 넘어간다.
        var opposite = gazing(toward: 0)
        let toward19 = pointer(toward: 19)
        #expect(step(&opposite, 1.5, toward19) == look(0))
        #expect(step(&opposite, turned(1.5, 1), toward19) == look(1))
        #expect(step(&opposite, turned(1.5, 7), toward19) == look(7))
        #expect(step(&opposite, turned(1.5, 8), toward19) == look(14))
        #expect(step(&opposite, justBefore(turned(1.5, 13)), toward19) == look(18))
        #expect(step(&opposite, turned(1.5, 13), toward19) == look(19))
        // 20 → 1도 정반대라 번호가 커지는 쪽으로 31·0을 지나 돈다.
        var oppositeWrap = gazing(toward: 20)
        let toward1 = pointer(toward: 1)
        #expect(step(&oppositeWrap, 1.5, toward1) == look(20))
        #expect(step(&oppositeWrap, turned(1.5, 1), toward1) == look(21))
        #expect(step(&oppositeWrap, turned(1.5, 11), toward1) == look(31))
        #expect(step(&oppositeWrap, turned(1.5, 12), toward1) == look(0))
        #expect(step(&oppositeWrap, turned(1.5, 13), toward1) == look(1))

        // 0/31 경계를 넘는 가까운 쪽: 2 → 30은 1·0·31을 거쳐 4칸.
        var wrap = gazing(toward: 2)
        let toward30 = pointer(toward: 30)
        #expect(step(&wrap, 1.5, toward30) == look(2))
        #expect(step(&wrap, turned(1.5, 1), toward30) == look(1))
        #expect(step(&wrap, turned(1.5, 2), toward30) == look(0))
        #expect(step(&wrap, turned(1.5, 3), toward30) == look(31))
        #expect(step(&wrap, turned(1.5, 4), toward30) == look(30))

        // 따라보기가 끝난 뒤 다시 움직이면 바로 그 표시 방향에서 새로 시작한다(1.5초 + 2.5초 = 4초에 끝남).
        #expect(!step(&wrap, 4, toward30).gazing)
        #expect(step(&wrap, 4.5, pointer(toward: 8)) == look(7))
        #expect(step(&wrap, 4.7, pointer(toward: 8)) == look(7))
    }

    // 규칙(AC7): 따라보는 중에는 포인터 각도가 원래 목표 방향(표시 방향이 아니다)에서 0.75칸(8.4375도)을 넘게
    // 벗어날 때만 목표를 바꾼다. 포인터는 기준점에서 60pt이고 단계마다 위치가 달라 움직임으로 센다.
    @Test func gazeKeepsTargetWithinHysteresis() {
        #expect(OfficePlayback.gazeHysteresis == 0.75)
        func angle(_ degrees: Double) -> Double? { OfficeLayout.gazeAngle(pointer: pointer(atDegrees: degrees), box: box) }
        #expect(angle(356.75).map { abs($0 - 356.75) < 1e-6 } == true)
        #expect(angle(120.5).map { abs($0 - 120.5) < 1e-6 } == true)

        // (a) 원래 31(348.75도)에서 356.75도(차이 8도)는 유지, 357.75도(차이 9도)는 0으로 바뀐다.
        var a = gazing(toward: 31)
        #expect(step(&a, 1.2, pointer(atDegrees: 356.75)) == look(31))
        #expect(step(&a, 1.4, pointer(atDegrees: 356.75)) == look(31))
        #expect(step(&a, 1.5, pointer(atDegrees: 357.75)) == look(31))
        #expect(step(&a, 1.58, pointer(atDegrees: 357.75)) == look(0))
        #expect(step(&a, 1.8, pointer(atDegrees: 357.75)) == look(0))

        // (b) 원래 0에서 352도(차이 8도)는 유지, 351도(차이 9도)는 31로 바뀐다.
        var b = gazing(toward: 0)
        #expect(step(&b, 1.2, pointer(atDegrees: 352)) == look(0))
        #expect(step(&b, 1.4, pointer(atDegrees: 352)) == look(0))
        #expect(step(&b, 1.5, pointer(atDegrees: 351)) == look(0))
        #expect(step(&b, 1.58, pointer(atDegrees: 351)) == look(31))

        // (c) 원래 10(112.5도, 표시 7)에서 120.5도(차이 8도)는 유지(표시 7), 121.5도(차이 9도)는 원래 11(표시 14)로 바뀐다.
        // 표시 번호 7(78.75도)을 기준으로 재면 120.5도에서 이미 바뀌어 이 시험이 실패한다.
        var c = gazing(toward: 10)
        #expect(step(&c, 1.2, pointer(atDegrees: 120.5)) == look(7))
        #expect(step(&c, 1.4, pointer(atDegrees: 120.5)) == look(7))
        #expect(step(&c, 1.6, pointer(atDegrees: 120.5)) == look(7))
        #expect(step(&c, 1.7, pointer(atDegrees: 121.5)) == look(7))
        #expect(step(&c, 1.78, pointer(atDegrees: 121.5)) == look(14))
        #expect(step(&c, 2, pointer(atDegrees: 121.5)) == look(14))
    }

    // 규칙: 쉬기에서 포인터가 움직이면 2.5초 동안 방향 컷을 쓰고, 그 뒤 쉬기 무작위 행동으로 돌아간다. 작업 중에는 따라보지 않는다.
    @Test func gazeHoldsForTwoAndHalfSeconds() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(7.92초). 3.5초는 휴대폰 컷 19(3.43~3.96초)이다.
        var playback = OfficePlayback(random: { 0.5 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        #expect(playback.update(now: 1, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        // 오른쪽(원래 8)은 표시 7이고, 시작부터 그 방향을 유지한다.
        #expect(playback.update(now: 1.2, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        #expect(playback.update(now: 1.4, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        #expect(playback.update(now: 3.49, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        let after = playback.update(now: 3.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
        #expect(after == idlePhone(19))
        // 작업 중에는 포인터가 움직여도 작업 컷을 쓴다.
        _ = playback.update(now: 4, signals: signals(working: true), pointer: right, box: box, reduceMotion: false)
        let busy = playback.update(now: 4.1, signals: signals(working: true), pointer: CGPoint(x: anchor.x - 80, y: anchor.y), box: box, reduceMotion: false)
        #expect(busy.motion == .work && !busy.gazing)
        let waiting = playback.update(now: 4.2, signals: signals(awaiting: true), pointer: right, box: box, reduceMotion: false)
        #expect(waiting == OfficeFrame(motion: .glasses, index: 0))
        // 칸 위치를 모르면 움직임은 세지만 방향 컷은 못 정한다.
        var unknown = OfficePlayback()
        _ = unknown.update(now: 0, signals: signals(), pointer: .zero, box: nil, reduceMotion: false)
        #expect(!unknown.update(now: 1, signals: signals(), pointer: CGPoint(x: 50, y: 50), box: nil, reduceMotion: false).gazing)
    }

    // 규칙(I6·J6·9차): 동작 줄이기면 쉬기·허락 대기는 휴대폰 그림 첫 컷 하나(picture .phone, index 0, motion은 .look·.phone),
    // 작업·안경은 첫 컷 하나만(방향 컷도 쓰지 않는다).
    @Test func reduceMotionUsesFirstFrame() {
        var playback = OfficePlayback(random: { 0 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(working: true), pointer: anchor, box: box, reduceMotion: true)
        #expect(playback.update(now: 0.5, signals: signals(working: true), pointer: anchor, box: box, reduceMotion: true)
                == OfficeFrame(motion: .work, index: 0))
        let resting = playback.update(now: 1, signals: signals(), pointer: CGPoint(x: anchor.x + 80, y: anchor.y), box: box, reduceMotion: true)
        #expect(resting == OfficeFrame(motion: .look, index: 0, picture: .phone))
        #expect(resting.motion.statusText == "쉬는 중")
        #expect(resting.resourceName == "phone-01")
        // 쉬기 무작위 행동이 휴대폰 컷을 넘기거나 스크롤로 넘어갈 시각(무작위 수 0: 3.96초부터 음표 스크롤)에도 첫 컷 그대로다.
        for now in stride(from: 1.0, through: 9.9, by: 0.1) {
            #expect(playback.update(now: now, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                    == OfficeFrame(motion: .look, index: 0, picture: .phone))
        }
        // 놓치기 행동(무작위 수 0.9: 휴대폰 2바퀴 뒤 놓치기) 중에도 첫 컷 그대로다.
        var dropping = OfficePlayback(random: { 0.9 })
        for now in stride(from: 0.0, through: 30.0, by: 0.1) {
            #expect(dropping.update(now: now, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                    == OfficeFrame(motion: .look, index: 0, picture: .phone))
        }
        let asked = playback.update(now: 10, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: true)
        #expect(asked == OfficeFrame(motion: .phone, index: 0, picture: .phone))
        #expect(asked.motion.statusText == "허락 대기")
        #expect(playback.update(now: 10.5, signals: signals(awaiting: true), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .glasses, index: 0))
        _ = playback.update(now: 11, signals: signals(), pointer: nil, box: box, reduceMotion: true)
        #expect(playback.update(now: 30, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .look, index: 0, picture: .phone))
        // 오래 조용해도 졸지 않는다.
        #expect(playback.update(now: 195, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .look, index: 0, picture: .phone))
    }

    // MARK: 쉬기 무작위 행동(OfficeIdle)

    /// 정해진 수열을 차례로 돌려주는 무작위 수(끝나면 처음부터).
    private final class ScriptedRandom {
        private let values: [Double]
        private var position = 0
        /// 지금까지 꺼낸 수의 개수(무작위 수 순서 확인용).
        var drawn: Int { position }
        init(_ values: [Double]) { self.values = values }
        func next() -> Double {
            defer { position += 1 }
            return values[position % values.count]
        }
    }

    /// 씨앗이 같으면 같은 수열을 내는 무작위 수(선형 합동). 긴 구간 훑기에 쓴다.
    private final class SeededRandom {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    private func idleFrame(_ playback: inout OfficePlayback, _ now: TimeInterval) -> OfficeFrame {
        playback.update(now: now, signals: signals(), pointer: nil, box: box, reduceMotion: false)
    }

    // 규칙(I1·J1): 쉬기 시작 직후는 motion .look, picture .phone, index 0이고, 휴대폰 구간 동안 index가
    // `OfficeMotion.phone.frame(at:)`을 따른다(글자 '쉬는 중').
    @Test func idleStartsWithPhone() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(0~7.92초).
        var playback = OfficePlayback(random: { 0.5 })
        let first = idleFrame(&playback, 0)
        #expect(first == idlePhone(0))
        #expect(first.motion == .look && first.picture == .phone && !first.gazing)
        #expect(first.motion.statusText == "쉬는 중")
        #expect(idleFrame(&playback, 0.619) == idlePhone(0))
        #expect(idleFrame(&playback, 0.7) == idlePhone(1))
        #expect(idleFrame(&playback, 1.0) == idlePhone(2))
        #expect(idleFrame(&playback, 1.2) == idlePhone(3))
        #expect(idleFrame(&playback, 1.3) == idlePhone(4))
        #expect(idleFrame(&playback, 1.4) == idlePhone(5))
        #expect(idleFrame(&playback, 3.5) == idlePhone(19))
        #expect(idleFrame(&playback, 4.0) == idlePhone(0))   // 둘째 바퀴
        // 휴대폰 구간(0~7.92초) 전체에서 컷은 phone 타임라인 그대로이고 스무 컷이 모두 나온다.
        var other = OfficePlayback(random: { 0.5 })
        var seen = Set<Int>()
        for step in 0..<792 {
            let now = Double(step) * 0.01
            let frame = idleFrame(&other, now)
            #expect(frame == idlePhone(OfficeMotion.phone.frame(at: now)), "\(now)초")
            seen.insert(frame.index)
        }
        #expect(seen == Set(0..<20))
    }

    // 규칙(J2): 휴대폰 구간 길이는 phone 한 바퀴(3.96초)의 1배 또는 2배다. 무작위 수 0.5 미만이면 1바퀴.
    @Test func idlePhoneLastsOneOrTwoCycles() {
        #expect(OfficeIdle.phoneCycle == 3.96)
        // 0 → 1바퀴: 3.96초에 보통 졸기(둘째 수 0.7).
        var one = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
        #expect(idleFrame(&one, 0) == idlePhone(0))
        #expect(idleFrame(&one, 3.95) == idlePhone(19))
        #expect(idleFrame(&one, 3.97) == OfficeFrame(motion: .sleep, index: 0))
        // 0.49 → 1바퀴.
        var almost = OfficePlayback(random: ScriptedRandom([0.49, 0.7]).next)
        _ = idleFrame(&almost, 0)
        #expect(idleFrame(&almost, 3.97) == OfficeFrame(motion: .sleep, index: 0))
        // 0.5 정확히 → 2바퀴: 3.96초는 둘째 바퀴 첫 컷, 7.92초에 졸기.
        var two = OfficePlayback(random: ScriptedRandom([0.5, 0.7]).next)
        _ = idleFrame(&two, 0)
        #expect(idleFrame(&two, 3.97) == idlePhone(0))
        #expect(idleFrame(&two, 7.91) == idlePhone(19))
        #expect(idleFrame(&two, 7.93) == OfficeFrame(motion: .sleep, index: 0))
        // 범위 밖·NaN 무작위 수도 멈추지 않는다(NaN·음수 → 1바퀴 뒤 스크롤, 1 이상 → 2바퀴 뒤 놓치기).
        for (value, end) in [(Double.nan, 3.96), (-3, 3.96), (5, 7.92)] {
            var odd = OfficePlayback(random: { value })
            _ = idleFrame(&odd, 0)
            #expect(idleFrame(&odd, end - 0.01).picture == .phone, "\(value)")
            #expect(idleFrame(&odd, end + 0.01).picture != .phone, "\(value)")
        }
    }

    // 규칙(I3·K4·8차): 보통 졸기는 sleep 한 바퀴(motion .sleep, '조는 중')를 보이고 다시 휴대폰으로 돌아간다.
    // 재생 상태 motion은 look 그대로다.
    @Test func idleDozeShowsOneSleepCycle() {
        // 수열 0.9, 0.7: 휴대폰 2바퀴 7.92초, 보통 졸기(0.7) 한 바퀴 6.58초(7.92~14.5초).
        #expect(OfficeMotion.sleep.cycleMilliseconds == 6580)
        var playback = OfficePlayback(random: ScriptedRandom([0.9, 0.7]).next)
        _ = idleFrame(&playback, 0)
        #expect(idleFrame(&playback, 7.9) == idlePhone(19))
        let dozing = idleFrame(&playback, 7.95)
        #expect(dozing == OfficeFrame(motion: .sleep, index: 0))
        #expect(dozing.picture == .sleep)
        #expect(dozing.motion.statusText == "조는 중")
        #expect(playback.motion == .look)
        #expect(idleFrame(&playback, 7.92 + 0.95) == OfficeFrame(motion: .sleep, index: 1))
        // 보통 졸기는 sleep 24컷을 끝까지 보인다(놓치기와 달리 22~24번도 나온다).
        #expect(idleFrame(&playback, 7.92 + 6.0) == OfficeFrame(motion: .sleep, index: 21))
        #expect(idleFrame(&playback, 14.45) == OfficeFrame(motion: .sleep, index: 23))
        #expect(playback.motion == .look)
        #expect(idleFrame(&playback, 14.6) == idlePhone(0))
        // 0.30 정확히도 보통 졸기다(수열 0, 0.30, 0.49: 휴대폰 1바퀴 0~3.96, 보통 졸기 3.96~10.54, 휴대폰 10.54~).
        var edge = OfficePlayback(random: ScriptedRandom([0, 0.30, 0.49]).next)
        _ = idleFrame(&edge, 0)
        #expect(idleFrame(&edge, 3.959) == idlePhone(19))
        #expect(idleFrame(&edge, 3.96) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&edge, 10.53).motion == .sleep)
        #expect(idleFrame(&edge, 10.545) == idlePhone(0))
        // 띄엄띄엄 갱신해도(한 번에 건너뛰어도) 같은 결과다.
        var sparse = OfficePlayback(random: ScriptedRandom([0, 0.30, 0.49]).next)
        _ = idleFrame(&sparse, 0)
        #expect(idleFrame(&sparse, 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&sparse, 10.6) == idlePhone(0))
    }

    // 규칙(8차): 휴대폰 놓치기 — sleep 01~21(motion .sleep) → phone-drop 01~72
    // (motion .look, picture .phoneDrop) → phone 02번부터 휴대폰 구간(phone 01 길이 0.62초만큼 앞당겨 시작).
    @Test func idlePhoneDropSequence() {
        // 수열: 1바퀴(0) → 놓치기(0.9) → 1바퀴(0) → 스크롤(0.1) → 음표(0.3, 첫 스크롤).
        // 휴대폰 0~3.96, 놓치기 3.96~17.43(sleep 3.96~9.91, phone-drop 9.91~17.43), 휴대폰 16.81~20.77(17.43부터 보임), 음표 20.77~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.9, 0, 0.1, 0.3]).next)
        #expect(idleFrame(&playback, 0) == idlePhone(0))
        #expect(idleFrame(&playback, 3.95) == idlePhone(19))
        var seenSleep = Set<Int>()
        var seenDrop = Set<Int>()
        var order: [OfficeMotion] = []
        for step in 0..<1347 {
            let now = 3.96 + Double(step) / 100
            let milliseconds = step * 10
            let frame = idleFrame(&playback, now)
            #expect(playback.motion == .look)
            #expect(!frame.gazing)
            if milliseconds < 5950 {
                #expect(frame == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: Double(milliseconds) / 1000)), "\(now)초")
                seenSleep.insert(frame.index)
            } else {
                let inDrop = Double(milliseconds - 5950) / 1000
                #expect(frame == OfficeFrame(motion: .look, index: OfficeMotion.phoneDrop.frame(at: inDrop), picture: .phoneDrop), "\(now)초")
                #expect(frame.motion.statusText == "쉬는 중")
                seenDrop.insert(frame.index)
            }
            if order.last != frame.picture { order.append(frame.picture) }
        }
        #expect(order == [.sleep, .phoneDrop])
        #expect(seenSleep == Set(0..<21))   // sleep 01~21만(22~24 없음)
        #expect(seenDrop == Set(0..<72))
        // 경계: sleep 21번(인덱스 20) → phone-drop 01번.
        var edge = OfficePlayback(random: ScriptedRandom([0, 0.9, 0, 0.1, 0.3]).next)
        _ = idleFrame(&edge, 0)
        let lastSleep = idleFrame(&edge, 9.90)
        #expect(lastSleep == OfficeFrame(motion: .sleep, index: 20))
        #expect(lastSleep.resourceName == "sleep-21")
        let firstDrop = idleFrame(&edge, 9.915)
        #expect(firstDrop == OfficeFrame(motion: .look, index: 0, picture: .phoneDrop))
        #expect(firstDrop.resourceName == "phone-drop-01")
        let lastDrop = idleFrame(&edge, 17.42)
        #expect(lastDrop == OfficeFrame(motion: .look, index: 71, picture: .phoneDrop))
        #expect(lastDrop.resourceName == "phone-drop-72")
        // 놓치기 뒤 휴대폰은 phone 02번부터다(phone 01 없음).
        let firstPhone = idleFrame(&edge, 17.435)
        #expect(firstPhone == idlePhone(1))
        #expect(firstPhone.resourceName == "phone-02")
        #expect(idleFrame(&edge, 17.74) == idlePhone(1))   // phone 02는 0.32초(16.81 + 0.62 ~ 16.81 + 0.94)
        #expect(idleFrame(&edge, 17.76) == idlePhone(2))
        // 바퀴 수는 그대로(1바퀴): 앞당긴 시작 16.81초 + 3.96초 = 20.77초에 끝나고 음표 스크롤로 간다.
        #expect(idleFrame(&edge, 20.76) == idlePhone(19))
        #expect(idleFrame(&edge, 20.78) == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
        // 한 번에 건너뛰어도 같다.
        var sparse = OfficePlayback(random: ScriptedRandom([0, 0.9, 0, 0.1, 0.3]).next)
        _ = idleFrame(&sparse, 0)
        #expect(idleFrame(&sparse, 12).picture == .phoneDrop)
        #expect(idleFrame(&sparse, 17.5) == idlePhone(1))
        // 2바퀴도 phone 02부터 시작해 2바퀴 끝(16.81 + 7.92 = 24.73초)에 다음 행동으로 간다.
        var twice = OfficePlayback(random: ScriptedRandom([0, 0.9, 0.5, 0.1, 0.3]).next)
        _ = idleFrame(&twice, 0)
        #expect(idleFrame(&twice, 17.435) == idlePhone(1))
        #expect(idleFrame(&twice, 20.78) == idlePhone(0))
        #expect(idleFrame(&twice, 24.72) == idlePhone(19))
        #expect(idleFrame(&twice, 24.74) == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
    }

    // 규칙(J3): 휴대폰 구간 뒤에 스크롤 3바퀴 또는 졸기가 나오고, 다시 휴대폰 구간으로 돌아간다.
    @Test func idleCyclesPhoneThenScrollOrDoze() {
        // 수열: 1바퀴(0) → 보통 졸기(0.7) → 2바퀴(0.5) → 스크롤(0.1) → 음표(0.3) → (처음부터) 1바퀴(0) → 보통 졸기(0.7) …
        // 휴대폰 0~3.96, 졸기 3.96~10.54, 휴대폰 10.54~18.46, 음표 18.46~22.78, 휴대폰 22.78~26.74, 졸기 26.74~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.7, 0.5, 0.1, 0.3]).next)
        #expect(idleFrame(&playback, 0) == idlePhone(0))
        #expect(idleFrame(&playback, 3.9) == idlePhone(19))
        #expect(idleFrame(&playback, 4.0) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&playback, 10.5).motion == .sleep)
        #expect(idleFrame(&playback, 10.6) == idlePhone(0))
        #expect(idleFrame(&playback, 14.55) == idlePhone(0))   // 둘째 바퀴(10.54 + 3.96 = 14.5)
        #expect(idleFrame(&playback, 18.4) == idlePhone(19))
        #expect(idleFrame(&playback, 18.5) == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
        #expect(idleFrame(&playback, 22.7).picture == .scrollMusic)
        #expect(idleFrame(&playback, 22.85) == idlePhone(0))
        #expect(idleFrame(&playback, 26.7) == idlePhone(19))
        #expect(idleFrame(&playback, 26.8).motion == .sleep)
        #expect(playback.motion == .look)
    }

    // 규칙(I4·J4·K6·8차): 쉬기 중 따라보기 없이는 look 그림이 하나도 나오지 않고(고개 돌리기·고개 숙인 컷·노트북 컷 없음),
    // picture .phone·스크롤·phone-hunt·phone-drop인 컷의 motion은 늘 .look이다.
    // 휴대폰·음표·하트 스크롤·날파리 사냥·보통 졸기·놓치기가 모두 나온다.
    @Test func idleNeverTurnsHeadWithoutGaze() {
        for seed: UInt64 in [1, 42, 2026] {
            var playback = OfficePlayback(random: SeededRandom(seed: seed).next)
            var sawPhone = false
            var sawMusic = false
            var sawHeart = false
            var sawHunt = false
            var sawNormalDoze = false
            var sawDrop = false
            var previous: OfficeMotion?
            // 칸에서 먼 포인터를 계속 움직여 조용함을 깨며 쉬기를 유지한다(따라보지는 않는다).
            for step in 0..<12_000 {
                let now = Double(step) * 0.05
                let pointer = CGPoint(x: step.isMultiple(of: 2) ? 500 : 520, y: 500)
                let frame = playback.update(now: now, signals: signals(), pointer: pointer, box: box, reduceMotion: false)
                #expect(playback.motion == .look)
                #expect(!frame.gazing)
                switch frame.picture {
                case .look:
                    Issue.record("seed \(seed), \(now)초: 따라보기 없이 look 컷 \(frame.index)")
                case .phone:
                    #expect(frame.motion == .look, "seed \(seed), \(now)초: 휴대폰 컷의 motion \(frame.motion)")
                    #expect((0..<20).contains(frame.index))
                    // 놓치기·날파리 바로 뒤 휴대폰은 phone 02부터다.
                    if previous == .phoneDrop || previous == .phoneHunt { #expect(frame.index == 1, "seed \(seed), \(now)초") }
                    sawPhone = true
                case .scrollMusic, .scrollHeart:
                    #expect(frame.motion == .look, "seed \(seed), \(now)초: 스크롤 컷의 motion \(frame.motion)")
                    #expect((0..<10).contains(frame.index))
                    if frame.picture == .scrollMusic { sawMusic = true } else { sawHeart = true }
                case .sleep:
                    #expect(frame.motion == .sleep)
                    if frame.index >= 21 { sawNormalDoze = true }   // sleep 22~24는 보통 졸기에만 나온다.
                case .phoneDrop:
                    #expect(frame.motion == .look, "seed \(seed), \(now)초: 놓치기 컷의 motion \(frame.motion)")
                    #expect((0..<72).contains(frame.index))
                    // phone-drop은 sleep(21번까지) 뒤에만 시작한다.
                    if previous != .phoneDrop {
                        #expect(previous == .sleep, "seed \(seed), \(now)초")
                    }
                    sawDrop = true
                case .phoneHunt:
                    #expect(frame.motion == .look, "seed \(seed), \(now)초: 날파리 컷의 motion \(frame.motion)")
                    #expect((0..<213).contains(frame.index))
                    // 날파리는 휴대폰 구간 뒤에만 시작한다.
                    if previous != .phoneHunt { #expect(previous == .phone, "seed \(seed), \(now)초") }
                    sawHunt = true
                case .work, .glasses:
                    Issue.record("seed \(seed), \(now)초: 쉬기에 \(frame.picture) 그림")
                }
                previous = frame.picture
            }
            #expect(sawPhone && sawMusic && sawHeart && sawHunt && sawNormalDoze && sawDrop, "seed \(seed)")
        }
    }

    // 규칙(I5): 따라보기는 무작위 행동보다 우선하고, 끝나면 휴대폰·스크롤·졸기 중 하나로 돌아간다(따라보는 동안에도 시간은 흐른다).
    @Test func gazeOverridesIdleThenResumes() {
        // 수열 0, 0.7: 휴대폰 0~3.96초, 보통 졸기 3.96~10.54초, 휴대폰 10.54~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        let start = CGPoint(x: anchor.x, y: anchor.y + 40)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        _ = playback.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(playback.update(now: 3, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        // 졸기 시각(3.96초~)이라도 따라보기가 우선한다(오른쪽 원래 8의 표시 7).
        #expect(playback.update(now: 4.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        // 따라보기가 끝나면(5.5초) 그 시각의 무작위 행동(3.96초에 시작한 졸기의 컷)이다.
        #expect(playback.update(now: 5.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: 5.5 - 3.96)))
        // 졸기 중에 따라보면 방향 컷, 끝나면 남은 졸기 컷(수열 0.9, 0.7: 휴대폰 0~7.92, 졸기 7.92~14.5).
        var dozing = OfficePlayback(random: ScriptedRandom([0.9, 0.7]).next)
        _ = dozing.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(dozing.update(now: 9, signals: signals(), pointer: start, box: box, reduceMotion: false).motion == .sleep)
        #expect(dozing.update(now: 9.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        let resumed = dozing.update(now: 12, signals: signals(), pointer: right, box: box, reduceMotion: false)
        #expect(resumed == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: 12 - 7.92)))
        // 스크롤 중에 따라보면 방향 컷, 끝나면 그 시각의 스크롤 컷(수열 0: 휴대폰 0~3.96, 음표 3.96~8.28).
        var scrolling = OfficePlayback(random: { 0 })
        _ = scrolling.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(scrolling.update(now: 4.2, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        #expect(scrolling.update(now: 6.8, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: 6.8 - 3.96), picture: .scrollMusic))
        // 놓치기 중에 따라보면 방향 컷, 끝나면 그 시각의 phone-drop 컷(수열 0, 0.9: 놓치기 3.96~, phone-drop 9.91~).
        var dropping = OfficePlayback(random: ScriptedRandom([0, 0.9]).next)
        _ = dropping.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(dropping.update(now: 10, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 7, gazing: true))
        #expect(dropping.update(now: 13, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: OfficeMotion.phoneDrop.frame(at: 13 - 9.91), picture: .phoneDrop))
    }

    // 규칙(I7·9차): 작업·답 대기에서 쉬기로 돌아오면 휴대폰 구간부터 다시 시작한다.
    @Test func returningToIdleRestartsPhone() {
        for busy in [signals(working: true), signals(awaiting: true)] {
            // 수열 0, 0.7: 휴대폰 1바퀴 3.96초 → 보통 졸기 한 바퀴.
            var playback = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
            _ = idleFrame(&playback, 0)
            #expect(idleFrame(&playback, 4.5) == OfficeFrame(motion: .sleep, index: 0))
            #expect(playback.update(now: 4.6, signals: busy, pointer: nil, box: box, reduceMotion: false).motion != .look)
            // 10초에 쉬기로 돌아오면 휴대폰 첫 컷부터 phone 타임라인을 따르고, 3.96초 뒤 졸기.
            #expect(idleFrame(&playback, 10) == idlePhone(0))
            #expect(idleFrame(&playback, 10.6) == idlePhone(0))
            #expect(idleFrame(&playback, 10.65) == idlePhone(1))
            #expect(idleFrame(&playback, 13.9) == idlePhone(19))
            #expect(idleFrame(&playback, 14.0) == OfficeFrame(motion: .sleep, index: 0))
        }
        // 무작위 졸기(놓치기 포함) 중에 일이 생겼다가 돌아와도 휴대폰 01부터다.
        var dozing = OfficePlayback(random: { 0.9 })
        _ = idleFrame(&dozing, 0)
        #expect(idleFrame(&dozing, 9).motion == .sleep)
        #expect(dozing.update(now: 9.5, signals: signals(working: true), pointer: nil, box: box, reduceMotion: false).motion == .work)
        #expect(idleFrame(&dozing, 10) == idlePhone(0))
        var dropping = OfficePlayback(random: { 0.9 })
        _ = idleFrame(&dropping, 0)
        #expect(idleFrame(&dropping, 15).picture == .phoneDrop)   // 0.9: 휴대폰 2바퀴(7.92) → 놓치기, phone-drop 13.87~
        #expect(dropping.update(now: 15.5, signals: signals(working: true), pointer: nil, box: box, reduceMotion: false).motion == .work)
        #expect(idleFrame(&dropping, 16) == idlePhone(0))
        // 허락 대기에서 작업을 거쳐 돌아와도 휴대폰 01부터다.
        var asked = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
        _ = idleFrame(&asked, 0)
        _ = asked.update(now: 4.5, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
        #expect(asked.update(now: 5, signals: signals(working: true), pointer: nil, box: box, reduceMotion: false).motion == .work)
        #expect(asked.update(now: 6, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
                == OfficeFrame(motion: .phone, index: 0, picture: .phone))
    }

    // 규칙: 갱신이 60초 넘게 끊겼다가 오면 밀린 행동을 따라 돌리지 않고 휴대폰 구간부터 새로 시작한다.
    @Test func idleRestartsPhoneAfterLongGap() {
        // 수열 0, 0.7: 휴대폰 0~3.96, 졸기 3.96~10.54. 끝난 지 60초 넘은 80초에 오면 80초부터 휴대폰.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
        _ = idleFrame(&playback, 0)
        #expect(idleFrame(&playback, 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&playback, 80) == idlePhone(0))
        #expect(idleFrame(&playback, 80.7) == idlePhone(1))
        // 스크롤 중에 끊겨도 같다(수열 0: 스크롤 3.96~8.28. 끝난 지 60초 넘은 80초에 오면 80초부터 휴대폰).
        var scrolling = OfficePlayback(random: { 0 })
        _ = idleFrame(&scrolling, 0)
        #expect(idleFrame(&scrolling, 5).picture == .scrollMusic)
        #expect(idleFrame(&scrolling, 80) == idlePhone(0))
        #expect(idleFrame(&scrolling, 80.7) == idlePhone(1))
        // 놓치기 중에 끊겨도 phone 02가 아니라 phone 01부터 새로 시작한다(수열 0, 0.9: 놓치기 3.96~17.43).
        var dropping = OfficePlayback(random: ScriptedRandom([0, 0.9]).next)
        _ = idleFrame(&dropping, 0)
        #expect(idleFrame(&dropping, 12).picture == .phoneDrop)
        #expect(idleFrame(&dropping, 90) == idlePhone(0))
    }

    // 규칙(K3·K5): 휴대폰 뒤 스크롤이면 스크롤 그림 3바퀴(4.32초) → 휴대폰이다(앞뒤 고개 숙인 컷 없음).
    // 모든 컷의 motion은 .look('쉬는 중', 강조 없음)이다.
    @Test func idleScrollWithoutBowedFrames() {
        // 수열: 1바퀴(0) → 스크롤(0.1) → 음표(0.3, 첫 스크롤) → 1바퀴(0) → 스크롤(0.1999) → 다른 쪽 하트(0.6) → (처음부터) 1바퀴(0) …
        // 휴대폰 0~3.96, 음표 3.96~8.28, 휴대폰 8.28~12.24, 하트 12.24~16.56, 휴대폰 16.56~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.1, 0.3, 0, 0.1999, 0.6]).next)
        #expect(idleFrame(&playback, 0) == idlePhone(0))
        #expect(idleFrame(&playback, 3.95) == idlePhone(19))
        // 시작부터 스크롤 컷이다.
        #expect(idleFrame(&playback, 3.96) == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
        // 음표 스크롤 3바퀴(3.96~8.28초) 동안 컷은 scroll-music 타임라인 그대로이고 열 컷이 모두 나온다.
        var seen = Set<Int>()
        var firstFrames = 0
        var previous = -1
        for step in 0..<432 {
            let now = 3.96 + Double(step) * 0.01
            let frame = idleFrame(&playback, now)
            let inScroll = Double(step) * 0.01
            #expect(frame == OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: inScroll), picture: .scrollMusic),
                    "\(now)초")
            #expect(!frame.gazing && frame.motion.statusText == "쉬는 중")
            #expect(playback.motion == .look)
            if frame.index == 0 && previous != 0 { firstFrames += 1 }
            previous = frame.index
            seen.insert(frame.index)
        }
        #expect(seen == Set(0..<10))
        #expect(firstFrames == 3)   // 3바퀴
        #expect(idleFrame(&playback, 8.275) == OfficeFrame(motion: .look, index: 9, picture: .scrollMusic))
        // 4.32초 뒤 바로 휴대폰으로 돌아간다(고개 숙인 컷 없음).
        #expect(idleFrame(&playback, 8.285) == idlePhone(0))
        #expect(idleFrame(&playback, 12.23) == idlePhone(19))
        // 둘째 스크롤은 하트(0.1999도 스크롤, 0.6은 직전과 다른 쪽).
        let heart = idleFrame(&playback, 12.25)
        #expect(heart == OfficeFrame(motion: .look, index: 0, picture: .scrollHeart))
        #expect(heart.resourceName == "scroll-heart-01" && heart.motion.statusText == "쉬는 중")
        #expect(idleFrame(&playback, 16.5) == OfficeFrame(motion: .look, index: 9, picture: .scrollHeart))
        #expect(idleFrame(&playback, 16.6) == idlePhone(0))
        #expect(playback.motion == .look)
    }

    // 규칙(9차·T-2): 구간 끝 고르기는 수 하나로 누적 구간에서 고른다(조용한 시간 60초 미만: 0.20 미만 스크롤, 0.30 미만 날파리,
    // 0.85 미만 보통 졸기, 나머지 놓치기). 스크롤일 때만 다음 수로 종류를 고르고(첫 스크롤 0.5 미만 음표),
    // 날파리·졸기·놓치기는 수를 더 꺼내지 않는다.
    @Test func idleChoiceBoundaries() {
        func frame(_ values: [Double], at now: TimeInterval) -> OfficeFrame {
            var playback = OfficePlayback(random: ScriptedRandom(values).next)
            _ = idleFrame(&playback, 0)
            return idleFrame(&playback, now)
        }
        // 휴대폰 1바퀴(3.96초) 뒤 0.54초.
        #expect(frame([0, 0, 0], at: 4.5).picture == .scrollMusic)
        #expect(frame([0, 0.1999, 0.49], at: 4.5).picture == .scrollMusic)
        #expect(frame([0, 0.1999, 0.5], at: 4.5).picture == .scrollHeart)
        #expect(frame([0, 0.1, 0.99], at: 4.5).picture == .scrollHeart)
        #expect(frame([0, 0.2], at: 4.5) == OfficeFrame(motion: .look, index: 4, picture: .phoneHunt))
        #expect(frame([0, 0.2999], at: 4.5) == OfficeFrame(motion: .look, index: 4, picture: .phoneHunt))
        #expect(frame([0, 0.3], at: 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(frame([0, 0.65], at: 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(frame([0, 0.99], at: 4.5) == OfficeFrame(motion: .sleep, index: 0))
        // 졸기 종류 경계: 졸기 시작 6.04초 뒤(10.0초)는 보통 졸기면 sleep 22번, 놓치기면 phone-drop 01번이다.
        #expect(frame([0, 0.3], at: 10.0) == OfficeFrame(motion: .sleep, index: 21))
        #expect(frame([0, 0.65], at: 10.0) == OfficeFrame(motion: .sleep, index: 21))
        #expect(frame([0, 0.8499], at: 10.0) == OfficeFrame(motion: .sleep, index: 21))
        #expect(frame([0, 0.85], at: 10.0) == OfficeFrame(motion: .look, index: 0, picture: .phoneDrop))
        #expect(frame([0, 0.99], at: 10.0) == OfficeFrame(motion: .look, index: 0, picture: .phoneDrop))
        // 보통 졸기는 수를 더 꺼내지 않는다: 보통 졸기(0.7) 뒤 다음 수(0)는 휴대폰 1바퀴, 그다음 수(0.9)로 놓치기다.
        // 휴대폰 0~3.96, 졸기 3.96~10.54, 휴대폰 10.54~14.5, 놓치기 14.5~(phone-drop 20.45~).
        var dozing = OfficePlayback(random: ScriptedRandom([0, 0.7, 0, 0.9]).next)
        _ = idleFrame(&dozing, 0)
        #expect(idleFrame(&dozing, 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&dozing, 10.6) == idlePhone(0))
        #expect(idleFrame(&dozing, 14.45) == idlePhone(19))
        #expect(idleFrame(&dozing, 14.6) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&dozing, 14.5 + 6.04) == OfficeFrame(motion: .look, index: 0, picture: .phoneDrop))
        // 스크롤은 종류 수를 하나 꺼낸다: 스크롤(0.1) → 음표(0.3) 뒤 다음 수(0)는 휴대폰 1바퀴, 그다음 수(0.7)로 보통 졸기다.
        // 휴대폰 0~3.96, 음표 3.96~8.28, 휴대폰 8.28~12.24, 보통 졸기 12.24~.
        var scrolling = OfficePlayback(random: ScriptedRandom([0, 0.1, 0.3, 0, 0.7]).next)
        _ = idleFrame(&scrolling, 0)
        #expect(idleFrame(&scrolling, 5).picture == .scrollMusic)
        #expect(idleFrame(&scrolling, 12.3) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&scrolling, 12.24 + 6.04) == OfficeFrame(motion: .sleep, index: 21))
        // 날파리는 수를 더 꺼내지 않는다: 날파리(0.25) 뒤 다음 수(0)는 휴대폰 1바퀴, 그다음 수(0.7)로 보통 졸기다.
        // 휴대폰 0~3.96, 날파리 3.96~13.64, 휴대폰 13.02~16.98(phone 02부터), 보통 졸기 16.98~.
        var hunting = OfficePlayback(random: ScriptedRandom([0, 0.25, 0, 0.7]).next)
        _ = idleFrame(&hunting, 0)
        #expect(idleFrame(&hunting, 5).picture == .phoneHunt)
        #expect(idleFrame(&hunting, 13.7) == idlePhone(1))
        #expect(idleFrame(&hunting, 16.95) == idlePhone(19))
        #expect(idleFrame(&hunting, 17.0) == OfficeFrame(motion: .sleep, index: 0))
    }

    // 규칙(9차): 허락 대기는 그림을 따로 쓰지 않는다. picture·index는 평소 모습 그대로이고 motion만 .phone이다
    // (칸이 '허락 대기' 글자와 강조 테두리를 그린다). 쉬기와 허락 대기를 오가도 평소 모습을 새로 시작하지 않고 이어 간다.
    @Test func askedShowsIdlePictureWithPhoneMotion() {
        // 수열 0.5, 0.1, 0.5: 휴대폰 2바퀴 0~7.92초 → 스크롤(0.1) 하트(0.5, 첫 스크롤) 7.92~12.24초.
        var playback = OfficePlayback(random: ScriptedRandom([0.5, 0.1, 0.5]).next)
        let resting = idleFrame(&playback, 0)
        #expect(resting == idlePhone(0) && resting.motion.statusText == "쉬는 중")
        for now in stride(from: 1.0, through: 7.75, by: 0.25) {
            let frame = playback.update(now: now, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
            // 1초에 허락 대기로 바뀌어도 0초에 시작한 휴대폰 구간을 이어 간다.
            #expect(frame == OfficeFrame(motion: .phone, index: OfficeMotion.phone.frame(at: now), picture: .phone), "\(now)초")
            #expect(playback.motion == .phone)
        }
        let scrolling = playback.update(now: 8, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
        #expect(scrolling == OfficeFrame(motion: .phone, index: OfficeMotion.scrollHeart.frame(at: 8 - 7.92), picture: .scrollHeart))
        #expect(scrolling.motion.statusText == "허락 대기")
        // 쉬기로 돌아와도 이어 간다(같은 하트 스크롤, motion만 .look).
        #expect(idleFrame(&playback, 9) == OfficeFrame(motion: .look, index: OfficeMotion.scrollHeart.frame(at: 9 - 7.92), picture: .scrollHeart))
        #expect(playback.update(now: 10, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
                == OfficeFrame(motion: .phone, index: OfficeMotion.scrollHeart.frame(at: 10 - 7.92), picture: .scrollHeart))

        // 졸기 컷도 그림은 sleep 그대로, motion만 .phone이다(수열 0, 0.7: 보통 졸기 3.96~10.54초).
        var dozing = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
        _ = idleFrame(&dozing, 0)
        let askedDoze = dozing.update(now: 4.5, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
        #expect(askedDoze == OfficeFrame(motion: .phone, index: 0, picture: .sleep))
        #expect(askedDoze.resourceName == "sleep-01")
        #expect(idleFrame(&dozing, 5) == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: 5 - 3.96)))

        // 허락 대기에서도 따라본다(look 그림 방향 컷, motion .phone). 끝나면 평소 모습 그대로다.
        var gazing = OfficePlayback(random: { 0.5 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = gazing.update(now: 0, signals: signals(asked: true), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        let look = gazing.update(now: 1, signals: signals(asked: true), pointer: right, box: box, reduceMotion: false)
        #expect(look == OfficeFrame(motion: .phone, index: 7, gazing: true, picture: .look))
        #expect(look.resourceName == "look-08")
        #expect(gazing.update(now: 1.4, signals: signals(asked: true), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .phone, index: 7, gazing: true, picture: .look))
        #expect(gazing.update(now: 3.5, signals: signals(asked: true), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .phone, index: 19, picture: .phone))
        // 같은 그림·같은 컷이라도 논리 동작이 다르면 다른 컷이다.
        #expect(OfficeFrame(motion: .phone, index: 0, picture: .phone) != idlePhone(0))
        #expect(OfficeFrame(motion: .phone, index: 0, picture: .phone).resourceName == idlePhone(0).resourceName)
    }

    // 규칙(J7): `resourceName`은 picture 기준이다(쉬기 휴대폰 컷 → `phone-NN`). picture를 주지 않으면 motion과 같다.
    @Test func resourceNameUsesPicture() {
        #expect(idlePhone(0).resourceName == "phone-01")
        #expect(idlePhone(19).resourceName == "phone-20")
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.7]).next)
        #expect(idleFrame(&playback, 0).resourceName == "phone-01")
        #expect(idleFrame(&playback, 0.7).resourceName == "phone-02")
        #expect(idleFrame(&playback, 4.5).resourceName == "sleep-01")   // 보통 졸기(0.7)
        // 스크롤(수열 0): 휴대폰 바로 뒤 음표 스크롤 그림(고개 숙인 컷 없음).
        var scrolling = OfficePlayback(random: { 0 })
        #expect(idleFrame(&scrolling, 0).resourceName == "phone-01")
        #expect(idleFrame(&scrolling, 4.0).resourceName == "scroll-music-01")
        #expect(idleFrame(&scrolling, 4.3).resourceName == "scroll-music-02")
        // picture 기본값.
        let work = OfficeFrame(motion: .work, index: 1)
        #expect(work.picture == .work && work.resourceName == "work-02")
        #expect(work == OfficeFrame(motion: .work, index: 1, picture: .work))
        #expect(OfficeFrame(motion: .look, index: 3, gazing: true).resourceName == "look-04")
        #expect(OfficeFrame(motion: .look, index: 31, gazing: true).resourceName == "look-32")
        #expect(OfficeFrame(motion: .look, index: 5, picture: .phoneDrop).resourceName == "phone-drop-06")
    }

    /// 날파리 구간(3.96~13.64초)의 `now` 컷. 수열 0, 0.25, …(휴대폰 1바퀴 → 날파리)일 때의 쉬기 컷이다.
    private func huntFrame(at now: TimeInterval, motion: OfficeMotion = .look) -> OfficeFrame {
        OfficeFrame(motion: motion, index: OfficeMotion.phoneHunt.frame(at: now - 3.96), picture: .phoneHunt)
    }

    // 규칙(AC-1.6·T-2b): 날파리 컷에도 허락 대기·따라보기·동작 줄이기·작업/안경 규칙이 그대로 걸린다.
    // 수열 0, 0.25, 0, 0.7: 휴대폰 1바퀴 0~3.96 → 날파리 3.96~13.64 → (끊기지 않으면) 휴대폰 phone 02부터.
    @Test func huntFollowsPlaybackRules() {
        let values: [Double] = [0, 0.25, 0, 0.7]
        // ① 허락 대기: 같은 시각의 picture·index는 쉬기와 같고 motion만 .phone. 쉬기로 돌아와도 날파리가 이어진다.
        var reference = OfficePlayback(random: ScriptedRandom(values).next)
        var asked = OfficePlayback(random: ScriptedRandom(values).next)
        for now in [0.0, 5.0] {
            _ = idleFrame(&reference, now)
            #expect(idleFrame(&asked, now) == idleFrame(&reference, now))
        }
        #expect(idleFrame(&asked, 5) == huntFrame(at: 5))
        for now in stride(from: 6.0, through: 9.0, by: 0.5) {
            let frame = asked.update(now: now, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: false)
            let idle = idleFrame(&reference, now)
            #expect(frame.motion == .phone && frame.picture == idle.picture && frame.index == idle.index && !frame.gazing, "\(now)초")
            #expect(frame == huntFrame(at: now, motion: .phone), "\(now)초")
            #expect(frame.motion.statusText == "허락 대기")
        }
        #expect(idleFrame(&asked, 10) == huntFrame(at: 10))
        #expect(idleFrame(&asked, 13.7) == idlePhone(1))

        // ② 따라보기: 칸 근처 움직임 → look 방향 컷. 범위를 벗어나거나 2.5초가 지나면 흐른 시간 기준 날파리 컷으로 이어진다.
        var gaze = OfficePlayback(random: ScriptedRandom(values).next)
        _ = step(&gaze, 0, outside)
        #expect(step(&gaze, 5, outside) == huntFrame(at: 5))
        let looking = step(&gaze, 5.5, pointer(toward: 8))
        #expect(looking == look(7) && looking.picture == .look && looking.gazing)
        #expect(step(&gaze, 6, outside) == huntFrame(at: 6))   // 범위 이탈 → 바로 날파리
        #expect(step(&gaze, 6.5, pointer(toward: 24)) == look(24))
        #expect(step(&gaze, 8.9, pointer(toward: 24)) == look(24))
        #expect(step(&gaze, 9.0, pointer(toward: 24)) == huntFrame(at: 9.0))   // 2.5초 뒤
        // 허락 대기의 따라보기도 같다(motion .phone).
        let askedLook = gaze.update(now: 9.5, signals: signals(asked: true), pointer: pointer(toward: 0), box: box, reduceMotion: false)
        #expect(askedLook == OfficeFrame(motion: .phone, index: 0, gazing: true, picture: .look))
        #expect(gaze.update(now: 12, signals: signals(asked: true), pointer: pointer(toward: 0), box: box, reduceMotion: false)
                == huntFrame(at: 12, motion: .phone))

        // ③ 동작 줄이기: 날파리 중이어도 휴대폰 첫 컷(picture .phone, index 0). 풀면 흐른 시간 기준 날파리 컷이다.
        var reduced = OfficePlayback(random: ScriptedRandom(values).next)
        _ = idleFrame(&reduced, 0)
        #expect(idleFrame(&reduced, 5) == huntFrame(at: 5))
        #expect(reduced.update(now: 5.5, signals: signals(), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .look, index: 0, picture: .phone))
        #expect(reduced.update(now: 6, signals: signals(asked: true), pointer: nil, box: box, reduceMotion: true)
                == OfficeFrame(motion: .phone, index: 0, picture: .phone))
        #expect(idleFrame(&reduced, 7) == huntFrame(at: 7))

        // ④ 작업·안경: 그 동작 컷. 쉬기로 돌아오면 날파리는 끊기고 phone 01부터 다시 시작한다(다음 수 0 → 1바퀴).
        for busy in [signals(working: true), signals(awaiting: true)] {
            var working = OfficePlayback(random: ScriptedRandom(values).next)
            _ = idleFrame(&working, 0)
            #expect(idleFrame(&working, 5) == huntFrame(at: 5))
            let base = OfficeMotion.base(for: busy)
            #expect(working.update(now: 6, signals: busy, pointer: nil, box: box, reduceMotion: false) == OfficeFrame(motion: base, index: 0))
            #expect(working.update(now: 6.25, signals: busy, pointer: nil, box: box, reduceMotion: false)
                    == OfficeFrame(motion: base, index: base.frame(at: 0.25)))
            #expect(idleFrame(&working, 7) == idlePhone(0))
            #expect(idleFrame(&working, 7.7) == idlePhone(1))
            #expect(idleFrame(&working, 10.9) == idlePhone(19))
            // 다시 시작한 휴대폰 1바퀴(7~10.96) 뒤 고르기 0.7은 보통 졸기.
            #expect(idleFrame(&working, 11) == OfficeFrame(motion: .sleep, index: 0))
        }
    }

    // 규칙(T-2·AC-1.3): 여러 씨앗으로 오래 돌려도 날파리는 직전 날파리의 예정 끝 시각 뒤 180초 안에 다시 나오지 않고,
    // 한 번에 한 바퀴(9.68초)만 보인 뒤 phone 02로 이어진다. 날파리는 나오고, 졸기는 sleep 한 바퀴를 넘겨 이어지지 않는다.
    @Test func huntNeverRepeatsWithinCooldown() {
        for seed: UInt64 in [1, 8, 42, 99, 2026, 4242, 31337, 777_777] {
            let random = SeededRandom(seed: seed)
            var idle = OfficeIdle(start: 0, random: random.next)
            var previousEnd: TimeInterval?
            var hunts = 0
            var huntStartSeen: TimeInterval?
            var lastHuntSeen: TimeInterval?
            var sleepStart: TimeInterval?
            var longestSleep: TimeInterval = 0
            var previous: OfficeMotion?
            for step in 0..<60_000 {
                let now = Double(step) * 0.05
                // 75초마다 조용함을 깨서 60초 미만·이상 비율을 모두 쓴다.
                let quietSince = (now / 75).rounded(.down) * 75
                let frame = idle.frame(at: now, quietSince: quietSince, random: random.next)
                if let end = idle.lastHuntEnd, end != previousEnd {
                    let start = end - OfficeIdle.huntDuration
                    if let previousEnd {
                        #expect(start - previousEnd >= OfficeIdle.huntCooldown, "seed \(seed): \(start)초 시작, 직전 끝 \(previousEnd)초")
                    }
                    previousEnd = end
                    hunts += 1
                }
                if frame.picture == .phoneHunt {
                    #expect(frame.motion == .look)
                    if previous != .phoneHunt {
                        #expect(previous == .phone, "seed \(seed), \(now)초")
                        if let lastHuntSeen {
                            // 관찰한 간격은 실제 간격(끝 → 다음 시작) 이상이다.
                            #expect(now - lastHuntSeen >= OfficeIdle.huntCooldown, "seed \(seed), \(now)초")
                        }
                        huntStartSeen = now
                    }
                    #expect(now - (huntStartSeen ?? now) < OfficeIdle.huntDuration, "seed \(seed), \(now)초")
                    lastHuntSeen = now
                } else if previous == .phoneHunt {
                    #expect(frame == idlePhone(1), "seed \(seed), \(now)초: 날파리 뒤 \(frame)")
                }
                if frame.motion == .sleep {
                    if sleepStart == nil { sleepStart = now }
                    longestSleep = max(longestSleep, now - (sleepStart ?? now))
                } else {
                    sleepStart = nil
                }
                previous = frame.picture
            }
            #expect(hunts >= 3, "seed \(seed): 날파리 \(hunts)번")
            #expect(longestSleep < OfficeIdle.dozeDuration, "seed \(seed): \(longestSleep)초")
        }
    }

    /// 쉬기의 휴대폰 컷(논리 동작 look, 그림 phone).
    private func idlePhone(_ index: Int) -> OfficeFrame {
        OfficeFrame(motion: .look, index: index, picture: .phone)
    }
}

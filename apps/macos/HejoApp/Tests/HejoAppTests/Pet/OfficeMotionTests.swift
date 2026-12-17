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

    // 규칙(K1·8차): 컷 수·한 바퀴 길이가 원본 timing-ms.json과 같다(200장).
    @Test func framesAndTimingMatchSource() {
        #expect(OfficeMotion.allCases.count == 8)
        #expect(OfficeMotion.allCases.map(\.frameCount).reduce(0, +) == 200)
        let table: [(OfficeMotion, Int, Int)] = [
            (.work, 16, 1150), (.glasses, 16, 1300), (.phone, 20, 3960), (.look, 32, 3990),
            (.scrollMusic, 10, 1440), (.scrollHeart, 10, 1440), (.sleep, 24, 6580), (.phoneDrop, 72, 7520),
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

    // 규칙(9차): 행동 비율은 고르는 그 시각의 조용한 시간으로 정한다. 60초 미만 0.65/0.85, 60초 이상 0.40/0.75(누적 경계).
    @Test func choiceRatioDependsOnQuiet() {
        #expect(OfficeIdle.choiceEdges(quiet: 0) == OfficeIdle.ChoiceEdges(scroll: 0.65, doze: 0.85))
        #expect(OfficeIdle.choiceEdges(quiet: 59.9) == OfficeIdle.ChoiceEdges(scroll: 0.65, doze: 0.85))
        #expect(OfficeIdle.choiceEdges(quiet: 60) == OfficeIdle.ChoiceEdges(scroll: 0.40, doze: 0.75))
        #expect(OfficeIdle.choiceEdges(quiet: 600) == OfficeIdle.ChoiceEdges(scroll: 0.40, doze: 0.75))

        /// 휴대폰 1바퀴(첫 수 0) 뒤 3.96초에 `draw`로 고른다. 그때 조용한 시간이 `quiet`이 되게 `quietSince`를 둔다.
        /// 4.5초 컷(스크롤이면 음표)과 10.0초 컷(보통 졸기면 sleep 22번, 놓치기면 phone-drop 01번)을 돌려준다.
        func pick(_ draw: Double, quiet: TimeInterval) -> (OfficeFrame, OfficeFrame) {
            let random = ScriptedRandom([0, draw, 0])
            var idle = OfficeIdle(start: 0, random: random.next)
            let since = OfficeIdle.phoneCycle - quiet
            let early = idle.frame(at: 4.5, quietSince: since, random: random.next)
            let late = idle.frame(at: 10.0, quietSince: since, random: random.next)
            return (early, late)
        }
        let scroll = OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: 0.54), picture: .scrollMusic)
        let doze = OfficeFrame(motion: .sleep, index: 21)
        let drop = OfficeFrame(motion: .look, index: 0, picture: .phoneDrop)
        // 59.9초: 스크롤 0.65, 보통 졸기 0.20, 놓치기 0.15.
        #expect(pick(0, quiet: 59.9).0 == scroll)
        #expect(pick(0.6499, quiet: 59.9).0 == scroll)
        #expect(pick(0.65, quiet: 59.9).1 == doze)
        #expect(pick(0.8499, quiet: 59.9).1 == doze)
        #expect(pick(0.85, quiet: 59.9).1 == drop)
        #expect(pick(0.99, quiet: 59.9).1 == drop)
        // 60초: 스크롤 0.40, 보통 졸기 0.35, 놓치기 0.25.
        #expect(pick(0.3999, quiet: 60).0 == scroll)
        #expect(pick(0.40, quiet: 60).1 == doze)
        #expect(pick(0.6499, quiet: 60).1 == doze)
        #expect(pick(0.7499, quiet: 60).1 == doze)
        #expect(pick(0.75, quiet: 60).1 == drop)
        #expect(pick(0.8499, quiet: 60).1 == drop)
        // 3분 넘게 조용해도 1분 이상과 같다.
        #expect(pick(0.3999, quiet: 300).0 == scroll)
        #expect(pick(0.7499, quiet: 300).1 == doze)
        #expect(pick(0.75, quiet: 300).1 == drop)
        // 조용함이 고르는 시각보다 뒤에 시작했으면(음수) 0초로 본다.
        #expect(pick(0.6499, quiet: -5).0 == scroll)
    }

    // 규칙(9차): 신호가 바뀌거나 포인터가 움직이면 조용한 시간을 처음부터 센다. 작업 중에는 졸지 않는다.
    @Test func signalChangeOrPointerResetsQuiet() {
        // 수열 0.5 반복: 휴대폰 2바퀴, 고르기 0.5(60초 미만 스크롤, 60초 이상 보통 졸기), 스크롤 종류 0.5.
        // 휴대폰 7.92초 + 스크롤 4.32초 = 12.24초씩 돌아 다섯째 고르기가 69.12초다.
        var quiet = OfficePlayback(random: { 0.5 })
        _ = quiet.update(now: 0, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        _ = quiet.update(now: 30, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        let dozing = quiet.update(now: 70, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        #expect(dozing.motion == .sleep && dozing.picture == .sleep)
        #expect(quiet.motion == .look)
        // 30초에 신호가 바뀌면(쉬기 그대로) 69.12초의 조용한 시간은 39초라 스크롤이다.
        var changed = OfficePlayback(random: { 0.5 })
        _ = changed.update(now: 0, signals: signals(), pointer: nil, box: box, reduceMotion: false)
        _ = changed.update(now: 30, signals: signals(failed: true), pointer: nil, box: box, reduceMotion: false)
        let scrolling = changed.update(now: 70, signals: signals(failed: true), pointer: nil, box: box, reduceMotion: false)
        #expect(scrolling.motion == .look && (scrolling.picture == .scrollMusic || scrolling.picture == .scrollHeart))
        // 칸에서 먼 포인터가 움직여도 같다(따라보지는 않는다).
        var moved = OfficePlayback(random: { 0.5 })
        _ = moved.update(now: 0, signals: signals(), pointer: CGPoint(x: 500, y: 500), box: box, reduceMotion: false)
        _ = moved.update(now: 30, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
        let movedFrame = moved.update(now: 70, signals: signals(), pointer: CGPoint(x: 520, y: 500), box: box, reduceMotion: false)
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

    // 규칙: 따라보기 범위는 칸보다 사방 24pt 넓다. 경계선 위는 범위 안, 24.5pt는 범위 밖이다.
    @Test func gazeRegionIncludesMargin() {
        let region = OfficeLayout.gazeRegion(inBox: box)
        #expect(region == CGRect(x: 76, y: 176, width: 264, height: 186))
        // 칸 안.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX, y: box.minY), box: box))
        // 사방 24pt 경계.
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 24, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24, y: box.midY), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.minY - 24), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.maxY + 24), box: box))
        #expect(OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24, y: box.maxY + 24), box: box))
        // 24.5pt는 범위 밖.
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.minX - 24.5, y: box.midY), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.maxX + 24.5, y: box.midY), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.minY - 24.5), box: box))
        #expect(!OfficeLayout.isInGazeRegion(pointer: CGPoint(x: box.midX, y: box.maxY + 24.5), box: box))
    }

    // 규칙: 칸 밖이어도 범위 안에서 움직이면 따라보고(16번에서 시작해 목표까지 돈다), 범위 밖에서 움직이면 따라보지 않는다.
    @Test func gazeFollowsNearBox() {
        var near = OfficePlayback()
        let start = CGPoint(x: box.maxX + 10, y: box.midY + 30)
        let moved = CGPoint(x: box.maxX + 10, y: box.midY - 30)
        let target = OfficeLayout.gazeFrame(pointer: moved, box: box)
        _ = near.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        let following = near.update(now: 1, signals: signals(), pointer: moved, box: box, reduceMotion: false)
        #expect(following.gazing && following.motion == .look && following.picture == .look)
        #expect(following.index == 16)
        // 16칸 넘게 돌 시간(0.8초)이 지나면 목표 방향이다.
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
        let left = playback.update(now: 1.5, signals: signals(), pointer: CGPoint(x: box.maxX + 30, y: anchor.y), box: box, reduceMotion: false)
        #expect(!left.gazing)
        #expect(left == idlePhone(6))
        // 범위 밖에 머무는 동안에도 따라보지 않는다.
        #expect(!playback.update(now: 2, signals: signals(), pointer: CGPoint(x: box.maxX + 30, y: anchor.y), box: box, reduceMotion: false).gazing)
    }

    // 규칙(8차): 방향 컷은 32개, 0이 위쪽, 시계 방향 11.25도씩(dy는 화면 아래 +). 8 오른쪽, 16 아래, 24 왼쪽. 6pt 안은 무시한다.
    @Test func gazeDirectionBoundaries() {
        #expect(OfficeLayout.gazeDirections == 32)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: -10) == 0)
        #expect(OfficeLayout.gazeFrame(dx: 10, dy: 0) == 8)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 10) == 16)
        #expect(OfficeLayout.gazeFrame(dx: -10, dy: 0) == 24)
        #expect(OfficeLayout.gazeFrame(dx: 10, dy: -10) == 4)
        #expect(OfficeLayout.gazeFrame(dx: 10, dy: 10) == 12)
        #expect(OfficeLayout.gazeFrame(dx: -10, dy: 10) == 20)
        #expect(OfficeLayout.gazeFrame(dx: -10, dy: -10) == 28)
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
        // 6pt 안은 무시, 6pt부터 쓴다.
        #expect(OfficeLayout.gazeDeadZone == 6)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 0) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 3, dy: 4) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 5.9, dy: 0) == nil)
        #expect(OfficeLayout.gazeFrame(dx: 6, dy: 0) == 8)
        #expect(OfficeLayout.gazeFrame(dx: 0, dy: 6) == 16)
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

    /// 기준점에서 `direction` 방향(0 위, 시계 방향)으로 60pt 떨어진 화면 좌표(y 위로 +). 칸 근처 범위 안이다.
    private func pointer(toward direction: Int) -> CGPoint {
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        let radians = Double(direction) * 11.25 * .pi / 180
        return CGPoint(x: anchor.x + CGFloat(sin(radians) * 60), y: anchor.y + CGFloat(cos(radians) * 60))
    }

    // 규칙(9차): 따라보기는 16번(아래)에서 시작해 0.05초마다 목표 쪽으로 한 칸씩, 32방향 원에서 가까운 쪽으로 돈다.
    // 목표가 바뀌면 지금 표시 방향에서 이어서 돈다.
    @Test func gazeTurnsOneStepAtATime() {
        #expect(OfficePlayback.gazeStep == 0.05 && OfficePlayback.gazeStartDirection == 16)
        for direction in [0, 2, 8, 20, 24, 30] {
            #expect(OfficeLayout.gazeFrame(pointer: pointer(toward: direction), box: box) == direction, "\(direction)")
        }
        func look(_ index: Int) -> OfficeFrame { OfficeFrame(motion: .look, index: index, gazing: true) }
        // 16 → 20: 시계 방향 4칸, 0.2초.
        var playback = OfficePlayback(random: { 0.5 })
        _ = playback.update(now: 0, signals: signals(), pointer: pointer(toward: 0), box: box, reduceMotion: false)
        let toward20 = pointer(toward: 20)
        #expect(playback.update(now: 1, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(16))
        #expect(playback.update(now: 1.04, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(16))
        #expect(playback.update(now: 1.05, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(17))
        #expect(playback.update(now: 1.1, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(18))
        #expect(playback.update(now: 1.15, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(19))
        #expect(playback.update(now: 1.2, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(20))
        #expect(playback.update(now: 1.5, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(20))
        // 띄엄띄엄 갱신해도 같은 방향이다.
        var sparse = OfficePlayback(random: { 0.5 })
        _ = sparse.update(now: 0, signals: signals(), pointer: pointer(toward: 0), box: box, reduceMotion: false)
        _ = sparse.update(now: 1, signals: signals(), pointer: toward20, box: box, reduceMotion: false)
        #expect(sparse.update(now: 1.1, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(18))
        #expect(sparse.update(now: 3, signals: signals(), pointer: toward20, box: box, reduceMotion: false) == look(20))

        // 목표 변경: 1.1초에 18까지 돈 뒤 목표가 8로 바뀌면 18에서 반시계 방향으로 10칸(0.5초) 이어서 돈다.
        var change = OfficePlayback(random: { 0.5 })
        _ = change.update(now: 0, signals: signals(), pointer: pointer(toward: 0), box: box, reduceMotion: false)
        _ = change.update(now: 1, signals: signals(), pointer: toward20, box: box, reduceMotion: false)
        let toward8 = pointer(toward: 8)
        #expect(change.update(now: 1.1, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(18))
        #expect(change.update(now: 1.15, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(17))
        #expect(change.update(now: 1.2, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(16))
        #expect(change.update(now: 1.55, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(9))
        #expect(change.update(now: 1.6, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(8))

        // 0/31 경계를 넘는 가까운 쪽: 16 → 0은 정반대(16칸)라 시계 방향, 0 → 30은 31을 거쳐 2칸, 30 → 2는 31·0·1을 거쳐 4칸.
        var wrap = OfficePlayback(random: { 0.5 })
        _ = wrap.update(now: 0, signals: signals(), pointer: pointer(toward: 16), box: box, reduceMotion: false)
        let up = pointer(toward: 0)
        #expect(wrap.update(now: 1, signals: signals(), pointer: up, box: box, reduceMotion: false) == look(16))
        #expect(wrap.update(now: 1.05, signals: signals(), pointer: up, box: box, reduceMotion: false) == look(17))
        #expect(wrap.update(now: 1.75, signals: signals(), pointer: up, box: box, reduceMotion: false) == look(31))
        #expect(wrap.update(now: 1.8, signals: signals(), pointer: up, box: box, reduceMotion: false) == look(0))
        let toward30 = pointer(toward: 30)
        #expect(wrap.update(now: 2, signals: signals(), pointer: toward30, box: box, reduceMotion: false) == look(0))
        #expect(wrap.update(now: 2.05, signals: signals(), pointer: toward30, box: box, reduceMotion: false) == look(31))
        #expect(wrap.update(now: 2.1, signals: signals(), pointer: toward30, box: box, reduceMotion: false) == look(30))
        let toward2 = pointer(toward: 2)
        #expect(wrap.update(now: 2.2, signals: signals(), pointer: toward2, box: box, reduceMotion: false) == look(30))
        #expect(wrap.update(now: 2.25, signals: signals(), pointer: toward2, box: box, reduceMotion: false) == look(31))
        #expect(wrap.update(now: 2.3, signals: signals(), pointer: toward2, box: box, reduceMotion: false) == look(0))
        #expect(wrap.update(now: 2.4, signals: signals(), pointer: toward2, box: box, reduceMotion: false) == look(2))

        // 따라보기가 끝난 뒤 다시 움직이면 16번부터 새로 시작한다(2.4초 + 2.5초 = 4.9초에 끝남).
        #expect(!wrap.update(now: 5, signals: signals(), pointer: toward2, box: box, reduceMotion: false).gazing)
        #expect(wrap.update(now: 5.5, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(16))
        #expect(wrap.update(now: 5.55, signals: signals(), pointer: toward8, box: box, reduceMotion: false) == look(15))
    }

    // 규칙: 쉬기에서 포인터가 움직이면 2.5초 동안 방향 컷을 쓰고, 그 뒤 쉬기 무작위 행동으로 돌아간다. 작업 중에는 따라보지 않는다.
    @Test func gazeHoldsForTwoAndHalfSeconds() {
        // 무작위 수 0.5: 휴대폰 그림 2바퀴(7.92초). 3.5초는 휴대폰 컷 19(3.43~3.96초)이다.
        var playback = OfficePlayback(random: { 0.5 })
        let anchor = OfficeLayout.gazeAnchor(inBox: box)
        _ = playback.update(now: 0, signals: signals(), pointer: CGPoint(x: anchor.x, y: anchor.y + 40), box: box, reduceMotion: false)
        let right = CGPoint(x: anchor.x + 80, y: anchor.y)
        #expect(playback.update(now: 1, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 16, gazing: true))
        // 16 → 8은 반시계 방향 8칸(0.4초).
        #expect(playback.update(now: 1.2, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 12, gazing: true))
        #expect(playback.update(now: 1.4, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 8, gazing: true))
        #expect(playback.update(now: 3.49, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 8, gazing: true))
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
        // 0.65 정확히도 보통 졸기다(수열 0, 0.65, 0.49: 휴대폰 1바퀴 0~3.96, 보통 졸기 3.96~10.54, 휴대폰 10.54~).
        var edge = OfficePlayback(random: ScriptedRandom([0, 0.65, 0.49]).next)
        _ = idleFrame(&edge, 0)
        #expect(idleFrame(&edge, 3.959) == idlePhone(19))
        #expect(idleFrame(&edge, 3.96) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&edge, 10.53).motion == .sleep)
        #expect(idleFrame(&edge, 10.545) == idlePhone(0))
        // 띄엄띄엄 갱신해도(한 번에 건너뛰어도) 같은 결과다.
        var sparse = OfficePlayback(random: ScriptedRandom([0, 0.65, 0.49]).next)
        _ = idleFrame(&sparse, 0)
        #expect(idleFrame(&sparse, 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&sparse, 10.6) == idlePhone(0))
    }

    // 규칙(8차): 휴대폰 놓치기 — sleep 01~21(motion .sleep) → phone-drop 01~72
    // (motion .look, picture .phoneDrop) → phone 02번부터 휴대폰 구간(phone 01 길이 0.62초만큼 앞당겨 시작).
    @Test func idlePhoneDropSequence() {
        // 수열: 1바퀴(0) → 놓치기(0.9) → 1바퀴(0) → 스크롤(0.2) → 음표(0.3, 첫 스크롤).
        // 휴대폰 0~3.96, 놓치기 3.96~17.43(sleep 3.96~9.91, phone-drop 9.91~17.43), 휴대폰 16.81~20.77(17.43부터 보임), 음표 20.77~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.9, 0, 0.2, 0.3]).next)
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
        var edge = OfficePlayback(random: ScriptedRandom([0, 0.9, 0, 0.2, 0.3]).next)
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
        var sparse = OfficePlayback(random: ScriptedRandom([0, 0.9, 0, 0.2, 0.3]).next)
        _ = idleFrame(&sparse, 0)
        #expect(idleFrame(&sparse, 12).picture == .phoneDrop)
        #expect(idleFrame(&sparse, 17.5) == idlePhone(1))
        // 2바퀴도 phone 02부터 시작해 2바퀴 끝(16.81 + 7.92 = 24.73초)에 다음 행동으로 간다.
        var twice = OfficePlayback(random: ScriptedRandom([0, 0.9, 0.5, 0.2, 0.3]).next)
        _ = idleFrame(&twice, 0)
        #expect(idleFrame(&twice, 17.435) == idlePhone(1))
        #expect(idleFrame(&twice, 20.78) == idlePhone(0))
        #expect(idleFrame(&twice, 24.72) == idlePhone(19))
        #expect(idleFrame(&twice, 24.74) == OfficeFrame(motion: .look, index: 0, picture: .scrollMusic))
    }

    // 규칙(J3): 휴대폰 구간 뒤에 스크롤 3바퀴 또는 졸기가 나오고, 다시 휴대폰 구간으로 돌아간다.
    @Test func idleCyclesPhoneThenScrollOrDoze() {
        // 수열: 1바퀴(0) → 보통 졸기(0.7) → 2바퀴(0.5) → 스크롤(0.2) → 음표(0.3) → (처음부터) 1바퀴(0) → 보통 졸기(0.7) …
        // 휴대폰 0~3.96, 졸기 3.96~10.54, 휴대폰 10.54~18.46, 음표 18.46~22.78, 휴대폰 22.78~26.74, 졸기 26.74~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.7, 0.5, 0.2, 0.3]).next)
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
    // picture .phone·스크롤·phone-drop인 컷의 motion은 늘 .look이다. 휴대폰·음표·하트 스크롤·보통 졸기·놓치기가 모두 나온다.
    @Test func idleNeverTurnsHeadWithoutGaze() {
        for seed: UInt64 in [1, 42, 2026] {
            var playback = OfficePlayback(random: SeededRandom(seed: seed).next)
            var sawPhone = false
            var sawMusic = false
            var sawHeart = false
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
                    // 놓치기 바로 뒤 휴대폰은 phone 02부터다.
                    if previous == .phoneDrop { #expect(frame.index == 1, "seed \(seed), \(now)초") }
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
                case .work, .glasses:
                    Issue.record("seed \(seed), \(now)초: 쉬기에 \(frame.picture) 그림")
                }
                previous = frame.picture
            }
            #expect(sawPhone && sawMusic && sawHeart && sawNormalDoze && sawDrop, "seed \(seed)")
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
                == OfficeFrame(motion: .look, index: 16, gazing: true))
        // 졸기 시각(3.96초~)이라도 따라보기가 우선한다(16 → 8은 0.4초).
        #expect(playback.update(now: 4.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 8, gazing: true))
        // 따라보기가 끝나면(5.5초) 그 시각의 무작위 행동(3.96초에 시작한 졸기의 컷)이다.
        #expect(playback.update(now: 5.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: 5.5 - 3.96)))
        // 졸기 중에 따라보면 방향 컷, 끝나면 남은 졸기 컷(수열 0.9, 0.7: 휴대폰 0~7.92, 졸기 7.92~14.5).
        var dozing = OfficePlayback(random: ScriptedRandom([0.9, 0.7]).next)
        _ = dozing.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(dozing.update(now: 9, signals: signals(), pointer: start, box: box, reduceMotion: false).motion == .sleep)
        #expect(dozing.update(now: 9.5, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 16, gazing: true))
        let resumed = dozing.update(now: 12, signals: signals(), pointer: right, box: box, reduceMotion: false)
        #expect(resumed == OfficeFrame(motion: .sleep, index: OfficeMotion.sleep.frame(at: 12 - 7.92)))
        // 스크롤 중에 따라보면 방향 컷, 끝나면 그 시각의 스크롤 컷(수열 0: 휴대폰 0~3.96, 음표 3.96~8.28).
        var scrolling = OfficePlayback(random: { 0 })
        _ = scrolling.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(scrolling.update(now: 4.2, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 16, gazing: true))
        #expect(scrolling.update(now: 6.8, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: OfficeMotion.scrollMusic.frame(at: 6.8 - 3.96), picture: .scrollMusic))
        // 놓치기 중에 따라보면 방향 컷, 끝나면 그 시각의 phone-drop 컷(수열 0, 0.9: 놓치기 3.96~, phone-drop 9.91~).
        var dropping = OfficePlayback(random: ScriptedRandom([0, 0.9]).next)
        _ = dropping.update(now: 0, signals: signals(), pointer: start, box: box, reduceMotion: false)
        #expect(dropping.update(now: 10, signals: signals(), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .look, index: 16, gazing: true))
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
        // 수열: 1바퀴(0) → 스크롤(0.2) → 음표(0.3, 첫 스크롤) → 1바퀴(0) → 스크롤(0.6499) → 다른 쪽 하트(0.6) → (처음부터) 1바퀴(0) …
        // 휴대폰 0~3.96, 음표 3.96~8.28, 휴대폰 8.28~12.24, 하트 12.24~16.56, 휴대폰 16.56~.
        var playback = OfficePlayback(random: ScriptedRandom([0, 0.2, 0.3, 0, 0.6499, 0.6]).next)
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
        // 둘째 스크롤은 하트(0.6499도 스크롤, 0.6은 직전과 다른 쪽).
        let heart = idleFrame(&playback, 12.25)
        #expect(heart == OfficeFrame(motion: .look, index: 0, picture: .scrollHeart))
        #expect(heart.resourceName == "scroll-heart-01" && heart.motion.statusText == "쉬는 중")
        #expect(idleFrame(&playback, 16.5) == OfficeFrame(motion: .look, index: 9, picture: .scrollHeart))
        #expect(idleFrame(&playback, 16.6) == idlePhone(0))
        #expect(playback.motion == .look)
    }

    // 규칙(9차): 구간 끝 고르기는 수 하나로 누적 구간에서 고른다(조용한 시간 60초 미만: 0.65 미만 스크롤, 0.85 미만 보통 졸기,
    // 나머지 놓치기). 스크롤일 때만 다음 수로 종류를 고르고(첫 스크롤 0.5 미만 음표), 졸기·놓치기는 수를 더 꺼내지 않는다.
    @Test func idleChoiceBoundaries() {
        func frame(_ values: [Double], at now: TimeInterval) -> OfficeFrame {
            var playback = OfficePlayback(random: ScriptedRandom(values).next)
            _ = idleFrame(&playback, 0)
            return idleFrame(&playback, now)
        }
        // 휴대폰 1바퀴(3.96초) 뒤 0.54초.
        #expect(frame([0, 0, 0], at: 4.5).picture == .scrollMusic)
        #expect(frame([0, 0.6499, 0.49], at: 4.5).picture == .scrollMusic)
        #expect(frame([0, 0.6499, 0.5], at: 4.5).picture == .scrollHeart)
        #expect(frame([0, 0.2, 0.99], at: 4.5).picture == .scrollHeart)
        #expect(frame([0, 0.65], at: 4.5) == OfficeFrame(motion: .sleep, index: 0))
        #expect(frame([0, 0.99], at: 4.5) == OfficeFrame(motion: .sleep, index: 0))
        // 졸기 종류 경계: 졸기 시작 6.04초 뒤(10.0초)는 보통 졸기면 sleep 22번, 놓치기면 phone-drop 01번이다.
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
        // 스크롤은 종류 수를 하나 꺼낸다: 스크롤(0.2) → 음표(0.3) 뒤 다음 수(0)는 휴대폰 1바퀴, 그다음 수(0.7)로 보통 졸기다.
        // 휴대폰 0~3.96, 음표 3.96~8.28, 휴대폰 8.28~12.24, 보통 졸기 12.24~.
        var scrolling = OfficePlayback(random: ScriptedRandom([0, 0.2, 0.3, 0, 0.7]).next)
        _ = idleFrame(&scrolling, 0)
        #expect(idleFrame(&scrolling, 5).picture == .scrollMusic)
        #expect(idleFrame(&scrolling, 12.3) == OfficeFrame(motion: .sleep, index: 0))
        #expect(idleFrame(&scrolling, 12.24 + 6.04) == OfficeFrame(motion: .sleep, index: 21))
    }

    // 규칙(9차): 허락 대기는 그림을 따로 쓰지 않는다. picture·index는 평소 모습 그대로이고 motion만 .phone이다
    // (칸이 '허락 대기' 글자와 강조 테두리를 그린다). 쉬기와 허락 대기를 오가도 평소 모습을 새로 시작하지 않고 이어 간다.
    @Test func askedShowsIdlePictureWithPhoneMotion() {
        // 무작위 수 0.5: 휴대폰 2바퀴 0~7.92초 → 스크롤(0.5) 하트(0.5, 첫 스크롤) 7.92~12.24초.
        var playback = OfficePlayback(random: { 0.5 })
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
        #expect(look == OfficeFrame(motion: .phone, index: 16, gazing: true, picture: .look))
        #expect(look.resourceName == "look-17")
        #expect(gazing.update(now: 1.4, signals: signals(asked: true), pointer: right, box: box, reduceMotion: false)
                == OfficeFrame(motion: .phone, index: 8, gazing: true, picture: .look))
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

    /// 쉬기의 휴대폰 컷(논리 동작 look, 그림 phone).
    private func idlePhone(_ index: Int) -> OfficeFrame {
        OfficeFrame(motion: .look, index: index, picture: .phone)
    }
}

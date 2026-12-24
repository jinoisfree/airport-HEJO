// 답 글자 나타내기의 계산: 흐름(AC-01), 은은함(AC-02), 지연(AC-03), 즉시 표시(AC-05).
import Foundation
import Testing

@testable import HejoApp

/// 실제 시계처럼 큰 값에서 시작해 소수 오차까지 본다.
private let base: TimeInterval = 788_000_000

private struct Arrival {
    let time: Double
    let count: Int
}

/// 장면마다 받은 글자 수와 보인 글자 수.
private struct Sample {
    let time: Double
    let arrived: Int
    let shown: Int
}

private let steady = (0..<12).map { Arrival(time: Double($0) * 0.5, count: 40) }

/// 18~44자가 340~760ms마다 온다. 같은 `seed`면 같은 결과다.
private func uneven(seed: UInt64) -> [Arrival] {
    var state = seed
    func next(_ range: ClosedRange<Double>) -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return range.lowerBound + Double(state >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
    }
    var time = 0.0
    return (0..<12).map { _ in
        defer { time += next(0.34...0.76) }
        return Arrival(time: time, count: Int(next(18...44.99)))
    }
}

private func arrived(_ arrivals: [Arrival], by time: Double) -> Int {
    arrivals.reduce(0) { $0 + ($1.time <= time + 1e-9 ? $1.count : 0) }
}

private func play(_ arrivals: [Arrival], completedAt: Double? = nil, hz: Int, until end: Double) -> [Sample] {
    var reveal = AnswerReveal(shown: 0, now: base)
    return (0...Int(end * Double(hz))).map { index in
        let time = Double(index) / Double(hz)
        let total = arrived(arrivals, by: time)
        reveal.advance(to: base + time, total: total, phase: completedAt.map { time >= $0 - 1e-9 } == true ? .completed : .streaming)
        return Sample(time: time, arrived: total, shown: reveal.frame(at: base + time).shown)
    }
}

private enum FlowProblem: Hashable {
    /// 한꺼번에 많이 나타난다.
    case lump
    /// 이웃 장면의 빠르기가 크게 다르다.
    case jerk
    /// 오래 멈춘다.
    case pause
}

/// AC-01의 검사. 한도는 1/60초 장면 기준이고, 더 잦은 장면은 같은 시간으로 바꿔 본다.
/// `backlogOnly`이면 밀린 글자가 있을 때의 멈춤만 센다.
private func problems(_ samples: [Sample], hz: Int, until end: Double, stillFrames: Int, backlogOnly: Bool = false) -> Set<FlowProblem> {
    let window = hz / 60
    var found: Set<FlowProblem> = []
    var still = 0
    for index in samples.indices where samples[index].time > 0.2 && samples[index].time <= end + 1e-9 {
        let sample = samples[index]
        let previous = samples[index - 1]
        let isStill = sample.shown == previous.shown && (!backlogOnly || sample.arrived > previous.shown)
        still = isStill ? still + 1 : 0
        if still > stillFrames * window { found.insert(.pause) }
        let step = sample.shown - samples[index - window].shown
        let before = samples[index - window].shown - samples[index - 2 * window].shown
        if step > 3 { found.insert(.lump) }
        if abs(step - before) > 2 { found.insert(.jerk) }
    }
    return found
}

@Suite struct AnswerRevealTests {
    // MARK: AC-01 흐름

    @Test(arguments: [60, 120]) func steadyChunksFlowEvenly(hz: Int) {
        let samples = play(steady, hz: hz, until: 5.5)
        #expect(problems(samples, hz: hz, until: 5.5, stillFrames: 2) == [])
    }

    @Test(arguments: [60, 120]) func unevenChunksFlowWithoutStalling(hz: Int) {
        for seed in 1...30 {
            let arrivals = uneven(seed: UInt64(seed))
            let end = arrivals.last!.time
            let samples = play(arrivals, hz: hz, until: end)
            #expect(problems(samples, hz: hz, until: end, stillFrames: 3, backlogOnly: true) == [], "seed \(seed)")
        }
    }

    @Test(arguments: [60, 120]) func flowCheckRejectsChoppyDrawing(hz: Int) {
        let window = hz / 60
        let times = (0...Int(5.5 * Double(hz))).map { (index: $0, time: Double($0) / Double(hz)) }
        let immediate = times.map { _, time in
            Sample(time: time, arrived: arrived(steady, by: time), shown: arrived(steady, by: time))
        }
        #expect(problems(immediate, hz: hz, until: 5.5, stillFrames: 2) == [.lump, .jerk, .pause], "받는 즉시 그리기")

        // 1/60초마다 4자씩 10장면 나타나고 20장면 멈춘다.
        let stopAndGo = times.map { index, time in
            let frame = index / window
            return Sample(time: time, arrived: arrived(steady, by: time), shown: frame / 30 * 40 + min(frame % 30 + 1, 10) * 4)
        }
        #expect(problems(stopAndGo, hz: hz, until: 5.5, stillFrames: 2) == [.lump, .jerk, .pause], "4자씩 10장면 뒤 20장면 멈춤")
    }

    @Test func refreshRateAndLongFramesDoNotChangeThePace() {
        let slow = play(steady, hz: 60, until: 5.5)
        let fast = play(steady, hz: 120, until: 5.5)
        for (index, sample) in slow.enumerated() { #expect(abs(sample.shown - fast[index * 2].shown) <= 1) }

        // 0.3초 동안 그리지 못해도 매 장면 그렸을 때와 같은 자리다.
        var smooth = AnswerReveal(shown: 0, now: base)
        for index in 0...30 { smooth.advance(to: base + Double(index) / 60, total: 200, phase: .streaming) }
        var hitched = AnswerReveal(shown: 0, now: base)
        for time in [0, 0.1, 0.4, 0.5] { hitched.advance(to: base + time, total: 200, phase: .streaming) }
        #expect(abs(smooth.frame(at: base + 0.5).shown - hitched.frame(at: base + 0.5).shown) <= 1)
    }

    // MARK: AC-02 은은함

    @Test func newLetterFadesInAlongSmoothstepInSixteenLevels() {
        var reveal = AnswerReveal(shown: 0, now: base)
        reveal.advance(to: base, total: 1, phase: .streaming)
        var birth = 0.0
        while reveal.frame(at: base + birth).shown == 0 {
            birth += 1.0 / 60
            reveal.advance(to: base + birth, total: 1, phase: .streaming)
        }
        var last = 0.0
        var levels: Set<Double> = []
        for age in stride(from: 0, to: AnswerReveal.fade - 0.001, by: 0.005) {
            let frame = reveal.frame(at: base + birth + age)
            #expect(frame.shown == 1 && frame.solid == 0 && frame.alphas.count == 1)
            let alpha = frame.alpha(at: 0)
            let part = age / AnswerReveal.fade
            #expect(abs(alpha - max(part * part * (3 - 2 * part), 1.0 / 16)) <= 1.0 / 32 + 1e-6)
            #expect(alpha > 0 && alpha <= 1 && alpha >= last && (alpha * 16).rounded() == alpha * 16)
            last = alpha
            levels.insert(alpha)
        }
        #expect(levels.count == 16)
        #expect(!reveal.isIdle(at: base + birth + 0.5, total: 1))
        #expect(reveal.frame(at: base + birth + AnswerReveal.fade + 1e-6) == RevealFrame(shown: 1, solid: 1, alphas: []))
        #expect(reveal.isIdle(at: base + birth + AnswerReveal.fade + 1e-6, total: 1))
    }

    @Test func lettersOfOneFrameAppearSpreadOverTheFrame() {
        var reveal = AnswerReveal(shown: 0, now: base)
        reveal.advance(to: base, total: 400, phase: .streaming)
        reveal.advance(to: base + 0.4, total: 400, phase: .streaming)
        let frame = reveal.frame(at: base + 0.4)
        #expect(frame.shown > 50 && frame.solid == 0 && frame.alphas.count == frame.shown)
        #expect(frame.alphas == frame.alphas.sorted(by: >), "앞 글자가 먼저 선명하다")
        #expect(Set(frame.alphas).count >= 10, "한꺼번에 같은 투명도로 나타나지 않는다")
    }

    @Test func fadingPartStaysShortHoweverLongTheAnswerIs() {
        var reveal = AnswerReveal(shown: 0, now: base)
        var longest = 0
        for index in 0...(60 * 60) {
            let time = Double(index) / 60
            reveal.advance(to: base + time, total: Int(time * 80), phase: .streaming)
            let frame = reveal.frame(at: base + time)
            #expect(frame.alphas.count == frame.shown - frame.solid)
            longest = max(longest, frame.alphas.count)
        }
        #expect(reveal.frame(at: base + 60).shown > 4_700)
        #expect(longest < 80)
    }

    @Test func fiveThousandFadingLettersStayCheap() {
        var reveal = AnswerReveal(shown: 0, now: base)
        reveal.advance(to: base, total: 5_000, phase: .completed)
        for index in 1...30 { reveal.advance(to: base + Double(index) / 60, total: 5_000, phase: .completed) }
        #expect(reveal.frame(at: base + 0.5).alphas.count > 4_000)
        let costs = (0..<20).map { index in
            ContinuousClock().measure {
                reveal.advance(to: base + 0.5 + Double(index) / 10_000, total: 5_000, phase: .completed)
                _ = reveal.frame(at: base + 0.5 + Double(index) / 10_000)
            }
        }
        // 다른 시험과 함께 돌아 느려진 회차는 빼고 본다.
        #expect(costs.sorted()[5] < .milliseconds(4))
    }

    // MARK: AC-03 지연

    @Test(arguments: [60, 120]) func medianDelayStaysUnderOneSecond(hz: Int) {
        for arrivals in [steady] + (1...10).map({ uneven(seed: $0) }) {
            let samples = play(arrivals, hz: hz, until: arrivals.last!.time + 3)
            var delays: [Double] = []
            var letter = 0
            var index = 0
            for arrival in arrivals {
                for _ in 0..<arrival.count {
                    letter += 1
                    while samples[index].shown < letter { index += 1 }
                    delays.append(samples[index].time - arrival.time)
                }
            }
            #expect(delays.sorted()[delays.count / 2] <= 1)
        }
    }

    @Test(arguments: [60, 120]) func lastTenLettersDoNotLinger(hz: Int) throws {
        for arrivals in [[Arrival(time: 0, count: 10)], steady, uneven(seed: 7)] {
            let end = arrivals.last!.time
            let samples = play(arrivals, hz: hz, until: end + 3).filter { $0.time >= end - 1e-9 }
            let total = arrived(arrivals, by: end)
            let tenLeft = try #require(samples.first { total - $0.shown <= 10 })
            let done = try #require(samples.first { $0.shown == total })
            #expect(done.time - tenLeft.time <= 0.6)
        }
    }

    @Test(arguments: [60, 120]) func completedAnswerFinishesInTime(hz: Int) throws {
        let cases: [(arrivals: [Arrival], completed: Double)] = [
            (steady, 5.5), (steady, 5.6), (steady, 5.9), ([Arrival(time: 0, count: 5_000)], 0.1), ([Arrival(time: 0, count: 5_000)], 0),
            ([Arrival(time: 0, count: 10), Arrival(time: 4, count: 300)], 4), ([Arrival(time: 0, count: 1)], 0),
        ]
        for (arrivals, completed) in cases {
            var reveal = AnswerReveal(shown: 0, now: base)
            var allShown: Double?
            var allClear: Double?
            for index in 0...Int((completed + 2) * Double(hz)) {
                let time = Double(index) / Double(hz)
                let total = arrived(arrivals, by: time)
                let isCompleted = time >= completed - 1e-9
                reveal.advance(to: base + time, total: total, phase: isCompleted ? .completed : .streaming)
                guard isCompleted else { continue }
                if allShown == nil, reveal.frame(at: base + time).shown == total { allShown = time }
                if allClear == nil, reveal.isIdle(at: base + time, total: total) { allClear = time }
            }
            let shown = try #require(allShown)
            let clear = try #require(allClear)
            #expect(shown - completed <= 0.6 + 1e-6)
            // 마지막 글자가 나타난 뒤 520ms. 장면 경계 때문에 한 장면까지 늦을 수 있다.
            #expect(clear - shown <= AnswerReveal.fade + 1 / Double(hz) + 1e-6)
        }
    }

    // MARK: 글자 수와 시계가 어긋날 때

    @Test func shrinkingTotalFitsTheNewLength() {
        var reveal = AnswerReveal(shown: 0, now: base)
        for index in 0...60 { reveal.advance(to: base + Double(index) / 60, total: 100, phase: .streaming) }
        let before = reveal.frame(at: base + 1).shown
        for total in [before - 3, 5, 0, -1] {
            reveal.advance(to: base + 1, total: total, phase: .streaming)
            let frame = reveal.frame(at: base + 1)
            #expect(frame.shown == max(0, total) && frame.solid <= frame.shown && frame.alphas.count == frame.shown - frame.solid)
        }
        reveal.advance(to: base + 1.1, total: 30, phase: .streaming)
        reveal.advance(to: base + 1.2, total: 30, phase: .streaming)
        #expect(reveal.frame(at: base + 1.2).shown > 0)
    }

    @Test func clockGoingBackKeepsTheFadeAndMovesOn() {
        var reveal = AnswerReveal(shown: 0, now: base)
        for index in 0...30 { reveal.advance(to: base + Double(index) / 60, total: 100, phase: .streaming) }
        let before = reveal.frame(at: base + 0.5)
        reveal.advance(to: base - 3_600, total: 100, phase: .streaming)
        #expect(reveal.frame(at: base - 3_600).shown == before.shown)
        #expect(reveal.frame(at: base - 3_600).solid == before.solid)
        reveal.advance(to: base - 3_599.9, total: 100, phase: .streaming)
        #expect(reveal.frame(at: base - 3_599.9).shown > before.shown)
        // 계산한 시각보다 앞선 장면을 물어도 죽지 않는다.
        #expect(reveal.frame(at: base - 7_200).alphas.allSatisfy { $0 > 0 && $0 <= 1 })
    }
}

/// 답 하나를 60Hz로 그리는 흉내.
@MainActor private final class Player {
    let tracker = AnswerRevealTracker()
    var now = base

    @discardableResult
    func draw(_ total: Int, _ phase: AnswerRevealPhase = .streaming, reduceMotion: Bool = false, after gap: Double = 1.0 / 60) -> RevealFrame {
        now += gap
        return tracker.frame("a", total: total, phase: phase, reduceMotion: reduceMotion, now: now)
    }

    /// 같은 글을 `seconds` 동안 그린다.
    @discardableResult
    func play(_ total: Int, _ phase: AnswerRevealPhase = .streaming, for seconds: Double) -> RevealFrame {
        var frame = draw(total, phase)
        for _ in 1..<Int(seconds * 60) { frame = draw(total, phase) }
        return frame
    }
}

@MainActor @Suite struct AnswerRevealTrackerTests {
    @Test func begunAnswerStartsFromNothingAndEndsClear() {
        let player = Player()
        #expect(!player.tracker.isRevealing("a"))
        player.tracker.begin(["a"], now: player.now)
        #expect(player.tracker.isRevealing("a"), "그리기 전에도 효과를 쓸 답이다")
        #expect(player.draw(30).shown == 0)
        let partial = player.play(30, for: 0.2)
        #expect(partial.shown > 0 && partial.shown < 30 && partial.solid == 0)

        #expect(player.play(30, for: 3) == RevealFrame(shown: 30, solid: 30, alphas: []))
        #expect(player.tracker.isRevealing("a"), "다 따라잡아 쉬는 동안에도 글이 더 올 수 있다")
        #expect(player.draw(30, .completed) == .all)
        #expect(!player.tracker.isRevealing("a"))
    }

    // R1: 조각 없이 통째로 온 답.
    @Test func answerArrivingWholeStillFlowsWithinTheLimit() throws {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        #expect(player.draw(800, .completed).shown == 0)
        let start = player.now
        var allShown: Double?
        while player.tracker.isRevealing("a"), player.now - start < 3 {
            let shown = player.draw(800, .completed).shown
            if allShown == nil, shown >= 800 { allShown = player.now - start }
        }
        #expect(try #require(allShown) <= 0.6 + 1e-6)
        #expect(player.now - start <= 0.6 + AnswerReveal.fade + 1.0 / 60 + 1e-6)
        #expect(player.draw(800, .completed) == .all)
    }

    @Test func oldAnswerShowsAtOnce() {
        let player = Player()
        #expect(player.draw(500, .completed) == .all)
        #expect(!player.tracker.isRevealing("a"))
        player.tracker.begin(["a"], now: player.now)
        #expect(!player.tracker.isRevealing("a"), "이미 보인 답은 되돌리지 않는다")
        #expect(player.draw(501, .completed) == .all, "옛 답은 글이 바뀌어도 바로 보인다")
    }

    @Test func answerAlreadyInProgressStartsFromWhatWasReceived() {
        let player = Player()
        #expect(player.draw(120) == RevealFrame(shown: 120, solid: 120, alphas: []))
        #expect(player.tracker.isRevealing("a"))
        let frame = player.play(160, for: 0.2)
        #expect(frame.shown > 120 && frame.shown < 160 && frame.solid == 120)
    }

    @Test func beginAgainDoesNotRestart() {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        let before = player.play(60, for: 0.5)
        player.tracker.begin(["a"], now: player.now)
        #expect(player.draw(60).shown >= before.shown)
        player.play(60, .completed, for: 1.5)
        player.tracker.begin(["a"], now: player.now)
        #expect(!player.tracker.isRevealing("a"))
        #expect(player.draw(60, .completed) == .all)
    }

    @Test(arguments: [false, true]) func stoppedOrReducedMotionShowsAtOnce(reduceMotion: Bool) {
        let phase: AnswerRevealPhase = reduceMotion ? .streaming : .stopped
        let first = Player()
        first.tracker.begin(["a"], now: first.now)
        #expect(first.draw(200, phase, reduceMotion: reduceMotion) == .all)
        #expect(!first.tracker.isRevealing("a"))

        let midway = Player()
        midway.tracker.begin(["a"], now: midway.now)
        #expect(midway.play(200, for: 0.2).shown < 200)
        #expect(midway.draw(200, phase, reduceMotion: reduceMotion) == .all)
        #expect(!midway.tracker.isRevealing("a"))
    }

    @Test(arguments: [AnswerRevealPhase.streaming, .completed]) func unfinishedAnswerShowsAtOnceAfterALongGap(phase: AnswerRevealPhase) {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        #expect(player.play(300, for: 0.2).shown < 300)
        let frame = player.draw(340, phase, after: 1.1)
        #expect(frame.slice(offset: 0, count: 340) == .all)
        #expect(player.tracker.isRevealing("a") == (phase == .streaming))

        let short = Player()
        short.tracker.begin(["a"], now: short.now)
        short.play(300, for: 0.2)
        #expect(short.draw(300, after: 0.3).shown < 300, "1초를 넘지 않으면 이어서 흐른다")
    }

    // 창이 가려졌거나 화면 밖이라 시작하고도 그리지 못한 답.
    @Test(arguments: [AnswerRevealPhase.streaming, .completed]) func answerFirstDrawnLateShowsAtOnce(phase: AnswerRevealPhase) {
        let late = Player()
        late.tracker.begin(["a"], now: late.now)
        late.tracker.begin(["a"], now: late.now + 5)
        #expect(late.draw(300, phase, after: 5).slice(offset: 0, count: 300) == .all, "다시 시작해도 처음 시각을 지킨다")
        #expect(late.tracker.isRevealing("a") == (phase == .streaming))

        let soon = Player()
        soon.tracker.begin(["a"], now: soon.now)
        #expect(soon.draw(300, phase, after: 0.9).shown < 300)
    }

    // 다 나타나 쉬던 답의 행이 화면 밖으로 나간 사이 온 글. 온 때부터 1초가 넘었으면 모두 보이고, 방금 온 글이면 흐른다.
    @Test(arguments: [0.5, 30]) func textThatArrivedOffScreenShowsAtOnceWhenOld(wait: Double) {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        player.tracker.received("a", length: 40, now: player.now)
        player.play(40, for: 3)
        player.now += 20
        player.tracker.received("a", length: 400, now: player.now)
        player.tracker.received("a", length: 900, now: player.now + wait / 2)
        let frame = player.draw(900, .completed, after: wait)
        #expect((frame.slice(offset: 0, count: 900) == .all) == (wait > 1))
        #expect(player.tracker.isRevealing("a") == (wait < 1))
    }

    // 도구 사용 등으로 쉬었다 온 글. 쉬는 동안 그렸든(시계가 돎) 그리지 않았든 같다.
    @Test(arguments: [false, true]) func answerFlowsOnAfterAPause(drawnWhileResting: Bool) {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        player.play(40, for: 3)
        if drawnWhileResting { player.play(40, for: 5) }
        let first = player.draw(80, after: drawnWhileResting ? 1.0 / 60 : 5)
        #expect(first.shown <= 41 && first.solid == 40, "쉰 시간만큼 튀어나오지 않는다")
        let next = player.play(80, for: 0.2)
        #expect(next.shown > 41 && next.shown < 80)
        #expect(player.play(80, for: 2) == RevealFrame(shown: 80, solid: 80, alphas: []))
    }

    // 화면 갱신 한 번에 여러 번 그려도(또는 120Hz여도) 배치를 다시 하지 않게 같은 장면을 준다. 완료는 놓치지 않는다.
    @Test func redrawingWithinOneRefreshKeepsTheScene() {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        let frame = player.play(90, for: 0.4)
        #expect(player.draw(90, after: 0.004) == frame)
        #expect(player.draw(200, after: 0.004) == frame, "새 글도 다음 장면부터 흐른다")
        #expect(player.draw(200, after: 0.009) != frame)

        player.play(200, for: 4)
        #expect(player.draw(200, .completed, after: 0.004) == .all)
        #expect(!player.tracker.isRevealing("a"))
    }

    @Test func drawingTheSameFrameAgainChangesNothing() {
        let player = Player()
        player.tracker.begin(["a"], now: player.now)
        let frame = player.play(90, for: 0.4)
        #expect(player.draw(90, after: 0) == frame)
        #expect(player.draw(90, after: 0) == frame)
        #expect(player.draw(90, after: -0.01).shown == frame.shown, "시각이 조금 뒤로 가도 그대로다")
    }

    @Test func answersDoNotAffectEachOther() {
        let tracker = AnswerRevealTracker()
        tracker.begin(["a", "b"], now: base)
        _ = tracker.frame("a", total: 10, phase: .stopped, reduceMotion: false, now: base)
        #expect(!tracker.isRevealing("a"))
        #expect(tracker.isRevealing("b"))
        #expect(tracker.frame("b", total: 10, phase: .streaming, reduceMotion: false, now: base).shown == 0)
    }
}

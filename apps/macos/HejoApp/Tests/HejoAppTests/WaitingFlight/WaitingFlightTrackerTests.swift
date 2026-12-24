import Foundation
import Testing
@testable import HejoApp

// 비행기 고르기의 고정 기대값: `a`는 제트기, `foobar`는 여객기, `hdg_0001`은 초음속기.
private let jetKey = "a"
private let linerKey = "foobar"
private let sstKey = "hdg_0001"

private func work(
    _ kind: WaitingInput.Kind, _ phase: WaitingInput.Phase, key: String = jetKey, seq: Int = 4
) -> WaitingInput {
    WaitingInput(key: key, kind: kind, phase: phase, settled: false, answerSeq: seq)
}

/// 할 일이 없어진 입력. 개발은 반영됐을 때만 `kind`가 `.development`다.
private func gone(_ kind: WaitingInput.Kind = .direct, settled: Bool = true, seq: Int) -> WaitingInput {
    WaitingInput(kind: kind, settled: settled, answerSeq: seq)
}

private func playing(_ scene: WaitingScene, _ craft: FlightCraft, _ startedAt: TimeInterval) -> WaitingFlightPlaying {
    WaitingFlightPlaying(scene: scene, craft: craft, startedAt: startedAt)
}

/// `inputs`를 1초 간격으로 100초부터 차례로 넣은 트래커.
private func tracker(_ inputs: WaitingInput..., visible: Bool = true) -> WaitingFlightTracker {
    var tracker = WaitingFlightTracker()
    for (index, input) in inputs.enumerated() {
        tracker.update(input, visible: visible, now: 100 + TimeInterval(index))
    }
    return tracker
}

private func isClose(_ a: TimeInterval?, _ b: TimeInterval) -> Bool {
    a.map { abs($0 - b) < 0.0001 } ?? false
}

@Suite struct FlightCraftPickTests {
    @Test func fixedKeysAlwaysGiveTheSameCraft() {
        #expect(FlightCraft.pick(for: "a") == .jet)
        #expect(FlightCraft.pick(for: "foobar") == .liner)
        #expect(FlightCraft.pick(for: "hdg_0001") == .sst)
    }

    @Test(arguments: ["hdg_", "job_", "topic_a#2026-01-01T00:00:"])
    func threeThousandIDsAreSpreadEvenly(prefix: String) {
        var counts: [FlightCraft: Int] = [:]
        for number in 0..<3_000 {
            counts[FlightCraft.pick(for: prefix + String(format: "%04d", number)), default: 0] += 1
        }
        for craft in FlightCraft.allCases {
            let share = Double(counts[craft] ?? 0) / 3_000
            #expect((0.28...0.39).contains(share), "\(craft): \(share)")
        }
    }
}

// MARK: 전환 표

@Suite struct WaitingFlightTrackerTests {
    @Test(arguments: [WaitingInput.Phase.working, .asking])
    func directWorkLandsWhenItsAnswerCame(phase: WaitingInput.Phase) {
        var flight = tracker(work(.direct, phase))
        flight.update(gone(seq: 5), visible: true, now: 110)
        #expect(flight.playing == playing(.landing, .jet, 110))
        #expect(flight.holdsWord)
        #expect(isClose(flight.nextDeadline, 111.5))
    }

    @Test func landingFlipsTheWordThenEnds() {
        var flight = tracker(work(.direct, .working))
        flight.update(gone(seq: 5), visible: true, now: 110)
        flight.advance(now: 111.4)
        #expect(flight.holdsWord)
        flight.advance(now: 111.5)
        #expect(!flight.holdsWord)
        #expect(flight.playing?.scene == .landing)
        #expect(isClose(flight.nextDeadline, 113.2))
        flight.advance(now: 113.1)
        #expect(flight.playing != nil)
        flight.advance(now: 113.21)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    @Test func delegationLandsOnlyAfterTheGrace() {
        var flight = tracker(work(.delegation, .reporting))
        flight.update(gone(seq: 5), visible: true, now: 110)
        #expect(flight.playing == playing(.working, .jet, 100))
        #expect(flight.holdsWord)
        #expect(isClose(flight.nextDeadline, 110.3))
        flight.advance(now: 110.2)
        #expect(flight.playing?.scene == .working)
        flight.advance(now: 110.31)
        #expect(flight.playing?.scene == .landing)
        #expect(isClose(flight.playing?.startedAt, 110.3))
        #expect(flight.holdsWord)
        #expect(isClose(flight.nextDeadline, 111.8))
    }

    @Test(arguments: [WaitingInput.Phase.working, .asking])
    func developmentLandsWithoutAnAnswerWhenItIsApplied(phase: WaitingInput.Phase) {
        var flight = tracker(work(.development, phase))
        flight.update(gone(.development, seq: 4), visible: true, now: 110)
        #expect(flight.playing == playing(.landing, .jet, 110))
    }

    /// 개발 취소·삭제로 짝이 풀리면 주제가 끝난 상태여도 결과가 온 것이 아니다.
    @Test func aReleasedDevelopmentPairDoesNotLand() {
        var flight = tracker(work(.development, .working))
        flight.update(gone(.direct, seq: 4), visible: true, now: 110)
        #expect(flight.playing == nil)
        #expect(!flight.holdsWord)
    }

    @Test(arguments: [WaitingInput.Kind.direct, .delegation, .development], [WaitingInput.Kind.direct, .delegation, .development])
    func handingWorkOnKeepsTheAircraft(from: WaitingInput.Kind, to: WaitingInput.Kind) {
        var flight = tracker(work(from, .working))
        flight.update(work(to, .working, key: linerKey), visible: true, now: 110)
        #expect(flight.playing == playing(.working, .jet, 100))
        flight.update(work(to, .asking, key: sstKey), visible: true, now: 120)
        #expect(flight.playing == playing(.asking, .jet, 120))
        flight.update(work(from, .working, key: linerKey), visible: true, now: 130)
        #expect(flight.playing == playing(.working, .jet, 130))
    }

    @Test(arguments: [WaitingInput.Phase.working, .asking])
    func directWorkStoppedBeforeAnAnswerJustDisappears(phase: WaitingInput.Phase) {
        var flight = tracker(work(.direct, phase))
        flight.update(gone(seq: 4), visible: true, now: 110)
        #expect(flight.playing == nil)
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
    }

    @Test(arguments: [WaitingInput.Phase.working, .asking])
    func aSkippedDelegationDisappearsAtOnce(phase: WaitingInput.Phase) {
        var flight = tracker(work(.delegation, phase))
        flight.update(gone(seq: 4), visible: true, now: 110)
        #expect(flight.playing == nil)
    }

    @Test func aStoppedReportDisappearsAfterTheGrace() {
        var flight = tracker(work(.delegation, .reporting))
        flight.update(gone(seq: 4), visible: true, now: 110)
        flight.advance(now: 110.31)
        #expect(flight.playing == nil)
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
    }

    @Test(arguments: [WaitingInput.Kind.direct, .delegation, .development], [WaitingInput.Phase.working, .asking, .reporting])
    func unsettledWorkNeverLands(kind: WaitingInput.Kind, phase: WaitingInput.Phase) {
        var flight = tracker(work(kind, phase))
        flight.update(gone(kind, settled: false, seq: 9), visible: true, now: 110)
        flight.advance(now: 111)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    @Test(arguments: [WaitingInput.Phase.working, .asking])
    func aDirectFailurePlaysOnceAndLeaves(phase: WaitingInput.Phase) {
        var flight = tracker(work(.direct, phase))
        let failed = work(.direct, .failed)
        flight.update(failed, visible: true, now: 110)
        #expect(flight.playing == playing(.failed, .jet, 110))
        #expect(flight.holdsWord)
        #expect(isClose(flight.nextDeadline, 111.9))
        flight.advance(now: 111.91)
        #expect(!flight.holdsWord)
        #expect(flight.playing == playing(.failed, .jet, 110))
        flight.advance(now: 117.4)
        #expect(flight.playing != nil)
        flight.advance(now: 117.5)
        #expect(flight.playing == nil)
        // 오류가 남아 있어도 다시 보이지 않는다.
        flight.update(failed, visible: true, now: 200)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    @Test(arguments: [WaitingInput.Kind.delegation, .development])
    func aDelegatedFailureStaysParkedWhileItLasts(kind: WaitingInput.Kind) {
        var flight = tracker(work(kind, .working))
        flight.update(work(kind, .failed), visible: true, now: 110)
        #expect(flight.playing == playing(.failed, .jet, 110))
        #expect(flight.holdsWord)
        flight.advance(now: 500)
        #expect(flight.playing == playing(.failed, .jet, 110))
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
        // 장면이 이미 끝난 뒤에 닫히면 바로 내린다. 답이 왔어도 착륙은 없다.
        flight.update(gone(seq: 5), visible: true, now: 501)
        #expect(flight.playing == nil)
    }

    @Test(arguments: [WaitingInput.Kind.delegation, .development])
    func aFailureClosedEarlyPlaysToTheEndWithoutLanding(kind: WaitingInput.Kind) {
        var flight = tracker(work(kind, .working))
        flight.update(work(kind, .failed), visible: true, now: 110)
        flight.update(gone(kind, seq: 5), visible: true, now: 111)
        #expect(flight.playing == playing(.failed, .jet, 110))
        #expect(flight.holdsWord)
        flight.advance(now: 111.91)
        #expect(!flight.holdsWord)
        flight.advance(now: 117.4)
        #expect(flight.playing == playing(.failed, .jet, 110))
        flight.advance(now: 117.5)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    /// 맡긴 일의 보고가 오류로 끝나면 실패가 이어지는 것이므로 장면을 다시 시작하지 않는다.
    @Test func aFailedReportOfAFailedDelegationDoesNotReplay() {
        var flight = tracker(work(.delegation, .working))
        flight.update(work(.delegation, .failed), visible: true, now: 110)
        flight.update(work(.direct, .failed), visible: true, now: 113)
        #expect(flight.playing == playing(.failed, .jet, 110))
        flight.advance(now: 117.5)
        #expect(flight.playing == nil)
    }

    // MARK: 처음 열었을 때

    @Test func openingTheListNeverReplaysAnEnding() {
        #expect(tracker(gone(seq: 7)).playing == nil)
        #expect(tracker(gone(.development, seq: 7)).playing == nil)
        let failed = tracker(work(.direct, .failed))
        #expect(failed.playing == nil)
        #expect(!failed.holdsWord)
        #expect(failed.nextDeadline == nil)
    }

    @Test func openingTheListFliesRunningWork() {
        #expect(tracker(work(.direct, .working)).playing == playing(.working, .jet, 100))
        #expect(tracker(work(.delegation, .asking, key: linerKey)).playing == playing(.asking, .liner, 100))
        #expect(tracker(work(.delegation, .reporting, key: sstKey)).playing == playing(.working, .sst, 100))
        #expect(!tracker(work(.development, .working)).holdsWord)
    }

    /// 이미 실패해 있던 맡긴 일은 고장 장면 없이 멈춘 모습이다.
    @Test func openingTheListShowsAnOldDelegatedFailureParked() throws {
        let flight = tracker(work(.delegation, .failed))
        let shown = try #require(flight.playing)
        #expect(shown.scene == .failed)
        #expect(100 - shown.startedAt >= WaitingFlightTiming.failureParked)
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
    }

    // MARK: 보이지 않는 동안

    @Test(arguments: [WaitingInput.Kind.direct, .delegation, .development])
    func workThatEndsOffScreenNeverLands(kind: WaitingInput.Kind) {
        let last = work(kind, kind == .delegation ? .reporting : .working)
        let end = gone(kind, seq: 5)
        var flight = tracker(last)
        flight.update(last, visible: false, now: 109)
        flight.update(end, visible: false, now: 110)
        #expect(flight.playing == nil)
        #expect(!flight.holdsWord)
        flight.update(end, visible: true, now: 110.1)
        flight.advance(now: 110.4)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    @Test func scrollingAwayDuringTheGraceCancelsTheLanding() {
        var flight = tracker(work(.delegation, .reporting))
        flight.update(gone(seq: 5), visible: true, now: 110)
        flight.update(gone(seq: 5), visible: false, now: 110.1)
        flight.advance(now: 110.31)
        #expect(flight.playing == nil)
        flight.update(gone(seq: 5), visible: true, now: 111)
        #expect(flight.playing == nil)
    }

    @Test func aDirectFailureOffScreenShowsNothingLater() {
        var flight = tracker(work(.direct, .working))
        flight.update(work(.direct, .failed), visible: false, now: 110)
        #expect(flight.playing == nil)
        flight.update(work(.direct, .failed), visible: true, now: 111)
        #expect(flight.playing == nil)
        #expect(!flight.holdsWord)
    }

    @Test func aDelegatedFailureOffScreenIsAlreadyParkedWhenSeen() throws {
        var flight = tracker(work(.delegation, .working))
        flight.update(work(.delegation, .failed), visible: false, now: 110)
        flight.update(work(.delegation, .failed), visible: true, now: 111)
        let shown = try #require(flight.playing)
        #expect(shown.scene == .failed)
        #expect(shown.craft == .jet)
        #expect(110 - shown.startedAt >= WaitingFlightTiming.failureParked)
        #expect(!flight.holdsWord)
    }

    @Test func aFailureClosedOffScreenIsGone() {
        var flight = tracker(work(.delegation, .working))
        flight.update(work(.delegation, .failed), visible: true, now: 110)
        flight.update(gone(seq: 5), visible: false, now: 111)
        #expect(flight.playing == nil)
        #expect(!flight.holdsWord)
    }

    @Test func runningWorkFliesOnAcrossScrolling() {
        var flight = tracker(work(.direct, .working))
        flight.update(work(.direct, .working), visible: false, now: 110)
        flight.update(work(.direct, .working), visible: true, now: 120)
        #expect(flight.playing == playing(.working, .jet, 100))
        flight.update(work(.direct, .asking), visible: false, now: 130)
        flight.update(work(.direct, .asking), visible: true, now: 140)
        #expect(flight.playing == playing(.asking, .jet, 130))
    }

    // MARK: 되풀이와 때

    @Test func repeatingTheSameInputChangesNothing() {
        let running: [WaitingInput] = [
            work(.direct, .working), work(.delegation, .asking), work(.delegation, .reporting), work(.development, .working),
        ]
        for input in running {
            var flight = tracker(input)
            let before = flight
            flight.update(input, visible: true, now: 150)
            #expect(flight == before)
        }
        let endings: [(WaitingInput, WaitingInput)] = [
            (work(.direct, .working), gone(seq: 5)),
            (work(.direct, .working), work(.direct, .failed)),
            (work(.delegation, .working), work(.delegation, .failed)),
            (work(.delegation, .reporting), gone(seq: 5)),
        ]
        for (start, end) in endings {
            var flight = tracker(start)
            flight.update(end, visible: true, now: 110)
            let before = flight
            flight.update(end, visible: true, now: 110.2)
            #expect(flight == before)
        }
    }

    @Test func theNextDeadlineIsAlwaysAhead() {
        let endings: [(WaitingInput, WaitingInput)] = [
            (work(.direct, .working), gone(seq: 5)),
            (work(.direct, .working), work(.direct, .failed)),
            (work(.delegation, .working), work(.delegation, .failed)),
            (work(.delegation, .reporting), gone(seq: 5)),
        ]
        for (start, end) in endings {
            for late in stride(from: 0.0, through: 9.0, by: 0.05) {
                var flight = tracker(start)
                flight.update(end, visible: true, now: 110)
                flight.advance(now: 110 + late)
                if let next = flight.nextDeadline { #expect(next > 110 + late) }
            }
        }
    }

    /// 타이머가 한참 늦어도(컴퓨터 잠자기 등) 지난 착륙을 뒤늦게 보이지 않는다.
    @Test func aVeryLateAdvanceDoesNotStartAnOldLanding() {
        var flight = tracker(work(.delegation, .reporting))
        flight.update(gone(seq: 5), visible: true, now: 110)
        flight.advance(now: 200)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    // MARK: 장면 중에 시작한 새 비행

    @Test func newWorkReplacesALandingWithItsOwnAircraft() {
        var flight = tracker(work(.direct, .working))
        flight.update(gone(seq: 5), visible: true, now: 110)
        flight.update(work(.direct, .working, key: linerKey, seq: 5), visible: true, now: 111)
        #expect(flight.playing == playing(.working, .liner, 111))
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
    }

    @Test func newWorkReplacesADirectFailureWithItsOwnAircraft() {
        var flight = tracker(work(.direct, .working))
        flight.update(work(.direct, .failed), visible: true, now: 110)
        flight.update(work(.direct, .working, key: sstKey), visible: true, now: 111)
        #expect(flight.playing == playing(.working, .sst, 111))
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
    }

    // MARK: 이벤트처럼 이어지는 흐름

    @Test func directWorkThenDelegationThenQuestionThenArrivalIsOneFlight() {
        var flight = tracker(work(.direct, .working, key: sstKey, seq: 4))
        flight.update(work(.delegation, .working, key: linerKey, seq: 4), visible: true, now: 105)
        // 맡겼다는 헤드의 답이 끝났다. 결과가 아니다.
        flight.update(work(.delegation, .working, key: linerKey, seq: 5), visible: true, now: 106)
        flight.update(work(.delegation, .asking, key: linerKey, seq: 5), visible: true, now: 110)
        #expect(flight.playing == playing(.asking, .sst, 110))
        flight.update(work(.delegation, .working, key: linerKey, seq: 5), visible: true, now: 120)
        flight.update(work(.delegation, .reporting, key: linerKey, seq: 5), visible: true, now: 130)
        #expect(flight.playing == playing(.working, .sst, 120))
        flight.update(work(.delegation, .reporting, key: linerKey, seq: 7), visible: true, now: 140)
        flight.update(gone(seq: 7), visible: true, now: 140.1)
        flight.advance(now: 140.5)
        #expect(flight.playing?.scene == .landing)
        #expect(flight.playing?.craft == .sst)
    }

    /// 맡겼다는 답만 온 뒤 보고를 멈추면, 그 앞의 답을 결과로 세지 않는다.
    @Test func anAnswerBeforeTheReportIsNotTheResult() {
        var flight = tracker(work(.delegation, .working, seq: 4))
        flight.update(work(.delegation, .working, seq: 5), visible: true, now: 105)
        flight.update(work(.delegation, .reporting, seq: 5), visible: true, now: 110)
        flight.update(gone(seq: 5), visible: true, now: 115)
        flight.advance(now: 116)
        #expect(flight.playing == nil)
    }

    /// 맡긴 뒤 헤드의 답까지 온 일을 건너뛰면 결과가 없으므로 바로 내린다.
    @Test(arguments: [WaitingInput.Phase.working, .asking])
    func aSkippedDelegationDoesNotLandOnTheHandOffAnswer(phase: WaitingInput.Phase) {
        var flight = tracker(work(.delegation, phase, seq: 4), work(.delegation, phase, seq: 5))
        flight.update(gone(seq: 5), visible: true, now: 110)
        #expect(flight.playing == nil)
        #expect(flight.nextDeadline == nil)
    }

    /// 맡은 직원이 먼저 끝나 정리를 기다리는 동안 맡겼다는 답이 오고, 이어진 보고를 멈추면 결과가 아니다.
    @Test(arguments: [true, false]) func aStoppedReportAfterTheHandOffAnswerDoesNotLand(stopped: Bool) {
        var flight = tracker(work(.delegation, .working, seq: 4), work(.delegation, .reporting, seq: 4))
        flight.update(work(.delegation, .reporting, seq: 5), visible: true, now: 105)
        var last = gone(seq: stopped ? 5 : 7)
        last.endedWithAnswer = !stopped
        flight.update(last, visible: true, now: 110)
        flight.advance(now: 111)
        #expect(flight.playing?.scene == (stopped ? nil : .landing))
    }

    /// 둘 중 하나가 실패하고 그 보고가 먼저 끝나도 실패 장면을 마친 뒤 남은 일로 돌아간다.
    @Test func aFailureAmongTwoDelegationsPlaysToTheEnd() {
        var flight = tracker(work(.delegation, .working))
        flight.update(work(.delegation, .failed), visible: true, now: 110)
        for now in [111, 113] {
            flight.update(work(.delegation, .working, seq: 5), visible: true, now: TimeInterval(now))
            #expect(flight.playing == playing(.failed, .jet, 110))
        }
        #expect(!flight.holdsWord)
        flight.advance(now: 117.5)
        #expect(flight.playing == playing(.working, .jet, 117.5))
        #expect(flight.nextDeadline == nil)
        // 장면이 도는 중에 남은 일까지 닫히면 장면만 마치고 내린다.
        flight = tracker(work(.delegation, .working))
        flight.update(work(.delegation, .failed), visible: true, now: 110)
        flight.update(work(.delegation, .reporting, seq: 5), visible: true, now: 111)
        flight.update(gone(seq: 6), visible: true, now: 113)
        #expect(flight.playing == playing(.failed, .jet, 110))
        flight.advance(now: 117.5)
        #expect(flight.playing == nil && flight.nextDeadline == nil)
        // 내 답이 필요해지면 기다리지 않는다.
        flight = tracker(work(.delegation, .working))
        flight.update(work(.delegation, .failed), visible: true, now: 110)
        flight.update(work(.delegation, .asking, seq: 5), visible: true, now: 111)
        #expect(flight.playing == playing(.asking, .jet, 111))
    }

    @Test func twoDelegationsKeepOneAircraftUntilBothFinish() {
        var flight = tracker(work(.delegation, .working, key: jetKey, seq: 4))
        // 먼저 맡긴 일이 끝나 목록에서 빠지면 key가 다음 위임으로 바뀐다.
        flight.update(work(.delegation, .working, key: linerKey, seq: 5), visible: true, now: 120)
        #expect(flight.playing == playing(.working, .jet, 100))
        flight.update(work(.delegation, .reporting, key: linerKey, seq: 5), visible: true, now: 130)
        flight.update(gone(seq: 6), visible: true, now: 140)
        flight.advance(now: 140.31)
        #expect(flight.playing?.scene == .landing)
        #expect(flight.playing?.craft == .jet)
    }

    @Test func aRestartGapInsideTheGraceIsInvisible() {
        let reporting = work(.delegation, .reporting)
        var flight = tracker(reporting)
        flight.update(gone(seq: 4), visible: true, now: 110)
        flight.update(reporting, visible: true, now: 110.2)
        #expect(flight.playing == playing(.working, .jet, 100))
        #expect(!flight.holdsWord)
        #expect(flight.nextDeadline == nil)
        flight.advance(now: 111)
        // 돌아온 뒤의 결과는 평소처럼 착륙한다.
        flight.update(gone(seq: 5), visible: true, now: 120)
        flight.advance(now: 120.31)
        #expect(flight.playing?.scene == .landing)
    }

    /// 화면 밖에서 잠깐 사라졌다 돌아와도 처음 정한 비행기를 쓴다.
    @Test func aRestartGapOffScreenKeepsTheAircraft() {
        var flight = tracker(work(.direct, .working, key: sstKey), work(.delegation, .reporting, key: linerKey))
        flight.update(gone(seq: 4), visible: false, now: 110)
        flight.update(work(.delegation, .reporting, key: linerKey), visible: true, now: 110.2)
        #expect(flight.playing == playing(.working, .sst, 110.2))
    }

    /// `advance`가 불리지 않았어도 유예가 지났으면 끝난 비행이고, 돌아온 일은 새 비행이다.
    @Test func aRestartGapOutsideTheGraceIsANewFlight() {
        let reporting = work(.delegation, .reporting)
        var flight = tracker(reporting)
        flight.update(gone(seq: 4), visible: true, now: 110)
        flight.update(reporting, visible: true, now: 110.4)
        #expect(flight.playing == playing(.working, .jet, 110.4))
        #expect(!flight.holdsWord)
    }
}

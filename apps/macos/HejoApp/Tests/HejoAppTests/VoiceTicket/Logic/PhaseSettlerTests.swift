import Foundation
import Testing
@testable import HejoApp

private let grace = WaitingFlightTiming.reappearGrace
private let approval = TicketPhase.asking(question: false)
private let question = TicketPhase.asking(question: true)

@Suite struct PhaseSettlerTests {
    /// 100초에 위임 `a`를 처음 받은 상태.
    private func started(_ phase: TicketPhase) -> PhaseSettler {
        var settler = PhaseSettler()
        settler.update(["a": phase], now: 100)
        return settler
    }

    @Test(arguments: [TicketPhase.working, approval, question, .arrived, .failed, .stopped])
    func theFirstValueIsUsedAtOnce(phase: TicketPhase) {
        let settler = started(phase)
        #expect(settler.settled == ["a": phase])
        #expect(settler.nextDeadline == nil)
    }

    @Test(arguments: [TicketPhase.working, approval])
    func aNewDelegationIsUsedAtOnceEvenAfterAnEmptyStart(phase: TicketPhase) {
        var settler = PhaseSettler()
        settler.update([:], now: 100)
        settler.update(["a": phase], now: 101)
        settler.update(["a": phase, "b": approval], now: 102)
        #expect(settler.settled == ["a": phase, "b": approval])
        #expect(settler.nextDeadline == nil)
    }

    @Test(arguments: [
        (TicketPhase.working, TicketPhase.arrived), (.working, .failed), (.working, .stopped),
        (approval, .working), (approval, .failed), (.arrived, .working),
    ])
    func otherChangesAreImmediate(from: TicketPhase, to: TicketPhase) {
        var settler = started(from)
        settler.update(["a": to], now: 101)
        #expect(settler.settled == ["a": to])
        #expect(settler.nextDeadline == nil)
    }

    @Test(arguments: [
        (TicketPhase.arrived, nil), (approval, nil), (.working, approval), (.working, question),
        (approval, question), (question, approval),
    ] as [(TicketPhase, TicketPhase?)])
    func vanishingAndAskingWaitForTheGrace(from: TicketPhase, to: TicketPhase?) {
        var settler = started(from)
        settler.update(to.map { ["a": $0] } ?? [:], now: 101)
        #expect(settler.settled["a"] == from)
        #expect(settler.nextDeadline == 101 + grace)
        settler.advance(now: 101.2)
        #expect(settler.settled["a"] == from)
        settler.advance(now: 101 + grace)
        #expect(settler.settled["a"] == to)
        #expect(settler.nextDeadline == nil)
    }

    @Test(arguments: [(TicketPhase.arrived, nil), (.working, approval)] as [(TicketPhase, TicketPhase?)])
    func returningWithinTheGraceChangesNothing(from: TicketPhase, detour: TicketPhase?) {
        var settler = started(from)
        settler.update(detour.map { ["a": $0] } ?? [:], now: 101)
        settler.update(["a": from], now: 101.2)
        #expect(settler.nextDeadline == nil)
        settler.advance(now: 105)
        #expect(settler.settled == ["a": from])
    }

    @Test func repeatingTheSameTargetKeepsTheDeadline() {
        var settler = started(.arrived)
        settler.update([:], now: 101)
        settler.update([:], now: 101.2)
        #expect(settler.nextDeadline == 101 + grace)
    }

    @Test(arguments: [(nil, approval), (approval, nil), (approval, question)] as [(TicketPhase?, TicketPhase?)])
    func aNewWaitingTargetStartsTheGraceAgain(first: TicketPhase?, second: TicketPhase?) {
        var settler = started(.working)
        settler.update(first.map { ["a": $0] } ?? [:], now: 101)
        settler.update(second.map { ["a": $0] } ?? [:], now: 101.2)
        #expect(settler.nextDeadline == 101.2 + grace)
        settler.advance(now: 101.4)
        #expect(settler.settled["a"] == .working)
        settler.advance(now: 101.2 + grace)
        #expect(settler.settled["a"] == second)
    }

    @Test(arguments: [nil, approval] as [TicketPhase?])
    func anImmediateChangeReplacesTheWaitingOne(waiting: TicketPhase?) {
        var settler = started(.working)
        settler.update(waiting.map { ["a": $0] } ?? [:], now: 101)
        settler.update(["a": .arrived], now: 101.1)
        #expect(settler.settled == ["a": .arrived])
        #expect(settler.nextDeadline == nil)
    }

    /// 한 번 나왔던 위임은 접힌 뒤 돌아와도 처음 보는 위임이 아니다.
    @Test func aReturningDelegationWaitsOnlyToAsk() {
        var settler = started(.arrived)
        settler.update([:], now: 101)
        settler.advance(now: 102)
        #expect(settler.settled.isEmpty)
        var asking = settler
        asking.update(["a": approval], now: 103)
        #expect(asking.settled.isEmpty)
        #expect(asking.nextDeadline == 103 + grace)
        settler.update(["a": .arrived], now: 103)
        #expect(settler.settled == ["a": .arrived])
    }

    @Test func aLateUpdateFirstAppliesWhatAlreadyHeld() {
        var settler = started(.working)
        settler.update(["a": approval], now: 101)
        settler.update([:], now: 110)
        #expect(settler.settled == ["a": approval])
        #expect(settler.nextDeadline == 110 + grace)
    }

    @Test func eachDelegationIsCountedSeparately() {
        var settler = PhaseSettler()
        settler.update(["a": .arrived, "b": .working, "c": .working], now: 100)
        settler.update(["b": .working, "c": .working], now: 101)
        settler.update(["b": approval, "c": .failed], now: 101.2)
        #expect(settler.settled == ["a": .arrived, "b": .working, "c": .failed])
        #expect(settler.nextDeadline == 101 + grace)
        settler.advance(now: 101 + grace)
        #expect(settler.settled == ["b": .working, "c": .failed])
        #expect(settler.nextDeadline == 101.2 + grace)
        settler.advance(now: 101.2 + grace)
        #expect(settler.settled == ["b": approval, "c": .failed])
        #expect(settler.nextDeadline == nil)
    }
}

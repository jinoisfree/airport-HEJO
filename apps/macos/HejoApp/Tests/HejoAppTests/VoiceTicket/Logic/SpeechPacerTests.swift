import Foundation
import Testing
@testable import HejoApp

@Suite struct SpeechPacerTests {
    /// 100초에 "가"를 처음 보인 상태.
    private func started() -> SpeechPacer {
        var pacer = SpeechPacer()
        pacer.update("가", key: "k", now: 100)
        return pacer
    }

    @Test func theFirstWordsShowAtOnce() {
        let pacer = started()
        #expect(pacer.shown == "가")
        #expect(pacer.nextDeadline == nil)
    }

    @Test func onlyTheLastWordsFollowAfterTheHold() {
        var pacer = started()
        pacer.update("나", key: "k", now: 100.4)
        pacer.update("다", key: "k", now: 101)
        #expect(pacer.shown == "가")
        #expect(pacer.nextDeadline == 101.5)
        pacer.advance(now: 101.4)
        #expect(pacer.shown == "가")
        pacer.advance(now: 101.5)
        #expect(pacer.shown == "다")
        #expect(pacer.nextDeadline == nil)
    }

    @Test func newWordsHoldFromWhenTheyWereShown() {
        var pacer = started()
        pacer.update("나", key: "k", now: 101)
        // 줄이 안 보이는 동안 예약이 늦게 불렸다.
        pacer.advance(now: 110)
        #expect(pacer.shown == "나")
        pacer.update("다", key: "k", now: 110.5)
        #expect(pacer.shown == "나")
        #expect(pacer.nextDeadline == 111.5)
    }

    @Test func wordsShownLongEnoughChangeAtOnce() {
        var pacer = started()
        pacer.update("나", key: "k", now: 101.5)
        #expect(pacer.shown == "나")
        #expect(pacer.nextDeadline == nil)
    }

    @Test func overdueWaitingWordsAreSkippedForNewerOnes() {
        var pacer = started()
        pacer.update("나", key: "k", now: 101)
        pacer.update("다", key: "k", now: 105)
        #expect(pacer.shown == "다")
        #expect(pacer.nextDeadline == nil)
    }

    @Test func returningToTheShownWordsCancelsTheChange() {
        var pacer = started()
        pacer.update("나", key: "k", now: 100.5)
        pacer.update("가", key: "k", now: 101)
        #expect(pacer.nextDeadline == nil)
        pacer.advance(now: 105)
        #expect(pacer.shown == "가")
    }

    @Test func repeatingTheSameWordsDoesNotExtendTheHold() {
        var pacer = started()
        pacer.update("가", key: "k", now: 101)
        pacer.update("나", key: "k", now: 101.2)
        #expect(pacer.nextDeadline == 101.5)
    }

    @Test func aNewKeyReplacesAtOnceAndDropsTheWaitingWords() {
        var pacer = started()
        pacer.update("나", key: "k", now: 100.2)
        pacer.update("다", key: "k2", now: 100.4)
        #expect(pacer.shown == "다")
        #expect(pacer.nextDeadline == nil)
        pacer.update("라", key: "k2", now: 100.5)
        #expect(pacer.shown == "다")
        #expect(pacer.nextDeadline == 100.4 + SpeechPacer.hold)
    }
}

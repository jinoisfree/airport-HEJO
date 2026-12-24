import Foundation
import HejoCore
import Testing
@testable import HejoApp

private func entry(_ delivery: String? = "dlv_1", _ state: WaitingState = .working) -> WaitingOn {
    WaitingOn(delegationID: "hdg_\(delivery ?? "old")", profile: "bob", topicID: "top_bob", state: state, deliveryID: delivery)
}

/// `number`번째로 시작한 활동. 이름은 `t<번호>`다.
private func step(_ number: Int, _ state: ActivityState = .running, kind: ActivityKind = .tool) -> Activity {
    Activity(
        id: "act_\(number)", kind: kind, name: "t\(number)", label: "", state: state,
        startedAt: String(format: "2026-01-01T00:%02d:%02dZ", number / 60, number % 60))
}

private func reply(
    _ activities: [Activity], delivery: String? = "dlv_1", state: MessageState = .streaming, truncated: Bool = false
) -> Message {
    Message(
        id: "msg_\(delivery ?? "")", topicID: "top_bob", seq: 2, authorKind: .agent, authorProfile: "bob", deliveryID: delivery,
        text: "", state: state, createdAt: "2026-01-01T00:00:00Z", activities: activities, activitiesTruncated: truncated)
}

private func event(_ activity: Activity, delivery: String = "dlv_1") -> MessageActivityData {
    MessageActivityData(topicID: "top_bob", messageID: "msg_\(delivery)", deliveryID: delivery, authorProfile: "bob", activity: activity)
}

@Suite struct DelegationActivityLedgerTests {
    private func watching(_ entries: WaitingOn...) -> DelegationActivityLedger {
        var ledger = DelegationActivityLedger()
        _ = ledger.watch(entries)
        return ledger
    }

    private func current(_ ledger: DelegationActivityLedger, _ delivery: String = "dlv_1") -> String? {
        ledger.activity(deliveryID: delivery)?.name
    }

    // MARK: 지켜보기

    @Test func onlyWorkingEntriesWithADeliveryAreReadOnce() {
        var ledger = DelegationActivityLedger()
        let entries = [entry("dlv_1"), entry(nil), entry("dlv_2", .reporting), entry("dlv_3", .failed)]
        #expect(ledger.watch(entries) == [entry("dlv_1")])
        #expect(ledger.watch(entries) == [])
        #expect(ledger.watch(entries + [entry("dlv_4")]) == [entry("dlv_4")])
        // 옛 이벤트가 재생되어 작업 중으로 돌아가면 그때 읽는다.
        #expect(ledger.watch([entry("dlv_2")]) == [entry("dlv_2")])
        #expect(ledger.activity(deliveryID: nil) == nil)
    }

    @Test func aDroppedDeliveryIsForgottenAndReadAgainWhenItReturns() {
        var ledger = watching(entry("dlv_1"), entry("dlv_2"))
        ledger.apply(event(step(1)))
        ledger.apply(event(step(2), delivery: "dlv_2"))
        #expect(ledger.watch([entry("dlv_2")]) == [])
        #expect(current(ledger) == nil)
        #expect(current(ledger, "dlv_2") == "t2")
        ledger.apply(event(step(3)))
        #expect(ledger.watch([entry("dlv_1"), entry("dlv_2")]) == [entry("dlv_1")])
        #expect(current(ledger) == nil)
    }

    @Test func resetForgetsEverything() {
        var ledger = watching(entry())
        ledger.apply(event(step(1)))
        ledger.reset()
        #expect(ledger == DelegationActivityLedger())
        #expect(ledger.watch([entry()]) == [entry()])
    }

    @Test func otherDeliveriesOfTheSameMemberAreIgnored() {
        var ledger = watching(entry("dlv_1"), entry("dlv_2"))
        ledger.apply(event(step(1)))
        ledger.seed(reply([step(2)], delivery: "dlv_2"))
        ledger.apply(event(step(3), delivery: "dlv_9"))
        ledger.seed(reply([step(4)], delivery: "dlv_9"))
        ledger.seed(reply([step(5)], delivery: nil))
        #expect(current(ledger) == "t1")
        #expect(current(ledger, "dlv_2") == "t2")
        #expect(current(ledger, "dlv_9") == nil)
    }

    // MARK: 지금 단계

    @Test func theLatestRunningStepWinsAndThinkingIsNotAStep() {
        var ledger = watching(entry())
        ledger.seed(reply([step(1), step(2), step(3, .done), step(4, kind: .thinking)]))
        #expect(current(ledger) == "t2")
        ledger.apply(event(step(2, .failed)))
        #expect(current(ledger) == "t1")
        ledger.apply(event(step(1, .done)))
        #expect(current(ledger) == nil)
    }

    // MARK: 읽기와 이벤트의 순서

    /// 읽지 못해 `seed`가 오지 않아도 이벤트만으로 단계를 안다.
    @Test func eventsAloneAreEnoughWhenReadingFails() {
        var ledger = watching(entry())
        #expect(current(ledger) == nil)
        ledger.apply(event(step(1)))
        #expect(current(ledger) == "t1")
    }

    @Test func eventsThatCameWhileReadingStayTheLatest() {
        var ledger = watching(entry())
        ledger.apply(event(step(3)))
        ledger.seed(reply([step(1), step(2)]))
        #expect(current(ledger) == "t3")
        ledger.apply(event(step(3, .done)))
        #expect(current(ledger) == "t2")
    }

    @Test func aFinishedStepNeverRunsAgain() {
        var ledger = watching(entry())
        ledger.apply(event(step(1, .done)))
        ledger.seed(reply([step(1)]))
        #expect(current(ledger) == nil)
        ledger.apply(event(step(1)))
        #expect(current(ledger) == nil)
    }

    /// 연결이 끊긴 동안 놓친 끝과 시작을 다시 읽은 답이 채운다.
    @Test func readingAgainCatchesUp() {
        var ledger = watching(entry())
        ledger.apply(event(step(1)))
        ledger.seed(reply([step(1, .done), step(2)]))
        #expect(current(ledger) == "t2")
        ledger.apply(event(step(2, .done)))
        #expect(current(ledger) == nil)
    }

    // MARK: 끝난 답

    @Test(arguments: [MessageState.completed, .failed, .cancelled])
    func nothingRunsAfterTheReplyEnded(state: MessageState) {
        var ledger = watching(entry())
        ledger.apply(event(step(1)))
        ledger.seed(reply([step(1), step(2)], state: state))
        #expect(current(ledger) == nil)
        ledger.seed(reply([step(1), step(2)]))
        ledger.apply(event(step(3)))
        #expect(current(ledger) == nil)
    }

    // MARK: 최대 50개

    @Test func onlyTheNewestFiftyAreKeptLikeTheChat() {
        let limit = ContractConstants.activitiesMax
        var ledger = watching(entry())
        ledger.apply(event(step(0)))
        for number in 1..<limit { ledger.apply(event(step(number, .done))) }
        #expect(current(ledger) == "t0")
        ledger.apply(event(step(limit, .done)))
        #expect(current(ledger) == nil)
    }

    @Test func stepsTheServerDroppedDoNotComeBackAsTheLatest() {
        let limit = ContractConstants.activitiesMax
        var ledger = watching(entry())
        ledger.apply(event(step(1)))
        ledger.apply(event(step(limit + 11)))
        ledger.seed(reply((11...(limit + 10)).map { step($0, .done) }, truncated: true))
        #expect(current(ledger) == "t\(limit + 11)")
        ledger.apply(event(step(limit + 11, .done)))
        #expect(current(ledger) == nil)
    }
}

import Foundation
import HejoCore
import Observation

/// 고른 주제에서 헤드가 맡긴 일의 상태와 단계. 판정과 거르기는 `VoiceTicket/Logic`이 하고, 여기서는 값을 넣고 때맞춰 부르기만 한다.
/// 메모리에만 있고 주제나 연결이 바뀌면 새로 시작한다.
@MainActor
@Observable
final class DelegationTickets {
    private var settler = PhaseSettler()
    private var ledger = DelegationActivityLedger()
    /// 위임 id마다 맡은 직원의 전달 번호.
    private var deliveries: [String: String] = [:]
    @ObservationIgnored private var topicID: String?
    @ObservationIgnored private var entries: [WaitingOn] = []
    @ObservationIgnored private var wake: Task<Void, Never>?
    /// 지금 시각. 시험이 바꿔 넣는다.
    @ObservationIgnored var clock: () -> TimeInterval = { Date.timeIntervalSinceReferenceDate }

    /// 이 위임이 탑승권으로 보이는가. 단계가 바뀌어도 다시 계산되지 않는다.
    func isOpen(_ delegationID: String) -> Bool { settler.settled[delegationID] != nil }

    func holder(_ link: DelegationLink) -> TicketHolder {
        TicketHolder(link: link, phase: settler.settled[link.id], activity: ledger.activity(deliveryID: deliveries[link.id]))
    }

    /// 고른 주제의 값을 맞춘다. 주제 내용을 아직 모르면(`waitingOn`이 `nil`) 전의 값을 그대로 둔다.
    /// 돌려주는 항목은 맡은 주제의 최근 답을 새로 읽어야 한다.
    func sync(topicID: String?, waitingOn: [WaitingOn]?, pending: [Pending]) -> [WaitingOn] {
        if topicID != self.topicID { reset() }
        self.topicID = topicID
        guard topicID != nil, let waitingOn else { return [] }
        entries = waitingOn
        let phases = waitingOn.compactMap { entry in
            TicketRules.phase(entry: entry, pending: pending).map { (entry.delegationID, $0) }
        }
        let now = clock()
        settle(now: now) { $0.update(Dictionary(phases) { first, _ in first }, now: now) }
        let ids = Dictionary(waitingOn.compactMap { entry in entry.deliveryID.map { (entry.delegationID, $0) } }) { first, _ in first }
        if ids != deliveries { deliveries = ids }
        return record { $0.watch(waitingOn) }
    }

    /// 이벤트를 놓쳤을 수 있을 때 다시 읽을 항목.
    var watched: [WaitingOn] { entries.filter { $0.deliveryID != nil && $0.state == .working } }

    func seed(_ message: Message) { record { $0.seed(message) } }

    func apply(_ data: MessageActivityData) { record { $0.apply(data) } }

    func reset() {
        wake?.cancel()
        wake = nil
        topicID = nil
        entries = []
        if !deliveries.isEmpty { deliveries = [:] }
        if settler != PhaseSettler() { settler = PhaseSettler() }
        record { $0.reset() }
    }

    /// 다른 직원의 활동도 여기로 오므로, 바뀐 것이 있을 때만 써서 채팅을 다시 그리지 않는다.
    @discardableResult
    private func record<Result>(_ change: (inout DelegationActivityLedger) -> Result) -> Result {
        var next = ledger
        let result = change(&next)
        if next != ledger { ledger = next }
        return result
    }

    private func settle(now: TimeInterval, _ change: (inout PhaseSettler) -> Void) {
        var next = settler
        change(&next)
        if next != settler { settler = next }
        wake?.cancel()
        wake = nil
        guard let deadline = next.nextDeadline else { return }
        // 아래 한도는 때가 막 지난 전환이 쉬지 않고 도는 것을 막는다.
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.01, deadline - now)))
            guard !Task.isCancelled, let self else { return }
            let now = self.clock()
            self.settle(now: now) { $0.advance(now: now) }
        }
    }
}

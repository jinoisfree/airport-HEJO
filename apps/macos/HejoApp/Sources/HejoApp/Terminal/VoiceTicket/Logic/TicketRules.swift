import HejoCore

/// 위임 하나의 상태와, 여러 명일 때 탑승권 앞자리에 나올 직원을 정한다.
enum TicketRules {
    /// `entry`는 원래 주제의 `waiting_on`에서 위임 id가 같은 항목, `pending`은 앱이 아는 모든 대기 항목이다.
    static func phase(entry: WaitingOn?, pending: [Pending]) -> TicketPhase? {
        guard let entry else { return nil }
        if entry.state == .failed { return .failed }
        if let deliveryID = entry.deliveryID, let first = pending.first(where: { $0.deliveryID == deliveryID }) {
            return .asking(question: first.kind == .question)
        }
        guard entry.state == .reporting else { return .working }
        return entry.stopped ? .stopped : .arrived
    }

    /// 앞자리에 나올 직원의 자리. 모두 작업 중일 때만 `turn`(3초 단위 번호)마다 돌아간다. 보일 상태가 없으면 `nil`.
    static func front(_ holders: [TicketHolder], turn: Int) -> Int? {
        let open = holders.indices.filter { holders[$0].phase != nil }
        guard let top = open.map({ priority(holders[$0].phase) }).max() else { return nil }
        if top == 0 { return open[(turn % open.count + open.count) % open.count] }
        return open.first { priority(holders[$0].phase) == top }
    }

    private static func priority(_ phase: TicketPhase?) -> Int {
        switch phase {
        case .asking: 4
        case .failed: 3
        case .arrived: 2
        case .stopped: 1
        case .working, nil: 0
        }
    }
}

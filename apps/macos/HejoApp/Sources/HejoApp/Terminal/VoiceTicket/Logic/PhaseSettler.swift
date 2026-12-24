import Foundation

/// 잠깐 사라졌다 돌아오는 상태를 거른다. 열쇠는 위임 id다.
struct PhaseSettler: Equatable {
    private struct Change: Equatable {
        /// `nil`이면 사라지는 것이다.
        let target: TicketPhase?
        let deadline: TimeInterval
    }

    private(set) var settled: [String: TicketPhase] = [:]
    /// 다음에 `advance`를 불러야 하는 때. 기다리는 변화가 없으면 `nil`.
    var nextDeadline: TimeInterval? { changes.values.map(\.deadline).min() }

    private var changes: [String: Change] = [:]
    /// 한 번이라도 나온 위임. 여기 없는 위임의 값은 처음 받은 값이다.
    private var known: Set<String> = []

    /// 위임마다 처음 받은 값은 바로 쓴다. 그 뒤 없어지거나 `asking`으로 바뀌는 것만 `WaitingFlightTiming.reappearGrace` 뒤에 반영한다.
    mutating func update(_ phases: [String: TicketPhase], now: TimeInterval) {
        advance(now: now)
        for id in known.union(phases.keys) {
            let target = phases[id]
            let first = known.insert(id).inserted
            if first || target == settled[id] || !Self.waits(target) {
                changes[id] = nil
                settled[id] = target
            } else if changes[id]?.target != target || changes[id] == nil {
                changes[id] = Change(target: target, deadline: now + WaitingFlightTiming.reappearGrace)
            }
        }
    }

    mutating func advance(now: TimeInterval) {
        for (id, change) in changes where change.deadline <= now {
            changes[id] = nil
            settled[id] = change.target
        }
    }

    private static func waits(_ target: TicketPhase?) -> Bool {
        switch target {
        case nil, .asking: true
        case .working, .arrived, .failed, .stopped: false
        }
    }
}

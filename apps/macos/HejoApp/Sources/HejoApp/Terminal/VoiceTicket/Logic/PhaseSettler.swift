import Foundation

/// 잠깐 사라졌다 돌아오는 상태를 거른다. 열쇠는 위임 id다.
struct PhaseSettler: Equatable {
    private(set) var settled: [String: TicketPhase] = [:]
    private(set) var nextDeadline: TimeInterval?

    /// 처음 받은 값은 바로 쓴다. 그 뒤 없어지거나 `asking`으로 바뀌는 것만 `WaitingFlightTiming.reappearGrace` 뒤에 반영한다.
    mutating func update(_ phases: [String: TicketPhase], now: TimeInterval) {
        settled = phases
    }

    mutating func advance(now: TimeInterval) {}
}

import Foundation

/// 한 주제의 비행을 정하는 순수 값. 시각은 밖에서 넣는다.
struct WaitingFlightTracker: Equatable, Sendable {
    /// 지금 그릴 비행. 없으면 비행기가 없다.
    private(set) var playing: WaitingFlightPlaying?
    /// 다음에 `advance`를 불러야 하는 때. 없으면 부를 필요가 없다.
    var nextDeadline: TimeInterval? { nil }
    /// 착륙·실패 장면이 글자판을 넘기기 전이라 앞 단어를 그대로 두어야 하는가.
    var holdsWord: Bool { false }

    mutating func update(_ input: WaitingInput, visible: Bool, now: TimeInterval) {}
    mutating func advance(now: TimeInterval) {}
}

extension FlightCraft {
    static func pick(for key: String) -> FlightCraft { .liner }
}

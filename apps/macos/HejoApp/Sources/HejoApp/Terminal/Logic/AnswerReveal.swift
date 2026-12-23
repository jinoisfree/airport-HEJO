import Foundation

enum AnswerRevealPhase: Equatable, Sendable {
    case streaming, completed
    /// 실패·중단.
    case stopped
}

struct AnswerReveal: Equatable, Sendable {
    /// 새 글자가 선명해지는 시간(초).
    static let fade: Double = 0.52

    init(shown: Int, now: TimeInterval) {}
    mutating func advance(to now: TimeInterval, total: Int, phase: AnswerRevealPhase) {}
    func frame(at now: TimeInterval) -> RevealFrame { .all }
    func isIdle(at now: TimeInterval, total: Int) -> Bool { true }
}

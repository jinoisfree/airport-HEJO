import Foundation

@MainActor final class AnswerRevealTracker {
    func begin(_ ids: Set<String>) {}
    func isRevealing(_ id: String) -> Bool { false }
    func frame(_ id: String, total: Int, phase: AnswerRevealPhase, reduceMotion: Bool, now: TimeInterval) -> RevealFrame { .all }
}

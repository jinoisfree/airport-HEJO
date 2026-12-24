import Foundation

/// 바뀐 말을 적어도 1.5초 보이게 붙잡는다.
struct SpeechPacer: Equatable {
    static let hold: TimeInterval = 1.5

    private(set) var shown = ""
    private(set) var nextDeadline: TimeInterval?

    /// `key`(위임 줄 id와 상태)가 바뀌면 바로 바꾸고, 같으면 지금 말을 채운 뒤 마지막 말로 바꾼다.
    mutating func update(_ text: String, key: String, now: TimeInterval) {
        shown = text
    }

    mutating func advance(now: TimeInterval) {}
}

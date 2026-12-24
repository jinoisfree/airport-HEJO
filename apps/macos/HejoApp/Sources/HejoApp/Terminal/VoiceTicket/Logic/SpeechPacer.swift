import Foundation

/// 바뀐 말을 적어도 1.5초 보이게 붙잡는다.
struct SpeechPacer: Equatable {
    static let hold: TimeInterval = 1.5

    private(set) var shown = ""
    /// 다음에 `advance`를 불러야 하는 때. 기다리는 말이 없으면 `nil`.
    var nextDeadline: TimeInterval? { waiting == nil ? nil : heldUntil }

    private var key: String?
    /// 지금 말이 1.5초를 채우는 때.
    private var heldUntil: TimeInterval = 0
    /// 그 뒤에 보일 마지막 말.
    private var waiting: String?

    /// `key`(위임 줄 id와 상태)가 바뀌면 바로 바꾸고, 같으면 지금 말을 채운 뒤 마지막 말로 바꾼다.
    mutating func update(_ text: String, key: String, now: TimeInterval) {
        if key != self.key {
            self.key = key
            show(text, now: now)
        } else if text == shown {
            waiting = nil
        } else if now >= heldUntil {
            show(text, now: now)
        } else {
            waiting = text
        }
    }

    mutating func advance(now: TimeInterval) {
        guard let waiting, now >= heldUntil else { return }
        show(waiting, now: now)
    }

    /// 늦게 불려도 실제로 보인 때부터 센다.
    private mutating func show(_ text: String, now: TimeInterval) {
        shown = text
        waiting = nil
        heldUntil = now + Self.hold
    }
}

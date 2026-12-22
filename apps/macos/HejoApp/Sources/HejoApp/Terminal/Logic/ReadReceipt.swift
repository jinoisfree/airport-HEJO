// 내 글 아래 '읽음' 표시의 판정과 글자. 순수 함수라 시험한다. 읽었는지는 읽음 장부(`ReadReceiptLedger.isRead`)만 본다.
import Foundation

enum ReadReceipt {
    static let label = "읽음"
    static let separator = " · "
    /// 서서히 나타나는 시간.
    static let fadeDuration: Double = 0.3

    /// 장부에 기록이 없는 글(`nil`)은 이번 실행 전에 주고받은 지난 글이므로 읽음이다.
    static func isRead(_ recorded: Bool?) -> Bool { recorded ?? true }

    /// 읽음 글자. 앞에 "○○에게 전달됨"이 있으면 같은 줄에 잇는다.
    static func suffix(delivered: String?) -> String { delivered == nil ? label : separator + label }

    /// 말풍선 아래 줄에 보이는 글 전체. 보일 것이 없으면 `nil`.
    static func text(delivered: String?, recorded: Bool?) -> String? {
        guard isRead(recorded) else { return delivered }
        return (delivered ?? "") + suffix(delivered: delivered)
    }

    /// 서서히 나타나게 할까: 화면에 있는 동안 읽지 않음에서 읽음으로 바뀔 때만. `previous`가 `nil`이면 처음 그리는 것이다.
    static func fadesIn(previous: Bool?, current: Bool, reduceMotion: Bool) -> Bool {
        previous == false && current && !reduceMotion
    }
}

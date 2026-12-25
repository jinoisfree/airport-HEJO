// `평일 아침 9시에 일정을 정리해 줘`에서 일정을 읽는다.
import Foundation

struct ScheduleSentence: Equatable {
    /// 읽은 일정을 `base`에 덧쓴 값.
    var rule: ScheduleRuleDraft
    /// 일정을 뺀 할 일.
    var rest: String
    /// 일정을 하나라도 읽었다.
    var found = false
    /// 두 가지로 읽히거나 나타낼 수 없다. 추측하지 않고 고르게 한다. 이때 `rule`은 `base` 그대로다.
    var ambiguous = false

    static func read(_ text: String, base: ScheduleRuleDraft, now: Date, zone: TimeZone = .current) -> ScheduleSentence {
        ScheduleSentence(rule: base, rest: text)
    }

    /// 할 일에서 지은 짧은 이름(18자까지).
    static func title(_ ask: String) -> String { String(ask.prefix(18)) }
}

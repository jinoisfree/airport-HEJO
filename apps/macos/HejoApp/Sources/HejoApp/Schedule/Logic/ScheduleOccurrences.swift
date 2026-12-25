// 일정이 실제로 도는 시각. 안내판·주간·`첫 실행`이 쓴다.
import Foundation

enum ScheduleOccurrences {
    /// `from` 뒤, `to` 이전의 실행 시각(이른 것부터). 계산할 수 없는 식이면 `nil`이다. 짐작한 시각을 주지 않는다.
    /// `anchor`는 간격 예약의 기준이 되는 다음 실행 시각이다. `limit`을 넘으면 앞에서부터 자른다.
    static func between(
        _ rule: ScheduleRuleDraft, from: Date, to: Date, anchor: Date? = nil, zone: TimeZone = .current, limit: Int = 2000
    ) -> [Date]? { nil }

    /// `after` 뒤의 실행 시각 `count`개.
    static func next(
        _ rule: ScheduleRuleDraft, after: Date, count: Int, anchor: Date? = nil, zone: TimeZone = .current
    ) -> [Date]? { nil }
}

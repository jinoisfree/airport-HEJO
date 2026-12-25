// 다섯 칸 창의 일정(`ScheduleRuleDraft`)과 Hermes 일정 문자열 사이의 변환, 화면에 보일 말.
import Foundation
import HejoCore

enum ScheduleRule {
    /// Hermes에 보낼 일정. `every 30m`, ISO 시각, cron식 다섯 칸 중 하나다. 아직 정하지 못했으면 `nil`.
    static func hermes(_ rule: ScheduleRuleDraft, now: Date) -> String? { nil }

    /// 저장된 예약의 일정을 창의 값으로 되돌린다. 알아보지 못하면 cron 직접 쓰기로 둔다.
    static func draft(of job: ScheduleJob) -> ScheduleRuleDraft { ScheduleRuleDraft() }

    /// Hermes 견본의 일정 문자열을 창의 값으로 되돌린다.
    static func draft(schedule: String, timeZone: String?) -> ScheduleRuleDraft? { nil }

    /// `평일 오후 2:00`, 시간대가 이 Mac과 다르면 `, 뉴욕 시각`을 붙인다.
    static func words(_ rule: ScheduleRuleDraft, local: TimeZone = .current) -> String { "" }

    /// 목록에 쓰는 짧은 말: `매일`, `평일`, `매주 월`, `3시간마다`.
    static func rhythm(_ rule: ScheduleRuleDraft) -> String { "" }

    /// 요일 점(일요일 0). 매일·평일·매주가 아니면 `nil`.
    static func weekdays(_ rule: ScheduleRuleDraft) -> Set<Int>? { nil }

    /// 하루에 여러 번 도는가.
    static func repeatsWithinDay(_ rule: ScheduleRuleDraft) -> Bool { false }

    /// 저장할 수 없는 까닭: `언제 할지 골라 주세요`, `시각을 정해 주세요`, `이미 지난 시각이에요` …
    static func problem(_ rule: ScheduleRuleDraft, now: Date) -> String? { nil }

    /// 시간대의 한국어 이름: `한국`, `뉴욕`. 모르는 곳은 IANA 이름의 도시.
    static func zoneName(_ identifier: String) -> String { identifier }
}

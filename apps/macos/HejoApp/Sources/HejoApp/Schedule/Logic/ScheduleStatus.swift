// 예약과 실행 기록에서 지금 상태와 마지막 결과를 정한다(핸드오프 REQ-SP-02).
import Foundation
import HejoCore

struct ScheduleStatus: Equatable {
    var condition: ScheduleCondition
    /// 마지막 실행의 결과. 없으면 `nil`.
    var last: ScheduleMark?
    var lastAt: Date?
    /// 확인이 필요한 까닭(한국어 한 줄). 확인할 것이 없으면 `nil`.
    var problem: String?
    /// `이번은 넘어가기`로 넘길 실행의 번호.
    var executionID: String?
    var section: ScheduleSection.Kind

    /// 실행기의 신호가 이 시간(초)을 넘으면 멈춘 것으로 본다.
    static let heartbeatLimit: Double = 200

    static func of(_ job: ScheduleJob, link: ScheduleLink?, needsAnswer: Bool, now: Date) -> ScheduleStatus {
        ScheduleStatus(condition: .scheduled, section: .upcoming)
    }

    /// 지난 실행 한 줄의 결과.
    static func mark(of run: ScheduleRun) -> ScheduleMark { .unknown }

    /// 지난 실행 한 줄에 보일 까닭이나 답의 앞부분.
    static func text(of run: ScheduleRun) -> String? { nil }
}

// 예약 화면 시험이 함께 쓰는 값: 정해 둔 시각과 직원, 화면이 보낸 일을 모으는 상자.
import Foundation
import HejoCore
import Observation

@testable import HejoApp

enum ScheduleFixture {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoul
        calendar.locale = Locale(identifier: "ko_KR")
        return calendar
    }()
    static let text = ScheduleText(calendar: calendar)
    /// 2026-12-24(목) 16:22 서울. 확정 시안의 시각과 같다.
    static let now = date(2026, 12, 24, 16, 22)

    static let head = ScheduleStaff(profile: "atlas", name: "아틀라스")
    static let mira = ScheduleStaff(profile: "mira", name: "미라")
    static let nova = ScheduleStaff(profile: "nova", name: "노바")

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, zone: TimeZone = seoul) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func job(
        _ id: String = "a1b2c3d4e5f6", profile: String = "atlas", name: String = "아침 브리핑", cron: String = "0 9 * * *",
        _ edit: (inout ScheduleJob) -> Void = { _ in }
    ) -> ScheduleJob {
        var job = ScheduleJob(id: id, profile: profile, name: name, prompt: "오늘 일정을 정리해 줘",
                              timing: ScheduleTiming(kind: .cron, expr: cron, display: cron))
        job.timezone = "Asia/Seoul"
        job.heartbeatAge = 8
        edit(&job)
        return job
    }
}

/// 화면 시험의 상자. 값을 바꾸면 화면이 다시 그려지고, 화면이 보낸 일은 `sent`에 쌓인다.
@MainActor
@Observable
final class ScheduleBox<State> {
    var state: State
    private(set) var sent: [ScheduleAction] = []

    init(_ state: State) { self.state = state }

    func send(_ action: ScheduleAction) { sent.append(action) }
}

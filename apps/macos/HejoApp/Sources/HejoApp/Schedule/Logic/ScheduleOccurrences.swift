// 일정이 실제로 도는 시각. 안내판·주간·`첫 실행`이 쓴다.
import Foundation

enum ScheduleOccurrences {
    /// `from` 뒤, `to` 이전의 실행 시각(이른 것부터). 계산할 수 없는 식이면 `nil`이다. 짐작한 시각을 주지 않는다.
    /// `anchor`는 간격 예약의 기준이 되는 다음 실행 시각이다. `limit`을 넘으면 앞에서부터 자른다.
    static func between(
        _ rule: ScheduleRuleDraft, from: Date, to: Date, anchor: Date? = nil, zone: TimeZone = .current, limit: Int = 2000
    ) -> [Date]? {
        series(rule, after: from, through: to, anchor: anchor, zone: zone, limit: limit)
    }

    /// `after` 뒤의 실행 시각 `count`개.
    static func next(
        _ rule: ScheduleRuleDraft, after: Date, count: Int, anchor: Date? = nil, zone: TimeZone = .current
    ) -> [Date]? {
        var anchor = anchor
        // 새로 만드는 간격 예약은 지금부터 센다.
        if anchor == nil, case .success(.interval(let minutes)) = ScheduleRule.plan(rule, zone: zone) {
            anchor = after.addingTimeInterval(Double(minutes * 60))
        }
        return series(rule, after: after, through: .distantFuture, anchor: anchor, zone: zone, limit: count)
    }

    private static func series(
        _ rule: ScheduleRuleDraft, after: Date, through end: Date, anchor: Date?, zone: TimeZone, limit: Int
    ) -> [Date]? {
        guard let zone = ScheduleRule.zone(of: rule, fallback: zone), case .success(let plan) = ScheduleRule.plan(rule, zone: zone)
        else { return nil }
        let following: (Date) -> Date?
        switch plan {
        case .once(let date):
            following = { date > $0 ? date : nil }
        case .interval(let minutes):
            guard let anchor else { return nil }
            let step = Double(minutes * 60)
            following = { base in
                let date = anchor.addingTimeInterval(max(0, (base.timeIntervalSince(anchor) / step).rounded(.down) + 1) * step)
                // 소수 초의 오차로 같은 시각에 머물지 않게 한다.
                return date.timeIntervalSince(base) > 0.5 || date == anchor ? date : date.addingTimeInterval(step)
            }
        case .cron(let expression):
            guard let cron = try? ScheduleCron(expression) else { return nil }
            let clock = ScheduleWallClock(zone: zone)
            following = { next(cron, clock, after: $0) }
        }
        var dates: [Date] = [], last = after
        while dates.count < limit, let date = following(last), date <= end {
            dates.append(date)
            last = date
        }
        return dates
    }

    /// Hermes의 `compute_next_run`과 같은 순서: 벽시계로 다음 시각을 찾고, 그 시각이 가리키는 때 가운데 기준보다 뒤인 첫 번째를 쓴다.
    private static func next(_ cron: ScheduleCron, _ clock: ScheduleWallClock, after base: Date) -> Date? {
        var minute = clock.minute(of: base)
        while let candidate = cron.next(after: minute) {
            if let date = clock.instants(candidate).first(where: { $0 > base }) { return date }
            minute = candidate
        }
        return nil
    }
}

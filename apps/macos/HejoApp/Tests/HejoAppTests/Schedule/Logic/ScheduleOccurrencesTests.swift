// 일정이 도는 시각. cron 기대값은 Hermes의 계산(`cron/jobs.py`의 `compute_next_run`)을 croniter 6.2.4로 돌려 얻었다.
import Foundation
import Testing

@testable import HejoApp

struct ScheduleOccurrencesTests {
    private static let now = ScheduleFixture.now
    private static let seoul = ScheduleFixture.seoul
    private static let newYork = TimeZone(identifier: "America/New_York")!

    private static func instants(_ text: String) -> [Date] {
        text.split(separator: " ").map { try! Date(String($0), strategy: .iso8601) }
    }

    private static func cron(_ expression: String) -> ScheduleRuleDraft {
        ScheduleRuleDraft(kind: .cron, cron: expression)
    }

    @Test(arguments: [
        ("0 9 * * *", "2026-12-25T09:00:00+09:00 2026-12-26T09:00:00+09:00"),
        // 매월 1일부터 다시 센다.
        ("0 9 */3 * *", "2026-12-25T09:00:00+09:00 2026-12-28T09:00:00+09:00 2026-12-31T09:00:00+09:00 2027-01-01T09:00:00+09:00"),
        // 날과 요일이 함께 있으면 둘 중 하나만 맞아도 돈다.
        ("0 9 1,15 * 1", "2026-12-28T09:00:00+09:00 2027-01-01T09:00:00+09:00 2027-01-04T09:00:00+09:00 2027-01-11T09:00:00+09:00 2027-01-15T09:00:00+09:00"),
        ("0 9 */2 * 1", "2026-12-25T09:00:00+09:00 2026-12-27T09:00:00+09:00 2026-12-28T09:00:00+09:00 2026-12-29T09:00:00+09:00"),
        ("0 9 */1 * 1", "2026-12-25T09:00:00+09:00 2026-12-26T09:00:00+09:00"),
        ("0 9 * * 5-7", "2026-12-25T09:00:00+09:00 2026-12-26T09:00:00+09:00 2026-12-27T09:00:00+09:00 2027-01-01T09:00:00+09:00"),
        ("0 9 * * 0", "2026-12-27T09:00:00+09:00"),
        ("0 9 * * 7", "2026-12-27T09:00:00+09:00"),
        ("0 9 * JAN,mar MON-wed", "2027-01-04T09:00:00+09:00 2027-01-05T09:00:00+09:00 2027-01-06T09:00:00+09:00 2027-01-11T09:00:00+09:00"),
        ("0 9 29 2 *", "2028-02-29T09:00:00+09:00 2032-02-29T09:00:00+09:00"),
        ("0 22-6/2 * * *", "2026-12-24T22:00:00+09:00 2026-12-25T00:00:00+09:00 2026-12-25T02:00:00+09:00 2026-12-25T04:00:00+09:00 2026-12-25T06:00:00+09:00 2026-12-25T22:00:00+09:00"),
        // 처음과 끝이 같은 범위는 croniter에서 전체를 뜻한다.
        ("0 9-9/6 * * *", "2026-12-24T18:00:00+09:00 2026-12-25T00:00:00+09:00 2026-12-25T06:00:00+09:00"),
        ("50/5 23 * * *", "2026-12-24T23:50:00+09:00 2026-12-24T23:55:00+09:00 2026-12-25T23:50:00+09:00"),
        ("0 7,19 * * *", "2026-12-24T19:00:00+09:00 2026-12-25T07:00:00+09:00 2026-12-25T19:00:00+09:00"),
    ])
    func readsCronLikeHermes(_ expression: String, _ expected: String) {
        let dates = Self.instants(expected)
        #expect(ScheduleOccurrences.next(Self.cron(expression), after: Self.now, count: dates.count, zone: Self.seoul) == dates)
    }

    /// 31일이 없는 달은 건너뛴다.
    @Test func skipsMonthsWithoutTheDay() {
        let rule = ScheduleRuleDraft(kind: .monthly, time: 600, dayOfMonth: 31)
        let start = ScheduleFixture.date(2026, 12, 31, 16, 22)
        #expect(ScheduleOccurrences.next(rule, after: start, count: 3, zone: Self.seoul)
            == Self.instants("2027-01-31T10:00:00+09:00 2027-03-31T10:00:00+09:00 2027-05-31T10:00:00+09:00"))
    }

    /// 여름 시간이 시작하면 없는 시각은 한 시간 뒤로 밀리고, 끝나면 두 번 오는 시각은 첫 번째에만 돈다.
    @Test(arguments: [
        ("30 2 * * *", "2026-03-07T12:00:00-05:00", "2026-03-08T03:30:00-04:00 2026-03-09T02:30:00-04:00 2026-03-10T02:30:00-04:00"),
        ("*/30 1-3 * * *", "2026-03-08T00:00:00-05:00",
         "2026-03-08T01:00:00-05:00 2026-03-08T01:30:00-05:00 2026-03-08T03:00:00-04:00 2026-03-08T03:30:00-04:00 2026-03-09T01:00:00-04:00"),
        ("15,45 2 * * *", "2026-03-08T00:00:00-05:00", "2026-03-08T03:15:00-04:00 2026-03-09T02:15:00-04:00 2026-03-09T02:45:00-04:00"),
        ("30 1 * * *", "2026-10-31T12:00:00-04:00", "2026-11-01T01:30:00-04:00 2026-11-02T01:30:00-05:00 2026-11-03T01:30:00-05:00"),
        ("*/30 0-3 * * *", "2026-11-01T00:00:00-04:00",
         "2026-11-01T00:30:00-04:00 2026-11-01T01:00:00-04:00 2026-11-01T01:30:00-04:00 2026-11-01T02:00:00-05:00 2026-11-01T02:30:00-05:00"),
        ("*/30 * * * *", "2026-11-01T06:10:00Z", "2026-11-01T01:30:00-05:00 2026-11-01T02:00:00-05:00 2026-11-01T02:30:00-05:00"),
        ("0 9 * * *", "2026-03-07T12:00:00-05:00", "2026-03-08T09:00:00-04:00 2026-03-09T09:00:00-04:00"),
    ])
    func followsDaylightSaving(_ expression: String, _ start: String, _ expected: String) {
        let dates = Self.instants(expected)
        #expect(ScheduleOccurrences.next(Self.cron(expression), after: Self.instants(start)[0], count: dates.count, zone: Self.newYork) == dates)
    }

    @Test func usesTheRulesOwnZone() {
        var rule = ScheduleRuleDraft(kind: .weekdays, time: 9 * 60)
        rule.timeZone = "America/New_York"
        // 뉴욕의 목요일 오전 9시는 서울의 목요일 밤 11시다.
        #expect(ScheduleOccurrences.next(rule, after: Self.now, count: 3, zone: Self.seoul)
            == [ScheduleFixture.date(2026, 12, 24, 23), ScheduleFixture.date(2026, 12, 25, 23), ScheduleFixture.date(2026, 12, 28, 23)])
        rule.timeZone = "Mars/Base"
        #expect(ScheduleOccurrences.next(rule, after: Self.now, count: 1, zone: Self.seoul) == nil)
    }

    @Test func coversEachKind() {
        func next(_ rule: ScheduleRuleDraft, _ count: Int) -> [Date]? {
            ScheduleOccurrences.next(rule, after: Self.now, count: count, zone: Self.seoul)
        }
        let date = ScheduleFixture.date
        #expect(next(.init(kind: .daily, time: 420), 2) == [date(2026, 12, 25, 7, 0, Self.seoul), date(2026, 12, 26, 7, 0, Self.seoul)])
        #expect(next(.init(kind: .weekdays, time: 1020), 3)
            == [date(2026, 12, 24, 17, 0, Self.seoul), date(2026, 12, 25, 17, 0, Self.seoul), date(2026, 12, 28, 17, 0, Self.seoul)])
        #expect(next(.init(kind: .weekly, time: 510, weekdays: [0, 1]), 2)
            == [date(2026, 12, 27, 8, 30, Self.seoul), date(2026, 12, 28, 8, 30, Self.seoul)])
        #expect(next(.init(kind: .every, interval: 3, unit: .hours, window: .init(from: 9, to: 21)), 3)
            == [date(2026, 12, 24, 18, 0, Self.seoul), date(2026, 12, 24, 21, 0, Self.seoul), date(2026, 12, 25, 9, 0, Self.seoul)])
        // 시간대의 끝 시각은 그 한 시간을 모두 포함한다(`*/30 9-17`은 17:30까지).
        #expect(next(.init(kind: .every, interval: 30, unit: .minutes, window: .init(from: 9, to: 17)), 4)
            == [date(2026, 12, 24, 16, 30, Self.seoul), date(2026, 12, 24, 17, 0, Self.seoul),
                date(2026, 12, 24, 17, 30, Self.seoul), date(2026, 12, 25, 9, 0, Self.seoul)])
        let once = ScheduleRuleDraft(kind: .once, time: 660, date: DateComponents(year: 2026, month: 12, day: 26))
        #expect(next(once, 3) == [date(2026, 12, 26, 11, 0, Self.seoul)])
    }

    /// 간격 예약은 Hermes가 정한 다음 실행에서 이어 간다. 실제로 흐른 시간으로 센다.
    @Test func continuesIntervalsFromTheAnchor() {
        let rule = ScheduleRuleDraft(kind: .every, interval: 3, unit: .hours)
        let anchor = ScheduleFixture.date(2026, 12, 24, 17, 10)
        #expect(ScheduleOccurrences.between(rule, from: Self.now, to: ScheduleFixture.date(2026, 12, 25), anchor: anchor, zone: Self.seoul)
            == [anchor, ScheduleFixture.date(2026, 12, 24, 20, 10), ScheduleFixture.date(2026, 12, 24, 23, 10)])
        // 밀린 기준에서도 지금보다 뒤의 것만 준다.
        #expect(ScheduleOccurrences.next(rule, after: Self.now, count: 1, anchor: ScheduleFixture.date(2026, 12, 24, 9), zone: Self.seoul)
            == [ScheduleFixture.date(2026, 12, 24, 18)])
        // 새로 만드는 예약은 지금부터 센다. 기준을 모르는 저장된 예약의 달력은 짐작하지 않는다.
        #expect(ScheduleOccurrences.next(rule, after: Self.now, count: 2, zone: Self.seoul)
            == [ScheduleFixture.date(2026, 12, 24, 19, 22), ScheduleFixture.date(2026, 12, 24, 22, 22)])
        #expect(ScheduleOccurrences.between(rule, from: Self.now, to: ScheduleFixture.date(2026, 12, 25), zone: Self.seoul) == nil)
    }

    @Test(arguments: [
        "0 9 L * *", "0 9 * * L5", "0 9 15W * *", "0 9 * * 1#2", "0 9 * * * 30", "0 9 * * * 30 2027", "0 9 * *", "", "60 9 * * *", "0 24 * * *",
        "0 9 0 * *", "0 9 * 13 *", "0 9 * * 8", "*/0 * * * *", "0 9 * * mon#1", "0 9 ? * 1", "@daily", "아침 9시 * * *", "1-2-3 * * * *", "*-5 * * * *", ", * * * *",
    ])
    func saysNothingAboutUnreadableCron(_ expression: String) {
        #expect(ScheduleOccurrences.next(Self.cron(expression), after: Self.now, count: 1, zone: Self.seoul) == nil)
        #expect(ScheduleOccurrences.between(Self.cron(expression), from: Self.now, to: ScheduleFixture.date(2027, 1, 1), zone: Self.seoul) == nil)
    }

    @Test func unfinishedRulesHaveNoTimes() {
        for rule in [ScheduleRuleDraft(), .init(kind: .daily), .init(kind: .weekly, time: 60, weekdays: []), .init(kind: .once, time: 60)] {
            #expect(ScheduleOccurrences.next(rule, after: Self.now, count: 1, zone: Self.seoul) == nil)
        }
    }

    /// 없는 날짜만 적은 식은 읽을 수는 있지만 실행이 없다.
    @Test func neverHappens() {
        #expect(ScheduleOccurrences.next(Self.cron("0 9 31 2 *"), after: Self.now, count: 1, zone: Self.seoul) == [])
    }

    @Test func windowEdges() {
        let rule = ScheduleRuleDraft(kind: .daily, time: 540)
        let nine = ScheduleFixture.date(2026, 12, 25, 9), tomorrow = ScheduleFixture.date(2026, 12, 26, 9)
        // 시작은 빼고 끝은 넣는다.
        #expect(ScheduleOccurrences.between(rule, from: nine, to: tomorrow, zone: Self.seoul) == [tomorrow])
        #expect(ScheduleOccurrences.between(rule, from: tomorrow, to: nine, zone: Self.seoul) == [])
        #expect(ScheduleOccurrences.between(rule, from: nine, to: ScheduleFixture.date(2027, 12, 25, 9), zone: Self.seoul, limit: 3)?.count == 3)
        let once = ScheduleRuleDraft(kind: .once, time: 540, date: DateComponents(year: 2026, month: 12, day: 25))
        #expect(ScheduleOccurrences.between(once, from: Self.now, to: nine, zone: Self.seoul) == [nine])
        #expect(ScheduleOccurrences.between(once, from: nine, to: tomorrow, zone: Self.seoul) == [])
    }

    /// 하루 1440번 도는 식의 일주일, 거의 돌지 않는 식의 몇 년.
    @Test func staysFastOnWideRanges() {
        let start = ContinuousClock.now
        let week = ScheduleOccurrences.between(Self.cron("* * * * *"), from: ScheduleFixture.date(2026, 12, 21),
                                               to: ScheduleFixture.date(2026, 12, 28), zone: Self.newYork, limit: 20000)
        #expect(week?.count == 7 * 1440)
        #expect(ScheduleOccurrences.next(Self.cron("0 9 29 2 *"), after: Self.now, count: 5, zone: Self.newYork)?.count == 5)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

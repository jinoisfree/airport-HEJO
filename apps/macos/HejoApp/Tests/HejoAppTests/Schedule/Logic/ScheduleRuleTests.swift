// 창의 일정과 Hermes 일정 문자열 사이의 변환.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

struct ScheduleRuleTests {
    private static let now = ScheduleFixture.now
    private static let seoul = ScheduleFixture.seoul

    private static func zoned(_ rule: ScheduleRuleDraft, _ zone: String = "Asia/Seoul") -> ScheduleRuleDraft {
        var rule = rule
        rule.timeZone = zone
        return rule
    }

    /// 창의 값, Hermes 문자열, 화면의 말, 목록의 짧은 말.
    struct Pair: Sendable, CustomTestStringConvertible {
        let rule: ScheduleRuleDraft
        let schedule: String
        let words: String
        let rhythm: String
        var testDescription: String { schedule }
    }

    static let pairs: [Pair] = [
        Pair(rule: zoned(.init(kind: .daily, time: 420)), schedule: "0 7 * * *", words: "매일 오전 7:00", rhythm: "매일"),
        Pair(rule: zoned(.init(kind: .weekdays, time: 840)), schedule: "0 14 * * 1-5", words: "평일 오후 2:00", rhythm: "평일"),
        Pair(rule: zoned(.init(kind: .weekly, time: 510)), schedule: "30 8 * * 1", words: "매주 월 오전 8:30", rhythm: "매주 월"),
        Pair(rule: zoned(.init(kind: .weekly, time: 600, weekdays: [0, 1, 6])), schedule: "0 10 * * 0,1,6", words: "매주 월·토·일 오전 10:00",
             rhythm: "매주 월·토·일"),
        Pair(rule: zoned(.init(kind: .monthly, time: 600, dayOfMonth: 25)), schedule: "0 10 25 * *", words: "매월 25일 오전 10:00", rhythm: "매월 25일"),
        Pair(rule: zoned(.init(kind: .every, time: 540, interval: 3, unit: .days)), schedule: "0 9 */3 * *", words: "3일마다 오전 9:00", rhythm: "3일마다"),
        Pair(rule: zoned(.init(kind: .every, interval: 3, unit: .hours)), schedule: "every 3h", words: "3시간마다", rhythm: "3시간마다"),
        Pair(rule: zoned(.init(kind: .every, interval: 90, unit: .minutes)), schedule: "every 90m", words: "90분마다", rhythm: "90분마다"),
        Pair(rule: zoned(.init(kind: .every, interval: 3, unit: .hours, window: .init(from: 9, to: 21))), schedule: "0 9-21/3 * * *",
             words: "3시간마다 (9시~21시)", rhythm: "3시간마다"),
        Pair(rule: zoned(.init(kind: .every, interval: 30, unit: .minutes, window: .init(from: 9, to: 18))), schedule: "*/30 9-18 * * *",
             words: "30분마다 (9시~18시)", rhythm: "30분마다"),
        Pair(rule: zoned(.init(kind: .every, interval: 10, unit: .minutes, window: .init(from: 9, to: 9))), schedule: "*/10 9 * * *",
             words: "10분마다 (9시~9시)", rhythm: "10분마다"),
        Pair(rule: zoned(.init(kind: .once, time: 660, date: DateComponents(year: 2026, month: 12, day: 26))), schedule: "2026-12-26T11:00:00+09:00",
             words: "12월 26일 오전 11:00 한 번", rhythm: "한 번"),
        Pair(rule: zoned(.init(kind: .cron, cron: "0 7,19 * * *")), schedule: "0 7,19 * * *", words: "직접 쓴 일정 0 7,19 * * *", rhythm: "직접 쓴 일정"),
        // 앱은 계산하지 못하지만 Hermes는 아는 식. 그대로 보낸다.
        Pair(rule: zoned(.init(kind: .cron, cron: "0 9 L * *")), schedule: "0 9 L * *", words: "직접 쓴 일정 0 9 L * *", rhythm: "직접 쓴 일정"),
    ]

    @Test(arguments: pairs)
    func goesToHermesAndBack(_ pair: Pair) {
        #expect(ScheduleRule.problem(pair.rule, now: Self.now) == nil)
        #expect(ScheduleRule.hermes(pair.rule, now: Self.now) == pair.schedule)
        #expect(ScheduleRule.draft(schedule: pair.schedule, timeZone: "Asia/Seoul") == pair.rule)
        #expect(ScheduleRule.words(pair.rule, local: Self.seoul) == pair.words)
        #expect(ScheduleRule.rhythm(pair.rule) == pair.rhythm)
    }

    /// Hermes가 저장한 모양에서 되돌린다.
    @Test func readsStoredJobs() {
        func draft(_ timing: ScheduleTiming, zone: String? = "Asia/Seoul") -> ScheduleRuleDraft {
            ScheduleRule.draft(of: ScheduleFixture.job { $0.timing = timing; $0.timezone = zone })
        }
        // 간격은 언제나 분으로 온다.
        #expect(draft(.init(kind: .interval, minutes: 180)) == Self.zoned(.init(kind: .every, interval: 3, unit: .hours)))
        #expect(draft(.init(kind: .interval, minutes: 90)) == Self.zoned(.init(kind: .every, interval: 90, unit: .minutes)))
        // `every 1d`는 시각을 정한 `1일마다`가 아니라 24시간 간격이다.
        #expect(draft(.init(kind: .interval, minutes: 1440)) == Self.zoned(.init(kind: .every, interval: 24, unit: .hours)))
        let noon = ScheduleFixture.date(2026, 12, 26, 12)
        #expect(draft(.init(kind: .once, runAt: noon), zone: "America/New_York")
            == Self.zoned(.init(kind: .once, time: 22 * 60, date: DateComponents(year: 2026, month: 12, day: 25)), "America/New_York"))
        // 알아보지 못하면 받은 글을 그대로 둔다.
        #expect(draft(.init(kind: .other("solar"), display: "at sunrise")) == Self.zoned(.init(kind: .cron, cron: "at sunrise")))
        #expect(draft(.init(kind: .interval, display: "every ?")) == Self.zoned(.init(kind: .cron, cron: "every ?")))
    }

    /// 같은 뜻으로 되돌릴 수 없는 식은 한 글자도 바꾸지 않는다.
    @Test(arguments: [
        "0 9 1 1 *", "0 9 1,15 * *", "0 9 1 * 1", "0 9-17 * * 1-5", "5 9-17/2 * * *", "*/7 9-17 * * *", "0 9-9/3 * * *", "0 22-6/2 * * *",
        "0 9 */20 * *", "0  9 L * *", "0 9 * * * 30", "0,30 9 * * *", "0 9 * * L5",
        "0 9-11,15-17 * * *", "*/30 9-11,15-17 * * *", "0 9-11/2,15-17/2 * * *",
    ])
    func keepsForeignCronUntouched(_ expression: String) {
        let rule = ScheduleRule.draft(of: ScheduleFixture.job(cron: expression))
        #expect(rule == Self.zoned(.init(kind: .cron, cron: expression)))
        #expect(ScheduleRule.hermes(rule, now: Self.now) == expression)
    }

    /// 다르게 적었지만 뜻이 같은 식.
    @Test(arguments: [
        ("0 9 * * MON-FRI", ScheduleRuleDraft(kind: .weekdays, time: 540)),
        ("0 9 * * 1,2,3,4,5", ScheduleRuleDraft(kind: .weekdays, time: 540)),
        ("0 9 * * 6,7", ScheduleRuleDraft(kind: .weekly, time: 540, weekdays: [0, 6])),
        ("0 9 * * 0-6", ScheduleRuleDraft(kind: .daily, time: 540)),
        ("0 */6 * * *", ScheduleRuleDraft(kind: .every, interval: 6, unit: .hours, window: .init(from: 0, to: 23))),
        ("*/30 * * * *", ScheduleRuleDraft(kind: .every, interval: 30, unit: .minutes, window: .init(from: 0, to: 23))),
        ("0 * * * *", ScheduleRuleDraft(kind: .every, interval: 1, unit: .hours, window: .init(from: 0, to: 23))),
        ("0 9-17 * * *", ScheduleRuleDraft(kind: .every, interval: 1, unit: .hours, window: .init(from: 9, to: 17))),
    ])
    func recognizesTheSameMeaning(_ expression: String, _ expected: ScheduleRuleDraft) throws {
        let rule = try #require(ScheduleRule.draft(schedule: expression, timeZone: nil))
        #expect(rule == expected)
        let again = try #require(ScheduleRule.hermes(rule, now: Self.now))
        let same = ScheduleRuleDraft(kind: .cron, cron: again), first = ScheduleRuleDraft(kind: .cron, cron: expression)
        #expect(ScheduleOccurrences.next(same, after: Self.now, count: 60, zone: Self.seoul)
            == ScheduleOccurrences.next(first, after: Self.now, count: 60, zone: Self.seoul))
    }

    @Test func readsOtherTemplateStrings() {
        #expect(ScheduleRule.draft(schedule: "2h", timeZone: nil) == .init(kind: .every, interval: 2, unit: .hours))
        #expect(ScheduleRule.draft(schedule: "every 45 minutes", timeZone: nil) == .init(kind: .every, interval: 45, unit: .minutes))
        #expect(ScheduleRule.draft(schedule: "2026-12-26T11:00", timeZone: "Asia/Seoul")
            == Self.zoned(.init(kind: .once, time: 660, date: DateComponents(year: 2026, month: 12, day: 26))))
        #expect(ScheduleRule.draft(schedule: "2026-12-26T02:00:00Z", timeZone: "Asia/Seoul")
            == Self.zoned(.init(kind: .once, time: 660, date: DateComponents(year: 2026, month: 12, day: 26))))
        for text in ["", "in 30m", "every monday 9am", "2026-02-30T09:00", "0 99 * * *", "sometimes"] {
            #expect(ScheduleRule.draft(schedule: text, timeZone: nil) == nil)
        }
    }

    /// 저장할 수 없으면 까닭이 있고, 까닭이 있으면 보낼 문자열이 없다.
    @Test(arguments: [
        (ScheduleRuleDraft(), "언제 할지 골라 주세요"),
        (.init(kind: .daily), "시각을 정해 주세요"),
        (.init(kind: .every, interval: 3, unit: .days), "시각을 정해 주세요"),
        (.init(kind: .weekly, time: 60, weekdays: []), "요일을 골라 주세요"),
        (.init(kind: .monthly, time: 60, dayOfMonth: 32), "날짜를 골라 주세요"),
        (.init(kind: .once, time: 60), "날짜를 골라 주세요"),
        (.init(kind: .once, time: 60, date: DateComponents(year: 2027, month: 2, day: 30)), "날짜를 골라 주세요"),
        (.init(kind: .once, date: DateComponents(year: 2027, month: 2, day: 3)), "시각을 정해 주세요"),
        (zoned(.init(kind: .once, time: 16 * 60 + 22, date: DateComponents(year: 2026, month: 12, day: 24))), "이미 지난 시각이에요"),
        (.init(kind: .every, time: 60, interval: 16, unit: .days), "날 간격은 1일부터 15일까지 고를 수 있어요"),
        (.init(kind: .every, interval: 0, unit: .hours), "간격을 1 이상으로 정해 주세요"),
        (.init(kind: .every, interval: 99999, unit: .hours), "간격이 너무 길어요"),
        (.init(kind: .every, interval: 7, unit: .minutes, window: .init(from: 9, to: 18)), "시간대를 정하면 10분, 15분, 30분처럼 60을 나누는 간격만 돼요"),
        (.init(kind: .every, interval: 24, unit: .hours, window: .init(from: 9, to: 18)), "시간대를 정하면 23시간까지 고를 수 있어요"),
        (.init(kind: .every, interval: 1, unit: .hours, window: .init(from: 18, to: 9)), "끝 시각을 시작 시각보다 늦게 골라 주세요"),
        (.init(kind: .cron, cron: "0 9 * *"), "형식을 확인해 주세요. 다섯 칸이어야 해요"),
        (.init(kind: .cron, cron: "0 9 31 2 *"), "실행되는 날이 없는 일정이에요"),
        (zoned(.init(kind: .daily, time: 60), "Mars/Base"), "알 수 없는 시간대예요"),
    ])
    func explainsWhatIsMissing(_ rule: ScheduleRuleDraft, _ reason: String) {
        #expect(ScheduleRule.problem(rule, now: Self.now) == reason)
        #expect(ScheduleRule.hermes(rule, now: Self.now) == nil)
    }

    /// 한 번짜리는 그 시간대의 오프셋을 붙인다. 없는 시각은 Hermes처럼 한 시간 밀린다.
    @Test func writesTheOffsetOfTheDay() {
        func once(_ month: Int, _ day: Int, _ time: Int) -> String? {
            ScheduleRule.hermes(Self.zoned(.init(kind: .once, time: time, date: DateComponents(year: 2027, month: month, day: day)),
                                           "America/New_York"), now: Self.now)
        }
        #expect(once(1, 5, 540) == "2027-01-05T09:00:00-05:00")
        #expect(once(7, 5, 540) == "2027-07-05T09:00:00-04:00")
        #expect(once(3, 14, 150) == "2027-03-14T03:30:00-04:00")
    }

    @Test func namesForeignZones() {
        let rule = ScheduleRuleDraft(kind: .weekdays, time: 840)
        #expect(ScheduleRule.words(Self.zoned(rule, "America/New_York"), local: Self.seoul) == "평일 오후 2:00, 뉴욕 시각")
        #expect(ScheduleRule.words(Self.zoned(rule), local: Self.seoul) == "평일 오후 2:00")
        #expect(ScheduleRule.words(rule, local: Self.seoul) == "평일 오후 2:00")
        // 흐른 시간으로 세는 간격에는 시간대가 뜻이 없다.
        #expect(ScheduleRule.words(Self.zoned(.init(kind: .every), "America/New_York"), local: Self.seoul) == "3시간마다")
        #expect(ScheduleRule.words(ScheduleRuleDraft(), local: Self.seoul) == "")
        #expect(ScheduleRule.words(.init(kind: .daily), local: Self.seoul) == "매일")
        #expect(ScheduleRule.zoneName("Asia/Seoul") == "한국")
        #expect(ScheduleRule.zoneName("America/New_York") == "뉴욕")
        #expect(ScheduleRule.zoneName("America/Argentina/Buenos_Aires") == "Buenos Aires")
    }

    @Test func dotsAndRepeats() {
        #expect(ScheduleRule.weekdays(.init(kind: .daily)) == Set(0...6))
        #expect(ScheduleRule.weekdays(.init(kind: .weekdays)) == Set(1...5))
        #expect(ScheduleRule.weekdays(.init(kind: .weekly, weekdays: [2, 4])) == [2, 4])
        for kind in [ScheduleRuleDraft.Kind.once, .monthly, .every, .cron] { #expect(ScheduleRule.weekdays(.init(kind: kind)) == nil) }

        #expect(ScheduleRule.repeatsWithinDay(.init(kind: .every, interval: 3, unit: .hours)))
        #expect(!ScheduleRule.repeatsWithinDay(.init(kind: .every, interval: 24, unit: .hours)))
        #expect(!ScheduleRule.repeatsWithinDay(.init(kind: .every, time: 540, interval: 3, unit: .days)))
        // 시간대 안에서 한 번만 도는 간격. `#expect` 안에 `.init`을 겹쳐 쓰면 매크로가 값을 잘못 판정해 밖에서 만든다.
        let single = ScheduleRuleDraft(kind: .every, interval: 5, unit: .hours, window: .init(from: 9, to: 12))
        #expect(!ScheduleRule.repeatsWithinDay(single))
        #expect(ScheduleRule.repeatsWithinDay(.init(kind: .cron, cron: "0 7,19 * * *")))
        #expect(!ScheduleRule.repeatsWithinDay(.init(kind: .cron, cron: "0 7 * * 1")))
        #expect(!ScheduleRule.repeatsWithinDay(.init(kind: .cron, cron: "0 9 L * *")))
        #expect(!ScheduleRule.repeatsWithinDay(.init(kind: .daily, time: 540)))
    }
}

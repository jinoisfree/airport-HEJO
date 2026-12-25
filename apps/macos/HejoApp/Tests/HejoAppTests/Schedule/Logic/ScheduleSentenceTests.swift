// 문장에서 일정을 읽는 기대값 표. 구현보다 먼저 적었다. 지금은 2026-12-24(목) 16:22 서울이다.
import Foundation
import Testing

@testable import HejoApp

struct ScheduleSentenceTests {
    /// 일정을 읽은 문장: 원문, 기대하는 일정, 남는 할 일.
    struct Reading: Sendable, CustomTestStringConvertible {
        let text: String
        let rule: ScheduleRuleDraft
        let rest: String
        var testDescription: String { text }

        init(_ text: String, _ rule: ScheduleRuleDraft, _ rest: String = "") {
            self.text = text
            self.rule = rule
            self.rest = rest
        }
    }

    static func at(_ hour: Int, _ minute: Int = 0) -> Int { hour * 60 + minute }

    static func rule(_ kind: ScheduleRuleDraft.Kind?, _ time: Int? = nil) -> ScheduleRuleDraft {
        ScheduleRuleDraft(kind: kind, time: time)
    }

    static func weekly(_ days: Set<Int>, _ time: Int? = nil) -> ScheduleRuleDraft {
        ScheduleRuleDraft(kind: .weekly, time: time, weekdays: days)
    }

    static func monthly(_ day: Int, _ time: Int? = nil) -> ScheduleRuleDraft {
        ScheduleRuleDraft(kind: .monthly, time: time, dayOfMonth: day)
    }

    static func once(_ year: Int, _ month: Int, _ day: Int, _ time: Int? = nil) -> ScheduleRuleDraft {
        ScheduleRuleDraft(kind: .once, time: time, date: DateComponents(year: year, month: month, day: day))
    }

    static func every(
        _ interval: Int, _ unit: ScheduleRuleDraft.Unit, _ window: (Int, Int)? = nil, time: Int? = nil
    ) -> ScheduleRuleDraft {
        ScheduleRuleDraft(kind: .every, time: time, interval: interval, unit: unit,
                          window: window.map { .init(from: $0.0, to: $0.1) })
    }

    static let readings: [Reading] = [
        // 매일·평일·매주
        Reading("평일 아침 9시에 일정을 정리해 줘", rule(.weekdays, at(9)), "일정을 정리해 줘"),
        Reading("매일 아침 7시에 오늘 일정, 날씨, 급한 메일을 정리해 줘", rule(.daily, at(7)), "오늘 일정, 날씨, 급한 메일을 정리해 줘"),
        Reading("매일 아침 7시 30분에 날씨를 알려 줘", rule(.daily, at(7, 30)), "날씨를 알려 줘"),
        Reading("매일아침7시에 날씨를 알려 줘", rule(.daily, at(7)), "날씨를 알려 줘"),
        Reading("매일 아침, 8시에 날씨를 알려 줘", rule(.daily, at(8)), "날씨를 알려 줘"),
        Reading("날마다 새벽 5시에 서버를 점검해 줘", rule(.daily, at(5)), "서버를 점검해 줘"),
        Reading("매일 07:30에 날씨를 알려 줘", rule(.daily, at(7, 30)), "날씨를 알려 줘"),
        Reading("매일 19:05에 뉴스를 요약해 줘", rule(.daily, at(19, 5)), "뉴스를 요약해 줘"),
        Reading("매일 21시에 내일 일정을 알려 줘", rule(.daily, at(21)), "내일 일정을 알려 줘"),
        Reading("매일 밤 열한 시 반에 하루를 돌아보게 해 줘", rule(.daily, at(23, 30)), "하루를 돌아보게 해 줘"),
        Reading("매일 정오에 점심 메뉴를 추천해 줘", rule(.daily, at(12)), "점심 메뉴를 추천해 줘"),
        Reading("매일 자정에 기록을 정리해 줘", rule(.daily, 0), "기록을 정리해 줘"),
        Reading("매일 밤 12시에 기록을 정리해 줘", rule(.daily, 0), "기록을 정리해 줘"),
        Reading("매일 낮 12시 15분에 환율을 알려 줘", rule(.daily, at(12, 15)), "환율을 알려 줘"),
        Reading("매일 0시에 기록을 정리해 줘", rule(.daily, 0), "기록을 정리해 줘"),
        Reading("하루에 한 번 재고를 확인해 줘", rule(.daily), "재고를 확인해 줘"),
        Reading("오전 9시마다 재고를 확인해 줘", rule(.daily, at(9)), "재고를 확인해 줘"),
        Reading("매일 뉴스를 요약해 줘", rule(.daily), "뉴스를 요약해 줘"),
        Reading("평일 오후 6시에 관심 분야의 새 소식 다섯 개를 골라 줘", rule(.weekdays, at(18)), "관심 분야의 새 소식 다섯 개를 골라 줘"),
        Reading("평일 오전 9시 업무 시작 알림", rule(.weekdays, at(9)), "업무 시작 알림"),
        Reading("매주 월요일 오후 3시 반", weekly([1], at(15, 30))),
        Reading("매주 일요일 오후 6시에 이번 주에 한 일과 남은 일을 정리해 줘", weekly([0], at(18)), "이번 주에 한 일과 남은 일을 정리해 줘"),
        Reading("매주 월·수·금 오전 8시 30분에 운동하라고 알려 줘", weekly([1, 3, 5], at(8, 30)), "운동하라고 알려 줘"),
        Reading("매주 화요일과 목요일 저녁 8시에 영어 숙제를 내 줘", weekly([2, 4], at(20)), "영어 숙제를 내 줘"),
        Reading("월수금마다 오전 7시에 운동 계획을 짜 줘", weekly([1, 3, 5], at(7)), "운동 계획을 짜 줘"),
        Reading("금요일마다 오후 5시에 주간 보고 초안을 써 줘", weekly([5], at(17)), "주간 보고 초안을 써 줘"),
        Reading("매주 월요일부터 목요일까지 오후 2시에 메일을 정리해 줘", weekly([1, 2, 3, 4], at(14)), "메일을 정리해 줘"),
        Reading("주말마다 오전 10시에 집안일 목록을 알려 줘", weekly([0, 6], at(10)), "집안일 목록을 알려 줘"),
        Reading("매주 일정을 정리해 줘", weekly([]), "일정을 정리해 줘"),
        Reading("매주 금요일 밤 12시에 백업을 확인해 줘", weekly([6], 0), "백업을 확인해 줘"),
        // 매월
        Reading("매월 1일 오전 10시", monthly(1, at(10))),
        Reading("매월 25일 오전 10시에 관리비 낼 날이라고 알려 줘", monthly(25, at(10)), "관리비 낼 날이라고 알려 줘"),
        Reading("매달 31일 오후 1시에 지출을 정리해 줘", monthly(31, at(13)), "지출을 정리해 줘"),
        // 간격
        Reading("3시간마다", every(3, .hours)),
        Reading("30분마다", every(30, .minutes)),
        Reading("3시간마다 메일을 보고 답이 급한 것만 알려 줘", every(3, .hours), "메일을 보고 답이 급한 것만 알려 줘"),
        Reading("메일을 2시간마다 확인해 줘", every(2, .hours), "메일을 확인해 줘"),
        Reading("두 시간마다 서버를 확인해 줘", every(2, .hours), "서버를 확인해 줘"),
        Reading("매시간 서버를 확인해 줘", every(1, .hours), "서버를 확인해 줘"),
        Reading("6시간에 한 번씩 가격을 확인해 줘", every(6, .hours), "가격을 확인해 줘"),
        Reading("오전 9시부터 오후 9시까지 3시간마다 항공권 가격을 봐 줘", every(3, .hours, (9, 21)), "항공권 가격을 봐 줘"),
        Reading("30분마다 9시~18시 새 메일을 확인해 줘", every(30, .minutes, (9, 18)), "새 메일을 확인해 줘"),
        Reading("매일 9시부터 6시까지 1시간마다 물 마시라고 알려 줘", every(1, .hours, (9, 18)), "물 마시라고 알려 줘"),
        Reading("3일마다 오전 9시에 화분에 물 주라고 알려 줘", every(3, .days, time: at(9)), "화분에 물 주라고 알려 줘"),
        Reading("이틀에 한 번 저녁 7시에 운동을 권해 줘", every(2, .days, time: at(19)), "운동을 권해 줘"),
        // 한 번
        Reading("내일 저녁 7시", once(2026, 12, 25, at(19))),
        Reading("내일 저녁 7시에 식당 예약을 확인해 줘", once(2026, 12, 25, at(19)), "식당 예약을 확인해 줘"),
        Reading("12월 31일 밤 11시", once(2026, 12, 31, at(23))),
        Reading("1월 3일 오전 9시에 새해 계획을 물어봐 줘", once(2027, 1, 3, at(9)), "새해 계획을 물어봐 줘"),
        Reading("2027년 3월 2일 오전 8시에 개학이라고 알려 줘", once(2027, 3, 2, at(8)), "개학이라고 알려 줘"),
        Reading("모레 오후 2시에 치과 가라고 알려 줘", once(2026, 12, 26, at(14)), "치과 가라고 알려 줘"),
        Reading("오늘 9시에 분리수거하라고 알려 줘", once(2026, 12, 24, at(21)), "분리수거하라고 알려 줘"),
        Reading("오늘 자정에 새 판이 나왔는지 봐 줘", once(2026, 12, 25, 0), "새 판이 나왔는지 봐 줘"),
        Reading("12월 31일 밤 12시에 새해 인사를 써 줘", once(2027, 1, 1, 0), "새해 인사를 써 줘"),
        Reading("다음 주 월요일 오전 10시에 회의 자료를 모아 줘", once(2026, 12, 28, at(10)), "회의 자료를 모아 줘"),
        Reading("이번 주 토요일 오후 1시에 장보기 목록을 알려 줘", once(2026, 12, 26, at(13)), "장보기 목록을 알려 줘"),
        Reading("금요일 오후 3시에 보고서를 확인해 줘", once(2026, 12, 25, at(15)), "보고서를 확인해 줘"),
        Reading("30분 뒤에 빨래를 꺼내라고 알려 줘", once(2026, 12, 24, at(16, 52)), "빨래를 꺼내라고 알려 줘"),
        Reading("한 시간 반 뒤에 약 먹으라고 알려 줘", once(2026, 12, 24, at(17, 52)), "약 먹으라고 알려 줘"),
        Reading("8시간 뒤에 결과를 확인해 줘", once(2026, 12, 25, at(0, 22)), "결과를 확인해 줘"),
        Reading("3일 뒤 오전 9시에 택배를 확인해 줘", once(2026, 12, 27, at(9)), "택배를 확인해 줘"),
        Reading("일주일 뒤에 다시 확인해 줘", once(2026, 12, 31), "다시 확인해 줘"),
        Reading("12월 31일 목요일 오전 9시에 알려 줘", once(2026, 12, 31, at(9)), "알려 줘"),
        Reading("2027-01-05 오전 9시에 알려 줘", once(2027, 1, 5, at(9)), "알려 줘"),
        // 할 일의 말과 헷갈리기 쉬운 것
        Reading("매일 아침 9시에 할 일을 정리해 줘", rule(.daily, at(9)), "할 일을 정리해 줘"),
        Reading("매일 아침 9시에 내일까지 할 일을 정리해 줘", rule(.daily, at(9)), "내일까지 할 일을 정리해 줘"),
        Reading("오후 3시 회의 자료를 매일 오전 9시쯤 정리해 줘", rule(.daily, at(9)), "오후 3시 회의 자료를 정리해 줘"),
        Reading("다음 주 일정을 월요일 오전 9시에 알려 줘", once(2026, 12, 28, at(9)), "다음 주 일정을 알려 줘"),
        // 일부만 읽은 것. 나머지는 고르게 한다.
        Reading("오후 3시에 회의록을 정리해 줘", rule(nil, at(15)), "회의록을 정리해 줘"),
        Reading("내일 회의 자료를 오후 3시에 보내 줘", rule(nil, at(15)), "내일 회의 자료를 보내 줘"),
        Reading("매일 아침 뉴스를 정리해 줘", rule(.daily), "아침 뉴스를 정리해 줘"),
        // 떨어져 있는 일정, 끝에 적은 일정, 여러 줄
        Reading("매일 뉴스를 아침 7시에 정리해 줘", rule(.daily, at(7)), "뉴스를 정리해 줘"),
        Reading("보고서를 정리해 줘. 매일 오전 9시", rule(.daily, at(9)), "보고서를 정리해 줘."),
        Reading("매일 오전 9시에 메일을 정리해 줘\n형식은 표로.\n오후 3시에 온 것은 빼 줘", rule(.daily, at(9)),
                "메일을 정리해 줘\n형식은 표로.\n오후 3시에 온 것은 빼 줘"),
    ]

    @Test(arguments: readings)
    func readsWhatTheSentenceSays(_ expected: Reading) {
        let sentence = ScheduleSentence.read(expected.text, base: ScheduleRuleDraft(), now: ScheduleFixture.now, zone: ScheduleFixture.seoul)
        #expect(sentence.rule == expected.rule)
        #expect(sentence.rest == expected.rest)
        #expect(sentence.found)
        #expect(!sentence.ambiguous)
    }

    /// 두 가지로 읽히거나 이 창의 일정으로 나타낼 수 없는 문장. 고르게 한다.
    static let unclear = [
        "매일 9시에 메일을 정리해 줘", "내일 7시에 알려 줘", "매주 월요일 3시 반에 회의 준비를 해 줘", "3시에 회의록을 정리해 줘",
        "매일 12시에 알려 줘", "매일 9:30에 알려 줘", "내일 자정에 알려 줘", "평일 자정에 알려 줘", "오늘 3시에 알려 줘",
        "격주 월요일 오전 9시에 보고서를 써 줘", "2주마다 오전 9시에 보고서를 써 줘", "20일마다 오전 9시에 필터를 확인해 줘",
        "매월 말일 오전 9시에 정산해 줘", "매달 1일과 15일 오전 9시에 정산해 줘", "매년 1월 1일 오전 9시에 인사해 줘",
        "하루에 두 번 메일을 확인해 줘", "오전 9시와 오후 6시에 메일을 확인해 줘", "매일 아침 7시에 뉴스를, 저녁 7시에 날씨를 알려 줘",
        "평일 3시간마다 메일을 확인해 줘", "7분마다 오전 9시부터 오후 6시까지 확인해 줘", "주말 오전 10시에 집안일을 알려 줘",
        "25일 오전 10시에 관리비를 내라고 알려 줘", "목요일 오후 6시에 알려 줘", "2월 30일 오전 9시에 알려 줘",
        "내일 저녁 7시 회식 장소를 알려 줘", "내일 오후 3시에 있는 회의를 준비해 줘", "매일 하는 운동을 추천해 줘",
        "내일 오후 3시까지 보고서를 써 줘", "매일 오후 6시부터 메일을 확인해 줘", "회의 끝나고 30분 뒤에 알려 줘",
        "월수금 오전 9시에 알려 줘", "12월 1일 오전 9시에 알려 줘", "내일부터 매일 오전 9시에 알려 줘", "12월 31일까지 매일 오전 9시에 알려 줘",
        "12월 31일 금요일 오전 9시에 알려 줘", "매일 25시에 알려 줘", "일주일에 한 번 메일을 정리해 줘", "9시부터 11시까지 1시간마다 확인해 줘",
        "다음 금요일 오전 9시에 알려 줘", "내일 밤 1시에 알려 줘",
    ]

    @Test(arguments: unclear)
    func asksInsteadOfGuessing(_ text: String) {
        let base = ScheduleRuleDraft(kind: .weekdays, time: 600)
        let sentence = ScheduleSentence.read(text, base: base, now: ScheduleFixture.now, zone: ScheduleFixture.seoul)
        #expect(sentence == ScheduleSentence(rule: base, rest: text, found: false, ambiguous: true))
    }

    /// 할 일 안의 시각과 날은 일정이 아니다.
    static let plain = [
        "3시 회의록을 정리해 줘", "오후 3시 회의록을 정리해 줘", "내일 일정을 정리해 줘", "오늘 온 메일을 요약해 줘", "이번 주에 한 일을 정리해 줘",
        "어제 3시에 한 회의를 정리해 줘", "지난주 금요일 오후 3시에 받은 메일을 찾아 줘", "매일경제 뉴스를 요약해 줘", "평일 저녁 메뉴를 추천해 줘",
        "경매일을 알려 줘", "다시 정리해 줘", "3시간짜리 영화를 추천해 줘", "30분 운동 계획을 짜 줘", "오후 6시까지 보고서를 써 줘",
        "이번 주말에 볼 영화를 골라 줘", "12월 지출을 정리해 줘", "점심에 먹을 메뉴를 추천해 줘", "월요일과 일정을 맞춰 줘", "일일 보고를 써 줘", "",
    ]

    @Test(arguments: plain)
    func leavesTimesInsideTheTask(_ text: String) {
        let base = ScheduleRuleDraft(kind: .weekdays, time: 600)
        let sentence = ScheduleSentence.read(text, base: base, now: ScheduleFixture.now, zone: ScheduleFixture.seoul)
        #expect(sentence == ScheduleSentence(rule: base, rest: text))
    }

    /// 읽은 칸만 덧쓴다.
    @Test func keepsWhatTheSentenceDoesNotSay() {
        var base = ScheduleRuleDraft(kind: .every, time: 480, interval: 2, unit: .hours, window: .init(from: 9, to: 21))
        base.timeZone = "America/New_York"
        let daily = ScheduleSentence.read("매일 뉴스를 요약해 줘", base: base, now: ScheduleFixture.now, zone: ScheduleFixture.seoul)
        #expect(daily.rule.kind == .daily)
        #expect(daily.rule.time == 480)
        #expect(daily.rule.timeZone == "America/New_York")
        let hourly = ScheduleSentence.read("3시간마다 뉴스를 요약해 줘", base: base, now: ScheduleFixture.now, zone: ScheduleFixture.seoul)
        #expect(hourly.rule.interval == 3)
        #expect(hourly.rule.window == nil)
    }

    /// `내일`과 `30분 뒤`는 일정의 시간대로 센다. 서울 16:22는 뉴욕의 같은 날 02:22다.
    @Test func countsDaysInTheRulesZone() {
        var base = ScheduleRuleDraft()
        base.timeZone = "America/New_York"
        let now = ScheduleFixture.date(2026, 12, 25, 8)
        let tomorrow = ScheduleSentence.read("내일 저녁 7시에 알려 줘", base: base, now: now, zone: ScheduleFixture.seoul)
        #expect(tomorrow.rule.date == DateComponents(year: 2026, month: 12, day: 25))
        let later = ScheduleSentence.read("30분 뒤에 알려 줘", base: base, now: now, zone: ScheduleFixture.seoul)
        #expect(later.rule.date == DateComponents(year: 2026, month: 12, day: 24))
        #expect(later.rule.time == 18 * 60 + 30)
    }

    @Test(arguments: [
        ("관리비 낼 날이라고 알려 줘", "관리비 낼 날"),
        ("잠깐 일어나서 스트레칭하라고 알려 줘", "잠깐 일어나서 스트레칭하기"),
        ("오늘 일정을 정리해 줘", "오늘 일정을 정리"),
        ("영어 단어를 골라 줘", "영어 단어"),
        ("  날씨 알려 주세요.\n표로 적어 줘", "날씨"),
        ("알려 줘", "알려 줘"),
        ("오늘 일정과 날씨와 급한 메일과 뉴스를 정리해 줘", "오늘 일정과 날씨와 급한 메일과…"),
        ("", ""),
    ])
    func namesTheTaskBriefly(_ ask: String, _ title: String) {
        #expect(ScheduleSentence.title(ask) == title)
        #expect(ScheduleSentence.title(ask).count <= 18)
    }
}

// 견본 16종의 빈칸을 채운 예약이 맞는지 표로 본다. 문장과 말은 확정 시안, 일정과 스킬은 Hermes의 견본 정의에서 옮겨 적었다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite("예약 견본 자료")
struct ScheduleTemplateItemTests {
    private typealias F = ScheduleTemplateFixture

    struct Case: Sendable, CustomTestStringConvertible {
        let key: String
        let title: String
        /// 채운 빈칸. 비어 있으면 기본값 그대로다.
        var values: [String: String] = [:]
        let ask: String
        /// Hermes에 보낼 일정.
        let schedule: String
        let words: String
        var skills: [String] = []
        var testDescription: String { "\(key) \(values.sorted { $0.key < $1.key }.map(\.value))" }
    }

    static let defaults = [
        Case(key: "morning-brief", title: "아침 브리핑", ask: "오늘 일정, 날씨, 급한 일을 짧게 정리해 줘", schedule: "0 8 * * *", words: "매일 오전 8:00"),
        Case(key: "important-mail", title: "중요한 메일만 알림", ask: "새 메일을 보고 이런 것만 알려 줘: 오늘 답해야 하거나 가족에게 온 메일. 없으면 말하지 마",
             schedule: "every 30m", words: "30분마다", skills: ["email-inbox-triage"]),
        Case(key: "weekly-review", title: "한 주 정리", ask: "이번 주에 한 일과 남은 일을 정리하고 다음 주 계획을 세워 줘", schedule: "0 18 * * 0",
             words: "매주 일 오후 6:00", skills: ["weekly-review-planning"]),
        Case(key: "workday-start", title: "업무 시작 알림", ask: "오늘 일정과 가장 먼저 할 일 세 가지를 알려 줘", schedule: "0 9 * * 1-5", words: "평일 오전 9:00"),
        Case(key: "custom-reminder", title: "내 말로 쓴 알림", ask: "이걸 알려 줘: 잠깐 쉬고 스트레칭하기", schedule: "0 14 * * *", words: "매일 오후 2:00"),
        Case(key: "evening-winddown", title: "저녁 마무리", ask: "내일 일정과 오늘 밤에 준비할 것을 알려 줘", schedule: "0 21 * * *", words: "매일 오후 9:00"),
        Case(key: "news-digest", title: "관심 소식 모음", ask: "인공지능과 기술의 새 소식을 5개까지 골라 줘. 전에 보낸 것은 빼 줘", schedule: "0 18 * * 1-5",
             words: "평일 오후 6:00"),
        Case(key: "bill-renewal-watch", title: "내는 날 알림", ask: "구독 갱신 전에 미리 알려 줘", schedule: "0 10 * * *", words: "매일 오전 10:00"),
        Case(key: "habit-checkin", title: "습관 확인", ask: "오늘 책 20분 읽기, 했는지 물어봐 줘", schedule: "0 20 * * *", words: "매일 오후 8:00"),
        Case(key: "hydration-move", title: "물 마시기와 스트레칭", ask: "물을 마시고 잠깐 일어나라고 짧게 알려 줘", schedule: "0 9-17/1 * * 1-5",
             words: "평일 9시부터 17시까지 1시간마다"),
        Case(key: "meal-plan", title: "한 주 식단", ask: "다음 주 식단을 짜 줘. 제한 없음, 저녁만, 간단하게. 장보기 목록도 붙여 줘", schedule: "0 17 * * 0",
             words: "매주 일 오후 5:00"),
        Case(key: "learn-daily", title: "하루 한 가지 배우기", ask: "스페인어 단어 한 가지를 가르쳐 줘. 지난번에 이어서", schedule: "30 8 * * 1-5",
             words: "평일 오전 8:30"),
        Case(key: "gratitude-journal", title: "하루 돌아보기", ask: "오늘 잘된 일과 고마운 일을 떠올리게 짧게 물어봐 줘", schedule: "30 21 * * *",
             words: "매일 오후 9:30"),
        Case(key: "on-this-day", title: "오늘의 상식", ask: "오늘의 역사 하나를 짧고 재미있게 알려 줘", schedule: "30 7 * * *", words: "매일 오전 7:30"),
    ]

    static let filled = [
        Case(key: "morning-brief", title: "아침 브리핑", values: ["time": "06:05"], ask: "오늘 일정, 날씨, 급한 일을 짧게 정리해 줘", schedule: "5 6 * * *",
             words: "매일 오전 6:05"),
        Case(key: "important-mail", title: "중요한 메일만 알림", values: ["interval_min": "15", "criteria": " 은행에서 온 메일 "],
             ask: "새 메일을 보고 이런 것만 알려 줘: 은행에서 온 메일. 없으면 말하지 마", schedule: "every 15m", words: "15분마다", skills: ["email-inbox-triage"]),
        Case(key: "weekly-review", title: "한 주 정리", values: ["time": "17:30", "day": "friday"], ask: "이번 주에 한 일과 남은 일을 정리하고 다음 주 계획을 세워 줘",
             schedule: "30 17 * * 5", words: "매주 금 오후 5:30", skills: ["weekly-review-planning"]),
        Case(key: "workday-start", title: "업무 시작 알림", values: ["time": "08:40"], ask: "오늘 일정과 가장 먼저 할 일 세 가지를 알려 줘",
             schedule: "40 8 * * 1-5", words: "평일 오전 8:40"),
        Case(key: "custom-reminder", title: "내 말로 쓴 알림", values: ["what": "약 먹기", "time": "13:00", "recurrence": "weekends"],
             ask: "이걸 알려 줘: 약 먹기", schedule: "0 13 * * 0,6", words: "매주 토·일 오후 1:00"),
        Case(key: "evening-winddown", title: "저녁 마무리", values: ["time": "22:15"], ask: "내일 일정과 오늘 밤에 준비할 것을 알려 줘", schedule: "15 22 * * *",
             words: "매일 오후 10:15"),
        Case(key: "news-digest", title: "관심 소식 모음", values: ["topic": "전기차", "time": "07:00", "recurrence": "everyday", "count": "3"],
             ask: "전기차의 새 소식을 3개까지 골라 줘. 전에 보낸 것은 빼 줘", schedule: "0 7 * * *", words: "매일 오전 7:00"),
        Case(key: "bill-renewal-watch", title: "내는 날 알림", values: ["what": "자동차세", "time": "11:20", "recurrence": "weekdays"],
             ask: "자동차세 전에 미리 알려 줘", schedule: "20 11 * * 1-5", words: "평일 오전 11:20"),
        Case(key: "price-watch", title: "가격 지켜보기", values: ["item": "https://example.com/item/1", "condition": "10만 원 아래면", "interval_h": "3"],
             ask: "https://example.com/item/1의 가격을 보고, 10만 원 아래면 알려 줘", schedule: "every 3h", words: "3시간마다",
             skills: ["product-price-monitor"]),
        Case(key: "competitor-watch", title: "회사 소식 지켜보기", values: ["companies": "가나전자", "categories": "투자", "time": "10:10", "recurrence": "everyday"],
             ask: "가나전자의 투자 소식을 출처와 함께 정리해 줘", schedule: "10 10 * * *", words: "매일 오전 10:10", skills: ["competitor-news-monitor"]),
        Case(key: "habit-checkin", title: "습관 확인", values: ["habit": "산책", "time": "19:00", "recurrence": "weekdays"], ask: "오늘 산책, 했는지 물어봐 줘",
             schedule: "0 19 * * 1-5", words: "평일 오후 7:00"),
        Case(key: "hydration-move", title: "물 마시기와 스트레칭", values: ["interval_hours": "2", "start_hour": "10", "end_hour": "19"],
             ask: "물을 마시고 잠깐 일어나라고 짧게 알려 줘", schedule: "0 10-19/2 * * 1-5", words: "평일 10시부터 19시까지 2시간마다"),
        Case(key: "meal-plan", title: "한 주 식단",
             values: ["diet": "low-carb", "meals": "lunch and dinner", "effort": "ambitious", "time": "12:00", "day": "saturday"],
             ask: "다음 주 식단을 짜 줘. 저탄수화물, 점심과 저녁, 제대로. 장보기 목록도 붙여 줘", schedule: "0 12 * * 6", words: "매주 토 오후 12:00"),
        Case(key: "learn-daily", title: "하루 한 가지 배우기", values: ["topic": "별자리", "time": "21:00", "recurrence": "weekends"],
             ask: "별자리 한 가지를 가르쳐 줘. 지난번에 이어서", schedule: "0 21 * * 0,6", words: "매주 토·일 오후 9:00"),
        Case(key: "gratitude-journal", title: "하루 돌아보기", values: ["time": "23:00", "recurrence": "weekdays"],
             ask: "오늘 잘된 일과 고마운 일을 떠올리게 짧게 물어봐 줘", schedule: "0 23 * * 1-5", words: "평일 오후 11:00"),
        Case(key: "on-this-day", title: "오늘의 상식", values: ["flavor": "quote of the day", "time": "00:00"], ask: "오늘의 명언 하나를 짧고 재미있게 알려 줘",
             schedule: "0 0 * * *", words: "매일 오전 12:00"),
    ]

    private func item(_ key: String) throws -> ScheduleTemplateItem {
        try #require(ScheduleTemplateItem.list(F.builtin).first { $0.id == key })
    }

    private func check(_ row: Case) throws {
        let item = try item(row.key), zone = ScheduleFixture.seoul
        let draft = item.draft(row.values, profile: "mira", destination: .topic("t1"), zone: zone)
        #expect(draft.name == row.title)
        #expect(draft.ask == row.ask)
        #expect(draft.text == row.ask)
        #expect(ScheduleRule.hermes(draft.rule, now: ScheduleFixture.now) == row.schedule)
        #expect(item.schedule(row.values, rule: draft.rule, zone: zone) == row.words)
        #expect(draft.skills == row.skills)
        #expect(draft.remembers == ["news-digest", "learn-daily"].contains(row.key), "앞의 결과가 있어야 되는 견본만 기억한다")
        #expect(draft.profile == "mira")
        #expect(draft.destination == .topic("t1"))
        #expect(draft.ruleIsManual, "창에서 문장을 고쳐도 고른 일정이 남아야 한다")
        #expect(draft.deliver.isEmpty)
        #expect(draft.rule.timeZone == (row.schedule.hasPrefix("every") ? nil : "Asia/Seoul"))
        #expect(item.problem(row.values, draft: draft, now: ScheduleFixture.now) == nil)
    }

    @Test("빈칸을 채운 예약", arguments: filled)
    func filledDraft(_ row: Case) throws { try check(row) }

    @Test("기본값 그대로 만든 예약", arguments: defaults)
    func defaultDraft(_ row: Case) throws { try check(row) }

    @Test("표가 16종을 모두 다루고, 기본 일정이 Hermes가 채운 일정과 같은 때다")
    func coversAll() throws {
        let keys = F.builtin.map(\.key)
        #expect(Self.filled.map(\.key) == keys)
        #expect(ScheduleTemplate.all.map(\.key) == keys)
        #expect(Set(ScheduleTemplate.all.map(\.title)).count == 16)
        for row in Self.defaults where !row.schedule.hasPrefix("every") {
            let prefill = try #require(F.builtin.first { $0.key == row.key }?.prefill)
            #expect(row.schedule == prefill.schedule, "\(row.key)")
        }
    }

    @Test("빈칸마다 한국어 이름이 있고, 고를 값에 영어가 남지 않는다")
    func everyWordIsKorean() {
        let english = #/[A-Za-z]/#
        for item in ScheduleTemplateItem.list(F.builtin) {
            #expect(item.korean != nil)
            #expect(item.fields.map(\.name) == item.blueprint.fields.map(\.name).filter { $0 != "deliver" }, "\(item.id)")
            for field in item.fields {
                #expect(!item.label(field).contains(english), "\(item.id) \(field.name)")
                for option in field.options {
                    let word = item.word(field, option)
                    #expect(!word.contains(english) && Int(word) == nil, "\(item.id) \(field.name) \(option)")
                }
                #expect(!item.value(field, [:]).isEmpty || !item.hint(field).isEmpty, "\(item.id) \(field.name)")
            }
        }
    }

    @Test("상품과 회사는 채우기 전에는 예약할 수 없고, 글 칸을 비워도 그렇다")
    func blanks() throws {
        for (key, values, label) in [
            ("price-watch", [:], "무엇을 볼까요"), ("competitor-watch", [:], "어느 회사"), ("custom-reminder", ["what": "  "], "무엇을 알릴까요"),
        ] as [(String, [String: String], String)] {
            let item = try item(key)
            let draft = item.draft(values, profile: "mira", destination: .none, zone: ScheduleFixture.seoul)
            #expect(item.problem(values, draft: draft, now: ScheduleFixture.now) == "‘\(label)’ 칸을 채워 주세요.")
        }
        // 기본값 `monday`는 고를 수 없는 값이다. 시안처럼 평일로 시작한다.
        let watch = try item("competitor-watch")
        let recurrence = try #require(watch.fields.first { $0.name == "recurrence" })
        #expect(watch.value(recurrence, [:]) == "weekdays")
    }

    @Test("16종에 없는 견본은 원문 그대로 뒤에 두고, Hermes가 주지 않은 견본은 없다")
    func foreign() throws {
        let items = ScheduleTemplateItem.list([F.foreign] + F.builtin.reversed().filter { $0.key != "meal-plan" })
        #expect(items.map(\.id) == F.builtin.map(\.key).filter { $0 != "meal-plan" } + ["garden:watering"])
        let item = try #require(items.last)
        #expect(item.title == "Water the garden")
        #expect(item.fields.isEmpty)
        let draft = item.draft([:], profile: "atlas", destination: .none, zone: ScheduleFixture.seoul)
        #expect(draft.name == "Water the garden")
        #expect(draft.ask == "Remind the user to water the plants.")
        #expect(draft.skills == ["garden-care"])
        #expect(ScheduleRule.hermes(draft.rule, now: ScheduleFixture.now) == "30 6 * * 1,4")
        #expect(item.problem([:], draft: draft, now: ScheduleFixture.now) == nil)
    }

    @Test("Hermes가 채우지 못한 원문 견본과 빈칸이 달라진 견본")
    func broken() throws {
        var foreign = F.foreign
        foreign.prefill = nil
        let bare = try #require(ScheduleTemplateItem.list([foreign]).first)
        let draft = bare.draft([:], profile: "atlas", destination: .none, zone: ScheduleFixture.seoul)
        #expect(draft.name == "Water the garden")
        #expect(bare.problem([:], draft: draft, now: ScheduleFixture.now) == "할 일은 ‘자세히 고치기’에서 적어 주세요.")

        // 한국어 문장이 쓰는 빈칸이 없어졌으면 틀린 문장을 만들지 않고 원문을 보인다.
        var news = try #require(F.builtin.first { $0.key == "news-digest" })
        news.fields.removeAll { $0.name == "count" }
        let changed = try #require(ScheduleTemplateItem.list([news]).first)
        #expect(changed.korean == nil)
        #expect(changed.draft([:], profile: "atlas", destination: .none, zone: ScheduleFixture.seoul).ask == "English prompt")

        // 새로 생긴 값은 받은 그대로 보인다.
        var meal = try #require(F.builtin.first { $0.key == "meal-plan" })
        let index = try #require(meal.fields.firstIndex { $0.name == "diet" })
        meal.fields[index].options.append("keto")
        let item = try #require(ScheduleTemplateItem.list([meal]).first)
        #expect(item.word(meal.fields[index], "keto") == "keto")
    }

    @Test("찾기는 띄어쓰기와 대소문자를 가리지 않고 제목, 설명, 분류를 본다")
    func search() {
        let items = ScheduleTemplateItem.list(F.builtin + [F.foreign])
        func found(_ query: String) -> [String] { items.filter { $0.matches(query) }.map(\.id) }
        #expect(found("").count == 17)
        #expect(found("한주") == ["weekly-review", "meal-plan"])
        #expect(found("장보기") == ["meal-plan"])
        #expect(found("메일") == ["important-mail"])
        #expect(found("WATER the") == ["garden:watering"])
        #expect(found("없는 말").isEmpty)
    }

    // MARK: 직원과 받을 곳

    @Test("고르지 않으면 헤드와 관제실이고, 새 직원이 쓸 수 없는 대화는 관제실로 돌아간다")
    func choices() {
        let staff = [ScheduleFixture.mira, ScheduleFixture.head, ScheduleFixture.nova]
        var form = ScheduleTemplateForm()
        #expect(form.person(in: staff, topics: F.topics) == ScheduleFixture.head)
        #expect(form.person(in: staff, topics: []) == ScheduleFixture.mira)
        #expect(form.topic(in: F.topics, for: "mira")?.id == "tower")
        #expect(form.topic(in: [], for: "mira") == nil)
        #expect(ScheduleTemplateForm.topics(F.topics, for: "mira").map(\.id) == ["tower", "study"])
        form.destination = .topic("work")
        #expect(form.topic(in: F.topics, for: "nova")?.id == "work")
        #expect(form.topic(in: F.topics, for: "mira")?.id == "tower")
        form.destination = ScheduleDraft.Destination.none
        #expect(form.topic(in: F.topics, for: "mira") == nil)
        form.profile = "nova"
        #expect(form.person(in: staff, topics: F.topics) == ScheduleFixture.nova)
        #expect(form.person(in: [ScheduleFixture.mira], topics: F.topics) == ScheduleFixture.mira, "사라진 직원")
    }

    @Test("한글을 조합하는 중에도 보이는 글로 예약하고, 칸에는 확정된 글만 되돌린다")
    func composing() {
        var form = ScheduleTemplateForm()
        form.set("산", for: "habit", in: "habit-checkin")
        form.compose("산채", for: "habit", in: "habit-checkin")
        #expect(form.settled("habit-checkin") == ["habit": "산"])
        #expect(form.values("habit-checkin") == ["habit": "산채"])
        #expect(form.values("news-digest").isEmpty)
        form.settle()
        #expect(form.settled("habit-checkin") == ["habit": "산채"])
        form.set("산책", for: "habit", in: "habit-checkin")
        #expect(form.values("habit-checkin") == ["habit": "산책"])
    }
}

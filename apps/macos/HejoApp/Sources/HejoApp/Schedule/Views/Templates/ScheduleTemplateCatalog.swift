// 견본 16종의 한국어: 제목, 설명, 빈칸의 말, 직원에게 전할 문장. `key`와 빈칸 이름, 고를 값은 Hermes의 `cron/blueprint_catalog.py`와 같다.
import Foundation

struct ScheduleTemplate: Sendable {
    struct Slot: Sendable {
        let label: String
        /// 글 칸의 처음 값. 고르는 칸에서는 Hermes의 기본값이 고를 수 있는 값이 아닐 때만 쓴다.
        var initial: String?
        /// 처음에 비워 두고 흐리게 보이는 말. 사람마다 달라서 채워야만 예약할 수 있는 칸에 쓴다.
        var hint: String?
        /// Hermes 값의 한국어.
        var words: [String: String] = [:]
        /// 숫자 값 뒤에 붙이는 말.
        var unit = ""
    }

    /// 빈칸의 값으로 일정을 만드는 방법.
    enum Rhythm: Sendable {
        case daily, weekdays
        /// `day` 칸의 요일마다.
        case day
        /// `recurrence` 칸의 매일·평일·주말.
        case recurrence
        case every(ScheduleRuleDraft.Unit, slot: String)
        /// 평일의 시작부터 끝까지 몇 시간마다.
        case workHours
    }

    let key: String
    let title: String
    let summary: String
    /// 찾기에 쓰는 분류.
    let category: String
    let rhythm: Rhythm
    var slots: [String: Slot] = [:]
    /// Hermes가 견본을 미리 채워 주지 못할 때(`prefill`이 없음)만 쓰는 스킬.
    var fallbackSkills: [String] = []
    /// 지난 결과를 알아야 문장대로 되는 견본. 실행은 매번 새 대화다.
    var remembers = false
    /// 빈칸 이름을 넣으면 그 칸의 말을 돌려받아 문장을 만든다.
    let ask: @Sendable (_ say: (String) -> String) -> String
}

extension ScheduleTemplate {
    /// Hermes의 요일 이름(일요일 0).
    static let dayValues = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    private static let time = Slot(label: "몇 시에")
    private static let recurrence = Slot(label: "반복", initial: "weekdays", words: ["everyday": "매일", "weekdays": "평일", "weekends": "주말"])
    private static let day = Slot(label: "요일", words: Dictionary(uniqueKeysWithValues: zip(dayValues, ScheduleText.dayNames.map { $0 + "요일" })))

    static let all: [ScheduleTemplate] = [
        ScheduleTemplate(key: "morning-brief", title: "아침 브리핑", summary: "오늘 일정, 날씨, 급한 일을 짧게", category: "매일",
                         rhythm: .daily, slots: ["time": time]) { _ in
            "오늘 일정, 날씨, 급한 일을 짧게 정리해 줘"
        },
        ScheduleTemplate(key: "important-mail", title: "중요한 메일만 알림", summary: "답이 급한 메일이 왔을 때만", category: "메일",
                         rhythm: .every(.minutes, slot: "interval_min"), slots: [
                             "interval_min": Slot(label: "얼마마다", unit: "분"),
                             "criteria": Slot(label: "어떤 메일을 알릴까요", initial: "오늘 답해야 하거나 가족에게 온 메일"),
                         ]) {
            "새 메일을 보고 이런 것만 알려 줘: \($0("criteria")). 없으면 말하지 마"
        },
        ScheduleTemplate(key: "weekly-review", title: "한 주 정리", summary: "한 일, 남은 일, 다음 주 계획", category: "매주",
                         rhythm: .day, slots: ["time": time, "day": day]) { _ in
            "이번 주에 한 일과 남은 일을 정리하고 다음 주 계획을 세워 줘"
        },
        ScheduleTemplate(key: "workday-start", title: "업무 시작 알림", summary: "평일 아침 일정과 먼저 할 일", category: "평일",
                         rhythm: .weekdays, slots: ["time": time]) { _ in
            "오늘 일정과 가장 먼저 할 일 세 가지를 알려 줘"
        },
        ScheduleTemplate(key: "custom-reminder", title: "내 말로 쓴 알림", summary: "원하는 때 원하는 말로", category: "일반",
                         rhythm: .recurrence, slots: [
                             "what": Slot(label: "무엇을 알릴까요", initial: "잠깐 쉬고 스트레칭하기"), "time": time, "recurrence": recurrence,
                         ]) {
            "이걸 알려 줘: \($0("what"))"
        },
        ScheduleTemplate(key: "evening-winddown", title: "저녁 마무리", summary: "내일 일정과 오늘 밤 준비할 것", category: "매일",
                         rhythm: .daily, slots: ["time": time]) { _ in
            "내일 일정과 오늘 밤에 준비할 것을 알려 줘"
        },
        ScheduleTemplate(key: "news-digest", title: "관심 소식 모음", summary: "전에 보낸 것은 빼고 새 소식만", category: "일반",
                         rhythm: .recurrence, slots: [
                             "topic": Slot(label: "어떤 주제", initial: "인공지능과 기술"), "time": time, "recurrence": recurrence,
                             "count": Slot(label: "몇 개", unit: "개"),
                         ], remembers: true) {
            "\($0("topic"))의 새 소식을 \($0("count"))까지 골라 줘. 전에 보낸 것은 빼 줘"
        },
        ScheduleTemplate(key: "bill-renewal-watch", title: "내는 날 알림", summary: "결제나 갱신 전에 미리", category: "일반",
                         rhythm: .recurrence, slots: [
                             "what": Slot(label: "무엇을 내나요", initial: "구독 갱신"), "time": time, "recurrence": recurrence,
                         ]) {
            "\($0("what")) 전에 미리 알려 줘"
        },
        ScheduleTemplate(key: "price-watch", title: "가격 지켜보기", summary: "값이 내리거나 재고가 생기면", category: "일반",
                         rhythm: .every(.hours, slot: "interval_h"), slots: [
                             "item": Slot(label: "무엇을 볼까요", hint: "상품 주소나 정확한 이름"),
                             "condition": Slot(label: "언제 알릴까요", initial: "정한 값보다 내려가면"),
                             "interval_h": Slot(label: "얼마마다", unit: "시간"),
                         ]) {
            "\($0("item"))의 가격을 보고, \($0("condition")) 알려 줘"
        },
        ScheduleTemplate(key: "competitor-watch", title: "회사 소식 지켜보기", summary: "출시, 가격, 투자 소식을 출처와 함께", category: "일반",
                         rhythm: .recurrence, slots: [
                             "companies": Slot(label: "어느 회사", hint: "회사 이름 두세 곳"),
                             "categories": Slot(label: "어떤 소식", initial: "새 제품, 가격 변경, 투자"), "time": time, "recurrence": recurrence,
                         ], fallbackSkills: ["competitor-news-monitor"]) {
            "\($0("companies"))의 \($0("categories")) 소식을 출처와 함께 정리해 줘"
        },
        ScheduleTemplate(key: "habit-checkin", title: "습관 확인", summary: "오늘 했는지 물어보기", category: "일반",
                         rhythm: .recurrence, slots: [
                             "habit": Slot(label: "어떤 습관", initial: "책 20분 읽기"), "time": time, "recurrence": recurrence,
                         ]) {
            "오늘 \($0("habit")), 했는지 물어봐 줘"
        },
        ScheduleTemplate(key: "hydration-move", title: "물 마시기와 스트레칭", summary: "낮 동안 가볍게", category: "평일",
                         rhythm: .workHours, slots: [
                             "interval_hours": Slot(label: "얼마마다", unit: "시간"), "start_hour": Slot(label: "시작", unit: "시"),
                             "end_hour": Slot(label: "끝", unit: "시"),
                         ]) { _ in
            "물을 마시고 잠깐 일어나라고 짧게 알려 줘"
        },
        ScheduleTemplate(key: "meal-plan", title: "한 주 식단", summary: "식단과 장보기 목록", category: "매주",
                         rhythm: .day, slots: [
                             "diet": Slot(label: "식단", words: [
                                 "no restrictions": "제한 없음", "vegetarian": "채식", "vegan": "완전 채식", "high-protein": "고단백",
                                 "low-carb": "저탄수화물",
                             ]),
                             "meals": Slot(label: "끼니", words: ["dinner only": "저녁만", "lunch and dinner": "점심과 저녁", "all three": "세 끼"]),
                             "effort": Slot(label: "요리 난이도", words: ["quick": "간단하게", "medium": "보통", "ambitious": "제대로"]),
                             "time": time, "day": day,
                         ]) {
            "다음 주 식단을 짜 줘. \($0("diet")), \($0("meals")), \($0("effort")). 장보기 목록도 붙여 줘"
        },
        ScheduleTemplate(key: "learn-daily", title: "하루 한 가지 배우기", summary: "조금씩 이어서", category: "매일",
                         rhythm: .recurrence, slots: [
                             "topic": Slot(label: "무엇을 배울까요", initial: "스페인어 단어"), "time": time, "recurrence": recurrence,
                         ], remembers: true) {
            "\($0("topic")) 한 가지를 가르쳐 줘. 지난번에 이어서"
        },
        ScheduleTemplate(key: "gratitude-journal", title: "하루 돌아보기", summary: "잘된 일과 고마운 일", category: "일반",
                         rhythm: .recurrence, slots: ["time": time, "recurrence": recurrence]) { _ in
            "오늘 잘된 일과 고마운 일을 떠올리게 짧게 물어봐 줘"
        },
        ScheduleTemplate(key: "on-this-day", title: "오늘의 상식", summary: "역사, 낱말, 과학, 명언", category: "매일",
                         rhythm: .daily, slots: [
                             "flavor": Slot(label: "종류", words: [
                                 "on this day in history": "오늘의 역사", "word of the day": "오늘의 낱말", "science fact": "과학 상식",
                                 "quote of the day": "오늘의 명언",
                             ]),
                             "time": time,
                         ]) {
            "\($0("flavor")) 하나를 짧고 재미있게 알려 줘"
        },
    ]
}

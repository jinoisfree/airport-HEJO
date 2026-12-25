// Hermes가 주는 견본 16종. 빈칸·기본값·고를 값·기본 일정·스킬은 Hermes 1.0.2와 1.0.6의 `cron/blueprint_catalog.py`에서 옮겨 적었다(두 판이 같다).
import HejoCore

@testable import HejoApp

enum ScheduleTemplateFixture {
    typealias Field = ScheduleBlueprint.Field

    private static func time(_ value: String) -> Field { Field(name: "time", type: "time", label: "What time?", defaultValue: value) }
    private static func text(_ name: String, _ label: String, _ value: String) -> Field {
        Field(name: name, type: "text", label: label, defaultValue: value)
    }
    private static func pick(_ name: String, _ label: String, _ value: String, _ options: [String]) -> Field {
        Field(name: name, type: "enum", label: label, defaultValue: value, options: options)
    }
    private static func repeats(_ value: String) -> Field {
        Field(name: "recurrence", type: "weekdays", label: "Repeat on", defaultValue: value, options: ["everyday", "weekdays", "weekends"])
    }
    private static let day = pick("day", "Which day?", "sunday", ["sunday", "monday", "friday", "saturday"])
    private static let deliver = pick("deliver", "Where to deliver?", "origin", ["origin", "local", "telegram"])

    /// `schedule`이 `nil`이면 Hermes가 미리 채우지 못한 견본이다.
    private static func blueprint(_ key: String, _ title: String, _ fields: [Field], schedule: String?, skills: [String] = []) -> ScheduleBlueprint {
        ScheduleBlueprint(
            key: key, title: title, summary: "English summary", category: "general", fields: fields + [deliver],
            prefill: schedule.map { .init(name: title, prompt: "English prompt", schedule: $0, deliver: "origin", skills: skills) })
    }

    static let builtin: [ScheduleBlueprint] = [
        blueprint("morning-brief", "Morning briefing", [time("08:00")], schedule: "0 8 * * *"),
        blueprint("important-mail", "Important-mail monitor", [
            pick("interval_min", "How often?", "30", ["15", "30", "60"]),
            text("criteria", "Only notify me if the mail…", "needs a reply today, is from my manager or family, or mentions a deadline"),
        ], schedule: "*/30 * * * *", skills: ["email-inbox-triage"]),
        blueprint("weekly-review", "Weekly review", [time("18:00"), day], schedule: "0 18 * * 0", skills: ["weekly-review-planning"]),
        blueprint("workday-start", "Workday start reminder", [time("09:00")], schedule: "0 9 * * 1-5"),
        blueprint("custom-reminder", "Custom reminder", [
            text("what", "Remind me to…", "take a break and stretch"), time("14:00"), repeats("everyday"),
        ], schedule: "0 14 * * *"),
        blueprint("evening-winddown", "Evening wind-down", [time("21:00")], schedule: "0 21 * * *"),
        blueprint("news-digest", "Topic news digest", [
            text("topic", "What topic?", "AI and technology"), time("18:00"), repeats("weekdays"),
            pick("count", "How many bullets?", "5", ["3", "5", "8"]),
        ], schedule: "0 18 * * 1-5"),
        blueprint("bill-renewal-watch", "Bills & renewals reminder", [
            text("what", "What's due?", "my streaming subscription renews soon"), time("10:00"), repeats("everyday"),
        ], schedule: "0 10 * * *"),
        blueprint("price-watch", "Price & availability watch", [
            text("item", "What exactly to watch?", "a product URL or exact flight/hotel/listing description"),
            text("condition", "Alert me when…", "the all-in price drops below my target"),
            pick("interval_h", "How often?", "6", ["1", "3", "6", "12", "24"]),
        ], schedule: "0 */6 * * *", skills: ["product-price-monitor"]),
        // 기본값 `monday`가 고를 값에 없어 Hermes가 미리 채우지 못한다.
        blueprint("competitor-watch", "Competitor news watch", [
            text("companies", "Which companies?", "two or three competitors, by canonical name"),
            text("categories", "Which events matter?", "product launches, pricing changes, funding, partnerships, executive moves, incidents"),
            time("09:00"), repeats("monday"),
        ], schedule: nil),
        blueprint("habit-checkin", "Habit check-in", [
            text("habit", "Which habit?", "20 minutes of reading"), time("20:00"), repeats("everyday"),
        ], schedule: "0 20 * * *"),
        blueprint("hydration-move", "Hydration & movement nudge", [
            pick("interval_hours", "How often?", "1", ["1", "2", "3"]), pick("start_hour", "Start hour", "9", ["7", "8", "9", "10"]),
            pick("end_hour", "End hour", "17", ["16", "17", "18", "19"]),
        ], schedule: "0 9-17/1 * * 1-5"),
        blueprint("meal-plan", "Weekly meal plan", [
            pick("diet", "Diet?", "no restrictions", ["no restrictions", "vegetarian", "vegan", "high-protein", "low-carb"]),
            pick("meals", "Meals per day?", "dinner only", ["dinner only", "lunch and dinner", "all three"]),
            pick("effort", "Cooking effort?", "quick", ["quick", "medium", "ambitious"]), time("17:00"), day,
        ], schedule: "0 17 * * 0"),
        blueprint("learn-daily", "Daily learning drip", [
            text("topic", "Learn about…", "Spanish vocabulary"), time("08:30"), repeats("weekdays"),
        ], schedule: "30 8 * * 1-5"),
        blueprint("gratitude-journal", "Gratitude & reflection prompt", [time("21:30"), repeats("everyday")], schedule: "30 21 * * *"),
        blueprint("on-this-day", "On-this-day discovery", [
            pick("flavor", "What kind?", "on this day in history",
                 ["on this day in history", "word of the day", "science fact", "quote of the day"]),
            time("07:30"),
        ], schedule: "30 7 * * *"),
    ]

    /// 16종에 없는 견본(다른 플러그인이 더한 것).
    static let foreign = ScheduleBlueprint(
        key: "garden:watering", title: "Water the garden", summary: "A nudge to water the plants.", category: "home",
        fields: [time("06:30"), deliver],
        prefill: .init(name: "Water the garden", prompt: "Remind the user to water the plants.", schedule: "30 6 * * 1,4", deliver: "origin",
                       skills: ["garden-care"]))

    static let topics = [
        ScheduleTopicChoice(id: "tower", projectID: "head", flightCode: "HJ001", title: "헤드와의 대화", projectName: "관제실", isHead: true,
                            members: ["atlas"]),
        ScheduleTopicChoice(id: "work", projectID: "p1", flightCode: "HJ036", title: "분기 보고", projectName: "업무", members: ["atlas", "nova"]),
        ScheduleTopicChoice(id: "study", projectID: "p2", flightCode: "HJ029", title: "영어 단어", projectName: "공부", members: ["mira"]),
    ]
}

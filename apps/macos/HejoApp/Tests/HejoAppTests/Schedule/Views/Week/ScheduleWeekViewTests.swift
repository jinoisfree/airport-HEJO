// 주간 화면을 실제 창에 띄워 주 옮기기와 칸마다 무엇을 고르는지 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("예약 주간 화면", .serialized, .oneWindow)
struct ScheduleWeekViewTests {
    static let week: ScheduleWeekState = {
        func item(_ key: String, _ name: String, _ day: Int, _ hour: Int, _ mark: ScheduleMark, count: Int? = nil) -> ScheduleWeekState.Item {
            .init(id: "\(key).\(day)", job: ScheduleSample.id(key), name: name, at: ScheduleFixture.date(2026, 12, day, hour), mark: mark, count: count)
        }
        return ScheduleWeekState(offset: 0, days: (21...27).map { day in
            var items = [item("brief", "아침 브리핑", day, 7, day <= 24 ? .ok : .next),
                         item("flight", "제주 항공권 가격 보기", day, 9, day < 24 ? .ok : .next, count: 5)]
            if day == 21 { items.append(item("news", "이번 주 새 소식 모음", day, 8, .missed)) }
            if day == 22 { items.append(item("hotel", "숙소 예약 확인", day, 15, .ok)) }
            if day <= 25 { items.append(item("mail", "분기 보고 답장 초안", day, 14, day < 24 ? .ok : day == 24 ? .needsAnswer : .next)) }
            if day <= 25 { items.append(item("words", "영어 단어 5개", day, 17, day < 24 ? .ok : .next)) }
            items.append(item("evening", "저녁 마무리", day, 21, day < 24 ? .ok : .next))
            return .init(date: ScheduleFixture.date(2026, 12, day), isToday: day == 24, items: items.sorted { $0.at < $1.at })
        })
    }()

    private func show(_ box: ScheduleBox<ScheduleWeekState>, selected: ScheduleID? = nil, size: CGSize = CGSize(width: 788, height: 654),
                      dark: Bool = true) -> NSWindow {
        SkillLibraryStage.show(size: size, dark: dark) {
            ScheduleWeekView(state: box.state, selected: selected, text: ScheduleFixture.text, send: box.send)
        }
    }

    private func press(_ window: NSWindow, _ id: String, _ box: ScheduleBox<ScheduleWeekState>, _ expected: ScheduleAction) async throws {
        let before = box.sent.count
        try await SkillLibraryStage.press(window, id)
        _ = await waitUntil(timeout: .seconds(5)) { box.sent.count > before }
        #expect(Array(box.sent.dropFirst(before)) == [expected], "\(id)")
    }

    @Test("이전·다음 주로 옮기고, 다른 주에서만 이번 주로가 보인다")
    func moveWeeks() async throws {
        let box = ScheduleBox(Self.week)
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.week.previous", box, .showWeek(-1))
        try await press(window, "schedule.week.next", box, .showWeek(1))
        #expect(!SkillLibraryStage.exists(window, "schedule.week.today"))
        #expect(try await SkillLibraryStage.node(window, "schedule.week.range").text == "12월 21일 ~ 12월 27일")

        box.state.offset = -2
        try await press(window, "schedule.week.today", box, .showWeek(0))
        try await press(window, "schedule.week.previous", box, .showWeek(-3))
        try await press(window, "schedule.week.next", box, .showWeek(-1))
    }

    @Test("칸을 누르면 그 예약을 고르고, 일곱 칸이 좁은 폭에서도 창 안에 있다", arguments: [704.0, 760.0, 788.0])
    func chips(width: Double) async throws {
        let box = ScheduleBox(Self.week)
        let window = show(box, selected: ScheduleSample.id("words"), size: CGSize(width: width, height: 654))
        defer { RowInteraction.close(window) }
        for id in ["news.21", "mail.24", "words.25", "evening.27"] {
            let job = ScheduleSample.id(String(id.split(separator: ".")[0]))
            try await press(window, "schedule.week.item.\(id)", box, .select(job))
        }
        let chips = RowInteraction.nodes(window).filter { $0.identifier?.hasPrefix("schedule.week.item.") == true }
        #expect(chips.count == Self.week.days.map(\.items.count).reduce(0, +))
        #expect(chips.allSatisfy { window.frame.insetBy(dx: -0.5, dy: -0.5).contains($0.frame) })
        #expect(Set(chips.map { $0.frame.minX.rounded() }).count == 7)
        #expect(chips.filter(\.isSelected).count == 5)
        let tops = Self.week.days.compactMap { day in
            chips.first { $0.identifier == "schedule.week.item.\(day.items[0].id)" }?.frame.maxY
        }
        #expect(tops.count == 7 && Set(tops).count == 1, "일곱 칸의 첫 줄이 같은 높이에 있다")
    }

    @Test("시각, 문제, 하루 횟수를 적는다")
    func words() async throws {
        let text = ScheduleFixture.text
        let item = { (id: String) in Self.week.days.flatMap(\.items).first { $0.id == id }! }
        #expect(ScheduleWeekView.words(item("brief.24"), text: text) == "07:00")
        #expect(ScheduleWeekView.words(item("mail.24"), text: text) == "14:00 답 필요")
        #expect(ScheduleWeekView.words(item("news.21"), text: text) == "08:00 놓침")
        #expect(ScheduleWeekView.words(item("flight.24"), text: text) == "09:00부터 5번")

        let window = show(ScheduleBox(Self.week))
        defer { RowInteraction.close(window) }
        #expect(try await SkillLibraryStage.node(window, "schedule.week.item.mail.24").label
            == "12월 24일(목) 14:00, 분기 보고 답장 초안, 내 답 기다림")
        #expect(try await SkillLibraryStage.node(window, "schedule.week.item.flight.24").label
            == "12월 24일(목) 09:00부터 5번, 제주 항공권 가격 보기, 예정")
        #expect(RowInteraction.nodes(window).contains { $0.text == "12월 24일(목), 오늘, 실행 5개" })
    }

    @Test("실행이 많거나 하나도 없는 주도 그린다", arguments: [true, false])
    func extremes(dark: Bool) async throws {
        var crowded = Self.week
        crowded.days[3].items = (0..<40).map {
            .init(id: "many.\($0)", job: ScheduleSample.id("many\($0)"), name: "이름이 아주 길어서 한 줄에는 도저히 들어가지 않는 예약 \($0)",
                  at: ScheduleFixture.date(2026, 12, 24, $0 / 2, $0 % 2 * 30), mark: .next)
        }
        let box = ScheduleBox(crowded)
        let window = show(box, dark: dark)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.week.item.many.0", box, .select(ScheduleSample.id("many0")))
        let days = crowded.days.map { ScheduleWeekState.Day(date: $0.date, isToday: $0.isToday, items: []) }
        box.state.days = days
        #expect(await waitUntil(timeout: .seconds(10)) { !SkillLibraryStage.exists(window, "schedule.week.item.many.0") })
        #expect(SkillLibraryStage.exists(window, "schedule.week.next"))
    }

    @Test("어둡게와 밝게 그린다", arguments: [true, false])
    func draws(dark: Bool) async throws {
        let window = show(ScheduleBox(Self.week), selected: ScheduleSample.id("words"), dark: dark)
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "schedule.week.item.mail.24")
        try SkillLibraryStage.snapshot(window, name: "V1-week-\(dark ? "dark" : "light")")
    }
}

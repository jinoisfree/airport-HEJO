// 견본 탭을 실제 창에 띄워 빈칸을 채우고 단추를 눌러 넘어오는 예약을 본다.
import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Observable
private final class TemplatesBox {
    var state = ScheduleTemplatesState(phase: .ready, blueprints: ScheduleTemplateFixture.builtin, topics: ScheduleTemplateFixture.topics)
    var query = ""
    var canChange = true
    private(set) var sent: [ScheduleAction] = []
    func send(_ action: ScheduleAction) { sent.append(action) }
}

@MainActor
@Suite("예약 견본 화면", .serialized, .oneWindow)
struct ScheduleTemplatesViewTests {
    private typealias Stage = SkillLibraryStage
    private static let staff = [ScheduleFixture.head, ScheduleFixture.mira, ScheduleFixture.nova]

    private func show(_ box: TemplatesBox, size: CGSize = CGSize(width: 1180, height: 720), dark: Bool = true) -> NSWindow {
        Stage.show(size: size, dark: dark) {
            ScheduleTemplatesView(state: box.state, query: box.query, staff: Self.staff, now: ScheduleFixture.now, canChange: box.canChange,
                                  text: ScheduleFixture.text, send: box.send)
                .padding(12)
        }
    }

    /// 누르고, 넘어온 일이 `expected`뿐인지 본다.
    private func press(_ window: NSWindow, _ id: String, _ box: TemplatesBox, _ expected: [ScheduleAction] = []) async throws {
        let before = box.sent.count
        try await Stage.press(window, id)
        _ = await waitUntil(timeout: .seconds(3)) { box.sent.count >= before + expected.count }
        #expect(Array(box.sent.dropFirst(before)) == expected, "\(id)")
    }

    /// `예약하기`를 눌러 넘어온 예약.
    private func create(_ window: NSWindow, _ box: TemplatesBox) async throws -> ScheduleDraft {
        let before = box.sent.count
        try await Stage.press(window, "schedule.template.create")
        _ = await waitUntil(timeout: .seconds(3)) { box.sent.count > before }
        try #require(box.sent.count == before + 1)
        guard case .createFromTemplate(let draft) = box.sent[before] else {
            Issue.record("예약하기가 다른 일을 보냈다: \(box.sent[before])")
            throw CancellationError()
        }
        return draft
    }

    private func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }

    private func write(_ window: NSWindow, _ text: String, in id: String) async throws {
        func search() -> SkillInputNSTextView? {
            window.contentView.flatMap { descendants($0).compactMap { $0 as? SkillInputNSTextView }.first { $0.accessibilityIdentifier() == id } }
        }
        _ = await waitUntil(timeout: .seconds(10)) { search() != nil }
        let field = try #require(search(), "입력칸 \(id)")
        window.makeFirstResponder(field)
        field.insertText(text, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
    }

    /// 받을 곳을 눌러 뜬 실제 메뉴의 항목을 읽고, `title`이 있으면 고른다.
    private func places(_ window: NSWindow, choose title: String? = nil) async throws -> [String] {
        try await ScheduleMenuHand.open(window, try await Stage.node(window, "schedule.template.place"), choose: title.map { [$0] } ?? []).titles
    }

    private func text(_ window: NSWindow, _ id: String) async throws -> String { Stage.text(try await Stage.node(window, id)) }

    @Test("견본을 고르고 빈칸, 직원, 받을 곳을 채워 예약한다")
    func fillAndCreate() async throws {
        let box = TemplatesBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(try await Stage.node(window, "schedule.template.morning-brief").isSelected, "처음에는 첫 견본이다")
        #expect(try await Stage.node(window, "schedule.template.first").label == "첫 실행 12월 25일(금) 오전 8:00")

        try await press(window, "schedule.template.news-digest", box)
        #expect(await waitUntil { RowInteraction.find(window, identifier: "schedule.template.field.count.3").count == 1 })
        try await write(window, "전기차", in: "schedule.template.field.topic")
        try await press(window, "schedule.template.field.recurrence.everyday", box)
        try await press(window, "schedule.template.field.count.3", box)
        #expect(try await Stage.node(window, "schedule.template.field.count.3").isSelected)
        #expect(try await !Stage.node(window, "schedule.template.field.count.5").isSelected)
        try await press(window, "schedule.template.staff.nova", box)
        #expect(try await places(window, choose: "HJ036 분기 보고, 업무") == ["관제실, 헤드와의 대화", "HJ036 분기 보고, 업무", "저장만 하기"])
        #expect(await waitUntil { RowInteraction.find(window, identifier: "schedule.template.place").first?.value == "HJ036 분기 보고, 업무" })
        #expect(try await text(window, "schedule.template.ask").contains("전기차의 새 소식을 3개까지 골라 줘. 전에 보낸 것은 빼 줘"))
        #expect(try await text(window, "schedule.template.when").contains("매일 오후 6:00"))

        let draft = try await create(window, box)
        #expect(draft.name == "관심 소식 모음")
        #expect(draft.ask == "전기차의 새 소식을 3개까지 골라 줘. 전에 보낸 것은 빼 줘")
        #expect(draft.profile == "nova")
        #expect(draft.destination == .topic("work"))
        #expect(ScheduleRule.hermes(draft.rule, now: ScheduleFixture.now) == "0 18 * * *")

        // 다른 견본에 다녀와도 채운 빈칸이 남고, 직원과 받을 곳은 이어진다.
        try await press(window, "schedule.template.habit-checkin", box)
        let habit = try await create(window, box)
        #expect(habit.ask == "오늘 책 20분 읽기, 했는지 물어봐 줘")
        #expect(habit.profile == "nova")
        try await press(window, "schedule.template.news-digest", box)
        #expect(try await create(window, box) == draft)
        try await press(window, "schedule.template.edit", box, [.newFromDraft(draft)])
    }

    @Test("시각을 고치면 일정과 첫 실행이 따라간다")
    func time() async throws {
        let box = TemplatesBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        _ = try await Stage.node(window, "schedule.template.create")
        func picker() -> NSDatePicker? { window.contentView.flatMap { descendants($0).compactMap { $0 as? NSDatePicker }.first } }
        try #require(await waitUntil(timeout: .seconds(10)) { picker() != nil })
        let field = try #require(picker())
        #expect(ScheduleFixture.text.clock(field.dateValue) == "08:00")
        field.dateValue = ScheduleFixture.date(2001, 1, 15, 17, 45)
        _ = field.sendAction(field.action, to: field.target)
        #expect(await waitUntil { RowInteraction.find(window, identifier: "schedule.template.first").first?.label == "첫 실행 12월 24일(목) 오후 5:45" })
        let draft = try await create(window, box)
        #expect(ScheduleRule.hermes(draft.rule, now: ScheduleFixture.now) == "45 17 * * *")
        #expect(draft.rule.timeZone == "Asia/Seoul")
        #expect(draft.destination == .topic("tower"))
        #expect(draft.profile == "atlas")
    }

    @Test("채워야 하는 칸이 비면 예약하기만 잠그고, 채우면 풀린다. 스킬은 쉬운 이름으로 보인다")
    func blank() async throws {
        let box = TemplatesBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.template.price-watch", box)
        #expect(try await text(window, "schedule.template.problem").contains("‘무엇을 볼까요’ 칸을 채워 주세요."))
        #expect(try await text(window, "schedule.template.when").contains("6시간마다, 스킬 가격 지켜보기"))
        try await press(window, "schedule.template.create", box)
        #expect(Stage.isEnabled(try await Stage.node(window, "schedule.template.edit")))
        try await write(window, "제주 항공권", in: "schedule.template.field.item")
        #expect(await waitUntil { !Stage.exists(window, "schedule.template.problem") })
        let draft = try await create(window, box)
        #expect(draft.ask == "제주 항공권의 가격을 보고, 정한 값보다 내려가면 알려 줘")
        #expect(draft.skills == ["product-price-monitor"])
    }

    @Test("저장만 하기를 고르면 대화로 받지 않는다")
    func saveOnly() async throws {
        let box = TemplatesBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        _ = try await places(window, choose: "저장만 하기")
        #expect(await waitUntil { RowInteraction.find(window, identifier: "schedule.template.place").first?.value == "저장만 하기" })
        #expect(try await create(window, box).destination == ScheduleDraft.Destination.none)
    }

    @Test("저장 중, 끊김, 오류")
    func locked() async throws {
        let box = TemplatesBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        let buttons = ["schedule.template.create", "schedule.template.edit"]
        func locks(_ expected: Bool) async -> Bool {
            await waitUntil(timeout: .seconds(5)) {
                buttons.allSatisfy { RowInteraction.find(window, identifier: $0).first.map(Stage.isEnabled) == !expected }
            }
        }
        #expect(await locks(false))
        box.state.saving = true
        #expect(await locks(true))
        #expect(try await text(window, "schedule.template.create").contains("예약하는 중"))
        for id in buttons { try await press(window, id, box) }
        box.state.saving = false
        box.state.error = "저장하지 못했어요"
        #expect(await locks(false))
        #expect(try await text(window, "schedule.template.error").contains("저장하지 못했어요"))
        box.canChange = false
        #expect(await locks(true))
        for id in buttons { try await press(window, id, box) }
        // 끊겨도 견본은 고를 수 있고 채운 빈칸은 남는다.
        try await press(window, "schedule.template.on-this-day", box)
        #expect(try await Stage.node(window, "schedule.template.on-this-day").isSelected)
    }

    @Test("찾기, 읽는 중, 읽지 못함, 견본 없음")
    func phases() async throws {
        let box = TemplatesBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(try await Stage.node(window, "schedule.templates.header").text == "견본, 16개")
        box.query = "한주"
        #expect(await waitUntil { RowInteraction.find(window, identifier: "schedule.templates.header").first?.text == "견본, 2개" })
        #expect(!Stage.exists(window, "schedule.template.morning-brief"))
        #expect(Stage.exists(window, "schedule.template.pass"), "고른 견본의 빈칸은 그대로다")
        box.query = "없는 말"
        try await press(window, "schedule.templates.clear", box, [.clearFilters])
        box.query = ""

        // 새로 읽지 못해도 먼저 읽은 견본은 쓸 수 있다.
        box.state.phase = .failed("서버가 답하지 않았어요")
        try await press(window, "schedule.templates.retry", box, [.retryTemplates])
        #expect(Stage.exists(window, "schedule.template.morning-brief"))

        box.state.blueprints = []
        #expect(await waitUntil { !Stage.exists(window, "schedule.template.pass") })
        #expect(Stage.allText(window).contains("견본을 불러오지 못했어요"))
        #expect(Stage.allText(window).contains("서버가 답하지 않았어요"))
        try await press(window, "schedule.templates.retry", box, [.retryTemplates])
        box.state.phase = .loading
        #expect(await waitUntil { Stage.allText(window).contains("견본을 불러오고 있어요") })
        box.state.phase = .ready
        #expect(await waitUntil { Stage.allText(window).contains("견본이 없어요") })
    }

    @Test("16종에 없는 견본은 원문으로 보이고 그대로 예약된다")
    func foreign() async throws {
        let box = TemplatesBox()
        box.state.blueprints.append(ScheduleTemplateFixture.foreign)
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.template.garden:watering", box)
        #expect(await waitUntil { Stage.allText(window).contains("Hermes가 준 원문이에요.") })
        #expect(try await text(window, "schedule.template.when").contains("매주 월·목 오전 6:30, 스킬 garden-care"))
        #expect(try await create(window, box).ask == "Remind the user to water the plants.")
    }

    @Test("좁은 창에서도 단추와 카드가 창 안에 있다. 어둡게와 밝게 모두 그려진다", arguments: [true, false])
    func layout(dark: Bool) async throws {
        let box = TemplatesBox()
        for (name, size) in [("wide", CGSize(width: 1220, height: 730)), ("small", CGSize(width: 900, height: 560))] {
            let window = show(box, size: size, dark: dark)
            defer { RowInteraction.close(window) }
            for id in ["schedule.template.create", "schedule.template.edit", "schedule.template.morning-brief", "schedule.template.pass"] {
                let frame = try await Stage.node(window, id).frame
                #expect(window.frame.contains(frame), "\(name) \(id)")
            }
            try Stage.snapshot(window, name: "V4-templates-\(name)-\(dark ? "dark" : "light")")
            try await press(window, "schedule.template.important-mail", box)
            _ = try await Stage.node(window, "schedule.template.field.criteria")
            try Stage.snapshot(window, name: "V4-templates-mail-\(name)-\(dark ? "dark" : "light")")
        }
    }
}

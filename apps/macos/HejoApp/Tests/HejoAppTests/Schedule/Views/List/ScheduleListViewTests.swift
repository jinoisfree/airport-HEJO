// 목록과 빈 화면을 실제 창에 띄워 단추마다 맞는 일이 한 번 가는지, 잠김·긴 이름·화살표 키·스크롤을 본다.
import AppKit
import ApplicationServices
import SwiftUI
import Testing

@testable import HejoApp

extension ScheduleSample {
    /// 확정 시안의 목록 열두 줄.
    static let list: ScheduleListState = {
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { ScheduleFixture.date(2026, 12, day, hour, minute) }
        func row(_ id: ScheduleID, _ name: String, _ staff: ScheduleStaff, _ rhythm: String, _ place: String, last: (ScheduleMark, Date)?,
                 next: Date?, _ condition: ScheduleCondition = .scheduled, _ edit: (inout ScheduleRow) -> Void = { _ in }) -> ScheduleRow {
            var row = ScheduleRow(id: id, name: name, staff: staff, condition: condition, last: last?.0, lastAt: last?.1, next: next,
                                  rhythm: rhythm, place: place, isOn: condition != .paused && condition != .finished)
            edit(&row)
            return row
        }
        let f = ScheduleFixture.self
        return ScheduleListState(sections: [
            ScheduleSection(kind: .attention, rows: [
                row(id("mail"), "분기 보고 답장 초안", f.nova, "평일", "HJ036 업무", last: (.needsAnswer, at(24, 14)), next: at(25, 14)) {
                    $0.problem = "답장 1통을 보내도 되는지 묻고 기다리는 중이에요"; $0.quick = .answer
                },
                row(chart, "반년 지출 흐름", f.head, "매일", "아티팩트", last: (.failed, at(24, 8)), next: at(25, 8)) {
                    $0.problem = "가계부 자료를 읽지 못했어요"; $0.source = .artifact
                },
                row(id("news"), "이번 주 새 소식 모음", f.mira, "매주 월", "관제실 외 1곳", last: (.missed, at(21, 8, 30)), next: at(28, 8, 30)) {
                    $0.problem = "서버가 꺼져 있어서 실행하지 못했어요"; $0.quick = .rerun
                },
            ]),
            ScheduleSection(kind: .upcoming, rows: [
                row(id("words"), "영어 단어 5개", f.mira, "평일", "HJ029 공부", last: (.ok, at(23, 17)), next: at(24, 17)),
                row(id("flight"), "제주 항공권 가격 보기", f.mira, "3시간마다", "저장만", last: (.ok, at(24, 15)), next: at(24, 18)) {
                    $0.source = .agent
                },
                row(id("evening"), "저녁 마무리", f.head, "매일", "관제실", last: (.ok, at(23, 21, 30)), next: at(24, 21, 30)),
                row(id("brief"), "아침 브리핑", f.head, "매일", "관제실", last: (.ok, at(24, 7)), next: at(25, 7)),
                row(id("fee"), "관리비 내는 날", f.head, "매월 25일", "HJ038 집", last: (.ok, ScheduleFixture.date(2026, 11, 25, 10)), next: at(25, 10)),
                row(id("report"), "주간 업무 보고 초안", f.nova, "매주 금", "HJ036 업무 외 1곳", last: (.ok, at(18, 16)), next: at(25, 16)),
                row(id("move"), "이사 업체에 전화하기", f.head, "한 번", "HJ031 집", last: nil, next: at(26, 11)),
            ]),
            ScheduleSection(kind: .paused, rows: [
                row(id("stretch"), "스트레칭 알림", f.head, "2시간마다", "관제실", last: (.ok, at(18, 18)), next: nil, .paused),
            ]),
            ScheduleSection(kind: .finished, rows: [
                row(id("hotel"), "숙소 예약 확인", f.mira, "한 번", "HJ035 여행", last: (.ok, at(22, 15)), next: nil, .finished) { $0.canToggle = false },
            ]),
        ], total: 12)
    }()
}

/// 고른 줄만 모델처럼 되돌려 넣는다.
@MainActor
@Observable
private final class ListBox {
    var state = ScheduleSample.list
    var selected: ScheduleID?
    var canChange = true
    private(set) var sent: [ScheduleAction] = []

    func send(_ action: ScheduleAction) {
        sent.append(action)
        if case .select(let id) = action { selected = id }
    }
}

@MainActor
@Suite("예약 목록 화면", .serialized, .oneWindow)
struct ScheduleListViewTests {
    private func show(_ box: ListBox, size: CGSize = CGSize(width: 788, height: 760), dark: Bool = true) -> NSWindow {
        SkillLibraryStage.show(size: size, dark: dark) {
            ScheduleListView(state: box.state, now: ScheduleFixture.now, selected: box.selected, canChange: box.canChange,
                             text: ScheduleFixture.text, send: box.send)
        }
    }

    private func press(_ window: NSWindow, _ id: String, _ box: ListBox, _ expected: ScheduleAction) async throws {
        let before = box.sent.count
        try await SkillLibraryStage.press(window, id)
        _ = await waitUntil(timeout: .seconds(5)) { box.sent.count > before }
        #expect(Array(box.sent.dropFirst(before)) == [expected], "\(id)")
    }

    /// 스위치는 AppKit 단추라 합성 마우스 대신 접근성 누르기로 바꾼다.
    private func flip(_ window: NSWindow, _ key: String) async throws {
        let element = try await SkillLibraryStage.node(window, "schedule.switch.\(key)").element
        #expect(inNestedRunLoop { AXUIElementPerformAction(element, kAXPressAction as CFString) } == .success)
    }

    @Test("줄은 고르고, 빠른 단추와 스위치는 줄을 고르지 않고 제 일만 한다")
    func everyButton() async throws {
        let box = ListBox()
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.row.atlas.words", box, .select(ScheduleSample.id("words")))
        #expect(try await SkillLibraryStage.node(window, "schedule.row.atlas.words").isSelected)
        try await press(window, "schedule.row.artifact.chart", box, .select(ScheduleSample.chart))
        try await press(window, "schedule.quick.atlas.mail", box, .openTopic(ScheduleSample.id("mail")))
        try await press(window, "schedule.quick.atlas.news", box, .run(ScheduleSample.id("news")))
        #expect(!SkillLibraryStage.exists(window, "schedule.quick.artifact.chart"), "빠른 단추가 없는 줄")

        for (key, id, on) in [("atlas.words", ScheduleSample.id("words"), false), ("atlas.stretch", ScheduleSample.id("stretch"), true),
                              ("artifact.chart", ScheduleSample.chart, false)] {
            let before = box.sent.count
            try await flip(window, key)
            _ = await waitUntil(timeout: .seconds(5)) { box.sent.count > before }
            #expect(Array(box.sent.dropFirst(before)) == [.setOn(id, on)], "\(key)")
        }
        #expect(!SkillLibraryStage.exists(window, "schedule.switch.atlas.hotel"), "끝난 예약에는 스위치가 없다")
    }

    @Test("줄 이름에 직원, 다음 실행, 마지막 결과, 까닭이 있고 묶음마다 수를 센다")
    func spoken() async throws {
        let window = show(ListBox())
        defer { RowInteraction.close(window) }
        #expect(try await SkillLibraryStage.node(window, "schedule.row.atlas.words").label
            == "영어 단어 5개, 미라, 평일, HJ029 공부, 다음 실행 오늘 17:00, 마지막 결과 어제 성공")
        #expect(try await SkillLibraryStage.node(window, "schedule.row.artifact.chart").label
            == "반년 지출 흐름, 아티팩트 갱신, 아틀라스, 매일, 아티팩트, 다음 실행 내일 08:00, 마지막 결과 오늘 실패, 가계부 자료를 읽지 못했어요")
        #expect(try await SkillLibraryStage.node(window, "schedule.quick.atlas.news").label == "이번 주 새 소식 모음 다시 실행")
        #expect(try await SkillLibraryStage.node(window, "schedule.switch.atlas.words").label == "영어 단어 5개 켜기")
        for (kind, words) in [("attention", "확인 필요, 3개"), ("upcoming", "예정, 7개"), ("paused", "멈춤, 1개"), ("finished", "끝남, 1개")] {
            #expect(try await SkillLibraryStage.node(window, "schedule.section.\(kind)").text == words)
        }
    }

    @Test("연결이 끊기면 바꾸는 단추만 잠그고 줄은 고를 수 있다")
    func locked() async throws {
        let box = ListBox()
        box.canChange = false
        let window = show(box)
        defer { RowInteraction.close(window) }
        for id in ["schedule.quick.atlas.mail", "schedule.quick.atlas.news", "schedule.switch.atlas.words", "schedule.switch.atlas.stretch"] {
            #expect(!SkillLibraryStage.isEnabled(try await SkillLibraryStage.node(window, id)), "\(id)")
        }
        try await SkillLibraryStage.press(window, "schedule.quick.atlas.news")
        #expect(!box.sent.contains(.run(ScheduleSample.id("news"))))
        try await press(window, "schedule.row.atlas.brief", box, .select(ScheduleSample.id("brief")))
    }

    @Test("다른 묶음으로 옮겨 간 줄은 새 내용으로 바뀐다", arguments: [false, true])
    func movedRowShowsItsNewContent(selected: Bool) async throws {
        let box = ListBox()
        let id = ScheduleSample.list.sections[0].rows[2].id
        if selected { box.selected = id }
        box.state.sections[0].rows[2].busy = true  // 누른 단추의 요청이 가는 중
        let window = show(box)
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "schedule.row.\(id.token)")

        var row = box.state.sections[0].rows.remove(at: 2)
        (row.problem, row.quick, row.last, row.busy) = (nil, nil, .ok, false)
        box.state.sections[1].rows.append(row)
        try await expectRow(window, row)
        #expect(SkillLibraryStage.isEnabled(try await SkillLibraryStage.node(window, "schedule.switch.\(id.token)")))

        // 옮겨 간 뒤의 변화도 보인다
        box.state.sections[1].rows.removeLast()
        (row.condition, row.isOn, row.next) = (.paused, false, nil)
        box.state.sections[2].rows.append(row)
        try await expectRow(window, row)
        #expect(isOn(try await SkillLibraryStage.node(window, "schedule.switch.\(id.token)")) == false)
    }

    private func isOn(_ node: AXNode) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node.element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private func expectRow(_ window: NSWindow, _ row: ScheduleRow) async throws {
        let words = ScheduleRowWords(row, now: ScheduleFixture.now, text: ScheduleFixture.text).spoken
        var label: String?
        for _ in 0..<50 where label != words {
            label = try await SkillLibraryStage.node(window, "schedule.row.\(row.id.token)").label
            if label != words { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(label == words)
    }

    @Test("요청 중이거나 실행 중이면 빠른 단추가 없고, 요청 중인 스위치는 잠긴다")
    func progress() async throws {
        let box = ListBox()
        box.state.sections[0].rows[2].busy = true
        box.state.sections[0].rows[0].condition = .running
        let window = show(box)
        defer { RowInteraction.close(window) }
        #expect(!SkillLibraryStage.isEnabled(try await SkillLibraryStage.node(window, "schedule.switch.atlas.news")))
        #expect(!SkillLibraryStage.exists(window, "schedule.quick.atlas.news"))
        #expect(!SkillLibraryStage.exists(window, "schedule.quick.atlas.mail"))
        #expect(SkillLibraryStage.isEnabled(try await SkillLibraryStage.node(window, "schedule.switch.atlas.mail")))
    }

    @Test("찾기 결과가 없으면 조건을 지울 수 있고, 조건이 없으면 단추가 없다")
    func noMatch() async throws {
        let box = ListBox()
        box.state = ScheduleListState(sections: [], total: 12, filtered: true)
        let window = show(box)
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.list.clear", box, .clearFilters)
        #expect(SkillLibraryStage.allText(window).contains("맞는 예약이 없어요"))
        box.state = ScheduleListState()
        #expect(await waitUntil(timeout: .seconds(10)) { !SkillLibraryStage.exists(window, "schedule.list.clear") })
        #expect(SkillLibraryStage.allText(window).contains("아직 예약이 없어요"))
    }

    @Test("이름과 까닭이 아주 길어도 단추가 창 밖으로 밀리지 않는다", arguments: [704.0, 760.0])
    func longNames(width: Double) async throws {
        let box = ListBox()
        for section in box.state.sections.indices {
            for row in box.state.sections[section].rows.indices {
                box.state.sections[section].rows[row].name = String(repeating: "아주 긴 예약 이름 ", count: 12)
                box.state.sections[section].rows[row].place = String(repeating: "긴 대화 이름 ", count: 12)
                if section == 0 { box.state.sections[section].rows[row].problem = String(repeating: "긴 까닭 ", count: 30) }
            }
        }
        let window = show(box, size: CGSize(width: width, height: 760))
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "schedule.quick.atlas.mail")
        let nodes = RowInteraction.nodes(window).filter { node in
            ["schedule.row.", "schedule.quick.", "schedule.switch."].contains { node.identifier?.hasPrefix($0) == true }
        }
        #expect(nodes.count >= 20)
        for node in nodes {
            #expect(node.frame.minX >= window.frame.minX && node.frame.maxX <= window.frame.maxX, "\(node.identifier ?? "")")
            if node.identifier?.hasPrefix("schedule.row.") == true { #expect(node.frame.height == ScheduleListPlan.rowHeight) }
        }
        try SkillLibraryStage.snapshot(window, name: "V1-list-long-\(Int(width))")
    }

    @Test("화살표 키로 묶음을 넘어 옮기고, 고른 줄이 가려지지 않게 목록이 따라간다")
    func arrowKeys() async throws {
        let box = ListBox()
        let window = show(box, size: CGSize(width: 760, height: 340))
        defer { RowInteraction.close(window) }
        try await press(window, "schedule.row.atlas.mail", box, .select(ScheduleSample.id("mail")))
        let order = ScheduleSample.list.sections.flatMap(\.rows).map(\.id)
        for id in order.dropFirst() {
            try key(window, NSDownArrowFunctionKey, 125)
            #expect(await waitUntil(timeout: .seconds(5)) { box.selected == id && covered(window, id) == false }, "\(id.token)")
        }
        try key(window, NSDownArrowFunctionKey, 125)
        for id in order.dropLast().reversed() {
            try key(window, NSUpArrowFunctionKey, 126)
            #expect(await waitUntil(timeout: .seconds(5)) { box.selected == id && covered(window, id) == false }, "\(id.token)")
        }
        #expect(box.sent.count == order.count * 2 - 1, "끝에서 더 눌러도 보내지 않는다")
    }

    @Test("다른 곳에서 고른 줄이 가려져 있으면 보이게 옮긴다")
    func revealsOutsideSelection() async throws {
        let box = ListBox()
        let window = show(box, size: CGSize(width: 760, height: 340))
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "schedule.row.atlas.mail")
        box.selected = ScheduleSample.id("stretch")
        #expect(await waitUntil(timeout: .seconds(5)) { covered(window, ScheduleSample.id("stretch")) == false })
    }

    @Test("아래에 가려진 수를 알리고 누르면 내려가며, 끝에서는 사라진다")
    func more() async throws {
        let box = ListBox()
        let window = show(box, size: CGSize(width: 760, height: 340))
        defer { RowInteraction.close(window) }
        // 340에서 보이는 것: 제목 28, 줄 3개, 제목 28, 줄 2개(끝 336). 열두 줄 가운데 일곱이 남는다.
        #expect(try await SkillLibraryStage.node(window, "schedule.list.more").text == "아래에 7개 더")
        for _ in 0..<4 where SkillLibraryStage.exists(window, "schedule.list.more") {
            let before = try await SkillLibraryStage.node(window, "schedule.list.more").text
            try await SkillLibraryStage.press(window, "schedule.list.more")
            #expect(await waitUntil(timeout: .seconds(5)) {
                RowInteraction.find(window, identifier: "schedule.list.more").first?.text != before
            })
        }
        #expect(await waitUntil(timeout: .seconds(5)) { !SkillLibraryStage.exists(window, "schedule.list.more") })
        #expect(covered(window, ScheduleSample.id("hotel")) == false)
        #expect(box.sent.isEmpty)
    }

    /// 줄이 위에 붙은 제목이나 창 끝에 가려졌는가. 그려지지 않았으면 `nil`.
    private func covered(_ window: NSWindow, _ id: ScheduleID) -> Bool? {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let frame = RowInteraction.find(window, identifier: "schedule.row.\(id.token)").first?.frame, let view = window.contentView else { return nil }
        let box = window.convertToScreen(view.convert(view.bounds, to: nil))
        let bottom = SkillLibraryStage.exists(window, "schedule.list.more") ? ScheduleListPlan.moreHeight : 0
        return frame.maxY > box.maxY - ScheduleListPlan.headerHeight + 0.5 || frame.minY < box.minY + bottom - 0.5
    }

    private func key(_ window: NSWindow, _ character: Int, _ code: UInt16) throws {
        let text = String(Character(UnicodeScalar(character)!))
        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
    }

    // MARK: 그림

    @Test("안내판과 목록을 앱과 같은 크기로 어둡게, 밝게 그린다", arguments: [true, false])
    func draws(dark: Bool) async throws {
        for (name, size) in [("wide", CGSize(width: 1192, height: 654)), ("small", CGSize(width: 1164, height: 534))] {
            let window = SkillLibraryStage.show(size: size, dark: dark) {
                VStack(spacing: 14) {
                    ScheduleBoardView(state: ScheduleSample.board, now: ScheduleFixture.now, selected: ScheduleSample.id("words"),
                                      text: ScheduleFixture.text, send: { _ in })
                    HStack(spacing: 12) {
                        ScheduleListView(state: ScheduleSample.list, now: ScheduleFixture.now, selected: ScheduleSample.id("words"), canChange: true,
                                         text: ScheduleFixture.text, send: { _ in })
                        Color.clear.frame(width: 392)
                    }
                }
            }
            defer { RowInteraction.close(window) }
            _ = try await SkillLibraryStage.node(window, "schedule.list.more")
            try SkillLibraryStage.snapshot(window, name: "V1-list-\(name)-\(dark ? "dark" : "light")")
        }
    }
}

@MainActor
@Suite("예약이 없을 때의 화면", .serialized, .oneWindow)
struct ScheduleEmptyViewTests {
    private func show(_ box: ScheduleBox<Bool>, size: CGSize = CGSize(width: 1164, height: 534), dark: Bool = true) -> NSWindow {
        SkillLibraryStage.show(size: size, dark: dark) {
            ScheduleEmptyView(staff: [ScheduleFixture.head], canChange: box.state, send: box.send)
        }
    }

    // 문장은 확정 시안의 견본 여섯 개(design.html의 EX)다.
    private static let sentences = [
        "매일 아침 7시에 오늘 일정, 날씨, 급한 메일을 정리해 줘", "3시간마다 메일을 보고 답이 급한 것만 알려 줘",
        "매주 일요일 오후 6시에 이번 주에 한 일과 남은 일을 정리해 줘", "평일 오후 6시에 관심 분야의 새 소식 다섯 개를 골라 줘",
        "6시간마다 이 상품 가격을 보고 내려가면 알려 줘: ", "매월 25일 오전 10시에 관리비 낼 날이라고 알려 줘",
    ]

    @Test("견본을 누르면 그 문장으로 창을 열고, 나머지 단추도 제 일을 한다")
    func buttons() async throws {
        let box = ScheduleBox(true)
        let window = show(box)
        defer { RowInteraction.close(window) }
        var steps: [(String, ScheduleAction)] = [
            ("schedule.empty.new", .newSchedule(text: "", profile: nil)), ("schedule.empty.talk", .talkToHead),
            ("schedule.empty.templates", .selectTab(.templates)),
        ]
        steps += Self.sentences.enumerated().map { ("schedule.empty.example.\($0)", .newSchedule(text: $1, profile: nil)) }
        for (id, action) in steps {
            let node = try await SkillLibraryStage.node(window, id)
            #expect(window.frame.contains(node.frame) && node.text?.isEmpty == false, "\(id)")
            let before = box.sent.count
            await SkillClick.click(window, node)
            _ = await waitUntil(timeout: .seconds(5)) { box.sent.count > before }
            #expect(Array(box.sent.dropFirst(before)) == [action], "\(id)")
        }
    }

    @Test("연결이 끊기면 만드는 단추를 잠그고 견본 보기는 남긴다")
    func locked() async throws {
        let box = ScheduleBox(false)
        let window = show(box)
        defer { RowInteraction.close(window) }
        for id in ["schedule.empty.new", "schedule.empty.talk", "schedule.empty.example.0"] {
            #expect(!SkillLibraryStage.isEnabled(try await SkillLibraryStage.node(window, id)), "\(id)")
            try await SkillLibraryStage.press(window, id)
        }
        try await SkillLibraryStage.press(window, "schedule.empty.templates")
        _ = await waitUntil(timeout: .seconds(5)) { !box.sent.isEmpty }
        #expect(box.sent == [.selectTab(.templates)])
    }

    @Test("어둡게와 밝게 그린다", arguments: [true, false])
    func draws(dark: Bool) async throws {
        let window = show(ScheduleBox(true), dark: dark)
        defer { RowInteraction.close(window) }
        _ = try await SkillLibraryStage.node(window, "schedule.empty.new")
        try SkillLibraryStage.snapshot(window, name: "V1-empty-\(dark ? "dark" : "light")")
    }
}

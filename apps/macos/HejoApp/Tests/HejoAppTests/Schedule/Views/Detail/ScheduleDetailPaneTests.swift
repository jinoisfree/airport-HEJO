// 상세 안의 작은 창(T4의 V2 해당분): 덧붙여 실행, 시각 정하기, 실행 멈추기, 멈춘 이유, 메모장.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("예약 상세의 작은 창", .serialized, .oneWindow)
struct ScheduleDetailPaneTests {
    typealias F = ScheduleDetailFixture

    // MARK: 이번만 덧붙여 실행

    @Test("덧붙여 실행은 1분 안에 시작한다고 알리고 쓴 말을 넘긴다")
    func runWith() async throws {
        let stage = ScheduleDetailStage(F.words { $0.pane = .runWith })
        defer { stage.close() }
        #expect(await stage.waitFor("1분 안에 시작해요."))
        #expect(try await !stage.enabled("schedule.pane.runWith.go"), "빈 말로는 실행하지 않는다")
        try await stage.enter(in: "schedule.pane.runWith.words")
        #expect(stage.box.sent.isEmpty)

        try await stage.write("  오늘은 영어로 써 줘 ", in: "schedule.pane.runWith.words")
        try await stage.press("schedule.pane.runWith.go", expect: [.runWith(F.id, "오늘은 영어로 써 줘")])
        try await stage.enter(in: "schedule.pane.runWith.words")
        #expect(stage.box.sent.count == 2, "Enter로도 실행한다")

        // 실패해도 쓴 말이 남는다.
        stage.box.state.error = "시간이 넘었어요"
        #expect(await stage.waitFor("시간이 넘었어요"))
        #expect(try await stage.field("schedule.pane.runWith.words").string == "  오늘은 영어로 써 줘 ")

        stage.knobs.canChange = false
        #expect(await stage.waitEnabled("schedule.pane.runWith.go", false))
        try await stage.enter(in: "schedule.pane.runWith.words")
        #expect(stage.box.sent.count == 2, "끊긴 동안에는 Enter도 넘기지 않는다")
        try await stage.press("schedule.pane.close", expect: [.closePane])
        try await stage.escape(in: "schedule.pane.runWith.words")
        #expect(stage.box.sent.last == .closePane && stage.box.sent.count == 4)
    }

    // MARK: 시각 정하기

    @Test("반복 예약: 원래 일정은 그대로라고 알리고 고른 시각을 넘긴다. 지난 시각은 고를 수 없다")
    func at() async throws {
        let stage = ScheduleDetailStage(F.words { $0.pane = .at(revive: false) })
        defer { stage.close() }
        #expect(await stage.waitFor("그때 한 번 더 실행해요. 원래 일정은 그대로예요."))
        let picker = try await stage.datePicker()
        let earliest = try #require(picker.minDate)
        #expect(earliest > ScheduleFixture.now && earliest <= ScheduleFixture.now.addingTimeInterval(60))
        #expect(picker.dateValue == F.at(12, 24, 17))
        #expect(picker.timeZone == ScheduleFixture.seoul)

        try await stage.pick(F.at(12, 26, 9, 30))
        try await stage.press("schedule.pane.at.go", expect: [.runAt(F.id, F.at(12, 26, 9, 30))])

        // 창을 열어 둔 사이 고른 시각이 지나면 막는다.
        stage.knobs.now = F.at(12, 26, 9, 30)
        #expect(await stage.waitFor("지금보다 뒤의 시각을 골라 주세요."))
        #expect(await stage.waitEnabled("schedule.pane.at.go", false))
        try await stage.press("schedule.pane.at.go")
        try await stage.press("schedule.pane.close", expect: [.closePane])
    }

    @Test("끝난 예약은 되살린다고 알린다")
    func revive() async throws {
        let stage = ScheduleDetailStage(F.words { $0.condition = .finished; $0.next = nil; $0.pane = .at(revive: true) })
        defer { stage.close() }
        #expect(await stage.waitFor("끝난 예약을 되살려 그때 한 번 실행해요."))
        #expect(!stage.shows("원래 일정은 그대로예요."))
        try await stage.press("schedule.pane.at.go", expect: [.runAt(F.id, F.at(12, 24, 17))])
    }

    // MARK: 실행 멈추기

    @Test("멈추는 이유는 비워도 되고 200자를 넘으면 보내지 않는다")
    func stop() async throws {
        let stage = ScheduleDetailStage(F.words { $0.condition = .running; $0.primary = .stop; $0.pane = .stop })
        defer { stage.close() }
        try await stage.press("schedule.pane.stop.go", expect: [.stop(F.id, reason: "")])
        try await stage.write("잘못 눌렀어요", in: "schedule.pane.stop.reason")
        try await stage.press("schedule.pane.stop.go", expect: [.stop(F.id, reason: "잘못 눌렀어요")])
        try await stage.write(String(repeating: "가", count: 201), in: "schedule.pane.stop.reason")
        #expect(await stage.waitFor("1자 넘었어요"))
        try await stage.press("schedule.pane.stop.go")

        try await stage.write("그만", in: "schedule.pane.stop.reason")
        stage.box.state.primary = .stopping
        #expect(await stage.waitEnabled("schedule.pane.stop.go", false))
        try await stage.press("schedule.pane.stop.go")
        try await stage.press("schedule.pane.close", expect: [.closePane])
    }

    // MARK: 멈춘 이유

    @Test("멈춘 예약은 이유를 적고 다시 켤 수 있다. 저장되기 전까지 쓴 글이 남는다")
    func paused() async throws {
        let stage = ScheduleDetailStage(F.words { $0.condition = .paused; $0.pauseNote = "여행 중"; $0.menu = [.resume, .delete] })
        defer { stage.close() }
        #expect(try await stage.field("schedule.pane.paused.note").string == "여행 중")
        #expect(stage.find("schedule.pane.paused.save").isEmpty, "고치기 전에는 저장 단추가 없다")
        try await stage.write("출장 중", in: "schedule.pane.paused.note")
        try await stage.press("schedule.pane.paused.save", expect: [.setPauseNote(F.id, "출장 중")])
        stage.box.state.error = "저장하지 못했어요"
        #expect(await stage.waitFor("저장하지 못했어요"))
        #expect(try await stage.field("schedule.pane.paused.note").string == "출장 중")

        stage.box.state.pauseNote = "출장 중"
        #expect(await stage.waitGone("schedule.pane.paused.save"))
        try await stage.press("schedule.pane.paused.resume", expect: [.setOn(F.id, true)])
        stage.knobs.canChange = false
        #expect(await stage.waitEnabled("schedule.pane.paused.resume", false))
    }

    // MARK: 메모장

    @Test("메모장을 읽는 중과 읽지 못함")
    func notesPhases() async throws {
        let stage = ScheduleDetailStage(F.words { $0.pane = .notes(ScheduleNotesState()) })
        defer { stage.close() }
        #expect(await stage.waitFor("메모장을 읽고 있어요"))
        #expect(stage.shows("비밀번호나 키 같은 비밀값은 적지 마세요."))
        stage.box.state.pane = .notes(ScheduleNotesState(phase: .failed("이 Hermes에서는 메모장을 쓸 수 없어요")))
        #expect(await stage.waitFor("이 Hermes에서는 메모장을 쓸 수 없어요"))
        #expect(stage.find("schedule.pane.notes.add").isEmpty)
        try await stage.press("schedule.pane.notes.reload", expect: [.reloadNotes])
        try await stage.press("schedule.pane.close", expect: [.closePane])
    }

    @Test("새 메모: 여러 줄 그대로 넘기고, 실패하면 남고, 저장되면 칸이 빈다")
    func notesAdd() async throws {
        let stage = ScheduleDetailStage(F.words { $0.pane = .notes(F.notes()) })
        defer { stage.close() }
        #expect(try await !stage.enabled("schedule.pane.notes.add"))
        let value = "아침 7시\n점심 12시"
        try await stage.write(" 본 항공편 ", in: "schedule.pane.notes.name")
        #expect(await stage.waitEnabled("schedule.pane.notes.add", false), "내용이 없으면 적지 않는다")
        try await stage.write(value, in: "schedule.pane.notes.value")
        try await stage.press("schedule.pane.notes.add", expect: [.setNote(key: "본 항공편", value: value)])

        stage.box.state.pane = .notes(F.notes { $0.saving = "본 항공편" })
        #expect(await stage.waitEnabled("schedule.pane.notes.add", false))
        #expect(try await !stage.enabled("schedule.note.지난 최저가.remove"), "한 번에 하나만 저장한다")
        #expect(stage.shows("본 항공편 저장하는 중"))
        stage.box.state.pane = .notes(F.notes { $0.error = "저장하지 못했어요" })
        #expect(await stage.waitFor("저장하지 못했어요"))
        #expect(try await stage.field("schedule.pane.notes.value").string == value)

        stage.box.state.pane = .notes(F.notes([ScheduleNote(key: "본 항공편", value: value), ScheduleNote(key: "지난 최저가", value: "89,000원")]))
        let name = try await stage.field("schedule.pane.notes.name"), body = try await stage.field("schedule.pane.notes.value")
        #expect(await waitUntil { name.string.isEmpty && body.string.isEmpty })
    }

    @Test("이름이 겹치면 고치기가 된다고 알리고, 고칠 수 없는 메모는 덮지 않는다")
    func notesSameName() async throws {
        let stage = ScheduleDetailStage(F.words {
            $0.pane = .notes(F.notes([ScheduleNote(key: "지난 최저가", value: "89,000원"), ScheduleNote(key: "긴 기록", value: "앞부분", editable: false)]))
        })
        defer { stage.close() }
        try await stage.write("지난 최저가", in: "schedule.pane.notes.name")
        try await stage.write("79,000원", in: "schedule.pane.notes.value")
        #expect(await stage.waitFor("같은 이름의 메모가 있어요. 저장하면 그 메모를 고쳐요."))
        #expect(try await stage.node("schedule.pane.notes.add").spoken == "고치기")
        try await stage.press("schedule.pane.notes.add", expect: [.setNote(key: "지난 최저가", value: "79,000원")])

        try await stage.write("긴 기록", in: "schedule.pane.notes.name")
        #expect(await stage.waitEnabled("schedule.pane.notes.add", false))
        try await stage.press("schedule.pane.notes.add")
        // 온전히 읽지 못한 메모는 보기만 한다.
        #expect(stage.shows("앞부분"))
        #expect(stage.find("schedule.note.긴 기록.remove").isEmpty && stage.find("schedule.note.긴 기록.value").isEmpty)

        try await stage.write(String(repeating: "이", count: 129), in: "schedule.pane.notes.name")
        #expect(await stage.waitFor("1자 넘었어요"))
        try await stage.press("schedule.pane.notes.add")
        try await stage.write("큰 메모", in: "schedule.pane.notes.name")
        // 한글은 3바이트라 5,462자면 16,384바이트를 넘는다.
        try await stage.write(String(repeating: "가", count: 5462), in: "schedule.pane.notes.value")
        #expect(await stage.waitFor("메모가 너무 길어요."))
        #expect(try await !stage.enabled("schedule.pane.notes.add"))
    }

    @Test("적힌 메모를 고치고 되돌리고 지운다. 목록이 다시 와도 고치던 글이 남는다")
    func notesEdit() async throws {
        let stage = ScheduleDetailStage(F.words { $0.pane = .notes(F.notes()) })
        defer { stage.close() }
        let field = "schedule.note.지난 최저가.value"
        #expect(stage.find("schedule.note.지난 최저가.save").isEmpty)
        try await stage.write("85,000원", in: field)
        try await stage.press("schedule.note.지난 최저가.save", expect: [.setNote(key: "지난 최저가", value: "85,000원")])
        // 직원이 그 사이 다른 메모를 적었다.
        stage.box.state.pane = .notes(F.notes([ScheduleNote(key: "마지막 확인", value: "오늘 15:00"), ScheduleNote(key: "지난 최저가", value: "89,000원")]))
        #expect(await stage.waitFor("마지막 확인"))
        #expect(try await stage.field(field).string == "85,000원")
        try await stage.press("schedule.note.지난 최저가.revert")
        let reverted = try await stage.field(field)
        #expect(await waitUntil { reverted.string == "89,000원" })

        // 창을 닫았다 열어도 쓰던 글이 남고, 저장되면 저장 단추가 사라진다.
        try await stage.write("80,000원", in: field)
        try await stage.escape(in: field)
        #expect(stage.box.sent.last == .closePane)
        stage.box.state.pane = nil
        #expect(await stage.waitGone("schedule.pane.notes"))
        stage.box.state.pane = .notes(F.notes())
        #expect(try await stage.field(field).string == "80,000원")
        stage.box.state.pane = .notes(F.notes([ScheduleNote(key: "지난 최저가", value: "80,000원")]))
        #expect(await stage.waitGone("schedule.note.지난 최저가.save"))

        try await stage.press("schedule.note.지난 최저가.remove", expect: [.removeNote(key: "지난 최저가")])
        #expect(try await stage.node("schedule.note.지난 최저가.remove").label == "지난 최저가 지우기")
        stage.knobs.canChange = false
        #expect(await stage.waitEnabled("schedule.note.지난 최저가.remove", false))
    }

    @Test("다른 예약을 고르면 쓰던 글이 옮겨 가지 않는다")
    func draftsStayWithTheirSchedule() async throws {
        let stage = ScheduleDetailStage(F.words { $0.pane = .notes(F.notes()) })
        defer { stage.close() }
        try await stage.write("85,000원", in: "schedule.note.지난 최저가.value")
        try await stage.write("새 메모", in: "schedule.pane.notes.name")
        stage.box.state = ScheduleDetailState(
            id: F.otherID, name: "분기 보고 답장 초안", staff: ScheduleFixture.nova, condition: .scheduled, caption: "HJ036 회사 일",
            ask: "초안을 써 줘", when: "평일 오후 2:00", pane: .notes(F.notes()))
        #expect(await stage.waitFor("초안을 써 줘"))
        #expect(try await stage.field("schedule.note.지난 최저가.value").string == "89,000원")
        #expect(try await stage.field("schedule.pane.notes.name").string == "")

        stage.box.state.pane = .runWith
        try await stage.write("영어로", in: "schedule.pane.runWith.words")
        stage.box.state = F.words { $0.pane = .runWith }
        #expect(await stage.waitFor("여행에서 쓸 영어 단어"))
        #expect(try await stage.field("schedule.pane.runWith.words").string == "")
    }
}

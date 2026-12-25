// 안내판을 실제 창에 띄워 다음 실행의 말, 오늘의 표시마다 무엇을 고르는지 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

/// 확정 시안의 예시 예약(2026-12-24 16:22). 안내판·목록·주간 시험이 함께 쓴다.
enum ScheduleSample {
    static func id(_ key: String) -> ScheduleID { .job(profile: "atlas", jobID: key) }
    static let chart = ScheduleID.artifact("chart")

    static let board: ScheduleBoardState = {
        func event(_ id: ScheduleID, _ name: String, _ hour: Int, _ minute: Int, _ mark: ScheduleMark, repeats: Bool = false,
                   count: Int? = nil) -> ScheduleBoardState.Event {
            .init(id: "\(id.token).\(hour)\(minute)", job: id, name: name, at: ScheduleFixture.date(2026, 12, 24, hour, minute), mark: mark,
                  repeats: repeats, count: count)
        }
        return ScheduleBoardState(
            headline: .init(id: id("words"), name: "영어 단어 5개", staff: ScheduleFixture.mira, place: "HJ029 공부",
                            at: ScheduleFixture.date(2026, 12, 24, 17), running: false),
            events: [
                event(id("brief"), "아침 브리핑", 7, 0, .ok),
                event(chart, "반년 지출 흐름", 8, 0, .failed),
                event(id("flight"), "제주 항공권 가격 보기", 9, 0, .ok, repeats: true, count: 5),
                event(id("flight"), "제주 항공권 가격 보기", 12, 0, .ok, repeats: true),
                event(id("flight"), "제주 항공권 가격 보기", 15, 0, .ok, repeats: true),
                event(id("mail"), "분기 보고 답장 초안", 14, 0, .needsAnswer),
                event(id("words"), "영어 단어 5개", 17, 0, .next),
                event(id("flight"), "제주 항공권 가격 보기", 18, 0, .next, repeats: true),
                event(id("flight"), "제주 항공권 가격 보기", 21, 0, .next, repeats: true),
                event(id("evening"), "저녁 마무리", 21, 30, .next),
            ])
    }()
}

@MainActor
@Suite("예약 안내판 화면", .serialized, .oneWindow)
struct ScheduleBoardViewTests {
    private func show(_ box: ScheduleBox<ScheduleBoardState>, selected: ScheduleID? = nil, width: CGFloat = 1192, dark: Bool = true) -> NSWindow {
        SkillLibraryStage.show(size: CGSize(width: width, height: 126), dark: dark) {
            ScheduleBoardView(state: box.state, now: ScheduleFixture.now, selected: selected, text: ScheduleFixture.text, send: box.send)
        }
    }

    // 1164는 앱 창의 최소 너비(1252)에서 메뉴와 오른쪽 여백을 뺀 값이다.
    @Test("표시마다 그 예약을 한 번 고르고, 이름에 시각과 결과가 있다", arguments: [1164.0, 1192.0])
    func everyMarkSelects(width: Double) async throws {
        let box = ScheduleBox(ScheduleSample.board)
        let window = show(box, selected: ScheduleSample.id("words"), width: width)
        defer { RowInteraction.close(window) }
        for event in ScheduleSample.board.events {
            let node = try await SkillLibraryStage.node(window, "schedule.board.event.\(event.id)")
            #expect(node.label == "\(ScheduleFixture.text.clock(event.at)) \(event.name), \(event.mark.label)")
            #expect(node.isSelected == (event.job == ScheduleSample.id("words")))
            #expect(window.frame.contains(node.frame))
            let before = box.sent.count
            await SkillClick.click(window, node)
            _ = await waitUntil(timeout: .seconds(5)) { box.sent.count > before }
            #expect(Array(box.sent.dropFirst(before)) == [.select(event.job)], "\(event.id)")
        }
    }

    @Test("다음 실행, 실행 중, 켜진 예약 없음을 말한다")
    func headline() async throws {
        let box = ScheduleBox(ScheduleSample.board)
        let window = show(box)
        defer { RowInteraction.close(window) }
        let label = { RowInteraction.find(window, identifier: "schedule.board.next").first?.label }
        #expect(await waitUntil(timeout: .seconds(10)) {
            label() == "다음 실행, 영어 단어 5개, 12월 24일(목) 오후 5:00, 38분 뒤, 미라, HJ029 공부"
        })

        box.state.headline = .init(id: ScheduleSample.id("mail"), name: "메일", staff: ScheduleFixture.nova, place: "관제실",
                                   at: ScheduleFixture.date(2026, 12, 24, 16, 20), running: true)
        #expect(await waitUntil(timeout: .seconds(10)) { label() == "지금 실행 중, 메일, 오후 4:20 시작, 노바, 관제실" })

        box.state = ScheduleBoardState()
        #expect(await waitUntil(timeout: .seconds(10)) { label() == "다음 실행, 켜진 예약이 없어요" })
        #expect(!RowInteraction.nodes(window).contains { $0.identifier?.hasPrefix("schedule.board.event.") == true })
    }
}

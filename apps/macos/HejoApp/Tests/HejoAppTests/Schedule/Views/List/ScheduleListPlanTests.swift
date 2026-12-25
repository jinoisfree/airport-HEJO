// 목록 한 줄의 말과 화살표 키·`아래에 N개 더`의 계산. 기대하는 말은 확정 시안의 목록에서 정했다.
import Foundation
import Testing

@testable import HejoApp

@Suite("예약 목록의 말과 계산")
struct ScheduleListPlanTests {
    private static func row(_ condition: ScheduleCondition = .scheduled, _ edit: (inout ScheduleRow) -> Void = { _ in }) -> ScheduleRow {
        var row = ScheduleRow(id: ScheduleSample.id("a"), name: "영어 단어", staff: ScheduleFixture.mira, condition: condition,
                              last: .ok, lastAt: ScheduleFixture.date(2026, 12, 23, 17), next: ScheduleFixture.date(2026, 12, 24, 17),
                              rhythm: "평일", place: "HJ029 공부", isOn: true)
        edit(&row)
        return row
    }

    private static func words(_ row: ScheduleRow) -> ScheduleRowWords {
        ScheduleRowWords(row, now: ScheduleFixture.now, text: ScheduleFixture.text)
    }

    @Test("예정인 줄은 다음 실행을, 문제가 있는 줄은 그 실행을 먼저 보인다")
    func leading() {
        let plain = Self.words(Self.row())
        #expect(plain.time == "17:00" && plain.note == "오늘" && plain.alarm == nil && plain.nextLine == nil)
        #expect(plain.trailing == .last("어제 성공"))

        let failed = Self.words(Self.row {
            $0.last = .failed; $0.lastAt = ScheduleFixture.date(2026, 12, 24, 8); $0.next = ScheduleFixture.date(2026, 12, 25, 8)
            $0.problem = "가계부 자료를 읽지 못했어요"; $0.quick = .rerun
        })
        #expect(failed.time == "08:00" && failed.note == "오늘 실패" && failed.alarm == .failed)
        #expect(failed.nextLine == "다음 내일 08:00")
        #expect(failed.trailing == .quick(.rerun))
        #expect(failed.spoken.contains("가계부 자료를 읽지 못했어요") && failed.spoken.contains("마지막 결과 오늘 실패"))
    }

    @Test("넘어간 실패는 확인 필요로 보이지 않고 마지막 결과로만 남는다")
    func skipped() {
        let words = Self.words(Self.row { $0.last = .failed })
        #expect(words.time == "17:00" && words.alarm == nil && words.trailing == .last("어제 실패"))
    }

    @Test("멈춤, 끝남, 일정 오류, 기록 없음을 구분한다")
    func conditions() {
        let paused = Self.words(Self.row(.paused) { $0.next = nil; $0.isOn = false })
        #expect(paused.time == "멈춤" && paused.note == nil && paused.dimmed)

        let finished = Self.words(Self.row(.finished) { $0.next = nil; $0.lastAt = ScheduleFixture.date(2026, 12, 22, 15) })
        #expect(finished.time == "15:00" && finished.note == "12/22 화" && finished.dimmed)
        #expect(finished.trailing == .last("12/22 화 성공"))

        let broken = Self.words(Self.row(.broken) { $0.next = nil; $0.problem = "일정을 읽을 수 없어요" })
        #expect(broken.time == "–" && broken.note == "일정 오류" && broken.alarm == .failed)

        let fresh = Self.words(Self.row { $0.last = nil; $0.lastAt = nil })
        #expect(fresh.trailing == .last("기록 없음"))
        #expect(Self.words(Self.row(.stalled)).spoken.contains("실행기 멈춤"))
    }

    @Test("실행 중과 요청 중에는 빠른 단추 대신 진행을 보인다")
    func progress() {
        #expect(Self.words(Self.row(.running) { $0.quick = .rerun }).trailing == .running)
        #expect(Self.words(Self.row { $0.quick = .rerun; $0.busy = true }).trailing == .busy)
    }

    @Test("누가 만든 예약인지 표시한다")
    func tags() {
        #expect(Self.words(Self.row()).tag == nil)
        #expect(Self.words(Self.row { $0.source = .agent }).tag == "직원이 만듦")
        #expect(Self.words(Self.row { $0.source = .artifact }).tag == "아티팩트 갱신")
        #expect(Self.words(Self.row { $0.source = .hejoInternal }).tag == "HEJO 내부용")
    }

    private static let sections = [
        ScheduleSection(kind: .attention, rows: ["a", "b"].map(plainRow)),
        ScheduleSection(kind: .paused, rows: ["c"].map(plainRow)),
    ]

    private static func plainRow(_ key: String) -> ScheduleRow {
        ScheduleRow(id: ScheduleSample.id(key), name: key, staff: ScheduleFixture.mira, condition: .scheduled, rhythm: "", place: "", isOn: true)
    }

    @Test("화살표는 묶음을 넘어 다음 줄로 가고 끝에서 멈춘다")
    func neighbor() {
        let move = { (key: String?, step: Int) in
            ScheduleListPlan.neighbor(of: key.map(ScheduleSample.id), step: step, in: Self.sections)
        }
        #expect(move("b", 1) == ScheduleSample.id("c"))
        #expect(move("c", -1) == ScheduleSample.id("b"))
        #expect(move("a", -1) == nil && move("c", 1) == nil)
        #expect(move(nil, 1) == ScheduleSample.id("a"))
        #expect(move("없는 것", 1) == ScheduleSample.id("a"), "찾기로 사라진 줄을 고르고 있었으면 첫 줄로 간다")
        #expect(ScheduleListPlan.neighbor(of: nil, step: 1, in: []) == nil)
    }

    @Test("아래 끝 밑으로 절반 넘게 가려진 줄만 센다")
    func below() {
        // 제목 28, 줄 56 두 개, 제목 28, 줄 56 = 224. 줄의 가운데는 56, 112, 196이다.
        #expect(ScheduleListPlan.below(Self.sections, bottom: 224) == 0)
        #expect(ScheduleListPlan.below(Self.sections, bottom: 204) == 0)
        #expect(ScheduleListPlan.below(Self.sections, bottom: 203) == 1)
        #expect(ScheduleListPlan.below(Self.sections, bottom: 119) == 2)
        #expect(ScheduleListPlan.below(Self.sections, bottom: 0) == 3)
    }
}

// 안내판 시간줄의 자리 계산. 기대값은 확정 시안(design.html)의 규칙에서 정했다:
// 양 끝 여백 22, 새벽 예약이 없으면 6시부터, 이름표는 위·아래 두 줄에 고른 것 → 문제 → 예정 → 지난 것 순서로 자리를 잡는다.
import Foundation
import Testing

@testable import HejoApp

@Suite("예약 안내판의 자리 계산")
struct ScheduleBoardPlanTests {
    typealias Event = ScheduleBoardState.Event

    private static func event(_ name: String, _ hour: Int, _ minute: Int = 0, _ mark: ScheduleMark = .next, repeats: Bool = false,
                              count: Int? = nil) -> Event {
        Event(id: "\(name)-\(hour)-\(minute)", job: .job(profile: "atlas", jobID: name), name: name,
              at: ScheduleFixture.date(2026, 12, 24, hour, minute), mark: mark, repeats: repeats, count: count)
    }

    private static func plan(_ events: [Event], selected: String? = nil, now: Date = ScheduleFixture.now, width: CGFloat = 900) -> ScheduleBoardPlan {
        ScheduleBoardPlan(events: events, now: now, selected: selected.map { .job(profile: "atlas", jobID: $0) }, width: width,
                          calendar: ScheduleFixture.calendar)
    }

    @Test("6시부터 24시까지 고르게 놓고, 더 이른 실행이 있으면 그 시각부터 그린다")
    func axis() {
        let day = Self.plan([Self.event("아침", 6), Self.event("낮", 15)], width: 944)
        // (944 - 44) / 18시간 = 한 시간에 50
        #expect(day.marks.map(\.x) == [22, 22 + 9 * 50])
        #expect(day.hours.first?.hour == 6)
        #expect(day.hours.last == ScheduleBoardPlan.Hour(hour: 24, x: 922))

        let dawn = Self.plan([Self.event("새벽", 3), Self.event("낮", 15)], width: 944)
        #expect(dawn.marks.first?.x == 22)
        #expect(dawn.hours.first?.hour == 4)
        #expect(Self.plan([]).marks.isEmpty)
    }

    @Test("예약이 몰려도 이름표가 서로, 지금 시각과, 판 끝과 겹치지 않는다", arguments: [500.0, 740.0, 930.0, 1300.0])
    func labelsNeverOverlap(width: Double) {
        let events = (0..<30).map { Self.event("이름이 꽤 긴 예약 \($0)번째", 6 + $0 % 18, $0 * 7 % 60, $0 % 5 == 0 ? .failed : .next) }
        let plan = Self.plan(events, selected: "이름이 꽤 긴 예약 17번째", width: width)
        #expect(plan.labels.count >= 4)
        for label in plan.labels {
            #expect(label.span.lowerBound >= 0 && label.span.upperBound <= width, "\(label.text)")
            if label.lane == .up { #expect(!label.span.overlaps(plan.nowSpan), "\(label.text)") }
            for other in plan.labels where other.id != label.id && other.lane == label.lane {
                #expect(!label.span.overlaps(other.span), "\(label.text) / \(other.text)")
            }
        }
        #expect(plan.labels.first?.selected == true, "고른 예약의 이름은 자리가 모자라도 보인다")
    }

    @Test("자리가 모자라면 문제, 예정, 지난 것 순서로 이름을 남긴다")
    func priority() {
        let plan = Self.plan([
            Self.event("지난 것", 9, 0, .ok), Self.event("다가올 것", 9, 1), Self.event("못 한 것", 9, 2, .failed),
        ])
        #expect(plan.marks.count == 3, "이름을 숨겨도 표시는 모두 있다")
        #expect(plan.labels.map(\.text) == ["실패 못 한 것", "다가올 것"])
    }

    @Test("이름표에 문제와 하루 횟수를 함께 적는다")
    func words() {
        #expect(ScheduleBoardPlan.text(Self.event("메일", 14, 0, .needsAnswer)) == "답 필요 메일")
        #expect(ScheduleBoardPlan.text(Self.event("메일", 14, 0, .missed)) == "놓침 메일")
        #expect(ScheduleBoardPlan.text(Self.event("메일", 14, 0, .undelivered)) == "못 보냄 메일")
        #expect(ScheduleBoardPlan.text(Self.event("메일", 14, 0, .ok)) == "메일")
        #expect(ScheduleBoardPlan.text(Self.event("항공권", 9, 0, .ok, repeats: true, count: 5)) == "항공권 5번")
        #expect(ScheduleBoardPlan.text(Self.event("항공권", 9, 0, .ok, repeats: true, count: 1)) == "항공권")
    }

    @Test("여러 번 도는 예약은 이름을 한 번만 적고, 붙은 점은 줄여도 실패한 실행은 남긴다")
    func dots() {
        let events = (0..<288).map {
            Self.event("5분마다", $0 / 12, $0 % 12 * 5, $0 == 101 ? .failed : .ok, repeats: true, count: $0 == 0 ? 288 : nil)
        }
        let plan = Self.plan(events)
        #expect(plan.labels.map(\.text) == ["5분마다 288번"])
        #expect(plan.marks.contains { $0.event.mark == .failed })
        let calm = plan.marks.filter { $0.event.mark == .ok }
        #expect(zip(calm, calm.dropFirst()).allSatisfy { $1.x - $0.x >= 14 })
        #expect(calm.count > 30)
    }

    @Test("늦은 밤에도 지금 시각의 글자가 판 안에 있다")
    func lateNight() {
        let plan = Self.plan([], now: ScheduleFixture.date(2026, 12, 24, 23, 40), width: 900)
        #expect(plan.nowSpan.upperBound <= 900)
        #expect(plan.nowSpan.contains(plan.nowX))
    }
}

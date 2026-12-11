// HEJO v1 10단계 추가 3(갈래 D). 가운데 영역 최소 너비(`CenterMetrics.minimumWidth` = 424)가 실제 뷰를 재어 정한 값인지 다시 잰다.
// 방법: ① 고정 칸 글자(FLIGHT·CREW·STATUS·DEPARTURES·필터·카드)의 자연 너비를 재서 칸에 들어가는지, ② 실제 `CenterView`에 너비를 제안해
// 스스로 답한 너비(`ViewProbe.reportedSize`)가 제안보다 크면 넘침(잘림·겹침)이라는 뜻이므로 최소 너비에서 넘치지 않고 그보다 좁으면 넘치는지 본다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct CenterMinimumWidthTests {
    static let minimum = TerminalColumnLayout.centerMinimum

    // 상수: 안내판 줄 360 = 78+96+26+116+36+8, 안내판 좌우 여백 24를 더해 384, 카드 좌우 40을 더해 424(직원 줄은 328이라 더 좁다).
    @Test func minimumIsBuiltFromTheMeasuredParts() {
        #expect(CenterMetrics.boardRowMinimum == CGFloat(360))
        #expect(CenterMetrics.boardMinimum == CGFloat(384))
        #expect(CenterMetrics.crewRowMinimum == CGFloat(328))
        #expect(CenterMetrics.minimumWidth == 424)
        #expect(TerminalColumnLayout.centerMinimum == 424)
    }

    // 안내판 열 이름: 칸에 한 줄로 다 보인다(CREW는 칸보다 2pt 넓어 옆 간격으로 넘치되 STATUS 글자와는 멀다).
    @Test func boardColumnLabelsFitTheirColumns() {
        func width(_ title: String) -> CGFloat { ViewProbe.naturalWidth(of: DeparturesBoard.columnLabel(title)) }
        #expect(width("FLIGHT") <= CenterMetrics.flightColumn)
        #expect(width("CREW") <= CenterMetrics.crewColumn + CenterMetrics.columnSpacing / 2)
        #expect(width("STATUS") <= CenterMetrics.statusColumn)
        // 주제 열 최소 안에 '주제' 글자가 들어간다.
        #expect(width("주제") <= CenterMetrics.topicColumnMinimum)
    }

    // 안내판 머리(DEPARTURES + ALL·ACTIVE·DONE): 세 자리 수 개수여도 최소 너비 안에 한 줄로 들어간다.
    @Test func boardHeaderFitsWithThreeDigitCounts() async {
        let counts = #"{"all":128,"active":104,"done":24}"#
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING"), Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: counts)))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.topics.counts?.all == 128 })
        let natural = ViewProbe.naturalWidth(of: DeparturesBoard(model: m).header)
        let available = Self.minimum - CenterMetrics.cardPadding * 2 - CenterMetrics.boardPadding * 2
        #expect(natural <= available, "안내판 머리 \(natural) > 안내판 안쪽 \(available)")
    }

    // 직원 카드: 이름·역할이 다 보이는 자연 너비(다섯 역할, 담당 아님)가 카드 최소 너비 안이다.
    @Test func crewCardsFitTheirMinimumWidth() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let project = try #require(h.model.selectedProject)
        let template = try #require(project.members.first)
        for role in ["researcher", "writer", "developer", "assistant", "analyst"] {
            var member = template
            member.role = role
            member.displayName = "Atlas"
            let natural = ViewProbe.naturalWidth(of: CrewCard(member: member, isLead: false))
            #expect(natural <= CenterMetrics.crewCardMinimum, "\(role): 카드 자연 너비 \(natural) > \(CenterMetrics.crewCardMinimum)")
        }
    }

    // 실제 가운데 영역: 최소 너비에서 넘치지 않고(안내판 열·직원 줄·프로젝트 머리·＋ 새 주제 버튼), 그보다 좁으면 넘친다 = 최소가 딱 맞다.
    // 장면: 기본, 고객 채널 연결됨(머리 칩이 더 길다), 아주 긴 프로젝트 이름·설명, 세 자리 수 개수.
    @Test func centerDoesNotOverflowAtItsMinimumAndOverflowsBelowIt() async throws {
        let counts = #"{"all":128,"active":104,"done":24}"#
        let longName = String(repeating: "아주 긴 프로젝트 이름 ", count: 8)
        let scenes: [(String, (MockHejoServer) -> Void)] = [
            ("기본", { _ in }),
            ("고객 채널 연결됨", { $0.plugin("GET", "/projects", .ok(Fixture.page([Fixture.projectWithChannel("proj_a", "랜딩 페이지", profile: "atlas", sources: ["instagram", "naver_talk"])]))) }),
            ("긴 이름·세 자리 개수", {
                $0.plugin("GET", "/projects", .ok(Fixture.page([Fixture.project("proj_a", longName)])))
                $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([Fixture.topic("topic_a", title: String(repeating: "긴 제목 ", count: 20), no: 1, status: "BOARDING")], counts: counts)))
            }),
        ]
        for (name, customize) in scenes {
            let h = await TerminalHarness.make(customize)
            defer { h.cleanup() }
            #expect(h.model.selectedProject != nil, "\(name): 프로젝트가 없다")
            let atMinimum = ViewProbe.reportedSize(of: CenterView(model: h.model), proposedWidth: Self.minimum)
            #expect(atMinimum.width <= Self.minimum, "\(name): 최소 너비 \(Self.minimum)에서 \(atMinimum.width)로 넘친다")
            let below = ViewProbe.reportedSize(of: CenterView(model: h.model), proposedWidth: Self.minimum - 24)
            #expect(below.width > Self.minimum - 24, "\(name): 최소보다 좁은데도 넘치지 않는다(최소가 너무 크다)")
            #expect(below.width == Self.minimum, "\(name): 줄일 수 없는 너비가 \(below.width) ≠ 최소 \(Self.minimum)")
        }
    }

    // '＋ 새 주제' 버튼은 가운데 영역 너비를 다 쓰고 줄바꿈 없이 한 줄이다(최소 너비에서도 한 줄 높이).
    @Test func newTopicButtonStaysOnOneLineAtTheMinimum() {
        let height = ViewProbe.fittingHeight(of: DashedButton(title: "＋ 새 주제", radius: 10) {}, width: Self.minimum - CenterMetrics.cardPadding * 2)
        #expect(height <= 44 && height >= 38, "버튼 높이 \(height)")
    }
}

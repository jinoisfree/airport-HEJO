// HEJO v1 10단계 추가 3(갈래 D). 가운데 영역 최소 너비(`CenterMetrics.minimumWidth` = 424)가 실제 뷰를 재어 정한 값인지 다시 잰다.
// 방법: ① 고정 칸 글자(FLIGHT·STATUS·DEPARTURES·필터·카드)의 자연 너비를 재서 칸에 들어가는지, ② 실제 `CenterView`에 너비를 제안해
// 스스로 답한 너비(`ViewProbe.reportedSize`)가 제안보다 크면 넘침(잘림·겹침)이라는 뜻이므로 최소 너비에서 넘치지 않고 그보다 좁으면 넘치는지 본다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct CenterMinimumWidthTests {
    static let minimum = TerminalColumnLayout.centerMinimum

    // 안내판 줄 360 = 66+162+108+16+8(ALERT 칸 64와 간격 8을 주제가 가져갔다), 안내판 좌우 여백 24를 더해 384, 카드 좌우 40을 더해 424.
    @Test func minimumIsBuiltFromTheMeasuredParts() {
        #expect(CenterMetrics.topicColumnMinimum == CGFloat(162))
        #expect(CenterMetrics.boardRowMinimum == CGFloat(360))
        #expect(CenterMetrics.boardMinimum == CGFloat(384))
        #expect(CenterMetrics.crewRowMinimum == CGFloat(328))
        #expect(CenterMetrics.minimumWidth == 424)
        #expect(TerminalColumnLayout.centerMinimum == 424)
    }

    // 안내판 열 이름: 칸에 한 줄로 다 보인다.
    @Test func boardColumnLabelsFitTheirColumns() {
        func width(_ title: String) -> CGFloat { ViewProbe.naturalWidth(of: DeparturesBoard.columnLabel(title)) }
        #expect(width("FLIGHT") <= CenterMetrics.flightColumn)
        #expect(width("STATUS") <= CenterMetrics.statusColumn)
        // 주제 열 최소 안에 '주제' 글자가 들어간다.
        #expect(width("주제") <= CenterMetrics.topicColumnMinimum)
    }

    // FLIGHT 일반 글자(줄과 같은 글꼴)와 STATUS 글자판이 고정 칸 안에 들어간다. 편명은 가장 긴 다섯 자리 번호까지 잰다.
    @Test func flightTextAndStatusTilesFitTheirFixedColumns() {
        for flightNo in [0, 1, 999, 99_999] {
            let flight = Text(BoardText.flightText(flightNo: flightNo)).font(.mono(12, .medium)).lineLimit(1)
            let natural = ViewProbe.naturalWidth(of: flight)
            #expect(natural <= CenterMetrics.flightColumn, "\(BoardText.flightText(flightNo: flightNo)) 너비 \(natural)")
        }
        let cases: [(TopicStatus, Bool, Bool)] = [
            (.holding, false, false), (.boarding, false, false), (.delayed, false, false),
            (.departed, false, false), (.departed, true, false), (.departed, false, true)
        ]
        for (status, reply, instagram) in cases {
            let display = BoardPresentation(status: status, hasUnreadReply: reply, isInstagramUnread: instagram)
            let tiles = ViewProbe.naturalWidth(of: BoardStatusTiles(presentation: display))
            #expect(tiles <= CenterMetrics.statusColumn, "\(display.kind.rawValue) 너비 \(tiles)")
        }
    }

    // 안내판에 ALERT 칸이 없다(머리줄 글자도, 줄의 알림 글자도 없다). FLIGHT는 글자판이 아닌 일반 글자다.
    @Test func departuresBoardHasNoAlertColumnAndPlainFlightText() throws {
        let view = try SourceFiles.terminalView("CenterView.swift")
        let board = try #require(view.range(of: "struct DeparturesBoard")).lowerBound
        let row = try #require(view.range(of: "struct DepartureRow")).lowerBound
        let popover = try #require(view.range(of: "struct AgentInfoPopover")).lowerBound
        let header = view[board..<row]
        let rowSource = view[row..<popover]
        #expect(!header.contains("\"ALERT\""), "안내판 머리줄에 ALERT가 남아 있다")
        #expect(!rowSource.contains("FlapTiles("), "FLIGHT가 아직 글자판이다")
        #expect(!rowSource.contains("BoardAlertText"), "줄에 ALERT 글자가 남아 있다")
        #expect(rowSource.contains("BoardText.flightText(flightNo:"))
        #expect(!view.contains("alertColumn"))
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
        for (name, customize) in scenes + [("선택 모드(아래 막대)", { _ in })] {
            let h = await TerminalHarness.make(customize)
            defer { h.cleanup() }
            #expect(h.model.selectedProject != nil, "\(name): 프로젝트가 없다")
            if name.hasPrefix("선택 모드") {
                #expect(await waitUntil { !h.model.displayedTopics.isEmpty })
                await h.model.perform(.startTopicBulk(checking: nil))
                await h.model.perform(.toggleAllTopicsChecked)
                #expect(h.model.topicBulk?.checked.isEmpty == false)
            }
            let center = CenterView(model: h.model).environment(\.agentPhotoStore, AgentPhotoStore(keys: NoPhotoKeys()))
            let atMinimum = ViewProbe.reportedSize(of: center, proposedWidth: Self.minimum)
            #expect(atMinimum.width <= Self.minimum, "\(name): 최소 너비 \(Self.minimum)에서 \(atMinimum.width)로 넘친다")
            let below = ViewProbe.reportedSize(of: center, proposedWidth: Self.minimum - 24)
            #expect(below.width > Self.minimum - 24, "\(name): 최소보다 좁은데도 넘치지 않는다(최소가 너무 크다)")
            #expect(below.width == Self.minimum, "\(name): 줄일 수 없는 너비가 \(below.width) ≠ 최소 \(Self.minimum)")
        }
    }

    // '+ New Topic' 버튼은 가운데 영역 너비를 다 쓰고 줄바꿈 없이 한 줄이다(최소 너비에서도 한 줄 높이).
    @Test func newTopicButtonStaysOnOneLineAtTheMinimum() {
        let height = ViewProbe.fittingHeight(of: DashedButton(title: DashedButton.newTopicTitle) {}, width: Self.minimum - CenterMetrics.cardPadding * 2)
        #expect(height <= 44 && height >= 38, "버튼 높이 \(height)")
    }

    // REQ-HV11-05: 출발 안내판에 늘 보이는 직원 열(열 머리 'CREW'와 줄마다의 동그란 아바타)이 없고, 그 폭 상수도 없다.
    // 줄은 FLIGHT·주제·STATUS 세 칸이며 주제 열이 남는 폭을 다 쓴다. 맡기고 기다리는 줄의 직원 사진은 주제 열 안에 들어가 폭을 늘리지 않는다.
    @Test func departuresBoardHasNoCrewColumn() throws {
        let view = try SourceFiles.terminalView("CenterView.swift")
        #expect(!view.contains("columnLabel(\"CREW\")"))
        #expect(!view.contains("crewColumn"))
        let board = try #require(view.range(of: "struct DeparturesBoard")).lowerBound
        let popover = try #require(view.range(of: "struct AgentInfoPopover")).lowerBound
        #expect(!view[board..<popover].contains("AvatarView"), "안내판 줄에 아바타가 남아 있다")
        let metrics = try String(contentsOf: RepositoryFiles.root.appendingPathComponent(
            "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/CenterMetrics.swift"), encoding: .utf8)
        #expect(!metrics.contains("crewColumn"))
        // 실제 줄: 넓은 폭에서 주제 열이 고정 두 칸과 간격을 뺀 나머지를 다 쓴다.
        let wide: CGFloat = 600
        let topic = try JSONDecoder().decode(Topic.self, from: Data(Fixture.topic("topic_a", title: "짧은 제목", no: 1).utf8))
        let row = ViewProbe.reportedSize(of: DepartureRow(topic: topic, isSelected: false), proposedWidth: wide, height: 40)
        #expect(row.width == wide, "줄 너비 \(row.width)")
        let crew = ["mira", "nova", "atlas", "juno"].map { WaitingCrew.Person(profile: $0, name: $0) }
        for width in [CenterMetrics.boardRowMinimum, wide] {
            let waiting = DepartureRow(topic: topic, isSelected: false, status: .boarding, crew: crew)
            #expect(ViewProbe.reportedSize(of: waiting, proposedWidth: width, height: 40).width == width)
        }
        #expect(CenterMetrics.boardRowMinimum == CenterMetrics.flightColumn + CenterMetrics.topicColumnMinimum
            + CenterMetrics.statusColumn + CenterMetrics.columnSpacing * 2 + CenterMetrics.boardRowPadding * 2)
    }
}

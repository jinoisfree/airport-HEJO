import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("아티팩트 목록 계산")
@MainActor
struct ArtifactGalleryRulesTests {
    private typealias Rules = ArtifactGalleryRules
    private typealias Fixture = ArtifactFixtureModel
    private let seoul = TimeZone(identifier: "Asia/Seoul")!

    private func item(_ id: String, _ updated: String) -> Artifact { Fixture.artifact(id, id, .document, updated: updated) }

    // MARK: 무엇을 보일까

    @Test func 상태마다_다른_것을_보인다() {
        func shown(_ phase: ArtifactPhase, _ query: ArtifactQuery = ArtifactQuery(), items: Bool = false, belt: Bool = false, trash: Int = 0) -> ArtifactGalleryBody {
            Rules.body(phase: phase, query: query, hasItems: items, hasBelt: belt, trash: trash)
        }
        #expect(shown(.loading) == .loading)
        #expect(shown(.loading, items: true) == .items)
        #expect(shown(.unsupported, items: true) == .unsupported)
        #expect(shown(.failed("서버 오류")) == .failed("서버 오류"))
        #expect(shown(.failed("서버 오류"), items: true) == .items)
        #expect(shown(.offline) == .blank)
        #expect(shown(.offline, items: true) == .items)
        #expect(shown(.ready) == .empty)
        #expect(shown(.ready, ArtifactQuery(sort: .title)) == .empty)
        #expect(shown(.ready, belt: true) == .blank)
        #expect(shown(.ready, ArtifactQuery(kind: .table)) == .noMatch)
        #expect(shown(.ready, ArtifactQuery(search: "보일러")) == .noMatch)
        #expect(shown(.ready, ArtifactQuery(scope: .trash)) == .trashEmpty)
        #expect(shown(.ready, ArtifactQuery(scope: .trash, search: "보일러"), trash: 2) == .noMatch)
        #expect(shown(.ready, ArtifactQuery(scope: .trash, search: "보일러"), trash: 0) == .trashEmpty)
    }

    // MARK: 묶음

    /// 지금은 서울 12월 22일 17:14다.
    @Test func 오늘_이번_주_달로_나누고_서버_순서를_지킨다() {
        let items = [
            item("a", "2026-12-22T01:00:00Z"), item("b", "2026-12-21T16:00:00Z"), item("c", "2026-12-18T00:00:00Z"),
            item("d", "2026-12-01T00:00:00Z"), item("e", "2026-11-30T00:00:00Z"), item("f", "2025-11-30T00:00:00Z"),
        ]
        let recent = Rules.sections(items, sort: .recent, hasMore: false, now: Fixture.now, timeZone: seoul)
        #expect(recent.map(\.title) == ["오늘", "이번 주", "12월", "11월", "2025년 11월"])
        #expect(recent.map { $0.items.map(\.id) } == [["a", "b"], ["c"], ["d"], ["e"], ["f"]])
        #expect(recent.map(\.count) == [2, 1, 1, 1, 1])

        let oldest = Rules.sections(items.reversed(), sort: .oldest, hasMore: true, now: Fixture.now, timeZone: seoul)
        #expect(oldest.map(\.title) == ["2025년 11월", "11월", "12월", "이번 주", "오늘"])
        #expect(oldest.last?.items.map(\.id) == ["b", "a"])
        #expect(oldest.map(\.count) == [1, 1, 1, 1, nil], "더 읽을 것이 있으면 마지막 묶음의 개수는 아직 모른다")

        let titled = Rules.sections(items, sort: .title, hasMore: false, now: Fixture.now, timeZone: seoul)
        #expect(titled.count == 1 && titled[0].title == nil && titled[0].items.map(\.id) == ["a", "b", "c", "d", "e", "f"])
        #expect(Rules.sections([], sort: .recent, hasMore: false, now: Fixture.now, timeZone: seoul).isEmpty)
    }

    // MARK: 글

    @Test func 끝_표시는_매일_갱신_형식_판의_차례다() {
        let pdf = ArtifactFile(name: "a.pdf", mime: "application/pdf", size: 1)
        #expect(Rules.tail(Fixture.artifact("a", "a", .file, version: 3, file: pdf, daily: true)) == "매일 갱신")
        #expect(Rules.tail(Fixture.artifact("a", "a", .file, version: 3, file: pdf)) == "PDF")
        #expect(Rules.tail(Fixture.artifact("a", "a", .document, version: 3)) == "3판")
        #expect(Rules.tail(Fixture.artifact("a", "a", .document)) == "")
    }

    @Test func 벨트_요약은_있는_것만_센다() {
        #expect(Rules.summary(ArtifactBelt(unread: [Fixture.standardItems[0]])) == "새 결과물 1개")
        let belt = ArtifactBelt(unread: Array(Fixture.standardItems.prefix(2)), requests: [
            Fixture.request("m1", "가", .working), Fixture.request("m2", "나", .failed),
            Fixture.request("m3", "다", .working, mode: .revise, artifactID: "art_jeju"), Fixture.request("m4", "라", .empty),
        ])
        #expect(Rules.summary(belt) == "새 결과물 2개, 만드는 중 1개, 고치는 중 1개, 실패 1개, 결과물 없음 1개")
    }

    @Test func 검색에_걸린_글은_첫_일치_앞을_줄이고_모두_강조한다() {
        let long = Rules.snippet("하나 둘 셋 넷 다섯 여섯 보일러와 배관, 보일러실", query: " 보일러 ")
        #expect(long.map(\.text) == ["…", "넷 다섯 여섯 ", "보일러", "와 배관, ", "보일러", "실"])
        #expect(long.map(\.marked) == [false, false, true, false, true, false])
        let short = Rules.snippet("A PDF file", query: "pdf")
        #expect(short.map(\.text) == ["A ", "PDF", " file"])
        #expect(short.map(\.marked) == [false, true, false])
        #expect(Rules.snippet("그대로", query: "없음").map(\.text) == ["그대로"])
    }

    // MARK: 열과 방향키

    @Test func 안내판은_좁아질수록_덜_중요한_열부터_뺀다() {
        #expect(ArtifactBoardColumn.visible(width: 932) == [.kind, .gate, .person, .date, .tail])
        #expect(ArtifactBoardColumn.visible(width: 612) == [.person, .date])
        #expect(ArtifactBoardColumn.visible(width: 340) == [])
        for width in stride(from: CGFloat(340), through: 1400, by: 20) {
            let used = ArtifactBoardColumn.visible(width: width).reduce(CGFloat(138)) { $0 + $1.width }
            #expect(width - used >= 200, "폭 \(width)에서 제목 자리가 모자란다")
        }
    }

    @Test func 방향키는_줄을_따라_옮기고_묶음을_넘는다() {
        let sections = [
            ArtifactGallerySection(id: "1", title: "오늘", items: ["a", "b", "c", "d", "e"].map { item($0, "") }, count: 5),
            ArtifactGallerySection(id: "2", title: "이번 주", items: ["f", "g"].map { item($0, "") }, count: 2),
        ]
        let rows = Rules.rows(sections, columns: 3)
        #expect(rows == [["a", "b", "c"], ["d", "e"], ["f", "g"]])
        #expect(Rules.step(from: nil, .down, rows: rows) == "a")
        #expect(Rules.step(from: "gone", .up, rows: rows) == "a")
        #expect(Rules.step(from: "c", .down, rows: rows) == "e", "아래 줄이 짧으면 그 줄의 끝")
        #expect(Rules.step(from: "e", .down, rows: rows) == "g")
        #expect(Rules.step(from: "g", .down, rows: rows) == "g")
        #expect(Rules.step(from: "f", .left, rows: rows) == "e")
        #expect(Rules.step(from: "c", .right, rows: rows) == "d")
        #expect(Rules.step(from: "a", .up, rows: rows) == "a" && Rules.step(from: "a", .left, rows: rows) == "a")
        #expect(Rules.step(from: "g", .right, rows: rows) == "g")
        #expect(Rules.step(from: nil, .down, rows: []) == nil)
    }

    @Test func 카드_열_수는_최소_폭_212와_간격_16으로_정한다() {
        #expect(Rules.columnCount(width: 100) == 1)
        #expect(Rules.columnCount(width: 439) == 1)
        #expect(Rules.columnCount(width: 440) == 2)
        #expect(Rules.columnCount(width: 612) == 2)
        #expect(Rules.columnCount(width: 932) == 4)
    }

    // MARK: 작은 종이

    @Test func 문서의_앞부분을_덩어리로_나눈다() {
        #expect(ArtifactSketch.blocks(markdown: #"|| ``a|b`` | c\|d |"#) == [.table([["", "a|b", "c|d"]])])
        let blocks = ArtifactSketch.blocks(markdown: """
        # 제주 **일정표**

        어른 둘, [렌터카](https://example.com) 기준

        | 날 | 오전 |
        | --- | :-: |
        | 첫째 | `공항` |

        ## 할 일
        - [ ] 예약
        - [x] 짐
        - 숲길
        2. 둘째
        ---
        > 인용
        """)
        #expect(blocks == [
            .heading(1, "제주 일정표"), .paragraph("어른 둘, 렌터카 기준"), .table([["날", "오전"], ["첫째", "공항"]]), .heading(2, "할 일"),
            .item(marker: "☐", "예약"), .item(marker: "☑", "짐"), .item(marker: "•", "숲길"), .item(marker: "2.", "둘째"), .rule, .paragraph("인용"),
        ])
        #expect(ArtifactSketch.blocks(markdown: "\n\n").isEmpty)
    }

    @Test func 표의_앞부분은_줄과_칸이다() {
        #expect(ArtifactSketch.blocks(Fixture.artifact("a", "a", .table, preview: "모델,무게\nA,1.4kg"))
            == [.table([["모델", "무게"], ["A", "1.4kg"]])])
    }
}

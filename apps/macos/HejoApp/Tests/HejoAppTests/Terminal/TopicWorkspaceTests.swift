import Foundation
import SwiftUI
import Testing
@testable import HejoApp

struct TopicWorkspaceTests {
    @Test(arguments: [564.0, 720.0, 889.0])
    func compactStudioUsesOnlyTwoColumns(width: Double) {
        let initial = TopicLayout(width: width, topics: 0, chat: 800, showsContent: false)
        for delta in [-5000.0, 0, 5000] {
            let layout = initial.dragging(chatEdge: true, by: delta)
            #expect(layout.content == 0 && layout.topics >= 174 && layout.chat >= 380)
            #expect(layout.topics + layout.chat + TopicLayout.divider == width)
        }
    }

    @Test func activityHasContinuousMotionAndFiveCycles() {
        let times = (0...1200).map { Double($0) / 60 }
        let phases = times.map { TopicActivity.phase(at: $0) }
        let turns = zip(phases, phases.dropFirst()).filter { $0 > $1 }
        #expect(turns.count == 5)
        for (a, b) in zip(phases, phases.dropFirst()) {
            let distance = b < a ? b + 1 - a : b - a
            #expect(abs(distance - 1 / (60 * 3.8)) < 1e-10)
        }
        for cycle in 0...5 {
            #expect(abs(TopicActivity.opacity(at: Double(cycle) * 2.6) - 1) < 1e-10)
            #expect(TopicActivity.opacity(at: Double(cycle) * 2.6 + 1.3) < 0.5)
        }
    }

    @Test(arguments: [1024.0, 1520.0])
    func independentEdges(width: Double) {
        let initial = TopicLayout(width: width, topics: 0, chat: 0)
        let left = initial.dragging(chatEdge: false, by: 5000)
        #expect(left.topics == 174)
        #expect(left.chat == initial.chat)
        let right = initial.dragging(chatEdge: true, by: 5000)
        #expect(right.chat == 380)
        #expect(right.content == initial.content)
        #expect(initial.dragging(chatEdge: false, by: -5000).content == 280)
        #expect(initial.dragging(chatEdge: true, by: -5000).topics == 174)
        #expect(initial.content + initial.topics + initial.chat == width - 20)
    }

    @Test func filterAfterSearch() {
        let rows: [TopicRowData] = (0..<4).map { (index: Int) -> TopicRowData in
            TopicRowData(id: String(index), title: "주제 \(index)", preview: index == 1 ? "Memo" : "",
                         completed: index >= 2, busy: index == 0)
        }
        let all = TopicResults(rows, search: "주제")
        #expect(all.rows(.all).count == 4)
        #expect(all.rows(.active).map(\.id) == ["0", "1"])
        #expect(all.rows(.completed).map(\.id) == ["2", "3"])
        let result = TopicResults(rows, search: " memo ")
        #expect(result.rows(.all).map(\.id) == ["1"])
        #expect(result.rows(.completed).isEmpty)
    }

    // T-A1
    @Test func archivedRowsHaveTheirOwnTab() {
        func row(_ id: String, completed: Bool, archived: Bool) -> TopicRowData {
            TopicRowData(id: id, title: "주제 \(id)", preview: "", completed: completed, busy: true, archived: archived)
        }
        let rows = [row("a", completed: false, archived: false), row("b", completed: true, archived: false),
                    row("c", completed: false, archived: true), row("d", completed: true, archived: true)]
        let results = TopicResults(rows, search: "")
        #expect(results.rows(.all).map(\.id) == ["a", "b"])
        #expect(results.rows(.active).map(\.id) == ["a"])
        #expect(results.rows(.completed).map(\.id) == ["b"])
        #expect(results.rows(.archived).map(\.id) == ["c", "d"])
        #expect(TopicListFilter.allCases.map { results.rows($0).count } == [2, 1, 1, 2])

        let plain = Array(rows.prefix(2))
        let unarchived = TopicResults(plain, search: "")
        #expect(unarchived.rows(.all) == plain)
        #expect(unarchived.rows(.active) == plain.filter { !$0.completed })
        #expect(unarchived.rows(.completed) == plain.filter(\.completed))
        #expect(unarchived.rows(.archived).isEmpty)
    }

    // T-A1
    @Test func tabsFollowSelection() {
        let standard = TopicSelection(rows: [], selectedID: nil, search: .constant(""), filter: .constant(.archived),
                                      select: { _ in }, create: {}, toggleCompletion: {})
        #expect(standard.filters.map(standard.label) == ["전체", "진행 중", "완료"])
        #expect(standard.current == .all)

        var studio = standard
        studio.filters = TopicListFilter.allCases
        studio.shortLabels = true
        #expect(studio.filters.map(studio.label) == ["전체", "진행", "완료", "보관"])
        #expect(studio.current == .archived)
    }

    // T-A2
    @Test func archivedCardIsQuiet() {
        let archived = TopicCard(row: TopicRowData(id: "1", title: "주제", preview: "", completed: false,
                                                   busy: true, archived: true),
                                 selected: false, compact: false, narrow: false)
        #expect(archived.statusText == "보관")
        #expect(archived.statusAccessibilityLabel == "보관")
        #expect(!archived.working)

        let busy = TopicCard(row: TopicRowData(id: "2", title: "주제", preview: "", completed: false, busy: true),
                             selected: false, compact: false, narrow: false)
        #expect(busy.statusText == "진행 중")
        #expect(busy.statusAccessibilityLabel == "작업 중")
        #expect(busy.working)
    }

    @Test func linkTracksOnlyVisibleSelection() {
        let viewport = CGRect(x: 0, y: 40, width: 240, height: 300)
        let row = CGRect(x: 7, y: 20, width: 226, height: 60)
        #expect(TopicLayout.linkY(row: row, viewport: viewport) == 60)
        #expect(TopicLayout.linkY(row: row.offsetBy(dx: 0, dy: -31), viewport: viewport) == nil)
        #expect(TopicLayout.linkY(row: row.offsetBy(dx: 0, dy: 400), viewport: viewport) == nil)
    }
}

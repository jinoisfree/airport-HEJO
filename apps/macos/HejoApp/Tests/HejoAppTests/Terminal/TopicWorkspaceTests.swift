import Foundation
import Testing
@testable import HejoApp

struct TopicWorkspaceTests {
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

    @Test func linkTracksOnlyVisibleSelection() {
        let viewport = CGRect(x: 0, y: 40, width: 240, height: 300)
        let row = CGRect(x: 7, y: 20, width: 226, height: 60)
        #expect(TopicLayout.linkY(row: row, viewport: viewport) == 60)
        #expect(TopicLayout.linkY(row: row.offsetBy(dx: 0, dy: -31), viewport: viewport) == nil)
        #expect(TopicLayout.linkY(row: row.offsetBy(dx: 0, dy: 400), viewport: viewport) == nil)
    }
}

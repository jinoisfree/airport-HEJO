import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct SubtaskLayoutTests {
    private static func topic(_ number: Int, status: String = "DEPARTED", tasks: Int = 0) -> String {
        let base = Fixture.topic("t\(number)", title: "주제 \(number)", no: number, status: status)
        guard tasks > 0 else { return base }
        let items = (0..<tasks).map { #"{"id":"s\#($0)","title":"작은 일 \#($0)","state":"working"}"# }
        return String(base.dropLast()) + #","subtasks":{"revision":"r","items":[\#(items.joined(separator: ","))]}}"#
    }

    private func show(_ model: TerminalModel, measure: ((String, CGFloat) -> Void)? = nil) -> CoverableWindow {
        NSApplication.shared.finishLaunching()
        let window = CoverableWindow(contentRect: NSRect(x: 80, y: 80, width: 460, height: 360),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: DeparturesBoard(measureRow: measure, model: model)
            .environment(\.hejoReduceMotion, false).memoryPhotos())
        window.orderFront(nil)
        return window
    }

    private func views<T: NSView>(_ node: NSView?, _ type: T.Type) -> [T] {
        guard let node else { return [] }
        return (node as? T).map { [$0] } ?? node.subviews.flatMap { views($0, type) }
    }

    private func firstPage(_ server: MockHejoServer, topics: [String]) {
        server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(topics, counts: Fixture.counts)))
        server.plugin("GET", "/topics/t1", .ok(topics[0]))
        server.plugin("GET", "/topics/t1/messages", .ok(Fixture.page([])))
    }

    private func update(_ h: TerminalHarness, event: String, topic: String) {
        h.server.emit("topic.updated", id: event, data: #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
    }

    private func scroll(_ list: NSScrollView, ticks: Int, delta: Int32) async throws {
        for _ in 0..<ticks {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                             wheel1: delta, wheel2: 0, wheel3: 0))
            list.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(500))
    }

    @Test(arguments: [true, false]) func preservesScrollPosition(atTop: Bool) async throws {
        let h = await TerminalHarness.make { firstPage($0, topics: (1...30).map { Self.topic($0) }) }
        let window = show(h.model)
        defer { RowInteraction.close(window); h.model.shutdown(); h.cleanup() }
        func listView() -> NSScrollView? {
            views(window.contentView, NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) > 600 }
        }
        try #require(await waitUntil { listView() != nil })
        let list = try #require(listView())
        let top = list.documentVisibleRect.minY
        try await scroll(list, ticks: 7, delta: -40)
        #expect(list.documentVisibleRect.minY > top + 200)
        if atTop {
            try await scroll(list, ticks: 12, delta: 40)
            try #require(abs(list.documentVisibleRect.minY - top) < 2)
            update(h, event: "open-at-top", topic: Self.topic(3, tasks: 5))
            try #require(await waitUntil { h.model.boardTopics.first { $0.id == "t3" }?.subtasks != nil })
            try await Task.sleep(for: .milliseconds(500))
            update(h, event: "rise-to-top", topic: Self.topic(28, status: "BOARDING"))
            try #require(await waitUntil { h.model.boardTopics.first?.id == "t28" })
            try await Task.sleep(for: .milliseconds(500))
            #expect(abs(list.documentVisibleRect.minY - top) < 2, "새로 일하는 주제가 보이도록 맨 위를 유지")
        } else {
            let offset = list.documentVisibleRect.minY
            update(h, event: "expand-above", topic: Self.topic(7, tasks: 5))
            try #require(await waitUntil { h.model.boardTopics.first { $0.id == "t7" }?.subtasks != nil })
            try await Task.sleep(for: .milliseconds(550))
            #expect(abs(list.documentVisibleRect.minY - offset - 158) < 2)
            update(h, event: "collapse-above", topic: Self.topic(7))
            try #require(await waitUntil { h.model.boardTopics.first { $0.id == "t7" }?.subtasks == nil })
            try await Task.sleep(for: .milliseconds(550))
            #expect(abs(list.documentVisibleRect.minY - offset) < 2)
        }
    }

    @Test func firstPageOpensWithoutAnimationButLaterWorkAnimates() async throws {
        var gate: MockGate?
        let h = await TerminalHarness.make(ready: false) { server in
            firstPage(server, topics: (1...4).map { Self.topic($0, status: "BOARDING", tasks: 3) } + [Self.topic(5, status: "BOARDING")])
            gate = server.gate("GET", "/projects/proj_a/topics")
        }
        let window = show(h.model)
        defer { gate?.open(); RowInteraction.close(window); h.model.shutdown(); h.cleanup() }
        try #require(await waitUntil { !h.server.sent("GET", "/projects/proj_a/topics").isEmpty })
        try await Task.sleep(for: .milliseconds(150))
        func observe() async throws -> Set<Int> {
            var heights = Set<Int>()
            let stop = ContinuousClock.now + .milliseconds(650)
            while ContinuousClock.now < stop {
                for view in views(window.contentView, SceneCanvas.Surface.self) where view.frame.width > 300 {
                    heights.insert(Int(view.frame.height.rounded()))
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            return heights
        }
        gate?.open()
        let first = try await observe()
        let folded = 58, open = 156
        #expect(first.contains(open), "첫 작업 묶음이 실제로 표시됨")
        #expect(!first.contains { $0 > folded && $0 < open }, "첫 페이지에서 중간 높이가 관찰됨: \(first.sorted())")
        update(h, event: "later-expand", topic: Self.topic(1, status: "BOARDING", tasks: 4))
        let later = try await observe()
        #expect(later.contains(186), "후속 작업이 실제로 표시됨")
        #expect(later.contains { $0 > open && $0 < 186 }, "후속 높이 변화가 보간됨: \(later.sorted())")
    }
}

extension SubtaskLayoutTests {
    @Test func scrollMatrix() async throws {
        let h = await TerminalHarness.make { firstPage($0, topics: (1...30).map { Self.topic($0) }) }
        var positions = [String: CGFloat]()
        let window = show(h.model) { positions[$0] = $1 }
        defer { RowInteraction.close(window); h.model.shutdown(); h.cleanup() }
        try await Task.sleep(for: .milliseconds(500))
        let list = try #require(views(window.contentView, NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) > 600 })
        var serial = 0
        for (place, ticks, anchor) in [("top", 0, 4), ("middle", 8, 12), ("bottom", 40, 26)] {
            if ticks > 0 { try await scroll(list, ticks: ticks, delta: -40) }
            let start = list.documentVisibleRect.minY
            let key = "t\(anchor)"
            let initial = try #require(positions[key])
            var cases = [("above", 1), ("here", anchor), ("below", anchor + 2)]
            if place != "top" { cases.append(("near", place == "middle" ? 8 : 23)) }
            for (side, first) in cases {
                for count in [1, 3] {
                    let repeats = side == "near" && count == 3 ? 6 : 2
                    for step in 0..<(2 * repeats) {
                        let size = step.isMultiple(of: 2) ? 5 : 0
                        let from = side == "near" ? first - count + 1 : first
                        for number in from..<(from + count) {
                            serial += 1
                            update(h, event: "matrix-\(serial)", topic: Self.topic(number, tasks: size))
                        }
                        try await Task.sleep(for: .milliseconds(380))
                        let focus = place == "top" && side == "above" ? list.documentVisibleRect.minY - start
                            : try #require(positions[key]) - initial
                        print("MATRIX", place, side, count, size, focus, list.documentVisibleRect.minY - start)
                        #expect(abs(focus) < 2, "\(place) \(side) ×\(count) tasks=\(size)")
                    }
                }
            }
        }
    }

    @Test func plainTopicKeepsOriginalMinimumWidth() throws {
        var topic = try JSONDecoder().decode(Topic.self, from: Data(Self.topic(9).utf8))
        topic.title = String(repeating: "프로젝트 일정 확인 ", count: 4)
        for taken in [CGFloat.zero, TopicGroupMetrics.checkWidth] {
            let row = DepartureRow(topic: topic, isSelected: false, taken: taken)
            let size = ViewProbe.reportedSize(of: row.header, proposedWidth: 320 - taken, height: 40)
            #expect(size.width == CenterMetrics.boardRowMinimum - taken)
        }
    }

    @Test func clampsWhenLastTopicShrinks() async throws {
        let h = await TerminalHarness.make {
            firstPage($0, topics: (1...30).map { Self.topic($0, tasks: $0 == 30 ? 5 : 0) })
        }
        let window = show(h.model)
        defer { RowInteraction.close(window); h.model.shutdown(); h.cleanup() }
        try await Task.sleep(for: .milliseconds(500))
        let list = try #require(views(window.contentView, NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) > 600 })
        try await scroll(list, ticks: 40, delta: -40)
        let before = list.documentVisibleRect.minY
        update(h, event: "shorter", topic: Self.topic(30))
        try await Task.sleep(for: .milliseconds(550))
        let end = try #require(list.documentView).frame.maxY
        #expect(abs(list.documentVisibleRect.maxY - end) < 2)
        #expect(abs(before - list.documentVisibleRect.minY - 158) < 2)
    }
}

extension SubtaskLayoutTests {
    @Test func aboveChangeKeepsWheelDistance() async throws {
        let h = await TerminalHarness.make { firstPage($0, topics: (1...30).map { Self.topic($0) }) }
        var positions = [String: CGFloat]()
        let window = show(h.model) { positions[$0] = $1 }
        defer { RowInteraction.close(window); h.model.shutdown(); h.cleanup() }
        try await Task.sleep(for: .milliseconds(500))
        let list = try #require(views(window.contentView, NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) > 600 })
        let start = try #require(positions["t2"])
        for index in 0..<14 {
            if index == 8 { update(h, event: "during-wheel", topic: Self.topic(7, tasks: 5)) }
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                             wheel1: -40, wheel2: 0, wheel3: 0))
            list.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(500))
        let end = try #require(positions["t16"])
        #expect(abs(end - start) < 2, "휠 560pt만큼 제목 열네 줄 이동")
    }
}

import AppKit
import SwiftUI
import Testing
@testable import HejoApp

private struct PositionProbe: NSViewRepresentable {
    let id: Int
    final class Marker: NSView { var number = 0 }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.number = id }
}

@MainActor @Observable private final class PositionRows {
    var rows: [StudioChatRow]
    init(short: Bool) {
        rows = (1...100).map { Self.line($0, short ? 0 : 35) }
    }
    static func line(_ id: Int, _ count: Int) -> StudioChatRow {
        .lead(seq: id, actor: id.isMultiple(of: 2) ? "user" : "lead",
              text: "글 \(id) " + String(repeating: "개발 대화입니다. ", count: count))
    }
    func edit(_ id: Int, _ count: Int) { rows[id - 1] = Self.line(id, count) }
    func append() { rows.append(Self.line(rows.count + 1, 1)) }
}

private struct PositionList: View {
    let model: PositionRows
    var body: some View {
        StudioHistoryScroll(rows: model.rows, row: \.self, paged: true, growth: model.rows.last?.signature ?? "") { slice in
            ForEach(slice) { row in
                if case .lead(_, let actor, let text) = row {
                    StudioPaseoMessage(actor: actor, text: text, name: actor == "user" ? nil : "개발팀장")
                        .background(StudioHistoryMarker(id: row.id))
                        .background(PositionProbe(id: row.id))
                }
            }
        }
    }
}

@MainActor private final class PositionRoom {
    let window: NSWindow
    let model: PositionRows
    let host: NSView
    let scroll: NSScrollView

    init(short: Bool = false) async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        model = PositionRows(short: short)
        let view = NSHostingView(rootView: PositionList(model: model)
            .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true))
        host = view
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 703, height: short ? 2000 : 645),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(450))
        func find(_ view: NSView) -> NSScrollView? {
            if let list = view as? NSScrollView { return list }
            for child in view.subviews {
                if let list = find(child) { return list }
            }
            return nil
        }
        scroll = try #require(find(view))
    }

    func settle() async throws {
        for _ in 0..<12 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // 행과 뷰포트의 화면상 윗변을 비교한다. 문서가 늘어도 같은 글의 화면 위치가 같아야 한다.
    var positions: [Int: CGFloat] {
        func top(_ view: NSView) -> CGFloat { window.convertToScreen(view.convert(view.bounds, to: nil)).maxY }
        var result: [Int: CGFloat] = [:]
        let origin = top(scroll.contentView)
        func visit(_ view: NSView) {
            if let marker = view as? PositionProbe.Marker { result[marker.number] = origin - top(marker) }
            for child in view.subviews { visit(child) }
        }
        visit(scroll)
        return result
    }

    func move(_ y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func read(_ id: Int) async throws {
        let y = try #require(positions[id])
        move(scroll.contentView.bounds.minY + y - 35)
        try await settle()
        try check(id)
    }

    func check(_ id: Int, at expected: CGFloat = 35) throws {
        let y = try #require(positions[id])
        #expect(abs(y - expected) <= 2, "글 \(id) 위치 \(y)pt, 기대 \(expected)pt")
    }

    func bottom() async throws {
        let doc = try #require(scroll.documentView)
        move(doc.frame.height - scroll.contentView.bounds.height)
        try await settle()
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct StudioHistoryPositionTests {
    @Test func fillLargeWindow() async throws {
        let room = try await PositionRoom(short: true)
        defer { room.window.close() }
        try await room.settle()
        let last = try #require(room.positions[100])
        #expect(last > room.scroll.contentView.bounds.height - 100)
        #expect(room.positions.count < 100)
    }

    @Test func resizeAndEdit() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        try await room.read(90)
        room.model.append()
        try await room.settle()
        try room.check(90)
        for size in [CGSize(width: 560, height: 465), CGSize(width: 703, height: 645)] {
            room.window.setContentSize(size)
            try await room.settle()
            try room.check(90)
        }
        room.model.edit(86, 120)
        try await room.settle()
        try room.check(90)
        let first = try #require(room.positions.keys.min())
        room.move(0)
        try await room.settle()
        #expect((room.positions.keys.min() ?? first) < first)
    }

    @Test func resumeFollowingAfterEdit() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        try await room.read(90)
        room.model.edit(90, 120)
        try await room.settle()
        try room.check(90)
        try await room.bottom()
        room.model.append()
        try await room.settle()
        let y = try #require(room.positions[101])
        #expect(y < room.scroll.contentView.bounds.height && y > room.scroll.contentView.bounds.height - 100)
    }
}

private struct ScrollSequence: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

extension StudioHistoryPositionTests {
    @Test(arguments: [UInt64(7), 83, 419, 913, 2027])
    func mixedChanges(seed: UInt64) async throws {
        var random = ScrollSequence(state: seed)
        let room = try await PositionRoom()
        defer { room.window.close() }
        let id = 90
        try await room.read(id)
        enum Step: CaseIterable { case append, width, height, before, reading, after, older, bottom }
        for step in Step.allCases.shuffled(using: &random) {
            switch step {
            case .append: room.model.append()
            case .width:
                room.window.setContentSize(CGSize(width: 560, height: room.host.bounds.height))
            case .height:
                room.window.setContentSize(CGSize(width: room.host.bounds.width, height: 490))
            case .before: room.model.edit(id - 3, 100)
            case .reading: room.model.edit(id, 145)
            case .after: room.model.edit(id + 3, 125)
            case .older:
                let first = try #require(room.positions.keys.min())
                room.move(0)
                let y = try #require(room.positions[first])
                try await room.settle()
                #expect((room.positions.keys.min() ?? first) < first)
                try room.check(first, at: y)
                try await room.read(id)
            case .bottom:
                try await room.bottom()
                room.model.append()
                try await room.settle()
                let last = try #require(room.positions[room.model.rows.count])
                #expect(last >= room.scroll.contentView.bounds.height - 100 && last < room.scroll.contentView.bounds.height)
                try await room.read(id)
            }
            try await room.settle()
            try room.check(id)
        }
    }
}

/// 앞 글 묶음이 실제로 붙고, 위치 보정이 실행되기 전의 이동을 재현한다.
@MainActor private final class ScrollOnGrowth: NSObject {
    let room: PositionRoom
    let height: CGFloat
    private(set) var moved = false

    init(_ room: PositionRoom, document: NSView) {
        self.room = room
        height = document.frame.height
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(grew),
                                               name: NSView.frameDidChangeNotification, object: document)
    }

    @objc private func grew(_ note: Notification) {
        guard !moved, let document = note.object as? NSView, document.frame.height > height else { return }
        moved = true
        room.move(room.scroll.contentView.bounds.minY + 24)
    }
}

extension StudioHistoryPositionTests {
    @Test func edge5() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        try await room.read(90)
        room.window.setContentSize(CGSize(width: 703, height: 480))
        room.host.layoutSubtreeIfNeeded()
        room.move(room.scroll.contentView.bounds.minY + 95)
        try await room.settle()
        try report(room, 90, "edge5", expected: 35 - 95)
    }

    @Test func momentum5() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        let clip = room.scroll.contentView
        for kind in ["control", "after", "height", "before"] {
            try await room.read(90)
            for i in 0..<7 {
                if i == 3 {
                    switch kind {
                    case "after": room.model.edit(94, 155)
                    case "height": room.window.setContentSize(CGSize(width: 703, height: 480))
                    case "before": room.model.edit(86, 155)
                    default: break
                    }
                    room.host.layoutSubtreeIfNeeded()
                }
                room.move(clip.bounds.minY + 24)
                try await Task.sleep(for: .milliseconds(32))
            }
            try await room.settle()
            try report(room, 90, kind, expected: 35 - 7 * 24)
        }
    }

    @Test func prependDuringMovement() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        let doc = try #require(room.scroll.documentView)
        let first = try #require(room.positions.keys.min())
        let trigger = ScrollOnGrowth(room, document: doc)
        defer { NotificationCenter.default.removeObserver(trigger) }
        room.move(0)
        let y = try #require(room.positions[first])
        try await room.settle()
        #expect(trigger.moved)
        try report(room, first, "prepend", expected: y - 24)
    }

    @Test func leaveBottomDuringGrowth() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        let clip = room.scroll.contentView
        let y = try #require(room.positions[100])
        room.model.edit(100, 155)
        room.host.layoutSubtreeIfNeeded()
        room.move(clip.bounds.minY - 95)
        try await room.settle()
        try report(room, 100, "leave", expected: y + 95)
        try await room.bottom()
        room.model.edit(100, 180)
        try await room.settle()
        let doc = try #require(room.scroll.documentView)
        #expect(abs(doc.frame.height - clip.bounds.maxY) <= 2)
    }

    @Test func streamingMovement() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        try await room.read(90)
        let clock = ContinuousClock()
        let start = clock.now
        var total: CGFloat = 0
        for ms in 0..<1200 where ms % 100 == 0 || ms % 32 == 0 {
            try await clock.sleep(until: start.advanced(by: .milliseconds(ms)))
            if ms % 100 == 0 {
                room.model.edit(100, 55 + ms / 5)
                room.host.layoutSubtreeIfNeeded()
            }
            if ms % 32 == 0 {
                let delta: CGFloat = (ms / 32) % 2 == 0 ? 24 : -20
                room.move(room.scroll.contentView.bounds.minY + delta)
                total += delta
            }
        }
        try await room.settle()
        try report(room, 90, "stream", expected: 35 - total)
    }

    private func report(_ room: PositionRoom, _ id: Int, _ name: String, expected: CGFloat) throws {
        let y = try #require(room.positions[id])
        print("POSITION", name, "expected", expected, "actual", y)
        #expect(abs(y - expected) <= 2)
    }
}

extension StudioHistoryPositionTests {
    @Test(arguments: [UInt64(171), 5209, 81173, 923, 31415, 66041])
    func independent5(seed: UInt64) async throws {
        var rng = ScrollSequence(state: seed)
        let room = try await PositionRoom()
        defer { room.window.close() }
        try await room.read(90)
        var worst: CGFloat = 0
        for round in 0..<3 {
            for op in (0...8).shuffled(using: &rng) {
                if op == 0 {
                    try await room.bottom()
                    room.model.append()
                    try await room.settle()
                    let y = try #require(room.positions[room.model.rows.count])
                    #expect(abs(y - room.scroll.contentView.bounds.height) < 100)
                    try await room.read(92)
                    continue
                }
                if op == 1 {
                    try await room.read(Int.random(in: 89...94, using: &rng))
                    continue
                }
                if op == 2 { room.move(0) }
                let mark = try #require(room.positions.filter { $0.value >= 0 }.min { $0.value < $1.value })
                switch op {
                case 3: room.model.append()
                case 4: room.window.setContentSize(CGSize(width: round == 1 ? 745 : 550, height: room.host.bounds.height))
                case 5: room.window.setContentSize(CGSize(width: room.host.bounds.width, height: round == 1 ? 710 : 490))
                case 6: room.model.edit(max(1, mark.key - 2), round == 1 ? 15 : 100)
                case 7: room.model.edit(mark.key + 2, round == 1 ? 12 : 88)
                case 8: room.model.edit(mark.key, round == 1 ? 21 : 95)
                default: break
                }
                try await room.settle()
                let after = try #require(room.positions[mark.key])
                worst = max(worst, abs(after - mark.value))
                if op == 2 { try await room.read(91) }
            }
        }
        print("WORST5", seed, worst)
        #expect(worst <= 2)
    }
}

extension StudioHistoryPositionTests {
    @Test func automaticClampingIsNotScrolling() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        room.model.edit(86, 350)
        try await room.settle()
        try await room.read(94)
        // 앞의 긴 글이 짧아져 기존 원점이 새 문서 끝을 벗어난다. 94번 글 뒤에는 여전히 화면 한 장이 남는다.
        room.model.edit(86, 15)
        room.window.setContentSize(CGSize(width: 703, height: 710))
        room.host.layoutSubtreeIfNeeded()
        try await room.settle()
        try report(room, 94, "clamp", expected: 35)
    }
}

extension StudioHistoryPositionTests {
    /// 같은 이동을 배치 직후와 도중에 실행한다. 이어지는 재배치도 화면에 보이는 글을 기준으로 해야 한다.
    @Test func movementThenResize() async throws {
        var control: CGFloat?
        for during in [false, true] {
            let room = try await PositionRoom()
            defer { room.window.close() }
            let clip = room.scroll.contentView
            room.window.setContentSize(CGSize(width: 703, height: 800))
            try await room.settle()
            try await room.read(90)
            room.model.edit(100, 120)
            room.host.layoutSubtreeIfNeeded()
            if !during { try await room.settle() }
            for step: CGFloat in [210, 230, 150] { room.move(clip.bounds.minY + step) }
            try await room.settle()
            let y = try #require(room.positions[94])
            room.window.setContentSize(CGSize(width: 560, height: 800))
            try await room.settle()
            let final = try #require(room.positions[94])
            print("WIDTH6", during, y, final)
            #expect(abs(final - y) <= 2)
            if let control { #expect(abs(final - control) <= 2) }
            control = final
        }
    }

    @Test func movementAfterHeightClamp() async throws {
        var control: CGFloat?
        for during in [false, true] {
            let room = try await PositionRoom()
            defer { room.window.close() }
            let clip = room.scroll.contentView
            let doc = try #require(room.scroll.documentView)
            room.move(doc.frame.height - clip.bounds.height - 44)
            try await room.settle()
            room.window.setContentSize(CGSize(width: 703, height: 800))
            room.host.layoutSubtreeIfNeeded()
            if !during { try await room.settle() }
            room.move(clip.bounds.minY - 25)
            let y = try #require(room.positions[98])
            try await room.settle()
            let final = try #require(room.positions[98])
            print("HEIGHT6", during, y, final)
            #expect(abs(final - y) <= 2)
            if let control { #expect(abs(final - control) <= 2) }
            control = final
            room.model.append()
            try await room.settle()
            try room.check(98, at: y)
        }
    }

    @Test func prependWhileResizingAndScrolling() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        let first = try #require(room.positions.keys.min())
        room.move(0)
        let y = try #require(room.positions[first])
        room.window.setContentSize(CGSize(width: 703, height: 715))
        room.host.layoutSubtreeIfNeeded()
        for step: CGFloat in [18, 24, -15, 9] { room.move(room.scroll.contentView.bounds.minY + step) }
        try await room.settle()
        #expect(room.positions[first - 1] != nil)
        try report(room, first, "PAGE6", expected: y - 36)
    }

    @Test func smallMovementWhileFollowing() async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        let clip = room.scroll.contentView
        let doc = try #require(room.scroll.documentView)
        for size in [60, 99, 140, 190] {
            room.model.edit(100, size)
            try await room.settle()
            #expect(abs(doc.frame.height - clip.bounds.maxY) <= 2)
        }
        room.move(clip.bounds.minY - 9)
        let y = try #require(room.positions[100])
        room.model.edit(100, 250)
        try await room.settle()
        try room.check(100, at: y)
        try await room.bottom()
        room.model.edit(100, 300)
        try await room.settle()
        #expect(abs(doc.frame.height - clip.bounds.maxY) <= 2)
    }

    @Test(arguments: [[74, 69, 47], [250, 260, 250], [-300, -320, 80], [101, -94, 47, -18]])
    func movementThenEdit(steps: [Int]) async throws {
        let room = try await PositionRoom()
        defer { room.window.close() }
        try await room.read(90)
        room.model.edit(100, 140)
        room.window.setContentSize(CGSize(width: 703, height: 485))
        room.host.layoutSubtreeIfNeeded()
        for step in steps { room.move(room.scroll.contentView.bounds.minY + CGFloat(step)) }
        try await room.settle()
        try room.check(90, at: 35 - CGFloat(steps.reduce(0, +)))
        let first = try #require(room.positions.filter { $0.value >= 0 }.min { $0.value < $1.value })
        room.model.edit(first.key - 2, 130)
        try await room.settle()
        try report(room, first.key, "EDIT6", expected: first.value)
    }
}

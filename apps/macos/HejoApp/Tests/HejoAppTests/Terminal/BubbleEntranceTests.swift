// 말풍선 등장 움직임(REQ-CDM-04, T-06): 정착한 뒤 목록 끝에 새로 붙은 말풍선만 움직인다.
// 앞쪽은 순수 판정, 뒤쪽은 실제 창에 채팅을 띄워 어떤 말풍선이 움직였는지(`BubbleEntranceProbe`)와 밀어 올리기를 본다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite struct BubbleEntranceTests {
    private typealias Row = BubbleEntrance.Row

    private func list(_ rows: [(String, BubbleEntrance.Content)], generation: Int = 1, below: Bool = false) -> BubbleEntrance.Snapshot {
        .init(rows: rows.map { Row(id: $0.0, content: $0.1) }, generation: generation, hasMoreBelow: below)
    }

    private func arrival(
        _ previous: BubbleEntrance.Snapshot?, _ current: BubbleEntrance.Snapshot, settled: Bool = true, reduceMotion: Bool = false
    ) -> BubbleEntrance.Arrival {
        BubbleEntrance.arrival(from: previous, to: current, settled: settled, reduceMotion: reduceMotion)
    }

    private func message(_ id: String, user: Bool = false, text: String, state: MessageState = .completed) -> Message {
        Message(
            id: id, topicID: "t", seq: 1, authorKind: user ? .user : .agent, authorProfile: user ? nil : "atlas", text: text, state: state,
            recipients: nil, createdAt: "2026-01-01T00:00:00Z", completedAt: nil)
    }

    // AC-01·02: 정착 뒤 끝에 붙은 글만.
    @Test func onlyBubblesAppendedAfterSettlingMove() {
        let old = list([("a", .bubble), ("b", .bubble)])
        let result = arrival(old, list([("a", .bubble), ("b", .bubble), ("c", .bubble)]))
        #expect(result == .init(bubbles: ["c"], rows: ["c"], pushes: true))
        #expect(arrival(list([]), list([("a", .bubble)])).bubbles == ["a"], "빈 주제의 첫 글")
        #expect(arrival(old, list([("a", .bubble), ("b", .bubble), ("c", .bubble), ("d", .blank)])).bubbles == ["c"], "한 번에 둘이 붙음")
    }

    // AC-04: 첫 화면, 정착 전, 이전 글, 아래쪽 이어 받기, 다시 불러오기, 그대로인 목록.
    @Test func openingPagingAndReloadingDoNotMove() {
        let old = list([("b", .bubble), ("c", .bubble)])
        let none = BubbleEntrance.Arrival()
        #expect(arrival(nil, old) == none)
        #expect(arrival(old, list([("b", .bubble), ("c", .bubble), ("d", .bubble)]), settled: false) == none)
        #expect(arrival(old, list([("a", .bubble), ("b", .bubble), ("c", .bubble)])) == none, "위쪽 이전 글")
        #expect(arrival(old, list([("b", .bubble), ("c", .bubble), ("d", .bubble)], generation: 2)) == none, "다시 불러오기")
        #expect(arrival(list([("b", .bubble)], below: true), list([("b", .bubble), ("c", .bubble)])) == none, "아래쪽 이어 받기")
        #expect(arrival(old, list([("x", .bubble), ("y", .bubble)])) == none, "아는 글이 하나도 없는 교체")
        #expect(arrival(old, old) == none)
        #expect(arrival(old, list([("b", .bubble)])) == none, "글이 지워짐")
    }

    // AC-02·04: 직원 행은 말풍선이 처음 생길 때 한 번만 움직이고, 이어 써지는 동안은 움직이지 않는다.
    @Test func replyMovesOnceWhenItsBubbleFirstAppears() {
        let asked = list([("q", .bubble)])
        let waiting = list([("q", .bubble), ("r", .blank)])
        let writing = list([("q", .bubble), ("r", .bubble)])
        #expect(arrival(asked, waiting) == .init(bubbles: [], rows: ["r"], pushes: true))
        #expect(arrival(waiting, writing) == .init(bubbles: ["r"], rows: [], pushes: true))
        #expect(arrival(writing, writing) == .init())
        #expect(BubbleEntrance.content(of: message("r", text: "", state: .streaming)) == .blank)
        #expect(BubbleEntrance.content(of: message("r", text: "가", state: .streaming)) == .bubble)
        #expect(BubbleEntrance.content(of: message("r", text: "가나다", state: .streaming)) == .bubble)
        #expect(BubbleEntrance.content(of: message("r", text: "[SILENT]")) == .blank)
        #expect(BubbleEntrance.content(of: message("q", user: true, text: "")) == .bubble)
    }

    // AC-05
    @Test func reduceMotionNeverMoves() {
        #expect(arrival(list([("a", .bubble)]), list([("a", .bubble), ("b", .bubble)]), reduceMotion: true) == .init())
    }

    // AC-07: 고객 카드는 움직이지 않고 위쪽 글도 밀지 않는다.
    @Test func customerCardIsNotATarget() {
        #expect(arrival(list([("a", .bubble)]), list([("a", .bubble), ("k", .card)])) == .init(bubbles: [], rows: ["k"], pushes: false))
    }

    @Test func pushNeverExceedsTheNewRow() {
        #expect(BubbleEntrance.pushDistance(jump: 48, growth: 48) == 48)
        #expect(BubbleEntrance.pushDistance(jump: 900, growth: 48) == 48, "위쪽 높이를 다시 어림해 크게 뛴 값")
        #expect(BubbleEntrance.pushDistance(jump: 900, growth: 0) == BubbleEntrance.unknownHeightPush)
        #expect(BubbleEntrance.pushDistance(jump: 900, growth: 900) == BubbleEntrance.maximumPush)
        #expect(BubbleEntrance.pushDistance(jump: -30, growth: 48) == 0, "사용자가 위로 올림")
        #expect(BubbleEntrance.duration == 0.3)
    }
}

/// 실제 목록에서 본다.
@Suite(.serialized, .oneWindow) @MainActor struct BubbleEntranceListTests {
    private func show(_ model: TerminalModel, probe: BubbleEntranceProbe, light: Bool = false, reduceMotion: Bool = false) -> NSWindow {
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 520, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatView(model: model).frame(width: 520, height: 700)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .environment(\.isLightTerminal, light)
            .environment(\.hejoReduceMotion, reduceMotion)
            .environment(\.bubbleEntranceProbe, probe))
        window.orderFront(nil)
        return window
    }

    private func emit(_ h: TerminalHarness, _ id: String, seq: Int, user: Bool, text: String, state: String = "completed") async throws {
        let json = Fixture.message(id, seq: seq, user: user, text: text, state: state, delivery: user ? nil : "dlv_\(id)")
        h.server.emit("message.created", id: "e-\(id)", data: #"{"topic_id":"topic_a","message":\#(json),"deliveries":[]}"#)
        let model = h.model
        try #require(await waitUntil { model.messages.items.contains { $0.id == id } })
    }

    private func withScene(
        light: Bool = false, reduceMotion: Bool = false, _ body: (TerminalHarness, BubbleEntranceProbe) async throws -> Void
    ) async throws {
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page((1...30).map {
                Fixture.message("m\($0)", seq: $0, user: $0 % 2 == 1, text: "지난 대화 \($0)")
            })))
        }
        defer { h.cleanup() }
        let probe = BubbleEntranceProbe()
        let window = show(h.model, probe: probe, light: light, reduceMotion: reduceMotion)
        defer { window.orderOut(nil); window.contentView = nil }
        // 첫 화면이 정착할 때까지(보정 60ms × 최대 6회).
        try await Task.sleep(for: .milliseconds(900))
        try #require(probe.entered.isEmpty, "주제를 열 때 움직였다: \(probe.entered)")
        try await body(h, probe)
    }

    // AC-01·02·04·07: 내 글과 답이 한 번씩 움직이고, 이어 써지거나 대기 카드가 떠도 더 움직이지 않는다. 전체·라이트 모두 같다.
    @Test(arguments: [false, true]) func newBubblesMoveOnceInEveryTerminal(light: Bool) async throws {
        try await withScene(light: light) { h, probe in
            try await emit(h, "mine", seq: 31, user: true, text: "새로 보낸 글")
            #expect(await waitUntil { probe.entered == ["mine"] }, "\(probe.entered)")
            try await emit(h, "reply", seq: 32, user: false, text: "", state: "streaming")
            try await Task.sleep(for: .milliseconds(300))
            #expect(probe.entered == ["mine"], "글이 오기 전의 직원 행이 움직였다")
            for index in 0..<3 {
                h.server.emit("message.delta", id: "e-d\(index)", data:
                    #"{"topic_id":"topic_a","message_id":"reply","delivery_id":"dlv_reply","author_profile":"atlas","index":\#(index),"text":"조각"}"#)
            }
            #expect(await waitUntil { probe.entered == ["mine", "reply"] }, "\(probe.entered)")
            h.server.emit("approval.requested", id: "e-pending", data: #"{"pending":\#(Fixture.approval("pend_1", topic: "topic_a"))}"#)
            let model = h.model
            try #require(await waitUntil { !model.pendingForSelectedTopic.isEmpty })
            try await Task.sleep(for: .milliseconds(500))
            #expect(probe.entered == ["mine", "reply"])
        }
    }

    /// 정착한 목록 끝에 새 말풍선이 붙은 직후의 상자(맨 아래 좌표 100).
    private func trackerAfterArrival(canPush: Bool = true, reduceMotion: Bool = false) -> BubbleEntranceTracker {
        let tracker = BubbleEntranceTracker()
        let old = BubbleEntrance.Row(id: "a", content: .bubble)
        tracker.scrolled(top: 100)
        tracker.observe(.init(rows: [old]), settled: true, reduceMotion: reduceMotion, canPush: canPush)
        tracker.observe(
            .init(rows: [old, .init(id: "b", content: .bubble)]), settled: true, reduceMotion: reduceMotion, canPush: canPush)
        return tracker
    }

    // AC-03: 새 행을 따라 맨 아래로 내려간 거리만큼 한 번 밀어 올린다.
    @Test func followingTheNewRowPushesOnce() {
        let tracker = trackerAfterArrival()
        tracker.measured("b", height: 48)
        #expect(tracker.push.step == .init())
        tracker.scrolled(top: 156)
        #expect(tracker.push.step == .init(count: 1, distance: 56), "행 높이 48 + 간격 8")
        tracker.scrolled(top: 300)
        #expect(tracker.push.step.count == 1, "답이 이어 써지며 내려가는 것은 밀지 않는다")
    }

    // AC-03·05·06: 사용자가 올렸거나, 올려 읽는 중(대기 카드 포함)이거나, 동작 줄이기면 밀지 않는다.
    @Test func otherScrollsDoNotPush() {
        let up = trackerAfterArrival()
        up.scrolled(top: 60)
        up.scrolled(top: 100)
        #expect(up.push.step == .init())
        for tracker in [trackerAfterArrival(canPush: false), trackerAfterArrival(reduceMotion: true)] {
            tracker.scrolled(top: 156)
            #expect(tracker.push.step == .init())
        }
    }

    // AC-04: 게으른 목록이 행을 다시 만들어도 되풀이하지 않는다.
    @Test func bubbleEntersOnlyOnce() {
        let tracker = trackerAfterArrival()
        #expect(tracker.isEntering("b") && !tracker.isEntering("a"))
        tracker.entered("b")
        #expect(!tracker.isEntering("b"))
    }

    // AC-05
    @Test func reduceMotionShowsBubblesAtOnce() async throws {
        try await withScene(reduceMotion: true) { h, probe in
            try await emit(h, "mine", seq: 31, user: true, text: "새로 보낸 글")
            try await Task.sleep(for: .milliseconds(500))
            #expect(probe.entered.isEmpty)
        }
    }
}

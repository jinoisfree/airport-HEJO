// 작업 중 채팅 스크롤 고정(작업 cf0ac8ba 갈래 A, REQ-01~03·05). 답이 진행 중일 때 사용자가 목록을 위로 올리면
// 새 조각·활동·직원 메시지가 와도 보던 자리를 지키고, 맨 아래를 보고 있으면 따라간다.
// 맨 아래에서 위로 올린 스크롤은 이벤트가 없어도 맨 아래로 되돌아가지 않는다(REQ-05).
// 실제 창(NSWindow 1280×768)과 모의 서버로 주제를 열고, 시험 코드에서만 `NSScrollView` 좌표로 위치를 잰다(AX를 쓰지 않는다).
// 거리 = 문서 높이 − 12(목록 하단 여백) − 보이는 영역 아래 끝. 기대값(1pt, 8pt, 20pt·400pt, 이벤트 횟수)은 설계 인계서 2.3이 원본이다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized) @MainActor struct MessageFollowScrollTests {
    /// `ChatView` 목록의 하단 여백(기준선 아래). 거리에 넣지 않는다.
    nonisolated static let bottomPadding: CGFloat = 12
    static let tolerance: CGFloat = 8
    static let minimumGrowth: CGFloat = 40

    // MARK: 장면

    /// 주제 B: 창보다 긴 지난 대화 + 마지막이 진행 중인 직원 답(`msg_run`, 전달 `dlv_run`).
    /// `shortTail`이면 답 끝에 짧은 문단을 하나 더 둔다(1자 조각이 줄 수를 바꾸지 않게, REQ-05.AC-02).
    static func installRunningTopic(_ server: MockHejoServer, shortTail: Bool = false) {
        // 진행 중 답은 처음부터 창보다 길게 둔다: 위로 400pt 올려도 그 행이 보이는 영역에 걸쳐 있어야 게으른 목록이 커진 높이를 다시 잰다.
        var opening = "진행 중인 답의 첫 부분입니다." + (1...3).map { _ in longText("앞부분") }.joined()
        if shortTail { opening += "\n\n짧은 끝 문단" }
        installTopic(server, last: Fixture.message("msg_run", topic: "topic_b", seq: 41, text: jsonEscaped(opening), state: "streaming", delivery: "dlv_run"))
    }

    /// 주제 B: 창보다 긴 지난 대화 + 마지막이 완료된 직원 답(`msg_done`, 진행 줄 없음). REQ-05.AC-01.
    static func installCompletedTopic(_ server: MockHejoServer) {
        let reply = "완료된 답입니다." + (1...3).map { _ in longText("완료") }.joined()
        installTopic(server, last: Fixture.message("msg_done", topic: "topic_b", seq: 41, text: jsonEscaped(reply)))
    }

    private static func installTopic(_ server: MockHejoServer, last: String) {
        var items: [String] = []
        for seq in 1...40 {
            let user = seq % 2 == 1
            items.append(Fixture.message(
                "m\(seq)", topic: "topic_b", seq: seq, user: user,
                text: "지난 대화 \(seq) · \(user ? "질문" : "답")입니다. 스크롤 고정 시험을 위해 한 줄을 조금 길게 씁니다."))
        }
        items.append(last)
        server.plugin("GET", "/topics/topic_b/messages", .ok(Fixture.page(items)))
    }

    /// 한글 400자 이상의 여러 문단(실제 줄바꿈 포함). `tag`로 조각마다 내용을 다르게 한다.
    static func longText(_ tag: String) -> String {
        let sentence = "이 문단은 진행 중인 답이 길어지는 상황을 흉내 내는 시험용 문장입니다 "
        let paragraph = String(repeating: sentence, count: 6)
        let text = "\n\n" + (1...3).map { "\(tag) 문단 \($0). " + paragraph }.joined(separator: "\n\n")
        precondition(text.filter { ("가"..."힣").contains($0) }.count >= 400)
        return text
    }

    /// JSON 문자열 안에 넣을 수 있게 줄바꿈·따옴표를 이스케이프한다.
    static func jsonEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
    }

    // MARK: 창·스크롤 측정

    private func show(_ model: TerminalModel) -> NSWindow {
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalRootView(model: model))
        window.orderFront(nil)
        return window
    }

    /// 메시지 목록 스크롤 뷰(내용이 창보다 훨씬 긴 것).
    private static func messageScrollView(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
        for child in view.subviews { if let found = messageScrollView(child) { return found } }
        return nil
    }

    /// 문서 위쪽에서 잰 좌표들.
    struct Metrics: CustomStringConvertible {
        var documentHeight: CGFloat
        var visibleTop: CGFloat
        var visibleBottom: CGFloat
        var visibleHeight: CGFloat { visibleBottom - visibleTop }
        var distance: CGFloat { documentHeight - MessageFollowScrollTests.bottomPadding - visibleBottom }
        var description: String { "문서 높이 \(documentHeight), 보이는 영역 \(visibleTop)…\(visibleBottom), 거리 \(distance)" }
    }

    private static func metrics(_ window: NSWindow) -> Metrics? {
        guard let scroll = messageScrollView(window.contentView), let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        let height = document.frame.height
        if document.isFlipped { return Metrics(documentHeight: height, visibleTop: visible.minY, visibleBottom: visible.maxY) }
        return Metrics(documentHeight: height, visibleTop: height - visible.maxY, visibleBottom: height - visible.minY)
    }

    /// 보이는 영역의 위쪽을 문서 위쪽 기준 `top`으로 옮긴다(사용자 스크롤처럼 클립 뷰를 직접 움직인다).
    private static func scroll(_ window: NSWindow, toTop top: CGFloat) throws {
        let scroll = try #require(messageScrollView(window.contentView))
        let document = try #require(scroll.documentView)
        let visibleHeight = scroll.contentView.bounds.height
        let y = document.isFlipped ? top : document.frame.height - visibleHeight - top
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 문서 높이가 연속 두 번 같은 값이 될 때까지 기다린 뒤 잰다(배치가 끝난 뒤).
    private static func settledMetrics(_ window: NSWindow) async throws -> Metrics {
        var previous: CGFloat?
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(60))
            let current = try #require(metrics(window), "메시지 목록 스크롤 뷰를 찾지 못했다")
            if let previous, previous == current.documentHeight { return current }
            previous = current.documentHeight
        }
        return try #require(metrics(window))
    }

    /// 주제 B를 열고 맨 아래에 정착할 때까지(정착 보정이 끝날 만큼) 기다린다. 거리 ≤ 8pt를 확인한다.
    private func openRunningTopic(_ h: TerminalHarness, _ window: NSWindow, lastID: String = "msg_run") async throws -> Metrics {
        try await Task.sleep(for: .milliseconds(300))
        await h.model.perform(.selectTopic("topic_b"))
        let m = h.model
        try #require(await waitUntil { m.messages.hasLoadedInitialPage && m.messages.items.last?.id == lastID })
        let reached = await waitUntil(timeout: .seconds(5)) { (Self.metrics(window)?.distance ?? .infinity) <= Self.tolerance }
        try #require(reached, "주제를 열었는데 맨 아래에 정착하지 않았다: \(Self.metrics(window).map(String.init(describing:)) ?? "목록 없음")")
        // 정착 보정(60ms × 최대 6회)이 끝나 정착으로 표시될 때까지.
        try await Task.sleep(for: .milliseconds(700))
        let start = try await Self.settledMetrics(window)
        try #require(start.distance <= Self.tolerance, "정착 뒤 거리 \(start)")
        return start
    }

    /// 위로 `amount`pt 옮기고 옮긴 직후 위치를 돌려준다(거리 > 8pt 확인).
    private func scrollUp(_ window: NSWindow, by amount: CGFloat) async throws -> Metrics {
        let before = try #require(Self.metrics(window))
        try Self.scroll(window, toTop: before.visibleTop - amount)
        try await Task.sleep(for: .milliseconds(200))
        let moved = try #require(Self.metrics(window))
        try #require(abs(before.visibleTop - amount - moved.visibleTop) <= 1, "스크롤을 \(amount)pt 옮기지 못했다: \(before) → \(moved)")
        try #require(moved.distance > Self.tolerance, "옮긴 뒤에도 거리가 허용값 안이다: \(moved)")
        return moved
    }

    /// 문서 끝까지 내린다(거리 −12).
    private func scrollToEnd(_ window: NSWindow) async throws -> Metrics {
        let now = try #require(Self.metrics(window))
        try Self.scroll(window, toTop: now.documentHeight - now.visibleHeight)
        try await Task.sleep(for: .milliseconds(200))
        return try #require(Self.metrics(window))
    }

    // MARK: 이벤트

    private final class Counter { var value = 0 }
    private let ids = Counter()

    private func nextID() -> String {
        ids.value += 1
        return "e-follow-\(ids.value)"
    }

    private func emitActivities(_ h: TerminalHarness, count: Int) async throws {
        let m = h.model
        let before = m.messages.items.last?.activities.count ?? 0
        for index in 0..<count {
            let activity = Fixture.activity("act_f\(ids.value)_\(index)", name: "web_search", context: "자료 찾기 \(index)", state: "running", ended: nil)
            h.server.emit("message.activity", id: nextID(), data: EventJSON.activity(topic: "topic_b", message: "msg_run", activity))
        }
        try #require(await waitUntil { (m.messages.items.last?.activities.count ?? 0) == before + count }, "활동 이벤트가 모델에 반영되지 않았다")
    }

    /// 긴 조각 `count`개를 보내고 모델의 마지막 글 길이로 반영을 확인한다.
    private func emitLongDeltas(_ h: TerminalHarness, count: Int) async throws {
        let m = h.model
        let start = m.messages.items.last?.text.count ?? 0
        var expected = start
        for _ in 0..<count {
            let text = Self.longText("조각 \(ids.value + 1)")
            expected += text.count
            let data = #"{"topic_id":"topic_b","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(ids.value),"text":"\#(Self.jsonEscaped(text))"}"#
            h.server.emit("message.delta", id: nextID(), data: data)
        }
        try #require(await waitUntil { m.messages.items.last?.id == "msg_run" && m.messages.items.last?.text.count == expected },
                     "조각이 모델에 반영되지 않았다(마지막 글 길이 \(m.messages.items.last?.text.count ?? -1), 기대 \(expected))")
    }

    private func emitCreated(_ h: TerminalHarness, id: String, seq: Int, user: Bool, text: String) async throws {
        let message = Fixture.message(id, topic: "topic_b", seq: seq, user: user, text: Self.jsonEscaped(text))
        h.server.emit("message.created", id: nextID(), data: #"{"topic_id":"topic_b","message":\#(message),"deliveries":[]}"#)
        let m = h.model
        try #require(await waitUntil { m.messages.items.last?.id == id && m.messages.items.last?.text.count == text.count }, "새 메시지가 모델에 반영되지 않았다")
    }

    /// 높이가 40pt 이상 늘었는지 먼저 확인한다(늘지 않으면 따라가기 누락을 잡을 수 없어 실패).
    private func requireGrowth(_ before: Metrics, _ after: Metrics, _ label: String) throws {
        try #require(after.documentHeight - before.documentHeight >= Self.minimumGrowth,
                     "\(label): 문서 높이가 40pt 이상 늘지 않았다(\(before.documentHeight) → \(after.documentHeight))")
    }

    private func withScene(
        install: @escaping (MockHejoServer) -> Void = { Self.installRunningTopic($0) }, lastID: String = "msg_run",
        _ body: (TerminalHarness, NSWindow, Metrics) async throws -> Void
    ) async throws {
        let h = await TerminalHarness.make(install)
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        let start = try await openRunningTopic(h, window, lastID: lastID)
        try await body(h, window, start)
    }

    /// 위로 `amount`pt 옮기고, 옮긴 직후(다음 런루프 전) 위쪽 좌표를 기준으로 1초 동안 반복해 잰다.
    /// 돌려주는 값: 옮긴 직후 위치와 그 뒤 기준에서 가장 멀어진 순간의 위치(되돌아감 확인용).
    private func scrollUpAndWatch(_ window: NSWindow, by amount: CGFloat) async throws -> (moved: Metrics, worst: Metrics) {
        let before = try #require(Self.metrics(window))
        try Self.scroll(window, toTop: before.visibleTop - amount)
        let moved = try #require(Self.metrics(window))
        try #require(abs(before.visibleTop - amount - moved.visibleTop) <= 1, "스크롤을 \(amount)pt 옮기지 못했다: \(before) → \(moved)")
        try #require(moved.distance > Self.tolerance, "옮긴 뒤에도 거리가 허용값 안이다: \(moved)")
        var worst = moved
        let end = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(4))
            let now = try #require(Self.metrics(window))
            if abs(now.visibleTop - moved.visibleTop) > abs(worst.visibleTop - moved.visibleTop) { worst = now }
        }
        return (moved, worst)
    }

    /// 글 길이만 1자 늘리는 조각(줄 수는 그대로여야 한다).
    private func emitOneCharDelta(_ h: TerminalHarness) async throws {
        let m = h.model
        let expected = (m.messages.items.last?.text.count ?? 0) + 1
        let data = #"{"topic_id":"topic_b","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(ids.value),"text":"가"}"#
        h.server.emit("message.delta", id: nextID(), data: data)
        try #require(await waitUntil { m.messages.items.last?.id == "msg_run" && m.messages.items.last?.text.count == expected },
                     "1자 조각이 모델에 반영되지 않았다(마지막 글 길이 \(m.messages.items.last?.text.count ?? -1), 기대 \(expected))")
    }

    // MARK: 수락 시험

    // REQ-01.AC-01(재현): 맨 아래에서 20pt만 올려도(표식은 아직 살아 있음) 활동 3회·긴 조각 3회 뒤 보던 자리를 지킨다.
    @Test func req01_ac01_scrollingUp20ptKeepsPositionWhileReplyStreams() async throws {
        try await withScene { h, window, _ in
            let moved = try await scrollUp(window, by: 20)
            try await emitActivities(h, count: 3)
            try await emitLongDeltas(h, count: 3)
            let after = try await Self.settledMetrics(window)
            try requireGrowth(moved, after, "REQ-01.AC-01")
            #expect(abs(after.visibleTop - moved.visibleTop) <= 1, "위로 20pt 올린 자리를 지키지 못했다: 옮긴 직후 \(moved) → 이벤트 뒤 \(after)")
        }
    }

    // REQ-01.AC-02(경계): 400pt 올린 경우도 같다.
    @Test func req01_ac02_scrollingUp400ptKeepsPositionWhileReplyStreams() async throws {
        try await withScene { h, window, _ in
            let moved = try await scrollUp(window, by: 400)
            try await emitActivities(h, count: 3)
            try await emitLongDeltas(h, count: 3)
            let after = try await Self.settledMetrics(window)
            try requireGrowth(moved, after, "REQ-01.AC-02")
            #expect(abs(after.visibleTop - moved.visibleTop) <= 1, "위로 400pt 올린 자리를 지키지 못했다: 옮긴 직후 \(moved) → 이벤트 뒤 \(after)")
        }
    }

    // REQ-02.AC-01: 스크롤하지 않고 맨 아래에 있으면 진행 중 답을 따라간다.
    @Test func req02_ac01_stayingAtBottomFollowsStreamingReply() async throws {
        try await withScene { h, window, start in
            try await emitActivities(h, count: 3)
            try await emitLongDeltas(h, count: 3)
            let after = try await Self.settledMetrics(window)
            try requireGrowth(start, after, "REQ-02.AC-01")
            #expect(after.distance <= Self.tolerance, "맨 아래를 따라가지 않았다: \(after)")
        }
    }

    // REQ-02.AC-02(재개): 올리면 고정이 풀리고(③), 문서 끝까지 내리면 다시 따라간다(⑤).
    @Test func req02_ac02_scrollingBackToBottomResumesFollowing() async throws {
        try await withScene { h, window, _ in
            // ① 맨 아래 정착은 withScene이 확인했다. ② 위로 400pt.
            let moved = try await scrollUp(window, by: 400)
            // ③ 긴 조각 2회 → 높이 증가, 자리 유지(고정이 실제로 풀렸음).
            try await emitLongDeltas(h, count: 2)
            let held = try await Self.settledMetrics(window)
            try requireGrowth(moved, held, "REQ-02.AC-02 ③")
            try #require(abs(held.visibleTop - moved.visibleTop) <= 1, "③ 올린 상태에서 조각이 오자 자리를 잃었다: \(moved) → \(held)")
            // ④ 문서 끝까지 내림.
            let end = try await scrollToEnd(window)
            try #require(end.distance <= Self.tolerance, "④ 문서 끝까지 내리지 못했다: \(end)")
            // ⑤ 긴 조각 2회 더 → 다시 따라간다.
            try await emitLongDeltas(h, count: 2)
            let after = try await Self.settledMetrics(window)
            try requireGrowth(end, after, "REQ-02.AC-02 ⑤")
            #expect(after.distance <= Self.tolerance, "⑤ 맨 아래로 돌아왔는데 따라가기가 다시 켜지지 않았다: \(after)")
        }
    }

    // REQ-03.AC-01: 위로 올려 읽는 중 직원의 새 메시지가 붙어도 자리를 지킨다.
    @Test func req03_ac01_newAgentMessageKeepsPositionWhileReadingAbove() async throws {
        try await withScene { h, window, _ in
            let moved = try await scrollUp(window, by: 400)
            try await emitCreated(h, id: "msg_new_agent", seq: 42, user: false, text: "새 직원 메시지." + Self.longText("직원"))
            let after = try await Self.settledMetrics(window)
            try requireGrowth(moved, after, "REQ-03.AC-01")
            #expect(abs(after.visibleTop - moved.visibleTop) <= 1, "직원의 새 메시지에 끌려갔다: \(moved) → \(after)")
        }
    }

    // REQ-03.AC-02: 사용자 자신의 새 메시지는 위로 올려 둔 상태에서도 맨 아래로 간다.
    @Test func req03_ac02_ownNewMessageScrollsToBottom() async throws {
        try await withScene { h, window, _ in
            _ = try await scrollUp(window, by: 400)
            try await emitCreated(h, id: "msg_new_user", seq: 42, user: true, text: "제가 보낸 새 메시지입니다.")
            let reached = await waitUntil(timeout: .seconds(3)) { (Self.metrics(window)?.distance ?? .infinity) <= Self.tolerance }
            let after = try await Self.settledMetrics(window)
            #expect(reached && after.distance <= Self.tolerance, "사용자 메시지 뒤 맨 아래로 가지 않았다: \(after)")
        }
    }

    // REQ-05.AC-01(T-R1, 재현): 완료된 대화(진행 줄·이벤트 없음)에서 맨 아래에 정착한 뒤 위로 올리면, 이벤트가 없어도 되돌아가지 않는다.
    // 정착 재시도가 이미 맨 아래에서 부른 `scrollTo`가 처리되지 않은 목표로 남았다가 사용자 스크롤에 적용되던 문제(F10·F11).
    @Test(arguments: [20, 100, 400])
    func req05_ac01_scrollingUpFromSettledCompletedTopicDoesNotSnapBack(amount: Int) async throws {
        try await withScene(install: { Self.installCompletedTopic($0) }, lastID: "msg_done") { _, window, _ in
            // 정착 뒤 0.8초 동안 이벤트를 넣지 않는다.
            try await Task.sleep(for: .milliseconds(800))
            let watched = try await scrollUpAndWatch(window, by: CGFloat(amount))
            #expect(abs(watched.worst.visibleTop - watched.moved.visibleTop) <= 1,
                    "위로 \(amount)pt 올린 뒤 이벤트 없이 자리를 잃었다: 옮긴 직후 \(watched.moved) → \(watched.worst)")
        }
    }

    // REQ-05.AC-02(T-R2, 경계): 진행 중 답이 마지막인 주제가 맨 아래에 있을 때, 높이를 바꾸지 않는 따라가기 유발(1자 조각) 3회 뒤
    // 위로 올려도 되돌아가지 않는다(맨 아래에서 높이 변화 없이 부른 따라가기가 목표를 남기지 않는다).
    @Test func req05_ac02_noHeightChangeDeltasAtBottomDoNotSnapBackLaterScroll() async throws {
        try await withScene(install: { Self.installRunningTopic($0, shortTail: true) }) { h, window, start in
            for _ in 0..<3 { try await emitOneCharDelta(h) }
            let after = try await Self.settledMetrics(window)
            try #require(abs(after.documentHeight - start.documentHeight) <= 1,
                         "1자 조각이 문서 높이를 바꿨다(장면 불성립): \(start.documentHeight) → \(after.documentHeight)")
            let watched = try await scrollUpAndWatch(window, by: 100)
            #expect(abs(watched.worst.visibleTop - watched.moved.visibleTop) <= 1,
                    "1자 조각 뒤 위로 100pt 올린 자리를 잃었다: 옮긴 직후 \(watched.moved) → \(watched.worst)")
        }
    }
}

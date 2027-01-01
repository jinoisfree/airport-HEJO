// '맨 아래로 가기' 버튼(`chat.latest`)의 실제 창 시험(작업 e3c451bf, 설계 인계서 8절 T-F).
// 모의 서버로 주제를 열고 `NSScrollView` 좌표로 거리를 잰다. 버튼은 이 프로세스의 접근성 트리에서 찾고 마우스 이벤트로 누른다.
// 거리 = 문서 높이 − 12(목록 하단 여백) − 보이는 영역 아래 끝. 기대값(8, 20·12, 60)은 인계서 2절이 원본이다.
// 내 글이 오면 앱이 스스로 맨 아래로 내려가므로, 새 답을 보는 시험은 직원 글만 보낸다.
import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 채팅 칸 하나를 띄운 창과 그 안을 재고 움직이는 도우미.
@MainActor private final class LatestScene {
    typealias Metrics = MessageFollowScrollTests.Metrics

    static let tolerance: CGFloat = 8
    static let minimumGrowth: CGFloat = 40
    static let olderCursor = "cur_old"

    let h: TerminalHarness
    let window: NSWindow
    let probe: LatestGlideProbe
    private var events = 0
    private var nextDelta: [String: Int] = [:]

    private init(h: TerminalHarness, window: NSWindow, probe: LatestGlideProbe) {
        self.h = h
        self.window = window
        self.probe = probe
    }

    // MARK: 장면

    private static func row(_ seq: Int, topic: String) -> String {
        let user = seq % 2 == 1
        return Fixture.message(
            "m\(seq)", topic: topic, seq: seq, user: user,
            text: "지난 대화 \(seq) · \(user ? "질문" : "답")입니다. 버튼 시험을 위해 한 줄을 조금 길게 씁니다.")
    }

    /// 주제 A: 지난 대화 40개와 창보다 긴 마지막 답(`last`). 마지막 답이 길어야 위로 올려도 게으른 목록의 어림 높이에 흔들리지 않는다.
    static func installChat(_ server: MockHejoServer, streaming: Bool = false) {
        let text = "마지막 답입니다." + (1...3).map { MessageFollowScrollTests.longText("부분 \($0)") }.joined()
        let last = Fixture.message(
            "last", seq: 41, text: MessageFollowScrollTests.jsonEscaped(text), state: streaming ? "streaming" : "completed")
        server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page((1...40).map { row($0, topic: "topic_a") } + [last])))
    }

    /// 최신 페이지(41~80)와 그 위에 이어 받을 지난 글(1~40). `older`를 주면 지난 글 요청에 그것으로 답한다.
    static func installPaged(_ server: MockHejoServer, topic: String = "topic_a", older: MockReply? = nil) {
        let latest = MockReply.ok(Fixture.page((41...80).map { row($0, topic: topic) }, before: olderCursor))
        let past = older ?? MockReply.ok(Fixture.page((1...40).map { row($0, topic: topic) }))
        let cursor = olderCursor
        server.plugin("GET", "/topics/\(topic)/messages") { request in request.query["before"] == cursor ? past : latest }
    }

    static func open(reduceMotion: Bool, install: (MockHejoServer) -> Void) async -> LatestScene {
        let h = await TerminalHarness.make(install)
        let probe = LatestGlideProbe()
        let window = RowInteraction.show(
            ChatView(model: h.model).frame(width: 520, height: 700)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.isLightTerminal, false)
                .environment(\.hejoReduceMotion, reduceMotion)
                .environment(\.latestGlideProbe, probe).memoryPhotos(),
            size: CGSize(width: 520, height: 700))
        return LatestScene(h: h, window: window, probe: probe)
    }

    func close() {
        RowInteraction.close(window)
        h.cleanup()
    }

    /// 주제가 맨 아래에서 열려 정착할 때까지 기다린다.
    func waitSettled() async throws {
        try #require(await reachesBottom(), "주제를 열었는데 맨 아래에 정착하지 않았다: \(state)")
        try await waitForCorrections()
        try #require(distance <= Self.tolerance, "정착 뒤 맨 아래가 아니다: \(state)")
    }

    /// 맨 아래로 맞추는 보정(60ms × 최대 6회)이 끝날 만큼 둔다. 끝났음을 밖에서 볼 값이 없다.
    func waitForCorrections() async throws { try await Task.sleep(for: .milliseconds(700)) }

    // MARK: 목록 재기

    private static func messageScrollView(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
        for child in view.subviews { if let found = messageScrollView(child) { return found } }
        return nil
    }

    var metrics: Metrics? {
        guard let scroll = Self.messageScrollView(window.contentView), let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        let height = document.frame.height
        if document.isFlipped { return Metrics(documentHeight: height, visibleTop: visible.minY, visibleBottom: visible.maxY) }
        return Metrics(documentHeight: height, visibleTop: height - visible.maxY, visibleBottom: height - visible.minY)
    }

    var distance: CGFloat { metrics?.distance ?? .infinity }

    /// 실패했을 때 보일 글.
    var state: String { "\(metrics.map(String.init(describing:)) ?? "목록 없음"), 버튼 '\(label ?? "없음")', 밀기 \(probe.glides)" }

    /// 문서 높이가 연속 두 번 같을 때까지 기다린다(배치가 끝난 뒤).
    private func waitForStableHeight() async {
        var previous: CGFloat?
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(60))
            let height = metrics?.documentHeight
            if height != nil, height == previous { return }
            previous = height
        }
    }

    /// 스크롤은 건드리지 않고 앱이 맨 아래에 닿는지 본다. `base`를 주면 문서가 그보다 길어진 뒤부터 본다
    /// (길어지기 전에는 이미 맨 아래라 거리만 보면 바로 참이 된다).
    func reachesBottom(grownFrom base: Metrics? = nil) async -> Bool {
        if let base {
            guard await waitUntil({ (metrics?.documentHeight ?? 0) - base.documentHeight >= Self.minimumGrowth }) else { return false }
        }
        guard await waitUntil({ distance <= Self.tolerance }) else { return false }
        await waitForStableHeight()
        return distance <= Self.tolerance
    }

    // MARK: 스크롤

    /// 보이는 영역의 위쪽을 문서 위쪽 기준 `top`으로 옮긴다(사용자 스크롤처럼 클립 뷰를 직접 움직인다).
    func scroll(toTop top: CGFloat) throws {
        let scroll = try #require(Self.messageScrollView(window.contentView), "메시지 목록 스크롤 뷰를 찾지 못했다")
        let document = try #require(scroll.documentView)
        let y = document.isFlipped ? top : document.frame.height - scroll.contentView.bounds.height - top
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 위로 `amount`pt 올리고, 옮긴 자리를 앱이 지키는지 확인한 뒤 버튼이 나타날 때까지 기다린다.
    func scrollUp(by amount: CGFloat) async throws {
        let before = try #require(metrics)
        try scroll(toTop: before.visibleTop - amount)
        try await Task.sleep(for: .milliseconds(200))
        try #require(distance > amount / 2, "위로 \(amount)pt 올리지 못했다: \(before) → \(state)")
        try #require(await waitUntil { showsButton }, "위로 올렸는데 버튼이 나타나지 않았다: \(state)")
    }

    /// 문서 끝까지 내린다. 게으른 목록이 높이를 다시 어림하면 한 번에 닿지 않아 실제 스크롤처럼 여러 번 내린다.
    func scrollToEnd() async throws {
        for _ in 0..<10 where distance > Self.tolerance {
            let now = try #require(metrics)
            try scroll(toTop: now.documentHeight - now.visibleHeight)
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(distance <= Self.tolerance, "문서 끝까지 내리지 못했다: \(state)")
    }

    /// 맨 위로 올려 지난 글 불러오기를 일으킨다. `done`이 참이 될 때까지 되풀이한다.
    func scrollToTop(until done: () -> Bool) async throws {
        for _ in 0..<60 where !done() {
            try scroll(toTop: 0)
            try await Task.sleep(for: .milliseconds(100))
        }
        let reached = done()
        try #require(reached, "맨 위로 올렸는데 지난 글을 불러오지 않았다: \(state)")
    }

    // MARK: 버튼

    /// 스크롤 뷰 안은 들어가지 않는다. 버튼은 목록 위에 얹은 덮개라 그 밖에 있고, 행까지 훑으면 잠깐 나타난 버튼을 놓친다.
    private static func find(_ node: AXNode, depth: Int = 0) -> AXNode? {
        if node.identifier == "chat.latest" { return node }
        guard depth < 80, node.role != (kAXScrollAreaRole as String) else { return nil }
        for child in node.children { if let found = find(child, depth: depth + 1) { return found } }
        return nil
    }

    var button: AXNode? {
        for node in AXNode(element: AXUIElementCreateApplication(getpid())).children where node.title == window.title {
            if let found = Self.find(node) { return found }
        }
        return nil
    }

    var showsButton: Bool { button != nil }
    var label: String? { button?.label }

    /// 목록 스크롤 뷰의 오른쪽·아래 끝에서 버튼까지의 거리.
    var buttonInsets: (right: CGFloat, bottom: CGFloat)? {
        guard let scroll = Self.messageScrollView(window.contentView), let frame = button?.frame, frame.width > 0 else { return nil }
        let list = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        return (list.maxX - frame.maxX, frame.minY - list.minY)
    }

    /// 버튼을 누른다. 부하가 크면 보낸 누름이 사라지기도 해, 아무 일도 없었을 때만 다시 누른다.
    func press() async throws {
        let before = try #require(metrics)
        try #require(showsButton, "누를 버튼이 없다: \(state)")
        var taken = false
        for _ in 0..<5 where !taken {
            guard let node = button else { break }
            await SkillClick.click(window, node)
            taken = await waitUntil(timeout: .seconds(2)) { !showsButton || (metrics?.visibleTop ?? 0) - before.visibleTop > 1 }
        }
        try #require(taken, "버튼을 눌러도 아무 일이 없다: \(state)")
    }

    func waitForLabel(_ text: String) async -> Bool { await waitUntil { label == text } }

    /// 이름이 `duration` 동안 한 번도 바뀌지 않는가.
    func keepsLabel(_ text: String, for duration: Duration = .milliseconds(500)) async -> Bool {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            if label != text { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// `body`가 도는 동안 짧은 간격으로 보아 버튼이 보인 횟수.
    func appearances(during body: () async throws -> Void) async throws -> Int {
        let watcher = Task { @MainActor [self] in
            var seen = 0
            while !Task.isCancelled {
                if showsButton { seen += 1 }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return seen
        }
        do { try await body() } catch {
            watcher.cancel()
            throw error
        }
        watcher.cancel()
        return await watcher.value
    }

    // MARK: 이벤트

    private func emit(_ name: String, _ data: String) {
        events += 1
        h.server.emit(name, id: "e-latest-\(events)", data: data)
    }

    func has(_ id: String) -> Bool { h.model.messages.items.contains { $0.id == id } }

    /// 직원의 새 글을 보내기만 한다(모델에 닿는 것은 기다리지 않는다).
    func sendReply(_ id: String, text: String = "직원의 새 답입니다.", state: String = "completed") {
        let message = Fixture.message(id, seq: 100 + events, text: MessageFollowScrollTests.jsonEscaped(text), state: state)
        emit("message.created", #"{"topic_id":"topic_a","message":\#(message),"deliveries":[]}"#)
    }

    func receiveReply(_ id: String, text: String = "직원의 새 답입니다.", state: String = "completed") async throws {
        sendReply(id, text: text, state: state)
        try #require(await waitUntil { has(id) }, "새 답 \(id)이 모델에 반영되지 않았다")
    }

    /// 진행 중인 답 `id`에 조각을 이어 붙인다.
    func receiveDelta(_ id: String, text: String) async throws {
        let model = h.model
        func length() -> Int? { model.messages.items.first { $0.id == id }?.text.count }
        let start = try #require(length(), "조각을 받을 답 \(id)이 없다")
        let expected = start + text.count
        // 조각 번호는 SSE 사건 번호와 별개다. 목록에 먼저 온 본문도 0번부터 재생한다.
        func delta(_ piece: String) {
            let index = nextDelta[id, default: 0]
            nextDelta[id] = index + 1
            emit("message.delta", #"{"topic_id":"topic_a","message_id":"\#(id)","delivery_id":"dlv_\#(id)","author_profile":"atlas","index":\#(index),"text":"\#(MessageFollowScrollTests.jsonEscaped(piece))"}"#)
        }
        if nextDelta[id] == nil, let existing = model.messages.items.first(where: { $0.id == id })?.text,
           !existing.isEmpty { delta(existing) }
        delta(text)
        try #require(await waitUntil { length() == expected }, "조각이 모델에 반영되지 않았다(길이 \(length() ?? -1), 기대 \(expected))")
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct LatestMessageFlowTests {
    private static let plain = "맨 아래로 가기"

    private static func counted(_ count: Int) -> String { "새 답 \(count)개, 맨 아래로 가기" }

    private func withScene(
        reduceMotion: Bool = false, install: (MockHejoServer) -> Void = { LatestScene.installChat($0) },
        _ body: (LatestScene) async throws -> Void
    ) async throws {
        let scene = await LatestScene.open(reduceMotion: reduceMotion, install: install)
        defer { scene.close() }
        try await scene.waitSettled()
        try await body(scene)
    }

    // MARK: AC-01 자리

    // 새 답이 와서 글자가 길어져도 오른쪽 끝은 그대로다.
    @Test func ac01_buttonSitsAtTheBottomRightOfTheList() async throws {
        try await withScene { scene in
            try await scene.scrollUp(by: 400)
            for name in [Self.plain, Self.counted(1)] {
                if name != Self.plain { try await scene.receiveReply("new_1") }
                try #require(await scene.waitForLabel(name), "\(scene.state)")
                // 나타나는 움직임이 끝나 제자리에 설 때까지 기다린다.
                _ = await waitUntil(timeout: .seconds(5)) {
                    scene.buttonInsets.map { abs($0.right - 20) <= 1 && abs($0.bottom - 12) <= 1 } ?? false
                }
                let insets = try #require(scene.buttonInsets, "버튼이나 목록의 틀을 읽지 못했다")
                #expect(abs(insets.right - 20) <= 1, "'\(name)' 오른쪽 간격 \(insets.right)")
                #expect(abs(insets.bottom - 12) <= 1, "'\(name)' 아래 간격 \(insets.bottom)")
            }
        }
    }

    // MARK: AC-02 나타남

    @Test func ac02_buttonAppearsOnlyWhileScrolledUp() async throws {
        try await withScene { scene in
            #expect(!scene.showsButton, "맨 아래인데 버튼이 있다: \(scene.state)")
            try await scene.scrollUp(by: 100)
            #expect(scene.label == Self.plain)
            try await scene.scrollToEnd()
            #expect(await waitUntil { !scene.showsButton }, "맨 아래로 돌아왔는데 버튼이 남았다: \(scene.state)")
        }
    }

    @Test func ac02_buttonNeverAppearsWhileFollowingAtTheBottom() async throws {
        try await withScene(install: { LatestScene.installChat($0, streaming: true) }) { scene in
            let seen = try await scene.appearances {
                for index in 0..<4 {
                    let before = try #require(scene.metrics)
                    try await scene.receiveDelta("last", text: MessageFollowScrollTests.longText("조각 \(index)"))
                    try #require(await scene.reachesBottom(grownFrom: before), "\(index)번째 조각을 따라가지 않았다: \(scene.state)")
                }
                for index in 0..<2 {
                    let before = try #require(scene.metrics)
                    try await scene.receiveReply("new_\(index)", text: "새 답." + MessageFollowScrollTests.longText("새 답 \(index)"))
                    try #require(await scene.reachesBottom(grownFrom: before), "\(index)번째 새 답을 따라가지 않았다: \(scene.state)")
                }
                try await scene.waitForCorrections()
            }
            #expect(seen == 0, "맨 아래를 따라가는 동안 버튼이 \(seen)번 보였다")
            // 이 창에서 버튼을 찾을 수 있음을 확인한다. 찾지 못하는 창이면 위의 0은 뜻이 없다.
            try await scene.scrollUp(by: 100)
        }
    }

    // MARK: AC-03 이동

    @Test func ac03_pressingReachesTheBottomAndFollowsAgain() async throws {
        try await withScene(install: { LatestScene.installChat($0, streaming: true) }) { scene in
            try await scene.scrollUp(by: 600)
            try await scene.press()
            #expect(await scene.reachesBottom(), "눌러도 맨 아래에 닿지 않았다: \(scene.state)")
            #expect(await waitUntil { !scene.showsButton }, "맨 아래에 닿았는데 버튼이 남았다: \(scene.state)")
            for index in 0..<2 {
                let before = try #require(scene.metrics)
                try await scene.receiveDelta("last", text: MessageFollowScrollTests.longText("이어서 \(index)"))
                #expect(await scene.reachesBottom(grownFrom: before), "누른 뒤 \(index)번째 조각을 따라가지 않았다: \(scene.state)")
            }
        }
    }

    @Test(arguments: [100, 400]) func ac03_scrollingUpAfterThePressStaysPut(amount: Int) async throws {
        try await withScene { scene in
            try await scene.scrollUp(by: 600)
            try await scene.press()
            try #require(await scene.reachesBottom(), "눌러도 맨 아래에 닿지 않았다: \(scene.state)")
            try await scene.waitForCorrections()

            let before = try #require(scene.metrics)
            try scene.scroll(toTop: before.visibleTop - CGFloat(amount))
            let moved = try #require(scene.metrics)
            try #require(abs(before.visibleTop - CGFloat(amount) - moved.visibleTop) <= 1, "\(amount)pt 올리지 못했다: \(before) → \(moved)")
            var worst = moved
            let end = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(4))
                let now = try #require(scene.metrics)
                if abs(now.visibleTop - moved.visibleTop) > abs(worst.visibleTop - moved.visibleTop) { worst = now }
            }
            #expect(abs(worst.visibleTop - moved.visibleTop) <= 1, "누른 뒤 다시 올린 자리를 잃었다: \(moved) → \(worst)")
            #expect(await waitUntil { scene.showsButton }, "다시 올렸는데 버튼이 없다: \(scene.state)")
        }
    }

    // MARK: AC-04 움직임

    @Test func ac04_pressingGlidesOnce() async throws {
        try await withScene { scene in
            try await scene.scrollUp(by: 600)
            let push = try #require(scene.probe.push, "목록이 밀어 올리기 값을 탐침에 달지 않았다")
            let before = push.step
            try #require(scene.probe.glides.isEmpty, "누르기 전에 밀었다: \(scene.probe.glides)")
            try await scene.press()
            #expect(await scene.reachesBottom(), "\(scene.state)")
            // 뒤늦은 두 번째 밀기가 있다면 일어났을 시간(걸어 둔 기한 0.5초)을 넘긴다.
            try await scene.waitForCorrections()
            #expect(scene.probe.glides.count == 1, "\(scene.probe.glides)")
            let glide = try #require(scene.probe.glides.first)
            #expect(glide > 0 && glide <= 60, "민 거리 \(glide)")
            // `distance`는 지금까지 민 거리의 합이므로, 누르기 전 값에 이번 거리만 더해졌는지 본다.
            #expect(push.step == .init(count: before.count + 1, distance: before.distance + glide))
        }
    }

    /// 밀지 않고 바로 맨 아래로 가는가.
    private func expectJump(_ scene: LatestScene) async throws {
        try await scene.scrollUp(by: 600)
        let push = try #require(scene.probe.push, "목록이 밀어 올리기 값을 탐침에 달지 않았다")
        let before = push.step.count
        try await scene.press()
        #expect(await scene.reachesBottom(), "\(scene.state)")
        try await scene.waitForCorrections()
        #expect(scene.probe.glides.isEmpty, "\(scene.probe.glides)")
        #expect(push.step.count == before)
    }

    @Test func ac04_reduceMotionJumps() async throws {
        try await withScene(reduceMotion: true) { try await expectJump($0) }
    }

    @Test func ac04_pendingCardJumps() async throws {
        try await withScene(install: { server in
            LatestScene.installChat(server)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("pend_1", topic: "topic_a")])))
        }) { scene in
            let model = scene.h.model
            try #require(await waitUntil { !model.pendingForSelectedTopic.isEmpty }, "대기 카드가 없다")
            // 카드가 창보다 늦게 왔으면 목록이 그것을 따라 내려간다.
            try #require(await scene.reachesBottom(), "\(scene.state)")
            try await scene.waitForCorrections()
            try await expectJump(scene)
        }
    }

    // R5: 누르는 순간 새 답이 함께 와도 버튼 때문에 미는 것은 많아야 한 번이다.
    // 새 말풍선이 같은 이동을 먼저 민 경우는 창에서 겹치게 만들 수 없어 `LatestGlideTests`가 본다.
    @Test(arguments: [true, false]) func ac04_replyArrivingWithThePressGlidesAtMostOnce(replyFirst: Bool) async throws {
        try await withScene { scene in
            try await scene.scrollUp(by: 600)
            let push = try #require(scene.probe.push, "목록이 밀어 올리기 값을 탐침에 달지 않았다")
            let node = try #require(scene.button)
            let before = push.step.count
            var moved = false
            var last = ""
            // 누름이 사라졌으면 새 답과 함께 다시 누른다.
            for round in 0..<5 where !moved {
                let id = "with_\(round)"
                last = id
                scene.sendReply(id, state: "streaming")
                if replyFirst {
                    // 화면이 새 답을 그리기 전에 누르도록, 모델에 닿자마자 이어서 누른다.
                    let deadline = ContinuousClock.now + .seconds(20)
                    while !scene.has(id), ContinuousClock.now < deadline { await Task.yield() }
                    try #require(scene.has(id), "새 답이 모델에 반영되지 않았다")
                }
                await SkillClick.click(scene.window, node)
                moved = await waitUntil(timeout: .seconds(2)) { push.step.count > before }
            }
            try #require(moved, "눌러도 글이 밀려 올라오지 않았다(장면 불성립): \(scene.state)")
            // 첫 이동의 밀기는 정해졌다. 기한 안에 한 번 더 움직이게 해 남은 것이 있으면 드러낸다.
            // 새 말풍선이 또 오면 그쪽이 밀어 결함이 가려지므로, 온 답을 길게 늘려 움직인다.
            let first = scene.probe.glides.count
            try #require(await waitUntil { scene.has(last) }, "새 답이 모델에 반영되지 않았다")
            try await scene.receiveDelta(last, text: MessageFollowScrollTests.longText("이어지는 글"))
            #expect(await scene.reachesBottom(), "\(scene.state)")
            try await scene.waitForCorrections()
            #expect(scene.probe.glides.count <= 1, "\(scene.probe.glides)")
            #expect(scene.probe.glides.count == first, "첫 이동 뒤에 버튼 때문에 또 밀었다: \(scene.probe.glides)")
        }
    }

    // MARK: AC-05·06 새 답

    @Test func ac05_countsRepliesUntilTheBottomIsReached() async throws {
        try await withScene { scene in
            try await scene.scrollUp(by: 400)
            #expect(await scene.keepsLabel(Self.plain), "처음 연 화면의 글을 셌다: \(scene.state)")
            try await scene.receiveReply("new_1")
            #expect(await scene.waitForLabel(Self.counted(1)), "\(scene.state)")
            try await scene.receiveReply("new_2")
            #expect(await scene.waitForLabel(Self.counted(2)), "\(scene.state)")

            try await scene.scrollToEnd()
            try #require(await waitUntil { !scene.showsButton }, "맨 아래인데 버튼이 남았다: \(scene.state)")
            try await scene.waitForCorrections()
            try await scene.scrollUp(by: 400)
            #expect(await scene.keepsLabel(Self.plain), "맨 아래에 다녀왔는데 개수가 남았다: \(scene.state)")
        }
    }

    @Test func ac06_streamingRowCountsOnceWhenItsTextStarts() async throws {
        try await withScene { scene in
            try await scene.scrollUp(by: 400)
            try await scene.receiveReply("new_1", text: "", state: "streaming")
            #expect(await scene.keepsLabel(Self.plain), "글이 없는 진행 중 행을 셌다: \(scene.state)")
            try await scene.receiveDelta("new_1", text: "첫 글입니다.")
            #expect(await scene.waitForLabel(Self.counted(1)), "\(scene.state)")
            try await scene.receiveDelta("new_1", text: MessageFollowScrollTests.longText("이어지는 글"))
            #expect(await scene.keepsLabel(Self.counted(1)), "이미 센 답이 길어지자 이름이 바뀌었다: \(scene.state)")
        }
    }

    @Test func ac06_olderPageDoesNotCount() async throws {
        try await withScene(install: { LatestScene.installPaged($0) }) { scene in
            let model = scene.h.model
            try #require(model.messages.items.first?.id == "m41", "열자마자 지난 글을 불렀다")
            try await scene.scrollUp(by: 200)
            try await scene.receiveReply("new_1")
            try #require(await scene.waitForLabel(Self.counted(1)), "\(scene.state)")
            try await scene.scrollToTop { model.messages.items.first?.id == "m1" }
            #expect(await scene.keepsLabel(Self.counted(1)), "이어 받은 지난 글을 셌다: \(scene.state)")
        }
    }

    // MARK: AC-07 불러오는 중

    @Test func ac07_pressWorksWhileOlderPageIsLoading() async throws {
        try await withScene(install: { LatestScene.installPaged($0) }) { scene in
            let model = scene.h.model
            try #require(model.messages.items.first?.id == "m41", "열자마자 지난 글을 불렀다")
            let gate = scene.h.server.gate("GET", "/topics/topic_a/messages")
            defer { gate.open() }
            try await scene.scrollToTop { model.messages.phase == .loadingAbove }

            try await scene.press()
            #expect(await scene.reachesBottom(), "불러오는 중에 눌러 맨 아래에 닿지 않았다: \(scene.state)")
            #expect(await waitUntil { !scene.showsButton }, "\(scene.state)")
            try #require(
                model.messages.phase == .loadingAbove && model.messages.items.first?.id == "m41", "누르는 동안 불러오기가 끝났다(장면 불성립)")
            try await scene.waitForCorrections()

            let before = try #require(scene.metrics)
            gate.open()
            try #require(await waitUntil { model.messages.items.first?.id == "m1" }, "지난 글이 앞에 붙지 않았다")
            #expect(await scene.reachesBottom(grownFrom: before), "지난 글이 붙자 맨 아래를 잃었다: \(before) → \(scene.state)")
            try await scene.waitForCorrections()
            #expect(scene.distance <= LatestScene.tolerance && !scene.showsButton, "맨 아래에 머물지 않았다: \(scene.state)")
        }
    }

    @Test func ac07_olderPageArrivingAtTheBottomKeepsTheBottom() async throws {
        try await withScene(install: { LatestScene.installPaged($0) }) { scene in
            let model = scene.h.model
            try #require(model.messages.items.first?.id == "m41", "열자마자 지난 글을 불렀다")
            let before = try #require(scene.metrics)
            let loader = try #require(model.messagesLoader)
            // 위로 올리지 않고 불러야 맨 아래에 고정된 채 앞에 붙는다.
            await loader.loadAbove()
            try #require(await waitUntil { model.messages.items.first?.id == "m1" }, "지난 글이 앞에 붙지 않았다")
            #expect(await scene.reachesBottom(grownFrom: before), "지난 글이 붙자 맨 아래를 잃었다: \(before) → \(scene.state)")
            try await scene.waitForCorrections()
            #expect(scene.distance <= LatestScene.tolerance && !scene.showsButton, "맨 아래에 머물지 않았다: \(scene.state)")
        }
    }

    // MARK: AC-08 불러오기 실패

    @Test func ac08_buttonWorksWhenRestoringTheReadingPositionFails() async throws {
        try await withScene(install: { server in
            LatestScene.installChat(server)
            LatestScene.installPaged(server, topic: "topic_b", older: .error(500, code: "internal_error", message: "잠시 오류"))
        }) { scene in
            let model = scene.h.model
            // 읽던 글(m5)은 최신 페이지에 없어, 다시 열면 지난 글부터 부른다.
            model.readingPositions["topic_b"] = .init(id: "m5", seq: 5, fraction: 0)
            await model.perform(.selectTopic("topic_b"))
            try #require(await waitUntil { model.messages.failure?.direction == .above }, "지난 글 불러오기가 실패하지 않았다(장면 불성립)")
            try #require(model.selectedTopicID == "topic_b" && model.messages.items.last?.id == "m80")
            try #require(
                await waitUntil { scene.metrics.map { $0.distance > LatestScene.tolerance } ?? false }, "목록이 맨 아래에 있다(장면 불성립): \(scene.state)")

            #expect(await waitUntil { scene.showsButton }, "불러오기가 실패하자 버튼이 없다: \(scene.state)")
            try await scene.press()
            #expect(await scene.reachesBottom(), "눌러도 맨 아래에 닿지 않았다: \(scene.state)")
            #expect(await waitUntil { !scene.showsButton }, "\(scene.state)")
        }
    }
}

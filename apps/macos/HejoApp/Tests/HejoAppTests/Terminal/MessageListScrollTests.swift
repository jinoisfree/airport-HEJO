// HEJO v1 10단계 보완 2(갈래 D, S16). 실패한 직원 답 아래 '다시 시도'(H7, AX id `message.retry`)가 주제를 열자마자 보이는가.
// AX 스모크와 같은 모양(메시지 105개 = 두 페이지, 마지막 근처 seq 104 실패 답 + 실패한 전달)을 실제 창(NSWindow 1280×768)에 띄우고
// 이 프로세스의 AX 트리에서 `message.retry`를 센다. 원인은 목록이 맨 아래로 내려가지 않고 위쪽(과거) 페이지를 먼저 불러 위에 묶이던 것이다.
import AppKit
import ApplicationServices
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct MessageListScrollTests {
    static let failedSeq = 104

    /// 스모크 seed_copy 와 같은 모양: 첫 페이지(최신 100개, seq 6…105, 위로 더 있음) + 위쪽 페이지(seq 1…5).
    static func installCopyTopic(_ server: MockHejoServer) {
        func message(_ seq: Int) -> String {
            let user = seq % 2 == 1
            return Fixture.message(
                "m\(seq)", topic: "topic_b", seq: seq, user: user, text: "복사 시험 \(user ? "질문" : "답") \(seq)",
                state: seq == failedSeq ? "failed" : (seq == 12 ? "cancelled" : "completed"))
        }
        let older = Fixture.page((1...5).map(message))
        let latest = Fixture.page((6...105).map(message), before: "cur_old")
        server.plugin("GET", "/topics/topic_b/messages") { request in .ok(request.query["before"] == "cur_old" ? older : latest) }
    }

    /// 실제 플러그인 모양(D7, AX 스모크에서 본 값): 첫 페이지는 최신 30개(seq 76…105, 위로 더 있음), 실패 답(seq 104)엔 오류가 붙는다.
    /// 첫 페이지 응답은 `gate`가 열릴 때까지 붙잡아, 빈 목록(맨 아래 표식만 보이는 상태)이 먼저 그려진 뒤 30개가 한꺼번에 들어오게 한다.
    static func installRealShapeCopyTopic(_ server: MockHejoServer) -> MockGate {
        func message(_ seq: Int) -> String {
            let user = seq % 2 == 1
            var json = Fixture.message(
                "m\(seq)", topic: "topic_b", seq: seq, user: user, text: "복사 시험 \(user ? "질문" : "답") \(seq)",
                state: seq == failedSeq ? "failed" : "completed")
            if seq == failedSeq { json = json.replacingOccurrences(of: #""error":null"#, with: #""error":{"code":"runner_error","message":"시험용 실패"}"#) }
            return json
        }
        let latest = Fixture.page((76...105).map(message), before: "cur_old")
        let older = Fixture.page((1...75).map(message))
        server.plugin("GET", "/topics/topic_b/messages") { request in .ok(request.query["before"] == "cur_old" ? older : latest) }
        return server.gate("GET", "/topics/topic_b/messages")
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// 병렬 시험이 연 다른 창을 제외한다. 창이 아직 그려지지 않은 경우([])와 AX 접근 실패(nil)를 구분한다.
    private static func axWindows(_ window: NSWindow) -> [AXUIElement]? {
        guard let windows = attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as String) as? [AXUIElement] else { return nil }
        return windows.filter { attribute($0, kAXTitleAttribute as String) as? String == window.title }
    }

    private static func axHasText(_ text: String, in window: NSWindow) -> Bool? {
        guard let windows = axWindows(window) else { return nil }
        func walk(_ element: AXUIElement, _ depth: Int) -> Bool {
            if attribute(element, kAXValueAttribute as String) as? String == text { return true }
            guard depth < 60 else { return false }
            return ((attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []).contains { walk($0, depth + 1) }
        }
        return windows.contains { walk($0, 0) }
    }

    private func show(_ model: TerminalModel) -> NSWindow {
        NSApplication.shared.finishLaunching()   // 앱 시작 전에는 이 프로세스의 AX 트리가 만들어지지 않는다
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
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

    /// 스크롤 위치(0 = 맨 위, 1 = 맨 아래). 목록을 못 찾으면 nil.
    private static func scrollFraction(_ window: NSWindow) -> CGFloat? {
        guard let scroll = messageScrollView(window.contentView), let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        let room = document.frame.height - visible.height
        guard room > 0 else { return 1 }
        let top = document.isFlipped ? visible.minY : document.frame.height - visible.maxY
        return top / room
    }

    /// 이 프로세스 AX 트리에서 AXIdentifier 가 `id`인 요소 수. AX 를 쓸 수 없으면 nil.
    private static func axCount(_ id: String, in window: NSWindow) -> Int? {
        guard let windows = axWindows(window) else { return nil }
        var count = 0
        func walk(_ element: AXUIElement, _ depth: Int) {
            if attribute(element, kAXIdentifierAttribute as String) as? String == id { count += 1 }
            guard depth < 60 else { return }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        for window in windows { walk(window, 0) }
        return count
    }

    private func openCopyTopic(_ h: TerminalHarness, _ window: NSWindow) async {
        try? await Task.sleep(for: .milliseconds(300))
        await h.model.perform(.selectTopic("topic_b"))
        let m = h.model
        _ = await waitUntil { m.messages.hasLoadedInitialPage && m.messages.items.count >= 100 }
        // 맨 아래로 정착할 때까지(게으른 목록 높이 보정 포함).
        _ = await waitUntil(timeout: .seconds(5)) { (Self.scrollFraction(window) ?? 0) > 0.98 }
        try? await Task.sleep(for: .milliseconds(300))
    }

    // S16: 주제를 열면 맨 아래로 내려가고, 위쪽 페이지를 먼저 부르지 않으며, 실패 답 아래 '다시 시도'가 AX 에 하나 보인다(정상 답엔 없음).
    @Test func s16_openingTopicScrollsToBottomAndShowsRetryOnFailedReplyOnly() async throws {
        let h = await TerminalHarness.make { Self.installCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        await openCopyTopic(h, window)

        let fraction = try #require(Self.scrollFraction(window), "메시지 목록 스크롤 뷰를 찾지 못했다")
        #expect(fraction > 0.98, "주제를 열었을 때 스크롤 위치 \(fraction)(맨 아래 = 1)")
        // 정착 전 맨 위 행들이 과거 페이지를 부르지 않았다(맨 아래에 있으니 위쪽 페이지 요청 0).
        #expect(h.server.sent("GET", "/topics/topic_b/messages").filter { $0.query["before"] == "cur_old" }.isEmpty)
        #expect(h.model.messages.items.first?.seq == 6)
        if let retries = Self.axCount("message.retry", in: window) {
            // 화면에 보이는 정상 답(완료)들에는 버튼이 없고, 실패 답 하나에만 있다.
            #expect(retries == 1, "'다시 시도' 버튼 수 \(retries)")
        } else {
            // 손쉬운 사용 권한이 없는 실행 환경: 스크롤 위치만 확인한다(버튼 자체는 AX 스모크 S16 이 확인).
            print("MessageListScrollTests: AX 트리를 읽지 못해 스크롤 위치만 확인했다(AXIsProcessTrusted=\(AXIsProcessTrusted()))")
        }
    }

    // S16(D7 회귀): 실제 앱 흐름 — 다른 주제를 보다가 새 주제를 누르면 빈 목록이 먼저 그려지고, 잠시 뒤 첫 페이지 30개가 한꺼번에 온다.
    // 예전엔 기본 고정점(`.defaultScrollAnchor(.bottom)`) 때문에 게으른 목록이 내용 높이를 짧게 잡아 마지막 행(seq 103–105)과
    // 실패 답의 '다시 시도'가 만들어지지 않은 채 '맨 아래'에 멈추는 일이 있었다(스크롤 위치만으로는 못 잡는다: 짧은 끝도 맨 아래다).
    // 그래서 마지막 메시지 글자와 '다시 시도'가 AX 트리에 실제로 있는지를 본다. 타이밍을 바꿔 여러 번 연다.
    @Test(arguments: [50, 150, 400])
    func s16_realFlowEmptyListThenFirstPageShowsLastRowsAndRetry(gateDelayMs: Int) async throws {
        var gate: MockGate?
        let h = await TerminalHarness.make { gate = Self.installRealShapeCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        try? await Task.sleep(for: .milliseconds(300))
        h.model.submit(.selectTopic("topic_b"))
        // 빈 목록(불러오는 중)이 먼저 그려지게 둔 뒤 첫 페이지를 내준다.
        try? await Task.sleep(for: .milliseconds(gateDelayMs))
        gate?.open()
        let m = h.model
        #expect(await waitUntil { m.messages.hasLoadedInitialPage && m.messages.items.count == 30 })
        guard Self.axHasText("복사 시험 질문 105", in: window) != nil else {
            print("MessageListScrollTests: AX 트리를 읽지 못해 건너뜀(AXIsProcessTrusted=\(AXIsProcessTrusted()))")
            return
        }
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axHasText("복사 시험 질문 105", in: window) == true }, "마지막 메시지(seq 105)가 AX 트리에 없다")
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry", in: window) == 1 }, "'다시 시도' 버튼 수 \(Self.axCount("message.retry", in: window) ?? -1)")
        // 글을 모두 배치하므로 마지막 글이 있다고 이미 내려간 것은 아니다.
        #expect(await waitUntil(timeout: .seconds(5)) { (Self.scrollFraction(window) ?? 0) > 0.98 })
        // 맨 아래에 정착했으니 위쪽 페이지는 부르지 않았다.
        #expect(h.server.sent("GET", "/topics/topic_b/messages").filter { $0.query["before"] == "cur_old" }.isEmpty)
    }

    // D7 회귀: 주제를 여러 번 오가며(다른 주제 → 이 주제) 열 때마다 마지막 행과 '다시 시도'가 AX 트리에 있다.
    @Test func s16_reopeningTopicRepeatedlyAlwaysShowsLastRowsAndRetry() async throws {
        var gate: MockGate?
        let h = await TerminalHarness.make { gate = Self.installRealShapeCopyTopic($0) }
        defer { h.cleanup() }
        gate?.open()
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        try? await Task.sleep(for: .milliseconds(300))
        guard Self.axWindows(window) != nil else { print("MessageListScrollTests: AX 트리를 읽지 못해 건너뜀"); return }
        let m = h.model
        for round in 0..<8 {
            h.model.submit(.selectTopic("topic_a"))
            // 모델 전환만으로는 화면 전환이 끝나지 않는다. 이전 B의 행이 사라지고 A가 그려졌는지 먼저 확인한다.
            try #require(await waitUntil {
                m.selectedTopicID == "topic_a" && m.messages.hasLoadedInitialPage
                    && Self.axHasText("처음 질문", in: window) == true
                    && Self.axHasText("복사 시험 질문 105", in: window) == false
                    && Self.axCount("message.retry", in: window) == 0
            }, "\(round)번째 열기: 주제 A 화면으로 전환되지 않았다")
            // 첫 렌더 뒤 비동기 스크롤 보정이 끝나도록 기존 주제 체류 시간을 유지한다.
            try await Task.sleep(for: .milliseconds(150))
            h.model.submit(.selectTopic("topic_b"))
            try #require(await waitUntil { m.selectedTopicID == "topic_b" && m.messages.hasLoadedInitialPage && m.messages.items.count >= 30 })
            #expect(await waitUntil(timeout: .seconds(3)) {
                Self.axCount("message.retry", in: window) == 1 && Self.axHasText("복사 시험 질문 105", in: window) == true
            }, "\(round)번째 열기: '다시 시도' 버튼 \(Self.axCount("message.retry", in: window) ?? -1)개, 마지막 메시지(seq 105) 표시 \(Self.axHasText("복사 시험 질문 105", in: window) == true)")
        }
    }

    // 진행 중 답 따라가기: 맨 아래에 고정돼 있으면 마지막 답이 길어질 때 맨 아래를 따라간다(기본 고정점을 뺀 대신).
    @Test func followsGrowingLastReplyOnlyWhilePinnedToBottom() {
        #expect(MessageScrollPolicy.followsGrowth(topicID: "t1", settledTopicID: "t1", pinnedToBottom: true))
        #expect(!MessageScrollPolicy.followsGrowth(topicID: "t1", settledTopicID: "t1", pinnedToBottom: false))
        #expect(!MessageScrollPolicy.followsGrowth(topicID: "t1", settledTopicID: nil, pinnedToBottom: true))
        let a = MessageScrollPolicy.growthSignature(lastID: "m1", textLength: 10, state: "streaming", activityCount: 0)
        #expect(a != MessageScrollPolicy.growthSignature(lastID: "m1", textLength: 11, state: "streaming", activityCount: 0))
        #expect(a != MessageScrollPolicy.growthSignature(lastID: "m1", textLength: 10, state: "completed", activityCount: 0))
        #expect(a != MessageScrollPolicy.growthSignature(lastID: "m1", textLength: 10, state: "streaming", activityCount: 1))
        // 정착 보정: 맨 아래 표식이 나타날 때까지, 횟수 한도 안에서만 다시 내린다.
        #expect(MessageScrollPolicy.shouldRetrySettle(attempt: 1, bottomVisible: false))
        #expect(!MessageScrollPolicy.shouldRetrySettle(attempt: 1, bottomVisible: true))
        #expect(!MessageScrollPolicy.shouldRetrySettle(attempt: MessageScrollPolicy.settleAttempts, bottomVisible: false))
    }

    // S16: 설정을 끄면 실패 답 아래 '다시 시도'가 사라지고, 다시 켜면 돌아온다.
    @Test func s16_turningSettingOffHidesRetry() async throws {
        let h = await TerminalHarness.make { Self.installCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        await openCopyTopic(h, window)
        guard Self.axCount("message.retry", in: window) != nil else { print("MessageListScrollTests: AX 트리를 읽지 못해 건너뜀"); return }
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry", in: window) == 1 })
        h.change(ChatPreferences.Keys.messageButtons, to: false)
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry", in: window) == 0 })
        h.change(ChatPreferences.Keys.messageButtons, to: true)
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry", in: window) == 1 })
    }

    // H3 유지: 정착 뒤 사용자가 맨 위로 올리면 위쪽(과거) 페이지를 그때 불러 앞에 붙인다.
    @Test func h3_scrollingToTopAfterSettlingStillLoadsOlderPage() async throws {
        let h = await TerminalHarness.make { Self.installCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        await openCopyTopic(h, window)
        let scroll = try #require(Self.messageScrollView(window.contentView))
        let m = h.model
        for _ in 0..<20 where m.messages.items.first?.seq != 1 {
            let document = scroll.documentView!
            let top = document.isFlipped ? NSPoint.zero : NSPoint(x: 0, y: document.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: top)
            scroll.reflectScrolledClipView(scroll.contentView)
            try? await Task.sleep(for: .milliseconds(150))
        }
        #expect(await waitUntil(timeout: .seconds(5)) { m.messages.items.first?.seq == 1 })
        #expect(h.server.sent("GET", "/topics/topic_b/messages").filter { $0.query["before"] == "cur_old" }.count == 1)
    }

    // 정착 규칙(순수 함수).
    @Test func scrollPolicyWaitsForTheInitialPageThenSettles() {
        #expect(!MessageScrollPolicy.shouldSettle(topicID: "t1", settledTopicID: nil, hasLoadedInitialPage: false))
        #expect(MessageScrollPolicy.shouldSettle(topicID: "t1", settledTopicID: nil, hasLoadedInitialPage: true))
        #expect(MessageScrollPolicy.shouldSettle(topicID: "t2", settledTopicID: "t1", hasLoadedInitialPage: true))
        #expect(!MessageScrollPolicy.shouldSettle(topicID: "t1", settledTopicID: "t1", hasLoadedInitialPage: true))
        #expect(MessageScrollPolicy.shouldRetryRow(attempt: 1, rowID: "m23", firstID: "m1", bottomVisible: false))
        #expect(MessageScrollPolicy.shouldRetryRow(attempt: 1, rowID: "m23", firstID: nil, bottomVisible: false))
        #expect(!MessageScrollPolicy.shouldRetryRow(attempt: 1, rowID: "m23", firstID: "m23", bottomVisible: false))
        #expect(!MessageScrollPolicy.shouldRetryRow(attempt: 1, rowID: "m60", firstID: "m40", bottomVisible: true))
        #expect(!MessageScrollPolicy.shouldRetryRow(attempt: MessageScrollPolicy.settleAttempts, rowID: "m23", firstID: "m1", bottomVisible: false))
        #expect(!MessageScrollPolicy.forwardsRowAppearance(topicID: "t2", settledTopicID: "t1"))
        #expect(MessageScrollPolicy.forwardsRowAppearance(topicID: "t1", settledTopicID: "t1"))
        #expect(!MessageScrollPolicy.keepsPositionOnPrepend(topicID: "t1", settledTopicID: nil, previousFirstID: "m6"))
        #expect(!MessageScrollPolicy.keepsPositionOnPrepend(topicID: "t1", settledTopicID: "t1", previousFirstID: nil))
        #expect(MessageScrollPolicy.keepsPositionOnPrepend(topicID: "t1", settledTopicID: "t1", previousFirstID: "m6"))
    }

    @Test func lightRestoresReadingAndFollowsOnlyAfterReturningToBottom() async throws {
        let topic = ControlRoomScene.topicID
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let messages = (1...60).map { Fixture.message("m\($0)", topic: topic, seq: $0, user: true, text: "지난 대화 \($0)") }
            server.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page(messages)))
        }
        defer { h.cleanup() }
        let model = h.model
        model.installPresentation(settings: PetSettings(defaults: h.settings))
        model.presentation.onSwitch = { _ in true }
        try #require(await model.enterHead())
        try #require(await waitUntil { model.messages.items.count == 60 })
        let window = show(model)
        defer { window.orderOut(nil); window.contentView = nil }
        try #require(await waitUntil { (Self.scrollFraction(window) ?? 0) > 0.98 })
        try await Task.sleep(for: .milliseconds(400)) // 최초 행 높이 보정이 끝난 뒤 직접 스크롤한다.

        func scroll(to fraction: CGFloat) throws {
            let list = try #require(Self.messageScrollView(window.contentView))
            let document = try #require(list.documentView)
            let distance = document.frame.height - list.contentView.bounds.height
            list.contentView.scroll(to: NSPoint(x: 0, y: distance * (document.isFlipped ? fraction : 1 - fraction)))
            list.reflectScrolledClipView(list.contentView)
        }
        func receive(_ seq: Int) {
            let message = Fixture.message("m\(seq)", topic: topic, seq: seq, text: "새 메시지 \(seq)")
            h.server.emit("message.created", id: "event-\(seq)", data:
                #"{"topic_id":"\#(topic)","message":\#(message),"deliveries":[]}"#)
        }
        // 게으른 목록의 예상 높이가 바뀌면 AppKit이 첫 이동을 보정할 수 있다.
        // 실제 스크롤처럼 여러 번 움직여 과거 글에 도착했는지 화면에서 확인한다.
        for _ in 0..<8 where !(0.2...0.7).contains(Self.scrollFraction(window) ?? 0) {
            try scroll(to: 0.45)
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require((0.2...0.7).contains(Self.scrollFraction(window) ?? 0))
        try #require(await waitUntil { model.readingPositions[topic] != nil })
        let saved = try #require(model.readingPositions[topic])
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopicID == topic })
        window.setContentSize(NSSize(width: 380, height: 600))
        try #require(await waitUntil { (0.2...0.7).contains(Self.scrollFraction(window) ?? 0) })
        receive(61)
        try #require(await waitUntil { model.messages.items.last?.seq == 61 })
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.readingPositions[topic]?.id == saved.id)
        #expect((0.2...0.7).contains(Self.scrollFraction(window) ?? 0))
        for _ in 0..<8 where (Self.scrollFraction(window) ?? 0) < 0.98 {
            try scroll(to: 1)
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(await waitUntil { model.readingPositions[topic] == nil })
        receive(62)
        #expect(await waitUntil(timeout: .seconds(4)) { model.messages.items.last?.seq == 62 && (Self.scrollFraction(window) ?? 0) > 0.98 })
        #expect(model.readingPositions[topic] == nil)
    }

    // REQ-02.AC-03: 맨 아래 고정. 보이는 영역이 움직였으면 거리 ≤ 8pt로 다시 정하고, 움직이지 않으면(내용 높이만 변함) 직전 값을 유지한다.
    @Test func pinnedToBottomFollowsViewportMovesOnly() {
        #expect(MessageScrollPolicy.bottomTolerance == 8)
        // 움직였고 8.0 이하 → 참(8.0 포함), 초과 → 거짓.
        #expect(MessageScrollPolicy.pinnedToBottom(previous: false, viewportMoved: true, distance: 8.0))
        #expect(MessageScrollPolicy.pinnedToBottom(previous: false, viewportMoved: true, distance: 0))
        #expect(!MessageScrollPolicy.pinnedToBottom(previous: true, viewportMoved: true, distance: 8.01))
        #expect(!MessageScrollPolicy.pinnedToBottom(previous: true, viewportMoved: true, distance: 400))
        // 거리 음수(문서 끝 −12, 넘겨 튕기는 중) → 참.
        #expect(MessageScrollPolicy.pinnedToBottom(previous: false, viewportMoved: true, distance: -12))
        #expect(MessageScrollPolicy.pinnedToBottom(previous: false, viewportMoved: true, distance: -80))
        // 움직이지 않음 → 직전 값 유지(내용이 길어져 거리가 커져도 고정이 풀리지 않고, 줄어도 다시 붙지 않는다).
        #expect(MessageScrollPolicy.pinnedToBottom(previous: true, viewportMoved: false, distance: 500))
        #expect(!MessageScrollPolicy.pinnedToBottom(previous: false, viewportMoved: false, distance: 0))
    }

    @Test func lostBottomNeedsABlankViewport() {
        #expect(MessageScrollPolicy.lostBottom(pinnedToBottom: true, isBlank: true))
        // 활동 단계를 펼치면 글이 보인 채 높이만 는다. 올려 읽는 중에도 두어야 한다.
        #expect(!MessageScrollPolicy.lostBottom(pinnedToBottom: true, isBlank: false))
        #expect(!MessageScrollPolicy.lostBottom(pinnedToBottom: false, isBlank: true))
        #expect(!MessageScrollPolicy.lostBottom(pinnedToBottom: false, isBlank: false))
    }

    // 지난 글 자리가 보이는데 글이 없으면 빈 화면이다. 흐르는 답·대기 카드·맨 아래 표식이 보여도 같다.
    @Test func viewportIsBlankWhenOlderRoomShowsNoRow() {
        func merged(_ parts: ChatViewport...) -> ChatViewport {
            parts.reduce(into: ChatViewport.defaultValue) { value, next in ChatViewport.reduce(value: &value) { next } }
        }
        let room = ChatViewport(olderRoom: 240)
        let olderRow = ChatViewport(first: .init(id: "m1", seq: 1, fraction: 0.5), showsOlderRow: true)
        let reply = ChatViewport(first: .init(id: "m9", seq: 9, fraction: 0))
        let card = ChatViewport(first: .init(id: "p1", seq: nil, fraction: 0))
        let bottom = ChatViewport(bottom: true)

        #expect(merged(room, bottom).isBlank, "맨 아래 표식만 보인다")
        #expect(merged(room, reply, bottom).isBlank, "흐르는 답만 보인다")
        #expect(merged(room, card, bottom).isBlank, "대기 카드만 보인다")
        #expect(!merged(olderRow, room, reply, bottom).isBlank)
        #expect(!merged(room, olderRow).isBlank, "순서와 상관없다")
        // 지난 글 자리가 화면 밖이면 답이나 개발실 창이 화면을 채운 정상 화면이다.
        #expect(!merged(reply, bottom).isBlank)
        #expect(!merged(bottom).isBlank)
        #expect(!ChatViewport.defaultValue.isBlank)
        // 14pt쯤의 좁은 틈도 빈 화면이고, 1pt까지는 반올림 오차다.
        #expect(ChatViewport(olderRoom: 14).isBlank)
        #expect(ChatViewport(olderRoom: 1.01).isBlank)
        #expect(!ChatViewport(olderRoom: 1).isBlank)

        // 합치기: 높이는 최댓값, 보이는가는 논리합, 첫 글은 먼저 온 값.
        let all = merged(ChatViewport(olderRoom: 30), olderRow, room, reply, bottom, ChatViewport(olderRoom: 10))
        #expect(all == ChatViewport(first: olderRow.first, bottom: true, olderRoom: 240, showsOlderRow: true))
    }

    // AC-7: 고정된 동안이나 맞추는 도중 온 증가는 기억하고, 올려 읽는 중이거나 정착 전이면 기억하지 않는다.
    @Test func growthIsRememberedWhilePinnedOrSettling() {
        func remembers(settled: String? = "t1", pinned: Bool, requested: Bool) -> Bool {
            MessageScrollPolicy.remembersGrowth(topicID: "t1", settledTopicID: settled, pinnedToBottom: pinned, latestRequested: requested)
        }
        #expect(remembers(pinned: true, requested: false))
        #expect(remembers(pinned: false, requested: true))
        #expect(!remembers(pinned: false, requested: false))
        #expect(!remembers(settled: nil, pinned: true, requested: true))
    }

    // AC-7: 남은 증가가 있고 거리가 8pt를 넘는 동안만 이어 맞추며, 새 증가가 없으면 정해진 횟수에서 멈춘다.
    @Test func followingContinuesOnlyUntilBottomOrAttemptLimit() {
        let limit = MessageScrollPolicy.settleAttempts
        #expect(MessageScrollPolicy.continuesFollowing(followPending: true, attempt: 1, distance: 8.01))
        #expect(!MessageScrollPolicy.continuesFollowing(followPending: true, attempt: 1, distance: 8))
        #expect(!MessageScrollPolicy.continuesFollowing(followPending: false, attempt: 1, distance: 400))
        #expect(!MessageScrollPolicy.continuesFollowing(followPending: true, attempt: 1, distance: nil))
        #expect(MessageScrollPolicy.continuesFollowing(followPending: true, attempt: limit - 1, distance: 400))
        #expect(!MessageScrollPolicy.continuesFollowing(followPending: true, attempt: limit, distance: 400))
        // 끝낼 때: 맨 아래에 닿았으면(높이가 그대로인 증가 포함) 지우고, 아직 멀면 늦은 배치를 기다린다.
        #expect(!MessageScrollPolicy.staysPending(followPending: true, distance: 0))
        #expect(!MessageScrollPolicy.staysPending(followPending: true, distance: 8))
        #expect(MessageScrollPolicy.staysPending(followPending: true, distance: 8.01))
        #expect(!MessageScrollPolicy.staysPending(followPending: false, distance: 400))
    }

    // AC-7·8: 맞추기 뒤 늦은 배치로 높이만 늘면 다시 맞추고, 사용자가 위로 올리거나 맨 아래에 닿으면 그만둔다.
    @Test func followStepResumesOnLateLayoutAndStopsWhenUserScrollsUp() {
        func step(requested: Bool = false, pinned: Bool = true, from: CGFloat? = 100, to top: CGFloat = 100, distance: CGFloat) -> MessageScrollPolicy.FollowStep {
            MessageScrollPolicy.followStep(latestRequested: requested, pinnedToBottom: pinned, previousTop: from, top: top, distance: distance)
        }
        #expect(step(distance: 400) == .resume)
        #expect(step(pinned: false, distance: 400) == .wait)
        #expect(step(requested: true, distance: 400) == .wait)
        #expect(step(from: nil, distance: 400) == .wait)
        // 맨 아래에 닿았다: 맞추는 도중이면 그쪽이 끝낸다.
        #expect(step(distance: 8) == .stop)
        #expect(step(requested: true, distance: 8) == .wait)
        // 위로 올림: 맞추는 도중이어도 그만둔다. 코드가 아래로 내린 직후의 어림 거리와, 내용이 줄어 당겨진 경우는 올린 것이 아니다.
        #expect(step(requested: true, to: 80, distance: 400) == .stop)
        #expect(step(to: 80, distance: 400) == .stop)
        #expect(step(requested: true, to: 700, distance: 400) == .wait)
        #expect(step(requested: true, to: 80, distance: -12) == .wait)
        // 예약해 둔 이동을 건너뛸지도 같은 기준으로 정한다. 따라가는 중이 아니거나(기준 없음) 배치 전이면 건너뛰지 않는다.
        #expect(MessageScrollPolicy.userScrolledUp(previousTop: 100, top: 80, distance: 8.01))
        #expect(!MessageScrollPolicy.userScrolledUp(previousTop: 100, top: 80, distance: 8))
        #expect(!MessageScrollPolicy.userScrolledUp(previousTop: 100, top: 100, distance: 400))
        #expect(!MessageScrollPolicy.userScrolledUp(previousTop: nil, top: 80, distance: 400))
        #expect(!MessageScrollPolicy.userScrolledUp(previousTop: 100, top: nil, distance: nil))
    }

    // REQ-05.AC-03: 애니메이션 없이 맨 아래로 내리는 호출의 생략 판정. 거리 1pt 이하(1.0·음수 포함)면 부르지 않고, 1pt 초과면 부른다.
    @Test func scrollToBottomIsSkippedWhenAlreadyAtBottom() {
        #expect(MessageScrollPolicy.alreadyAtBottomEpsilon == 1)
        #expect(!MessageScrollPolicy.needsScrollToBottom(distance: 1.0))
        #expect(!MessageScrollPolicy.needsScrollToBottom(distance: 0))
        #expect(!MessageScrollPolicy.needsScrollToBottom(distance: -12))
        #expect(MessageScrollPolicy.needsScrollToBottom(distance: 1.01))
        #expect(MessageScrollPolicy.needsScrollToBottom(distance: 300))
        // 거리를 아직 모르면(배치 전) 부른다.
        #expect(MessageScrollPolicy.needsScrollToBottom(distance: nil))
        // 표식이 안 보이면 거리와 상관없이 부르고, 따라가는 중에 표식이 보이면 어림 거리가 커도 부르지 않는다.
        #expect(MessageScrollPolicy.needsScrollToBottom(bottomVisible: false, followPending: false, distance: 0))
        #expect(MessageScrollPolicy.needsScrollToBottom(bottomVisible: false, followPending: true, distance: 400))
        #expect(!MessageScrollPolicy.needsScrollToBottom(bottomVisible: true, followPending: true, distance: 400))
        #expect(MessageScrollPolicy.needsScrollToBottom(bottomVisible: true, followPending: false, distance: 400))
        #expect(!MessageScrollPolicy.needsScrollToBottom(bottomVisible: true, followPending: false, distance: 1))
    }

    // REQ-03: 새 마지막 메시지는 정착 뒤, 고정 중이거나 사용자 자신의 메시지일 때만 맨 아래로 간다.
    @Test func newLastMessageScrollsOnlyWhenPinnedOrOwnMessage() {
        #expect(MessageScrollPolicy.scrollsToNewLastMessage(topicID: "t1", settledTopicID: "t1", pinnedToBottom: true, author: .agent))
        #expect(!MessageScrollPolicy.scrollsToNewLastMessage(topicID: "t1", settledTopicID: "t1", pinnedToBottom: false, author: .agent))
        #expect(MessageScrollPolicy.scrollsToNewLastMessage(topicID: "t1", settledTopicID: "t1", pinnedToBottom: false, author: .user))
        #expect(MessageScrollPolicy.scrollsToNewLastMessage(topicID: "t1", settledTopicID: "t1", pinnedToBottom: true, author: .user))
        #expect(!MessageScrollPolicy.scrollsToNewLastMessage(topicID: "t1", settledTopicID: "t1", pinnedToBottom: false, author: nil))
        // 정착 전에는 움직이지 않는다(정착 절차가 맡는다).
        #expect(!MessageScrollPolicy.scrollsToNewLastMessage(topicID: "t1", settledTopicID: nil, pinnedToBottom: true, author: .user))
    }

    // 화면이 움직이면 보이는 첫 글을, 맨 아래가 보이면 마지막 글도 알린다. 아래 페이지를 받는 동안 위쪽 페이지가 빠져 맨 아래가 계속 보여도 이어서 알린다.
    @Test func movingTheViewReportsTheFirstAndLastRows() {
        func view(_ id: String?, seq: Int? = 1, bottom: Bool = false) -> ChatViewport {
            ChatViewport(first: id.map { .init(id: $0, seq: seq, fraction: 0) }, bottom: bottom)
        }
        #expect(MessageList.appeared(from: view(nil), to: view("a"), last: nil) == ["a"])
        #expect(MessageList.appeared(from: view("a"), to: view("a"), last: "z").isEmpty)
        #expect(MessageList.appeared(from: view("a"), to: view("p", seq: nil), last: nil).isEmpty, "대기 카드")
        #expect(MessageList.appeared(from: view("a"), to: view("b"), last: "z") == ["b"], "맨 아래가 보이지 않는다")
        #expect(MessageList.appeared(from: view("a"), to: view("a", bottom: true), last: "z") == ["z"])
        #expect(MessageList.appeared(from: view("a", bottom: true), to: view("a", bottom: true), last: "z").isEmpty)
        #expect(MessageList.appeared(from: view("a", bottom: true), to: view("k", bottom: true), last: "z") == ["k", "z"])
        #expect(MessageList.appeared(from: view("a"), to: view("a", bottom: true), last: nil).isEmpty, "더 받을 글이 없다")
    }
}

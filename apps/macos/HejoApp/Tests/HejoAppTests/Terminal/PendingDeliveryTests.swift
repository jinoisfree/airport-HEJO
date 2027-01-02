// 헤드가 맡긴 일의 승인·질문이 헤드 대화에서 놓치지 않고 보이는가(d7a1a6d8 REQ-02 AC-01·02·04·05·06).
// 기대값 원본은 spec.md 4절과 docs/api-contract.md 5절 `origin`·6절 '내 답 필요 N'이다. 모의 서버만 쓴다(실제 키체인·`~/.hermes`를 쓰지 않는다).
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite("공개 전달 상태 표시")
struct DeliveryStatusTextTests {
    @Test func steerReceiptsStayOutsideTheRankedQueue() {
        let ordinary = Delivery(id: "q", messageID: "u1", recipientProfile: "atlas", topicSessionID: "a", state: .queued)
        let running = Delivery(id: "s1", messageID: "u2", recipientProfile: "atlas", topicSessionID: "a", state: .running)
        let waiting = Delivery(id: "s2", messageID: "u2", recipientProfile: "mira", topicSessionID: "b", state: .queued)
        let confirmed = DeliveryStatusText.lines(
            deliveries: [running, waiting], mode: nil, members: [], queue: [ordinary], requestedSteer: true
        )
        #expect(confirmed == ["atlas · 대기 1번째", "atlas · 답하는 중", "mira · 대기 중"])
        let afterReconnect = DeliveryStatusText.lines(
            deliveries: [running, waiting], mode: nil, members: [],
            queue: [ordinary, waiting], requestedSteer: true, unconfirmed: [running.id, waiting.id]
        )
        #expect(afterReconnect == ["atlas · 대기 1번째", "mira · 대기 1번째", "atlas · 전달 상태 확인 중"])
    }

    @Test func queueRanksFollowServerOrderWithinEachSessionAndClearWhenConfirmedEmpty() {
        let running = Delivery(id: "running", messageID: "u1", recipientProfile: "atlas", topicSessionID: "a", state: .running)
        let earlier = Delivery(id: "z", messageID: "u4", recipientProfile: "atlas", topicSessionID: "a", state: .queued)
        let later = Delivery(id: "a", messageID: "u2", recipientProfile: "atlas", topicSessionID: "a", state: .queued)
        let other = Delivery(id: "b", messageID: "u3", recipientProfile: "mira", topicSessionID: "b", state: .queued)
        let local = [running, earlier, later, other]

        #expect(DeliveryStatusText.lines(deliveries: local, mode: nil, members: [], queue: [running, earlier, other, later]) == [
            "atlas · 답하는 중", "atlas · 대기 1번째", "mira · 대기 1번째", "atlas · 대기 2번째"
        ])
        #expect(DeliveryStatusText.lines(deliveries: local, mode: nil, members: [], queue: [other, later]) == [
            "mira · 대기 1번째", "atlas · 대기 1번째"
        ])
        #expect(DeliveryStatusText.lines(deliveries: local, mode: nil, members: [], queue: []).isEmpty)
        #expect(DeliveryStatusText.lines(deliveries: local, mode: nil, members: [], isLive: false, queue: local) == [
            "atlas · 전달 상태 확인 중", "atlas · 전달 상태 확인 중", "atlas · 전달 상태 확인 중", "mira · 전달 상태 확인 중"
        ])
    }

    @Test func separatesWaitingAndRunningWithoutRankingAndHoldsThemWhileDisconnected() {
        let running = Delivery(id: "d9", messageID: "u1", recipientProfile: "atlas", topicSessionID: "session_a", state: .running)
        let later = Delivery(id: "d2", messageID: "u4", recipientProfile: "atlas", topicSessionID: "session_a", state: .queued)
        var waiting = Delivery(id: "d7", messageID: "u3", recipientProfile: "atlas", topicSessionID: "session_a", state: .queued)
        let other = Delivery(id: "d1", messageID: "u2", recipientProfile: "mira", topicSessionID: "session_b", state: .queued)
        let failed = Delivery(id: "d3", messageID: "u5", recipientProfile: "mira", topicSessionID: "session_b", state: .failed)
        let deliveries = [running, later, waiting, other, failed]

        #expect(DeliveryStatusText.lines(deliveries: deliveries, mode: nil, members: []) == [
            "atlas · 답하는 중", "atlas · 대기 중", "atlas · 대기 중", "mira · 대기 중", "mira · 전달하지 못했어요"
        ])
        #expect(DeliveryStatusText.lines(deliveries: deliveries, mode: nil, members: [], isLive: false) == [
            "atlas · 전달 상태 확인 중", "atlas · 전달 상태 확인 중", "atlas · 전달 상태 확인 중",
            "mira · 전달 상태 확인 중", "mira · 전달하지 못했어요"
        ])

        waiting.state = .running
        var finished = running
        finished.state = .done
        #expect(DeliveryStatusText.lines(deliveries: [finished, waiting, later], mode: nil, members: []) == [
            "atlas · 답하는 중", "atlas · 대기 중"
        ])
    }
}

// MARK: 장면

/// 헤드가 관제실 주제(topic_twr)에서 넘긴 글로 직원이 가계부 자동화(proj_b)의 topic_z에서 허락을 묻는다.
private enum DeliveryScene {
    static func origin(_ topic: String = ControlRoomScene.topicID, project: String = ControlRoomScene.projectID) -> String {
        #","origin":{"topic_id":"\#(topic)","project_id":"\#(project)","message_id":"msg_head"}}"#
    }

    static func delegated(_ id: String = "pnd_head", origin: String = origin()) -> String {
        String(Fixture.approval(id, project: "proj_b", topic: "topic_z").dropLast()) + origin
    }

    static func install(_ server: MockHejoServer, pending: [String] = [delegated()]) {
        ControlRoomScene.install(server)
        server.plugin("GET", "/pending", .ok(Fixture.pendingList(pending)))
    }

    static func requested(_ item: String) -> String { #"{"pending":\#(item)}"# }

    static func resolved(_ id: String, topic: String) -> String {
        #"{"pending_id":"\#(id)","topic_id":"\#(topic)","profile":"atlas","delivery_id":"dlv_1","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#
    }

    static func respondedOK(_ id: String) -> MockReply {
        .ok(#"{"id":"\#(id)","kind":"approval","state":"resolved","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#)
    }

    static func headTopicUpdated(archived: Bool) -> String {
        let topic = Fixture.topic(
            ControlRoomScene.topicID, project: ControlRoomScene.projectID, title: "오늘 할 일", no: 1, recipient: "default", archived: archived)
        return #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"\#(archived ? "archived" : "unarchived")","takeoff":false}"#
    }
}

/// 이벤트 구독이 열리는 때와 끊기는 이유를 시험이 정하는 모의 서버.
private final class DeliveryServer: HTTPTransport, @unchecked Sendable {
    let inner = MockHejoServer()
    private let lock = NSLock()
    private var gate: MockGate?
    private var openCount = 0
    private var current: AsyncThrowingStream<Data, Error>.Continuation?

    /// 이벤트 구독이 열린 횟수.
    var opens: Int { lock.withLock { openCount } }
    var pendingReads: Int { inner.sent("GET", "/pending").count }

    /// 풀 때까지 이벤트 구독이 열리지 않는다.
    func holdEvents() -> MockGate {
        let gate = MockGate()
        lock.withLock { self.gate = gate }
        return gate
    }

    /// 이벤트 기준점이 만료돼 구독이 끊긴다.
    func expireCursor() {
        lock.withLock { current }?.finish(throwing: HejoError.cursorExpired(reason: .retention, ServerMessage(code: "cursor_expired")))
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse { try await inner.send(request) }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        if let gate = lock.withLock({ gate }) { await gate.wait() }
        let upstream = try await inner.openStream(request)
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task {
            do { for try await chunk in upstream.chunks { continuation.yield(chunk) } } catch {}
        }
        continuation.onTermination = { _ in pump.cancel() }
        lock.withLock {
            current = continuation
            openCount += 1
        }
        return HTTPStream(status: upstream.status, headers: upstream.headers, chunks: stream)
    }
}

/// 아직 시작하지 않은 모델과 그 서버. 시험이 기다림·응답을 정한 뒤 `model.start()`로 시작한다.
@MainActor
private struct DeliveryHarness {
    let server = DeliveryServer()
    let model: TerminalModel
    let cleanup: () -> Void

    init(signer: (any VaultSigner)? = nil, _ install: (MockHejoServer) -> Void) {
        Fixture.installStandard(server.inner)
        install(server.inner)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let (settings, _, cleanup) = TestDefaults.make("delivery")
        var dependencies = TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: { "http://127.0.0.1:9119" })
        dependencies.approvalSigner = signer
        model = TerminalModel(
            dependencies: dependencies, settingsDefaults: settings, settingsCenter: NotificationCenter(), makeVoiceEngine: { FakeVoiceEngine() })
        self.cleanup = cleanup
    }

    func end() {
        model.shutdown()
        cleanup()
    }
}

// MARK: 카드로 이동

@MainActor
@Suite("헤드가 맡긴 일의 카드로 이동(REQ-02)")
struct PendingFocusTests {
    @Test("'내 답 필요'를 누르면 직원 대화가 아니라 관제실의 원래 주제가 열리고 그 카드로 이동한다")
    func jumpOpensHeadTopicAtItsCard() async {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.attentionCount == 1 })
        await m.perform(.jumpToNextAttention)
        #expect(m.selectedProjectID == ControlRoomScene.projectID && m.selectedTopicID == ControlRoomScene.topicID)
        #expect(m.pendingForSelectedTopic.map(\.id) == ["pnd_head"])
        #expect(m.presentation.pendingFocusTopicID == ControlRoomScene.topicID)
    }

    @Test("이미 그 주제를 보고 있어도 다시 누르면 카드로 이동한다")
    func jumpOnTheSameTopicFocusesAgain() async {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.attentionCount == 1 })
        await m.perform(.jumpToNextAttention)
        m.presentation.pendingFocusTopicID = nil  // 화면이 카드로 옮긴 뒤 지운다
        await m.perform(.jumpToNextAttention)
        #expect(m.selectedTopicID == ControlRoomScene.topicID)
        #expect(m.presentation.pendingFocusTopicID == ControlRoomScene.topicID)
    }

    @Test("사용자가 직원 대화에 직접 쓴 글의 승인은 직원 대화로 가고, 맡긴 일과 따로 센다")
    func directRequestStaysWithTheAgent() async {
        let h = await TerminalHarness.make {
            DeliveryScene.install($0, pending: [Fixture.approval("pnd_direct", project: "proj_b", topic: "topic_z"), DeliveryScene.delegated()])
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.attentionCount == 2 })
        await m.perform(.jumpToNextAttention)
        #expect(m.selectedProjectID == "proj_b" && m.selectedTopicID == "topic_z")
        #expect(m.presentation.pendingFocusTopicID == "topic_z")
        await m.perform(.jumpToNextAttention)
        #expect(m.selectedTopicID == ControlRoomScene.topicID)
    }

    @Test("알림과 펫이 쓰는 openTopic도 카드로 이동하고, 대기가 없는 주제에서는 이동하지 않는다")
    func openTopicFocusesOnlyWhenSomethingWaits() async {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.attentionCount == 1 && m.headProject != nil })
        #expect(await m.openTopic(id: ControlRoomScene.topicID))
        #expect(m.isHeadSelected && m.selectedTopicID == ControlRoomScene.topicID)
        #expect(m.presentation.pendingFocusTopicID == ControlRoomScene.topicID)

        #expect(await m.openTopic(id: "topic_z"))
        #expect(m.selectedTopicID == "topic_z" && m.presentation.pendingFocusTopicID == "topic_z")

        m.presentation.pendingFocusTopicID = nil
        h.server.plugin("GET", "/topics/topic_b", .ok(Fixture.topic("topic_b", title: "견적 정리", no: 2)))
        #expect(await m.openTopic(id: "topic_b"))
        #expect(m.selectedTopicID == "topic_b" && m.presentation.pendingFocusTopicID == nil)
    }

    @Test("카드로 가는 이동이 끝나기 전에 다른 주제로 가면 그 요청은 남지 않는다")
    func leavingTheTopicDropsTheFocus() async {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.attentionCount == 1 })
        await m.perform(.jumpToNextAttention)
        #expect(m.presentation.pendingFocusTopicID == ControlRoomScene.topicID)
        m.selectProject("proj_a", topic: "topic_a")
        #expect(m.presentation.pendingFocusTopicID == nil, "나중에 다시 열면 읽던 자리가 보여야 한다")
    }

    @Test("간단 창에서도 openTopic이 헤드 대화의 카드로 이동한다")
    func openTopicFocusesInLightMode() async throws {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        m.installPresentation(settings: PetSettings(defaults: h.settings))
        m.presentation.onSwitch = { _ in true }
        try #require(m.switchTerminalMode())
        try #require(await waitUntil { m.lightReady && m.selectedTopicID == ControlRoomScene.topicID && m.attentionCount == 1 })
        #expect(await m.openTopic(id: ControlRoomScene.topicID))
        #expect(m.presentation.mode == .light)
        #expect(m.presentation.pendingFocusTopicID == ControlRoomScene.topicID)
    }
}

// MARK: 화면에서 카드가 보이는가

@MainActor
@Suite("카드가 화면 밖일 때(REQ-02 AC-01)", .serialized, .oneWindow)
struct PendingFocusWindowTests {
    /// 대화 목록(내용이 창보다 훨씬 긴 스크롤 뷰).
    private func messageList(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
        for child in view.subviews { if let found = messageList(child) { return found } }
        return nil
    }

    /// 보이는 영역 아래에 남은 높이. 카드는 목록의 마지막이라 0에 가까우면 카드가 보인다.
    private func hiddenBelow(_ window: NSWindow) -> CGFloat? {
        guard let scroll = messageList(window.contentView), let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        return document.isFlipped ? document.frame.height - visible.maxY : visible.minY
    }

    @Test("그 주제를 보며 위로 올려 읽던 중 '내 답 필요'를 누르면 카드가 다시 보인다")
    func jumpScrollsBackToTheCard() async throws {
        let topic = ControlRoomScene.topicID
        let h = await TerminalHarness.make { server in
            DeliveryScene.install(server)
            server.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page((1...40).map { seq in
                Fixture.message("m\(seq)", topic: topic, seq: seq, user: seq % 2 == 1, text: "지난 대화 \(seq)입니다. 창보다 긴 대화를 만들려고 한 줄을 조금 길게 씁니다.")
            })))
        }
        defer { h.cleanup() }
        let m = h.model
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalRootView(model: m))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try #require(await waitUntil { m.attentionCount == 1 })

        await m.perform(.jumpToNextAttention)
        try #require(await waitUntil { m.selectedTopicID == topic && m.presentation.pendingFocusTopicID == nil && (self.hiddenBelow(window) ?? 999) < 40 })

        // 정착 보정이 끝나기 전에 올리면 목록이 스스로 맨 아래로 돌아가 이 시험이 보려는 것과 섞인다(MessageFollowScrollTests와 같은 여유).
        try await Task.sleep(for: .milliseconds(700))
        let scroll = try #require(messageList(window.contentView))
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? 0 : document.frame.height - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(300))
        try #require((hiddenBelow(window) ?? 0) > 400, "카드를 화면 밖으로 보내지 못했다")

        await m.perform(.jumpToNextAttention)
        #expect(await waitUntil { m.presentation.pendingFocusTopicID == nil && (self.hiddenBelow(window) ?? 999) < 40 })
    }

    /// 카드가 창보다 높으면 카드로 가는 이동은 목록을 위로 올린다. 이것을 사용자가 올린 것으로 보고 이동을 끝맺지 못하면 이후의 이동과 따라가기가 모두 멈춘다.
    @Test("진행 중인 답을 따라가던 중에 창보다 높은 카드로 가도 이동이 끝난다")
    func jumpFinishesWhileFollowingAnAnswer() async throws {
        let command = MessageFollowScrollTests.jsonEscaped((1...120).map { "echo 줄 \($0)" }.joined(separator: "\n"))
        let h = await TerminalHarness.make { server in
            MessageFollowScrollTests.installRunningTopic(server)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([
                Fixture.approval("tall", topic: "topic_b").replacingOccurrences(of: #""command":"ls""#, with: #""command":"\#(command)""#),
            ])))
        }
        defer { h.cleanup() }
        let m = h.model
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalRootView(model: m))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try #require(await waitUntil { m.attentionCount == 1 })
        m.selectProject("proj_a", topic: "topic_b")
        try #require(await waitUntil { m.pendingForSelectedTopic.count == 1 && (self.hiddenBelow(window) ?? 999) < 40 })

        for round in 1...5 {
            let text = MessageFollowScrollTests.jsonEscaped(MessageFollowScrollTests.longText("조각\(round)"))
            h.server.emit("message.delta", id: "e-tall-\(round)", data:
                #"{"topic_id":"topic_b","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(round),"text":"\#(text)"}"#)
            try await Task.sleep(for: .milliseconds(30))
            await m.perform(.jumpToNextAttention)
            try #require(await waitUntil { m.presentation.pendingFocusTopicID == nil }, "\(round)번째 이동이 끝나지 않았다")
            // 다음 조각도 따라가던 중이 되게 맨 아래로 돌아간다.
            try await Task.sleep(for: .milliseconds(300))
            let scroll = try #require(messageList(window.contentView))
            let document = try #require(scroll.documentView)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? document.frame.height - scroll.contentView.bounds.height : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(300))
        }
    }
}

// MARK: 대기 목록 읽기

@MainActor
@Suite("대기 목록을 빠짐없이 읽는다(REQ-02 AC-06)")
struct PendingReadTests {
    @Test("목록을 읽는 사이 온 요청은 남고, 그 사이 해결된 것은 되살아나지 않는다")
    func eventsDuringReadSurvive() async throws {
        let h = DeliveryHarness { DeliveryScene.install($0, pending: [Fixture.approval("pnd_old", topic: "topic_a")]) }
        defer { h.end() }
        let m = h.model
        let gate = h.server.inner.gate("GET", "/pending")
        defer { gate.open() }
        m.start()
        try #require(await waitUntil { m.eventStream == .live && h.server.pendingReads >= 1 })
        h.server.inner.emit("approval.requested", id: "e-1", data: DeliveryScene.requested(DeliveryScene.delegated("pnd_new")))
        h.server.inner.emit("approval.resolved", id: "e-2", data: DeliveryScene.resolved("pnd_old", topic: "topic_a"))
        h.server.inner.emit("question.requested", id: "e-3", data: DeliveryScene.requested(Fixture.question("pnd_last", topic: "topic_b")))
        try #require(await waitUntil { m.pending.items.map(\.id) == ["pnd_new", "pnd_last"] })
        gate.open()
        try #require(await waitUntil { m.pendingLoaded })
        #expect(m.pending.items.map(\.id) == ["pnd_new", "pnd_last"])
    }

    @Test("목록을 읽는 사이 답한 카드는 되살아나지 않는다")
    func answerDuringReadStaysAnswered() async throws {
        let h = DeliveryHarness {
            DeliveryScene.install($0, pending: [Fixture.approval("pnd_a", topic: "topic_a")])
            $0.plugin("POST", "/pending/pnd_a/respond", DeliveryScene.respondedOK("pnd_a"))
        }
        defer { h.end() }
        let m = h.model
        let gate = h.server.inner.gate("GET", "/pending")
        defer { gate.open() }
        m.start()
        try #require(await waitUntil { m.eventStream == .live && h.server.pendingReads >= 1 })
        h.server.inner.emit("approval.requested", id: "e-1", data: DeliveryScene.requested(Fixture.approval("pnd_a", topic: "topic_a")))
        try #require(await waitUntil { m.pending.count == 1 })
        let item = try #require(m.pending.items.first)
        await m.perform(.respondApproval(item, .allowOnce))
        #expect(m.pending.items.isEmpty)
        gate.open()
        try #require(await waitUntil { m.pendingLoaded })
        #expect(m.pending.items.isEmpty)
    }

    @Test("첫 목록을 읽은 뒤 이벤트 구독이 열리기 전에 온 요청도 보인다")
    func requestBeforeFirstSubscriptionIsFound() async throws {
        let h = DeliveryHarness { DeliveryScene.install($0, pending: []) }
        defer { h.end() }
        let m = h.model
        let events = h.server.holdEvents()
        defer { events.open() }
        m.start()
        try #require(await waitUntil { m.pendingLoaded })
        #expect(m.attentionCount == 0)
        h.server.inner.plugin("GET", "/pending", .ok(Fixture.pendingList([DeliveryScene.delegated()])))
        events.open()
        #expect(await waitUntil { m.attentionCount == 1 })
    }

    @Test("이벤트 기준점이 만료되면 다시 구독한 뒤의 목록을 읽는다")
    func expiredCursorReadsAfterResubscribing() async throws {
        let h = DeliveryHarness { DeliveryScene.install($0, pending: []) }
        defer { h.end() }
        let m = h.model
        let server = h.server
        // 두 번째 구독이 열린 뒤에 읽어야만 새 요청이 보인다.
        server.inner.plugin("GET", "/pending") { [weak server] _ in
            .ok(Fixture.pendingList((server?.opens ?? 0) >= 2 ? [DeliveryScene.delegated()] : []))
        }
        m.start()
        try #require(await waitUntil { m.eventStream == .live && m.pendingLoaded })
        #expect(m.attentionCount == 0)
        server.expireCursor()
        #expect(await waitUntil { server.opens == 2 && m.attentionCount == 1 })
    }
}

/// 시험이 직접 푸는 기다림. 얼마나 기다리려 했는지만 적고 실제 시간은 쓰지 않는다.
@MainActor
private final class ManualWait {
    private(set) var delays: [TimeInterval] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait(_ delay: TimeInterval) async {
        delays.append(delay)
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        let released = waiters
        waiters.removeAll()
        for waiter in released { waiter.resume() }
    }
}

@MainActor
@Suite("대기 목록을 읽지 못하면 스스로 다시 읽는다(REQ-02 AC-06)")
struct PendingRetryTests {
    /// 읽기 횟수를 정확히 세려고 이벤트 구독은 열지 않는다(열리면 한 번 더 읽는다).
    private func failing() -> (h: DeliveryHarness, wait: ManualWait, events: MockGate) {
        let h = DeliveryHarness {
            DeliveryScene.install($0)
            $0.plugin("GET", "/pending", .error(500, code: "internal"))
        }
        let wait = ManualWait()
        h.model.waitBeforePendingRetry = { await wait.wait($0) }
        return (h, wait, h.server.holdEvents())
    }

    @Test("1·3·9초 뒤 다시 읽고, 읽히면 안내를 지우고 멈춘다")
    func recoversAfterFailures() async throws {
        let (h, wait, events) = failing()
        defer { wait.release(); events.open(); h.end() }
        let m = h.model
        m.start()
        try #require(await waitUntil { wait.delays == [1] })
        #expect(!m.pendingLoaded && m.notice?.contains("대기 중인 허락·질문") == true)
        wait.release()
        try #require(await waitUntil { wait.delays == [1, 3] })
        h.server.inner.plugin("GET", "/pending", .ok(Fixture.pendingList([DeliveryScene.delegated()])))
        wait.release()
        try #require(await waitUntil { m.pendingLoaded })
        #expect(m.attentionCount == 1 && m.notice == nil)
        #expect(h.server.pendingReads == 3 && wait.delays == [1, 3])
    }

    @Test("계속 실패하면 세 번 다시 읽고 그친다")
    func givesUpAfterThreeRetries() async throws {
        let (h, wait, events) = failing()
        defer { wait.release(); events.open(); h.end() }
        h.model.start()
        for expected: [TimeInterval] in [[1], [1, 3], [1, 3, 9]] {
            try #require(await waitUntil { wait.delays == expected })
            wait.release()
        }
        try #require(await waitUntil { h.server.pendingReads == 4 })
        // 마지막 실패가 처리될 만큼 다른 요청을 한 번 오간 뒤에도 더 기다리지 않는다.
        #expect(await h.model.openTopic(id: "topic_z"))
        #expect(wait.delays == [1, 3, 9] && h.server.pendingReads == 4)
    }

    @Test("기다리는 사이 연결이 바뀌면 이전 연결로 다시 읽지 않는다")
    func stopsWhenConnectionChanges() async throws {
        let (h, wait, events) = failing()
        defer { wait.release(); events.open(); h.end() }
        let m = h.model
        m.start()
        try #require(await waitUntil { wait.delays == [1] })
        h.server.inner.plugin("GET", "/pending", .ok(Fixture.pendingList([])))
        await m.connectAndLoad()
        try #require(await waitUntil { m.pendingLoaded })
        #expect(h.server.pendingReads == 2)
        wait.release()
        #expect(await m.openTopic(id: "topic_z"))
        #expect(h.server.pendingReads == 2 && wait.delays == [1])
    }
}

// MARK: 다시 연결

@MainActor
@Suite("처음 연결하지 못하면 스스로 다시 연결한다(C-01)")
struct ConnectionRetryTests {
    private static let status = "/api/status"

    private func offline() -> (h: DeliveryHarness, wait: ManualWait) {
        let h = DeliveryHarness { $0.route("GET", Self.status, .failure(.cannotConnectToHost)) }
        let wait = ManualWait()
        h.model.waitBeforePendingRetry = { await wait.wait($0) }
        return (h, wait)
    }

    @Test("두 번 실패한 뒤 서버가 살아나면 손대지 않아도 연결되고, 다시 끊겼다 이어져도 쓰던 글이 남는다")
    func connectsAfterTwoFailures() async throws {
        let (h, wait) = offline()
        defer { wait.release(); h.end() }
        let m = h.model, server = h.server.inner
        m.start()
        try #require(await waitUntil { wait.delays == [1] })
        let shown = m.phase
        #expect(!shown.isConnected && shown != .connecting)
        wait.release()
        try #require(await waitUntil { wait.delays == [1, 2] })
        #expect(m.phase == shown, "다시 연결하는 동안 화면 상태는 그대로다")
        Fixture.installStandard(server)
        wait.release()
        try #require(await waitUntil { m.phase.isConnected && m.selectedTopicID == "topic_a" })
        #expect(server.sent("GET", Self.status).count == 3 && wait.delays == [1, 2])

        m.setDraftText("쓰던 글")
        server.route("GET", Self.status, .failure(.cannotConnectToHost))
        await m.connectAndLoad()
        try #require(await waitUntil { wait.delays == [1, 2, 1] })
        Fixture.installStandard(server)
        wait.release()
        try #require(await waitUntil { m.phase.isConnected && m.selectedTopicID == "topic_a" })
        #expect(m.draft.text == "쓰던 글")
    }

    @Test("직접 연결하거나 끄면 예약해 둔 다시 연결은 하지 않는다", arguments: [true, false])
    func manualConnectAndShutdownCancelTheRetry(shutdown: Bool) async throws {
        let (h, wait) = offline()
        defer { wait.release(); h.end() }
        let m = h.model, server = h.server.inner
        m.start()
        try #require(await waitUntil { wait.delays == [1] })
        Fixture.installStandard(server)
        if shutdown { m.shutdown() } else { await m.connectAndLoad() }
        let connected = m.pluginClient?.connectionID
        #expect((connected == nil) == shutdown)
        let requests = server.sent("GET", Self.status).count
        wait.release()
        // 취소하지 않은 다시 연결이라면 이 사이에 요청을 보낸다.
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(server.sent("GET", Self.status).count == requests)
        #expect(m.pluginClient?.connectionID == connected && wait.delays == [1])
    }

    @Test("로그인이나 권한 문제면 되풀이하지 않는다", arguments: [401, 403])
    func accessProblemsAreNotRetried(status: Int) async throws {
        let h = DeliveryHarness { $0.plugin("GET", "/health", .error(status, code: status == 401 ? "unauthorized" : "forbidden")) }
        let wait = ManualWait()
        h.model.waitBeforePendingRetry = { await wait.wait($0) }
        defer { wait.release(); h.end() }
        await h.model.connectAndLoad()
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!h.model.phase.isConnected && wait.delays.isEmpty)
        #expect(h.server.inner.sent("GET", "/health").count == 1)
    }
}

// MARK: 헤드 읽기

/// 실제 키체인 없이 금고 요청 읽기를 돌리는 서명자.
private struct DeliverySigner: VaultSigner {
    func currentKey() async throws -> VaultDeviceKey? {
        VaultDeviceKey(fingerprint: String(repeating: "a", count: 64), publicKey: "sample")
    }
    func createKey() async throws -> VaultDeviceKey { throw VaultSigningError.invalidChallenge }
    func sign(_ challenge: VaultChallenge, decision: String) async throws -> String { throw VaultSigningError.invalidChallenge }
}

@MainActor
@Suite("헤드를 읽지 못하면 스스로 다시 읽는다(C-04)")
struct HeadRetryTests {
    private func harness(head: MockReply) -> (h: DeliveryHarness, wait: ManualWait) {
        let h = DeliveryHarness(signer: DeliverySigner()) {
            ControlRoomScene.install($0)
            $0.plugin("GET", "/head", head)
            $0.plugin("POST", "/vault", .ok(#"{"registered":true,"items":[]}"#))
        }
        let wait = ManualWait()
        h.model.waitBeforePendingRetry = { await wait.wait($0) }
        return (h, wait)
    }

    private func reads(_ h: DeliveryHarness) -> Int { h.server.inner.sent("GET", "/head").count }

    /// 금고 요청 읽기가 돌고 통화를 시작할 수 있다.
    private func expectHeadWorks(_ h: DeliveryHarness, vaultReads: Int) async {
        #expect(await waitUntil { h.server.inner.sent("POST", "/vault").count > vaultReads })
        h.model.voiceCall.start()
        #expect(h.model.voiceCall.phase == .connecting)
        h.model.voiceCall.hangUp()
    }

    @Test("첫 연결에서 시간 초과해도 다시 읽어 금고 요청과 통화가 열린다")
    func recoversOnTheFirstConnection() async throws {
        let (h, wait) = harness(head: .failure(.timedOut))
        defer { wait.release(); h.end() }
        let m = h.model
        m.start()
        try #require(await waitUntil { wait.delays == [1] && m.eventStream == .live })
        #expect(m.head == nil && h.server.inner.sent("POST", "/vault").isEmpty)
        m.voiceCall.start()
        #expect(m.voiceCall.phase == .failed(.startFailed))
        m.voiceCall.dismiss()
        h.server.inner.plugin("GET", "/head", .ok(ControlRoomScene.head()))
        wait.release()
        try #require(await waitUntil { m.headProject != nil })
        #expect(reads(h) == 2 && wait.delays == [1])
        await expectHeadWorks(h, vaultReads: 0)
    }

    @Test("다시 이어진 뒤에도 헤드 읽기는 이벤트를 막지 않고, 시간 초과하면 다시 읽는다")
    func recoversAfterReconnecting() async throws {
        let (h, wait) = harness(head: .ok(ControlRoomScene.head()))
        defer { wait.release(); h.end() }
        let m = h.model, server = h.server.inner
        m.start()
        try #require(await waitUntil { m.headProject != nil && m.eventStream == .live && !server.sent("POST", "/vault").isEmpty })
        let before = reads(h), vaultReads = server.sent("POST", "/vault").count
        server.plugin("GET", "/head", .failure(.timedOut))
        let gate = server.gate("GET", "/head")
        defer { gate.open() }
        h.server.expireCursor()
        try #require(await waitUntil { h.server.opens == 2 && self.reads(h) == before + 1 })
        server.emit("approval.requested", id: "e-1", data: DeliveryScene.requested(DeliveryScene.delegated()))
        #expect(await waitUntil { m.attentionCount == 1 }, "헤드를 읽는 동안에도 이벤트를 받는다")
        gate.open()
        try #require(await waitUntil { wait.delays == [1] })
        server.plugin("GET", "/head", .ok(ControlRoomScene.head()))
        wait.release()
        await expectHeadWorks(h, vaultReads: vaultReads)
        #expect(reads(h) == before + 2 && wait.delays == [1])
    }

    @Test("로그인이나 권한 문제면 되풀이하지 않는다", arguments: [401, 403])
    func accessProblemsAreNotRetried(status: Int) async throws {
        let (h, wait) = harness(head: .error(status, code: status == 401 ? "unauthorized" : "forbidden"))
        defer { wait.release(); h.end() }
        let m = h.model
        m.start()
        try #require(await waitUntil { m.eventStream == .live && self.reads(h) == 1 })
        await m.refreshHead()
        // 다시 읽기를 예약했다면 다른 요청이 한 번 오가는 사이에 기다리기 시작한다.
        #expect(await m.openTopic(id: "topic_z"))
        #expect(reads(h) == 2 && wait.delays.isEmpty)
    }

    @Test("기다리는 사이 연결이 바뀌면 이전 되풀이는 멈춘다")
    func stopsWhenConnectionChanges() async throws {
        let (h, wait) = harness(head: .failure(.timedOut))
        defer { wait.release(); h.end() }
        let m = h.model
        m.start()
        try #require(await waitUntil { wait.delays == [1] })
        h.server.inner.plugin("GET", "/head", .ok(ControlRoomScene.head()))
        await m.connectAndLoad()
        try #require(await waitUntil { m.headProject != nil })
        #expect(reads(h) == 2)
        wait.release()
        #expect(await m.openTopic(id: "topic_z"))
        #expect(reads(h) == 2 && wait.delays == [1])
    }
}

// MARK: 주제 하나 읽기

@MainActor
@Suite("주제 하나를 읽지 못하면 한 번 더 읽고, 그래도 안 되면 알린다")
struct TopicLookupTests {
    private func responder(failures: Int) -> SequenceResponder {
        SequenceResponder(Array(repeating: .failure(.timedOut), count: failures)
            + [.ok(Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova"))])
    }

    @Test("openTopic은 한 번 실패하면 열리고, 읽은 주제를 그대로 써서 또 읽지 않는다")
    func openTopicRecoversFromOneFailure() async {
        let responder = responder(failures: 1)
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/topics/topic_z", responder.next)
            server.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page([])))
        }
        defer { h.model.shutdown(); h.cleanup() }
        #expect(await h.model.openTopic(id: "topic_z"))
        #expect(h.model.selectedProjectID == "proj_b" && h.model.selectedTopic?.title == "월 지출")
        #expect(h.server.sent("GET", "/topics/topic_z").count == 2 && h.model.notice == nil)
    }

    @Test("두 번 실패하면 알리고 보던 주제에 머문다")
    func openTopicReportsTwoFailures() async {
        let responder = responder(failures: 2)
        let h = await TerminalHarness.make { $0.plugin("GET", "/topics/topic_z", responder.next) }
        defer { h.model.shutdown(); h.cleanup() }
        #expect(await h.model.openTopic(id: "topic_z") == false)
        #expect(h.model.selectedProjectID == "proj_a" && h.model.selectedTopicID == "topic_a")
        #expect(h.server.sent("GET", "/topics/topic_z").count == 2)
        #expect(h.model.notice?.hasPrefix("그 대화를 열지 못했어요") == true)
    }

    @Test("목록에 없는 주제를 바로 골랐을 때도 두 번까지 읽는다", arguments: [1, 2])
    func selectedTopicOutsideTheListIsReadTwice(failures: Int) async {
        let responder = responder(failures: failures)
        let h = await TerminalHarness.make { $0.plugin("GET", "/topics/topic_z", responder.next) }
        // 목록이 오면 목록에 없는 주제를 따로 확인하는 읽기가 섞인다.
        let list = h.server.gate("GET", "/projects/proj_b/topics")
        defer { list.open(); h.model.shutdown(); h.cleanup() }
        h.model.selectProject("proj_b", topic: "topic_z")
        #expect(await waitUntil { failures == 1 ? h.model.selectedTopic != nil : h.model.notice != nil })
        #expect(h.server.sent("GET", "/topics/topic_z").count == 2)
        #expect((h.model.notice == nil) == (failures == 1))
    }
}

// MARK: 지워지거나 보관된 원래 주제

@MainActor
@Suite("원래 주제가 없어지면 직원 대화로 간다(REQ-02 AC-04)")
struct PendingOriginTests {
    /// 카드는 남고, 답할 주제와 '내 답 필요'가 직원 주제로 바뀌었다.
    private func expectAgentTopic(_ m: TerminalModel) async {
        #expect(m.pending.items.map(\.id) == ["pnd_head"])
        #expect(m.pending.topicIDsNeedingAnswer == ["topic_z"])
        #expect(m.pending.items(forTopic: ControlRoomScene.topicID).isEmpty)
        await m.perform(.jumpToNextAttention)
        #expect(m.selectedProjectID == "proj_b" && m.selectedTopicID == "topic_z")
        #expect(m.presentation.pendingFocusTopicID == "topic_z")
    }

    @Test("지운 주제: 그 자리에서 바뀌고, 지우기 전에 만들어진 목록과 요청이 늦게 와도 같다")
    func deletedOriginFallsBackToAgentTopic() async throws {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        try #require(await waitUntil { m.pending.topicIDsNeedingAnswer == [ControlRoomScene.topicID] })
        let reads = h.server.sent("GET", "/pending").count
        let connection = try #require(m.pluginClient?.connectionID)
        m.topicWasDeleted(TopicDeletionNotice(connectionID: connection, topicID: ControlRoomScene.topicID, jobID: nil))
        #expect(m.pending.topicIDsNeedingAnswer == ["topic_z"])
        try #require(await waitUntil { h.server.sent("GET", "/pending").count > reads && m.pendingLoaded })
        await expectAgentTopic(m)
        h.server.emit("approval.requested", id: "e-late", data: DeliveryScene.requested(DeliveryScene.delegated("pnd_late")))
        try #require(await waitUntil { m.pending.count == 2 })
        #expect(m.pending.topicIDsNeedingAnswer == ["topic_z"])
    }

    @Test("보관한 주제: 이벤트를 받으면 바뀌고, 보관을 풀면 서버의 목록을 다시 따른다")
    func archivedOriginFallsBackToAgentTopic() async throws {
        let h = await TerminalHarness.make { DeliveryScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        try #require(await waitUntil { m.pending.topicIDsNeedingAnswer == [ControlRoomScene.topicID] })
        h.server.emit("topic.updated", id: "e-archived", data: DeliveryScene.headTopicUpdated(archived: true))
        try #require(await waitUntil { m.pending.topicIDsNeedingAnswer == ["topic_z"] })
        await expectAgentTopic(m)
        h.server.emit("topic.updated", id: "e-unarchived", data: DeliveryScene.headTopicUpdated(archived: false))
        #expect(await waitUntil { m.pending.topicIDsNeedingAnswer == [ControlRoomScene.topicID] })
    }
}

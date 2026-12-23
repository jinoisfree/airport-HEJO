// 헤드가 맡긴 일의 승인·질문이 헤드 대화에서 놓치지 않고 보이는가(d7a1a6d8 REQ-02 AC-01·02·04·05·06).
// 기대값 원본은 spec.md 4절과 docs/api-contract.md 5절 `origin`·6절 '내 답 필요 N'이다. 모의 서버만 쓴다(실제 키체인·`~/.hermes`를 쓰지 않는다).
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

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

    init(_ install: (MockHejoServer) -> Void) {
        Fixture.installStandard(server.inner)
        install(server.inner)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let (settings, _, cleanup) = TestDefaults.make("delivery")
        model = TerminalModel(dependencies: TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: { "http://127.0.0.1:9119" }), settingsDefaults: settings, settingsCenter: NotificationCenter())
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

// 허락·질문 알림 시험(REQ-02 AC-05·AC-07): 잠깐 기다렸다가 아직 풀리지 않은 것만 알리고, 풀리면 지우고, 누르면 답할 주제를 연다.
// 기다림은 시험이 직접 푼다. 실제 알림 센터·키체인·네트워크는 쓰지 않는다. 시간 제한은 멈춘 시험을 끝내는 안전장치일 뿐이다.
import AppKit
import Foundation
import HejoCore
import Observation
import Testing
@testable import HejoApp

/// 시험이 하나씩 푸는 기다림.
@MainActor @Observable private final class ManualWait {
    private(set) var started = 0
    @ObservationIgnored private var holds: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { holds.append($0); started += 1 }
    }
    /// 가장 먼저 시작한 기다림을 끝낸다.
    func finishFirst() {
        guard !holds.isEmpty else { Issue.record("시작한 기다림이 없다"); return }
        holds.removeFirst().resume()
    }
}

/// 알림 센터 대역. `shown`은 지금 알림 센터에 남아 있는 알림이다.
@MainActor @Observable private final class FakeCenter: NotificationControlling {
    private(set) var posted: [SystemNotice] = []
    private(set) var shown: [String] = []
    @ObservationIgnored var open: (@MainActor (String) -> Void)?
    /// 권한을 묻는 사이·게시가 끝나기 전에 생기는 일.
    @ObservationIgnored var duringAuthorization: (@MainActor () async -> Void)?
    @ObservationIgnored var duringPost: (@MainActor () async -> Void)?

    func authorizationStatus() async -> NotificationAuthorization { await duringAuthorization?(); return .authorized }
    func requestAuthorization() async -> NotificationAuthorization { .authorized }
    func post(_ notice: SystemNotice) async {
        await duringPost?()
        posted.append(notice)
        shown.append(notice.id)
    }
    func withdraw(id: String) { shown.removeAll { $0 == id } }
    func onSelect(_ open: @escaping @MainActor (String) -> Void) { self.open = open }
    func openSystemSettings() {}
}

/// 관찰하는 값이 조건을 채울 때까지 기다린다(시계를 보지 않는다).
@MainActor private func reached(_ condition: @escaping @MainActor () -> Bool) async {
    while !condition() {
        guard !Task.isCancelled else { return }
        let (changes, change) = AsyncStream<Void>.makeStream()
        withObservationTracking { _ = condition() } onChange: { change.finish() }
        for await _ in changes {}
    }
}

private enum Ask: CaseIterable {
    case approval, question

    func noticeID(_ id: String) -> String { (self == .approval ? "approval:" : "question:") + id }

    func requested(_ id: String, origin: PendingOrigin? = nil) -> HejoEvent {
        switch self {
        case .approval:
            var item = ApprovalPending(
                id: id, projectID: "proj_work", topicID: "topic_work", flightCode: "HJ101", profile: "writer", deliveryID: "d1",
                toolName: "terminal", command: "ls", description: "파일 보기", createdAt: "2026-01-01T00:00:00Z")
            item.origin = origin
            return .approvalRequested(ApprovalRequestedData(pending: item))
        case .question:
            var item = QuestionPending(
                id: id, projectID: "proj_work", topicID: "topic_work", flightCode: "HJ101", profile: "writer", deliveryID: "d1",
                questions: [PendingQuestion(qid: "a", question: "어느 쪽?")], createdAt: "2026-01-01T00:00:00Z")
            item.origin = origin
            return .questionRequested(QuestionRequestedData(pending: item))
        }
    }

    func resolved(_ id: String, by: ResolvedBy = .auto) -> HejoEvent {
        switch self {
        case .approval:
            return .approvalResolved(ApprovalResolvedData(
                pendingID: id, topicID: "topic_work", profile: "writer", deliveryID: "d1", choice: .allowOnce,
                resolvedBy: by, resolvedAt: "2026-01-01T00:00:01Z"))
        case .question:
            return .questionResolved(QuestionResolvedData(
                pendingID: id, topicID: "topic_work", profile: "writer", deliveryID: "d1", answers: ["a": "왼쪽"],
                resolvedBy: by, resolvedAt: "2026-01-01T00:00:01Z"))
        }
    }
}

private func completed(_ id: String, state: MessageState = .completed) -> HejoEvent {
    let message = Message(
        id: id, topicID: "topic_work", seq: 2, authorKind: .agent, authorProfile: "writer", deliveryID: "d1",
        text: "답", state: state, createdAt: "2026-01-01T00:00:00Z")
    let delivery = Delivery(
        id: "d1", messageID: "m0", recipientProfile: "writer", topicSessionID: "s1",
        state: state == .failed ? .failed : .done, replyMessageID: id)
    return .messageCompleted(MessageCompletedData(topicID: "topic_work", message: message, delivery: delivery))
}

@MainActor private final class Rig {
    let center = FakeCenter()
    let waits = ManualWait()
    let dispatcher: NotificationDispatcher

    init() {
        // 알림 설정은 모두 기본값이고 쓰지 않으므로 임시 도메인을 바로 지운다.
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let waits = waits
        dispatcher = NotificationDispatcher(
            store: SettingsStore(defaults: defaults, center: NotificationCenter()), notifications: center,
            activity: MockActivity(), wait: { await waits.wait() }, showInApp: { _, _ in })
    }

    /// 이벤트를 보내고 그 기다림이 시작될 때까지 본다.
    func ask(_ event: HejoEvent) async -> Task<NotificationRoute?, Never> {
        let next = waits.started + 1
        let task = Task { await dispatcher.handle(event) }
        await reached { self.waits.started == next }
        return task
    }

    /// 요청을 받고 기다림까지 끝낸다.
    @discardableResult
    func askAndWait(_ event: HejoEvent) async -> NotificationRoute? {
        let task = await ask(event)
        waits.finishFirst()
        return await task.value
    }
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct ApprovalNotificationTests {
    // MARK: 기다렸다가 알리기 (AC-07)

    @Test(arguments: Ask.allCases) fileprivate func resolvedWhileWaitingPostsNothing(_ ask: Ask) async {
        let rig = Rig()
        let request = await rig.ask(ask.requested("p1"))
        await rig.dispatcher.handle(ask.resolved("p1"))
        rig.waits.finishFirst()
        #expect(await request.value == nil)
        #expect(rig.center.posted.isEmpty)
    }

    @Test(arguments: Ask.allCases) fileprivate func unansweredPostsOnlyAfterTheWait(_ ask: Ask) async {
        let rig = Rig()
        let request = await rig.ask(ask.requested("p1"))
        #expect(rig.center.posted.isEmpty)
        rig.waits.finishFirst()
        #expect(await request.value == .system(sound: true))
        #expect(rig.center.shown == [ask.noticeID("p1")])
    }

    // 답장·실패와 이벤트 밖의 알림(개발실)은 기다리지 않는다.
    @Test func otherNoticesAreNotDelayed() async {
        let rig = Rig()
        await rig.dispatcher.handle(completed("m1"))
        await rig.dispatcher.handle(completed("m2", state: .failed))
        await rig.dispatcher.deliver(NotificationNotice(id: "studio-1", kind: .approval, title: "AI 개발실", body: "", topicID: nil))
        #expect(rig.waits.started == 0)
        #expect(rig.center.shown == ["completed:m1", "failed:m2", "studio-1"])
    }

    // MARK: 풀리면 지우기 (AC-07)

    @Test(arguments: Ask.allCases) fileprivate func resolvingWithdrawsOnlyThatNotice(_ ask: Ask) async {
        let rig = Rig()
        await rig.askAndWait(ask.requested("p1"))
        await rig.askAndWait(ask.requested("p2"))
        await rig.dispatcher.handle(completed("m1"))
        await rig.dispatcher.handle(ask.resolved("p1", by: .user))
        #expect(rig.center.shown == [ask.noticeID("p2"), "completed:m1"])
    }

    // 권한을 묻는 사이에 풀리면 보내지 않고, 게시하는 사이에 풀리면 게시가 끝난 뒤 지운다.
    @Test func resolvingDuringDeliveryLeavesNothing() async {
        let early = Rig()
        early.center.duringAuthorization = { await early.dispatcher.handle(Ask.approval.resolved("p1")) }
        #expect(await early.askAndWait(Ask.approval.requested("p1")) == nil)
        #expect(early.center.posted.isEmpty)
        early.center.duringAuthorization = nil

        let late = Rig()
        late.center.duringPost = { await late.dispatcher.handle(Ask.approval.resolved("p1")) }
        await late.askAndWait(Ask.approval.requested("p1"))
        #expect(late.center.posted.count == 1 && late.center.shown.isEmpty)
        late.center.duringPost = nil
    }

    // MARK: 순서와 반복

    // 앱을 켜기 전부터 있던 대기는 목록으로만 알게 된다. 그 응답이 전달되지 못해 다시 열리면 알려야 한다.
    @Test(arguments: Ask.allCases) fileprivate func reopenedRequestNeverSeenBeforeNotifies(_ ask: Ask) async {
        let rig = Rig()
        await rig.dispatcher.handle(ask.resolved("p1", by: .user))
        #expect(await rig.askAndWait(ask.requested("p1")) == .system(sound: true))
        #expect(rig.center.shown == [ask.noticeID("p1")])
    }

    @Test func repeatedRequestIsHandledOnce() async {
        let rig = Rig()
        let request = await rig.ask(Ask.approval.requested("p1"))
        #expect(await rig.dispatcher.handle(Ask.approval.requested("p1")) == nil)
        rig.waits.finishFirst()
        #expect(await request.value == .system(sound: true))
        #expect(await rig.dispatcher.handle(Ask.approval.requested("p1")) == nil)
        #expect(rig.waits.started == 1 && rig.center.posted.count == 1)
    }

    // 계약 11절: 응답 전달이 실패하면 풀림 뒤에 같은 id의 요청이 다시 온다. 다시 답해야 하므로 새 요청처럼 기다렸다가 알린다.
    @Test func reopenedRequestNotifiesAgain() async {
        let rig = Rig()
        let first = await rig.ask(Ask.approval.requested("p1"))
        await rig.dispatcher.handle(Ask.approval.resolved("p1", by: .user))
        let second = await rig.ask(Ask.approval.requested("p1"))
        rig.waits.finishFirst()
        #expect(await first.value == nil, "앞 요청의 기다림이 다시 열린 요청을 일찍 알리지 않는다")
        #expect(rig.center.posted.isEmpty)
        rig.waits.finishFirst()
        #expect(await second.value == .system(sound: true))
        #expect(rig.center.shown == ["approval:p1"])
    }

    // MARK: 연결

    @Test func changingConnectionDropsWaitingAndWithdrawsShown() async {
        let rig = Rig()
        let (old, new) = (UUID(), UUID())
        rig.dispatcher.connectionChanged(to: old)
        await rig.askAndWait(Ask.approval.requested("shown"))
        await rig.dispatcher.handle(completed("m1"))
        await rig.dispatcher.handle(Ask.question.resolved("early"))
        let waiting = await rig.ask(Ask.question.requested("waiting"))

        // 같은 연결을 다시 알리는 것은 아무 일도 아니다.
        rig.dispatcher.connectionChanged(to: old)
        #expect(rig.center.shown == ["approval:shown", "completed:m1"])

        rig.dispatcher.connectionChanged(to: nil)
        rig.waits.finishFirst()
        #expect(await waiting.value == nil)
        #expect(rig.center.shown == ["completed:m1"], "답할 수 없게 된 허락·질문만 지운다")

        // 이전 연결에서 본 id가 새 연결의 요청을 막지 않는다.
        rig.dispatcher.connectionChanged(to: new)
        await rig.askAndWait(Ask.question.requested("waiting"))
        await rig.askAndWait(Ask.question.requested("early"))
        await rig.askAndWait(Ask.approval.requested("shown"))
        #expect(rig.center.shown == ["completed:m1", "question:waiting", "question:early", "approval:shown"])
    }

    // MARK: 답할 주제 (AC-05)

    @Test(arguments: Ask.allCases) fileprivate func noticeOpensTheAnswerTopic(_ ask: Ask) async {
        let rig = Rig()
        await rig.askAndWait(ask.requested("p1", origin: PendingOrigin(topicID: "topic_head", projectID: "proj_head", messageID: "m1")))
        await rig.askAndWait(ask.requested("p2"))
        #expect(rig.center.posted.map(\.topicID) == ["topic_head", "topic_work"])
    }

    // 게시한 알림에서 누를 때 열 주제를 그대로 읽는다. 주제 없는 알림은 열 것이 없다.
    @Test func systemNoticeCarriesItsTopic() {
        func content(_ topicID: String?) -> [AnyHashable: Any] {
            SystemNotifications.content(for: SystemNotice(
                id: "approval:p1", title: "허락", body: "HJ101", sound: false, topicID: topicID, kind: .approval)).userInfo
        }
        #expect(SystemNotifications.topicID(in: content("topic_head")) == "topic_head")
        #expect(SystemNotifications.topicID(in: content(nil)) == nil)
    }

    // 앱 연결: 이벤트가 알림이 되고, 알림을 누르면 그 주제가 열리고, 연결을 끊으면 허락 알림이 사라진다.
    @Test func appOpensTheNoticeTopicAndClearsOnDisconnect() async throws {
        _ = NSApplication.shared
        let server = MockHejoServer()
        Fixture.installStandard(server)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let (defaults, _, cleanup) = TestDefaults.make("approval-notice")
        defer { cleanup() }
        let window = TerminalWindowController(dependencies: TerminalDependencies(
            connect: { await connector.connect() }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") },
            currentAddress: { "http://127.0.0.1:9119" }).memoryPhotos(), sizeSettings: PetSettings(defaults: defaults), startsModel: false)
        window.coverage = { _ in false }
        let model = window.model
        defer { model.shutdown(); window.hide() }
        await model.connectAndLoad()

        let rig = Rig()
        let app = AppDelegate()
        app.attachForTesting(terminal: window, pet: nil)
        app.connectNotifications(rig.center, dispatcher: rig.dispatcher)

        let origin = PendingOrigin(topicID: "topic_z", projectID: "proj_b", messageID: "m1")
        model.onEvent?(Ask.approval.requested("p1", origin: origin))
        await reached { rig.waits.started == 1 }
        rig.waits.finishFirst()
        await reached { rig.center.shown == ["approval:p1"] }

        let topic = try #require(rig.center.posted.first?.topicID)
        let press = try #require(rig.center.open)
        press(topic)
        await reached { model.selectedTopicID == "topic_z" }
        #expect(window.isVisible && model.selectedProjectID == "proj_b")

        model.shutdown()
        model.reconnect()
        await reached { rig.center.shown.isEmpty }
    }

    // 알림을 눌러 앱이 켜지면 연결보다 누름이 먼저 온다. 연결된 뒤 마지막에 누른 주제를 연다.
    @Test func pressBeforeConnectingOpensTheTopicOnceConnected() async throws {
        _ = NSApplication.shared
        let server = MockHejoServer()
        Fixture.installStandard(server)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let (defaults, _, cleanup) = TestDefaults.make("approval-notice-cold")
        defer { cleanup() }
        let window = TerminalWindowController(dependencies: TerminalDependencies(
            connect: { await connector.connect() }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") },
            currentAddress: { "http://127.0.0.1:9119" }).memoryPhotos(), sizeSettings: PetSettings(defaults: defaults), startsModel: false)
        window.coverage = { _ in false }
        let model = window.model
        defer { model.shutdown(); window.hide() }

        let rig = Rig()
        let app = AppDelegate()
        app.attachForTesting(terminal: window, pet: nil)
        app.connectNotifications(rig.center, dispatcher: rig.dispatcher)
        let press = try #require(rig.center.open)
        press("topic_b")
        press("topic_z")
        #expect(window.isVisible && model.selectedTopicID == nil)

        await model.connectAndLoad()
        await reached { model.selectedTopicID == "topic_z" }
        #expect(model.selectedProjectID == "proj_b")
        #expect(server.sent("GET", "/topics/topic_b").isEmpty)
    }

    // 창이 열려 있어도 다른 앱 창에 가려져 있으면, 알림을 눌렀을 때 앞으로 가져온다.
    @Test func pressRaisesACoveredWindow() throws {
        _ = NSApplication.shared
        let (defaults, _, cleanup) = TestDefaults.make("approval-notice-covered")
        defer { cleanup() }
        let window = TerminalWindowController(dependencies: TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") }).memoryPhotos(),
            sizeSettings: PetSettings(defaults: defaults), startsModel: false)
        window.coverage = { _ in false }
        defer { window.model.shutdown(); window.hide() }

        let rig = Rig()
        let app = AppDelegate()
        app.attachForTesting(terminal: window, pet: nil)
        app.connectNotifications(rig.center, dispatcher: rig.dispatcher)
        let press = try #require(rig.center.open)

        // `show`는 올린 직후의 가림을 잠시 무시하므로 창만 직접 띄운다.
        window.panel.orderFrontRegardless()
        window.coverage = { _ in true }
        window.refreshWindowState()
        try #require(window.isVisible && window.windowState == .covered)
        press("topic_z")
        #expect(window.isVisible && window.windowState == .front)
    }
}

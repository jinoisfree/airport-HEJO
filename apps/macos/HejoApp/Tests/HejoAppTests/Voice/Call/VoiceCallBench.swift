// 통화 모델 시험의 가짜 엔진·서버·시계. 마이크·키체인·네트워크를 쓰지 않는다.
// 서버 쪽 id·프로필·오류 글에는 모두 `MARK`를 심어, 웹 보기로 새어 나가면 바로 보이게 한다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 시험이 직접 움직이는 시계. 멈춰 있는 동안 `sleep`은 끝나지 않는다.
final class ManualVoiceClock: @unchecked Sendable {
    private struct Sleeper {
        let deadline: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var elapsed: TimeInterval = 0
    private var nextID = 0
    private var sleepers: [Int: Sleeper] = [:]
    private var cancelled: Set<Int> = []
    private let origin: Date

    init(_ iso: String = "2026-12-22T03:00:00Z") { origin = ISO8601DateFormatter().date(from: iso)! }

    var clock: VoiceCallClock {
        VoiceCallClock(date: { self.date }, uptime: { self.uptime }, sleep: { try await self.sleep($0) })
    }

    var uptime: TimeInterval { lock.withLock { elapsed } }
    var date: Date { origin.addingTimeInterval(uptime) }
    /// 지금부터 `seconds`보다 뒤에 깨어날 잠이 있는가.
    func isSleeping(atLeast seconds: TimeInterval) -> Bool {
        lock.withLock { sleepers.values.contains { $0.deadline - elapsed >= seconds - 0.001 } }
    }

    func advance(_ seconds: TimeInterval) {
        let due = lock.withLock { () -> [Sleeper] in
            elapsed += seconds
            let ready = sleepers.filter { $0.value.deadline <= elapsed + 0.0001 }
            for id in ready.keys { sleepers[id] = nil }
            return ready.values.sorted { $0.deadline < $1.deadline }
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        let id = lock.withLock { () -> Int in
            nextID += 1
            return nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stop = lock.withLock { () -> Bool in
                    if cancelled.remove(id) != nil { return true }
                    sleepers[id] = Sleeper(deadline: elapsed + seconds, continuation: continuation)
                    return false
                }
                if stop { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                if let found = sleepers.removeValue(forKey: id) { return found }
                cancelled.insert(id)
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }
}

/// 시험이 열어 줄 때까지 붙잡는 문.
@MainActor
final class VoiceTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0

    func pass() async {
        arrivals += 1
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@MainActor
final class FakeVoiceEngine: VoiceEngine {
    var onMessage: ((VoiceEngineMessage) async -> VoiceEngineReply)?
    var startGate: VoiceTestGate?
    var startError: VoiceEngineError?
    private(set) var greeting: Bool?
    private(set) var history: [VoiceHistoryItem] = []
    private(set) var commands: [VoiceEngineCommand] = []
    private(set) var replies: [VoiceEngineReply] = []
    private(set) var micOpen = false
    private(set) var ready = false
    private(set) var stops = 0

    func start(greeting: Bool, history: [VoiceHistoryItem]) async throws {
        self.greeting = greeting
        self.history = history
        await startGate?.pass()
        if let startError { throw startError }
        micOpen = true
        ready = true
    }

    func send(_ command: VoiceEngineCommand) { commands.append(command) }

    func stop() async {
        stops += 1
        micOpen = false
    }

    @discardableResult
    func post(_ message: VoiceEngineMessage) async -> VoiceEngineReply {
        let reply = await onMessage?(message) ?? .none
        replies.append(reply)
        return reply
    }

    var turns: [VoiceTurnUpdate] {
        commands.compactMap { if case .turn(let update) = $0 { update } else { nil } }
    }

    var attention: [Bool] {
        commands.compactMap { if case .attention(let open) = $0 { open } else { nil } }
    }
}

@MainActor
final class FakeVoiceServer: VoiceCallServer {
    struct Sent: Equatable {
        var topicID: String
        var head: String
        var text: String
        var clientMessageID: String
        var voice: VoiceSend
        var mode: SendMode?
    }

    /// 부른 순서. 글이나 값은 담지 않는다.
    private(set) var log: [String] = []
    private(set) var sent: [Sent] = []
    private(set) var createdTitles: [String] = []
    private(set) var sessionHistory: [VoiceHistoryItem] = []

    var checkResults: [Result<HeadVoice, any Error>] = []
    var sessionResult: Result<VoiceSessionAnswer, any Error> = .success(.init(sdp: "v=0\r\nanswer\r\n", protocol: "frameless_bidi"))
    /// 있으면 `sessionResult` 대신 이 답을 쓴다(실제 웹 보기의 SDP에 답해야 하는 시험).
    var answerSession: ((String) async throws -> VoiceSessionAnswer)?
    var enableResult: Result<HeadVoice, any Error> = .success(VoiceBench.voice(ready: true))
    var settingsValue = VoiceBench.voice(ready: false, auth: "api_key")
    var topics: [String: Topic] = [:]
    var topicError: (any Error)?
    var createErrors: [any Error] = []
    var messages: [Message] = []
    /// 순서대로 쓰고, 비면 새 전달을 만들어 돌려준다.
    var sendResults: [Result<SendResult, any Error>] = []
    var checkGate: VoiceTestGate?
    var createGate: VoiceTestGate?
    var sendGate: VoiceTestGate?
    var sessionGate: VoiceTestGate?

    func count(_ name: String) -> Int { log.filter { $0 == name }.count }

    func settings() async throws -> HeadVoice {
        log.append("settings")
        return settingsValue
    }

    func enable() async throws -> HeadVoice {
        log.append("enable")
        return try enableResult.get()
    }

    func check(head: String) async throws -> HeadVoice {
        log.append("check")
        await checkGate?.pass()
        return checkResults.isEmpty ? VoiceBench.voice(ready: true) : try checkResults.removeFirst().get()
    }

    func openSession(head: String, sdp: String, history: [VoiceHistoryItem]) async throws -> VoiceSessionAnswer {
        log.append("session")
        sessionHistory = history
        await sessionGate?.pass()
        if let answerSession { return try await answerSession(sdp) }
        return try sessionResult.get()
    }

    func topic(id: String) async throws -> Topic {
        log.append("topic")
        if let topicError { throw topicError }
        guard let topic = topics[id] else { throw HejoError.notFound(.topic, ServerMessage(code: "topic_not_found")) }
        return topic
    }

    func createVoiceTopic(projectID: String, title: String) async throws -> Topic {
        log.append("create")
        createdTitles.append(title)
        let topic = VoiceBench.topic("MARK-topic-\(createdTitles.count)", title: title, project: projectID)
        await createGate?.pass()
        if !createErrors.isEmpty { throw createErrors.removeFirst() }
        topics[topic.id] = topic
        return topic
    }

    func recentMessages(topicID: String) async throws -> [Message] {
        log.append("messages")
        return messages
    }

    func send(
        topicID: String, head: String, text: String, clientMessageID: String, voice: VoiceSend, mode: SendMode?
    ) async throws -> SendResult {
        log.append(mode == .steer ? "steer" : "send")
        sent.append(.init(topicID: topicID, head: head, text: text, clientMessageID: clientMessageID, voice: voice, mode: mode))
        let number = sent.count
        await sendGate?.pass()
        if !sendResults.isEmpty { return try sendResults.removeFirst().get() }
        return VoiceBench.sent("MARK-dlv-\(number)")
    }

    func interrupt(topicID: String, head: String) async throws { log.append("interrupt") }
}

/// 통화 모델 하나와 그 가짜 부품.
@MainActor
final class VoiceBench {
    static let head = "MARK-profile"
    static let project = "MARK-project"
    static let ts = "2026-12-22T03:00:00Z"

    let preferences: VoicePreferences
    let time: ManualVoiceClock
    let server = FakeVoiceServer()
    let workspace = NotificationCenter()
    let lock = NotificationCenter()
    private(set) var engines: [FakeVoiceEngine] = []
    var prepareEngine: (FakeVoiceEngine) -> Void = { _ in }
    private(set) var model: VoiceCallModel!
    let connection = UUID()

    init(clock: ManualVoiceClock = ManualVoiceClock(), connected: Bool = true) {
        time = clock
        preferences = VoicePreferences(defaults: UserDefaults(suiteName: TestDefaults.name("voice-call"))!)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        var number = 0
        model = VoiceCallModel(
            preferences: preferences,
            makeEngine: { [unowned self] in
                let engine = FakeVoiceEngine()
                self.prepareEngine(engine)
                self.engines.append(engine)
                return engine
            },
            clock: clock.clock, calendar: calendar, workspaceCenter: workspace, lockCenter: lock,
            makeMessageID: {
                number += 1
                return "cmid-\(number)"
            })
        if connected { model.update(context: context()) }
    }

    /// 엔진이 아직 없으면 이 시험만 실패로 적고 빈 엔진을 준다. `try? #require`는 실패를 적지 않는다.
    var engine: FakeVoiceEngine {
        if let engine = engines.last { return engine }
        Issue.record("통화 엔진이 만들어지지 않았다")
        return FakeVoiceEngine()
    }

    func context(
        connection: UUID? = nil, key: String = "MARK-server", head: String? = VoiceBench.head,
        project: String? = VoiceBench.project, server: FakeVoiceServer? = nil
    ) -> VoiceCallContext {
        VoiceCallContext(
            connectionID: connection ?? self.connection, serverKey: key, head: head, projectID: project, server: server ?? self.server)
    }

    /// 통화를 열고 듣는 상태까지 간다.
    func connect() async {
        let before = engines.count
        model.start()
        #expect(await waitUntil { self.engines.count == before + 1 && self.engine.ready })
        await engine.post(.session(sdp: "v=0 offer", history: engine.history))
        await engine.post(.phase(name: "listening", deep: false))
        #expect(await waitUntil { self.model.phase == .listening || self.model.phase == .asking })
    }

    @discardableResult
    func delegate(
        _ text: String = "오늘 일정 알려줘", route: VoiceRoute = .fast, action: VoiceEngineMessage.Action = .new
    ) async -> VoiceEngineReply {
        await engine.post(.delegate(prompt: text, context: "사용자: 안녕", route: route, action: action))
    }

    /// 묶어 보내는 간격을 넘겨 가며 조건을 기다린다.
    func settle(_ condition: @MainActor () -> Bool) async -> Bool {
        await waitUntil {
            if condition() { return true }
            self.time.advance(VoiceTurnDesk.flushInterval)
            return false
        }
    }

    // MARK: 값

    static func voice(ready: Bool, auth: String = "subscription") -> HeadVoice { HeadVoice(profile: head, ready: ready, auth: auth) }

    static func topic(
        _ id: String, title: String = "음성대화 12월 22일", project: String = VoiceBench.project, status: TopicStatus = .departed,
        archived: Bool = false, pending: Int = 0
    ) -> Topic {
        Topic(
            id: id, projectID: project, title: title, flightNo: 1, flightCode: "HJ001", status: status, archived: archived,
            pendingCount: pending, createdAt: ts, updatedAt: ts)
    }

    static func delivery(_ id: String, state: DeliveryState = .queued, reply: String? = nil, profile: String = head) -> Delivery {
        Delivery(
            id: id, messageID: "MARK-user-\(id)", recipientProfile: profile, topicSessionID: "MARK-session", state: state,
            replyMessageID: reply)
    }

    static func sent(_ id: String, state: DeliveryState = .queued, reply: String? = nil) -> SendResult {
        let message = Message(
            id: "MARK-user-\(id)", topicID: "MARK-topic-1", seq: 1, authorKind: .user, text: "말", state: .completed, createdAt: ts)
        return SendResult(message: message, deliveries: [delivery(id, state: state, reply: reply)], recipientRule: .mention)
    }

    static func reply(
        _ id: String, delivery: String, text: String = "", state: MessageState = .streaming, topic: String = "MARK-topic-1",
        author: String = head, seq: Int = 2
    ) -> Message {
        Message(
            id: id, topicID: topic, seq: seq, authorKind: .agent, authorProfile: author, deliveryID: delivery, text: text,
            state: state, error: state == .failed ? ItemError(code: "hermes_error", message: "MARK-host 쿠키") : nil, createdAt: ts)
    }

    static func began(_ id: String, delivery: String, topic: String = "MARK-topic-1", author: String = head) -> HejoEvent {
        .messageCreated(.init(topicID: topic, message: reply(id, delivery: delivery, topic: topic, author: author), deliveries: []))
    }

    static func delta(
        _ index: Int, _ text: String, _ id: String, delivery: String, topic: String = "MARK-topic-1", author: String = head
    ) -> HejoEvent {
        .messageDelta(.init(topicID: topic, messageID: id, deliveryID: delivery, authorProfile: author, index: index, text: text))
    }

    static func completed(
        _ id: String, delivery: String, text: String, state: MessageState = .completed, topic: String = "MARK-topic-1",
        author: String = head, primary: String? = nil
    ) -> HejoEvent {
        .messageCompleted(.init(
            topicID: topic, message: reply(id, delivery: primary ?? delivery, text: text, state: state, topic: topic, author: author),
            delivery: self.delivery(delivery, state: state == .completed ? .done : .failed, reply: id, profile: author)))
    }

    static func activity(_ state: ActivityState, kind: ActivityKind, _ id: String, delivery: String) -> HejoEvent {
        .messageActivity(.init(
            topicID: "MARK-topic-1", messageID: id, deliveryID: delivery, authorProfile: head,
            activity: Activity(id: "MARK-act", kind: kind, name: "MARK-tool", label: "MARK-label", context: "MARK-context", state: state, startedAt: ts)))
    }

    static func approval(_ id: String, topic: String = "MARK-topic-1", profile: String = head) -> HejoEvent {
        .approvalRequested(.init(pending: ApprovalPending(
            id: id, projectID: project, topicID: topic, flightCode: "HJ001", profile: profile, deliveryID: "MARK-dlv-1",
            command: "MARK-command", description: "MARK", createdAt: ts)))
    }

    static func approved(_ id: String) -> HejoEvent {
        .approvalResolved(.init(
            pendingID: id, topicID: "MARK-topic-1", profile: head, deliveryID: "MARK-dlv-1", choice: .allowOnce, resolvedBy: .user, resolvedAt: ts))
    }

    static func question(_ id: String) -> HejoEvent {
        .questionRequested(.init(pending: QuestionPending(
            id: id, projectID: project, topicID: "MARK-topic-1", flightCode: "HJ001", profile: head, deliveryID: "MARK-dlv-1",
            questions: [], createdAt: ts)))
    }

    static func answered(_ id: String) -> HejoEvent {
        .questionResolved(.init(
            pendingID: id, topicID: "MARK-topic-1", profile: head, deliveryID: "MARK-dlv-1", answers: [:], resolvedBy: .user, resolvedAt: ts))
    }

    static func updated(_ topic: Topic, reason: TopicUpdateReason = .status, takeoff: Bool = false) -> HejoEvent {
        .topicUpdated(.init(topic: topic, previousStatus: nil, reason: reason, takeoff: takeoff))
    }
}

// 헤드 음성대화 한 통화의 상태. 통화를 시작·끝내고, 엔진의 메시지와 서버 이벤트를 잇는다.
// 자막·종료 기록·상태는 앱 메모리에만 둔다. 엔진은 통화마다 새로 만든다.
import AppKit
import Foundation
import HejoCore
import Observation

@MainActor
@Observable
final class VoiceCallModel: VoiceCalling {
    /// 엔진이 시작됐는데 이 시간 안에 연결되지 않으면 실패로 끝낸다(세션 요청의 최대 45초보다 길다).
    static let connectLimit: TimeInterval = 75
    /// 서버 연결이 없는 채로 이만큼 지나면 끊는다. 잠깐 끊겼다 같은 서버에 다시 붙는 것은 통화를 끊지 않는다.
    static let offlineLimit: TimeInterval = 30
    static let historyCount = 12
    static let historyCharacters = 800

    private(set) var phase: VoicePhase = .idle
    private(set) var topicID: String?
    private(set) var startedAt: Date?
    private(set) var muted = false
    private(set) var deepNext = false
    private(set) var caption: VoiceCaption?
    private(set) var lastEnded: VoiceEndedRecord?
    private(set) var settings: HeadVoice?
    private(set) var enabling = false

    /// 음성 주제를 화면에 연다.
    @ObservationIgnored var onOpenTopic: (String) -> Void = { _ in }

    /// 진행 중인 통화 하나. 비동기 작업은 돌아올 때마다 이 통화가 아직 지금의 통화인지 본다.
    private final class Call {
        var context: VoiceCallContext
        let head: String
        let idleLimit: TimeInterval
        var desk: VoiceTurnDesk?
        var attention = VoiceAttention()
        var attentionSent = false
        var engine: (any VoiceEngine)?
        /// `engine.start`가 끝나 명령을 받을 수 있다.
        var engineReady = false
        /// 엔진이 마지막으로 알린 상태(허락 대기는 따로 센다).
        var enginePhase = VoicePhase.listening
        /// 보냈지만 엔진이 아직 확인하지 않은 음소거.
        var muteWanted: Bool?
        var connectedAt: TimeInterval?
        var lastActivity: TimeInterval = 0
        var idleWatch: Task<Void, Never>?
        var offlineWatch: Task<Void, Never>?

        init(context: VoiceCallContext, head: String, idleLimit: TimeInterval) {
            self.context = context
            self.head = head
            self.idleLimit = idleLimit
        }
    }

    /// 음성 주제 만들기 하나. 결과를 모르고 끝나도 뒤늦게 온 이벤트로 그 주제를 찾아 쓴다.
    private final class TopicCreation {
        let serverKey: String
        let projectID: String
        let title: String
        let day: String
        var task: Task<String, any Error>?
        var foundID: String?

        init(serverKey: String, projectID: String, title: String, day: String) {
            self.serverKey = serverKey
            self.projectID = projectID
            self.title = title
            self.day = day
        }
    }

    @ObservationIgnored private let preferences: VoicePreferences
    @ObservationIgnored private let makeEngine: () -> any VoiceEngine
    @ObservationIgnored private let clock: VoiceCallClock
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let makeMessageID: () -> String
    @ObservationIgnored private var systemWatch: VoiceSystemWatch?

    @ObservationIgnored private var context: VoiceCallContext?
    /// 마지막으로 연결됐던 서버와 헤드. 바뀌면 남은 안내·실패 표시를 지운다.
    @ObservationIgnored private var lastTarget: (serverKey: String, head: String?)?
    @ObservationIgnored private var topicServerKey: String?
    @ObservationIgnored private var call: Call?
    @ObservationIgnored private var creation: TopicCreation?
    /// 보안 입력 카드가 열려 있는 주제. 통화를 걸기 전에 열린 카드도 알 수 있게 통화가 없을 때도 적어 둔다.
    @ObservationIgnored private var secureTopicID: String?
    /// 앞 통화의 엔진을 놓는 중. 다음 통화는 이것이 끝난 뒤 마이크를 연다.
    @ObservationIgnored private var closing: Task<Void, Never>?

    init(
        preferences: VoicePreferences,
        makeEngine: @escaping () -> any VoiceEngine,
        clock: VoiceCallClock = .system,
        calendar: Calendar = VoiceTopicName.calendar,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        lockCenter: NotificationCenter = DistributedNotificationCenter.default(),
        makeMessageID: @escaping () -> String = { "voice-" + UUID().uuidString.lowercased() }
    ) {
        self.preferences = preferences
        self.makeEngine = makeEngine
        self.clock = clock
        self.calendar = calendar
        self.makeMessageID = makeMessageID
        systemWatch = VoiceSystemWatch(workspace: workspaceCenter, lock: lockCenter) { [weak self] in self?.end($0) }
    }

    // MARK: 화면의 동작

    func start() {
        guard call == nil, !enabling else { return }
        guard let context else { return show(.failed(.startFailed)) }
        guard let head = context.head, !head.isEmpty else { return show(.needsSetup(.headMissing)) }
        let call = Call(context: context, head: head, idleLimit: TimeInterval(preferences.idleMinutes) * 60)
        self.call = call
        show(.connecting)
        let closing = closing
        Task {
            await closing?.value
            await self.open(call)
        }
    }

    func hangUp() { end(.user) }

    func toggleMute() {
        guard let call else { return }
        let on = !(call.muteWanted ?? muted)
        call.muteWanted = on
        send(.mute(on), to: call)
    }

    func stopSpeaking() {
        if let call { send(.stopSpeaking, to: call) }
    }

    /// 어느 턴을 멈출지는 웹 보기가 알고, `cancel(turnID:)`로 되돌아온다.
    func cancelTurn() {
        if let call { send(.cancelTurn, to: call) }
    }

    func toggleDeepNext() {
        guard let call else { return }
        deepNext.toggle()
        send(.deepNext(deepNext), to: call)
    }

    func openTopic() {
        guard let topicID, topicServerKey == (context ?? call?.context)?.serverKey else { return }
        onOpenTopic(topicID)
    }

    func enable() {
        guard phase == .needsSetup(.enable), !enabling, call == nil else { return }
        guard let context else { return show(.failed(.startFailed)) }
        enabling = true
        Task {
            let result: Result<HeadVoice, any Error>
            do { result = .success(try await context.server.enable()) } catch { result = .failure(error) }
            self.enabling = false
            // 기다리는 사이 안내를 닫았거나 서버·헤드가 바뀌었으면 통화를 시작하지 않는다.
            guard self.phase == .needsSetup(.enable), self.context?.serverKey == context.serverKey,
                  self.context?.head == context.head else { return }
            switch result {
            case .success(let voice):
                self.settings = voice
                self.start()
            case .failure(let error):
                self.show(Self.refusal(error).phase)
            }
        }
    }

    func dismiss() {
        if call == nil { show(.idle) }
    }

    // MARK: 연결용 표면(통합 담당이 부른다)

    /// 연결·헤드가 바뀔 때마다 부른다. `head`와 `serverKey`를 아직 읽지 못했으면 그 값을 비워 부르지 말고 `nil`을 준다
    /// (빈 헤드는 헤드가 해제된 것으로 보고 통화를 끊는다).
    func update(context next: VoiceCallContext?) {
        let previous = context
        guard let next else {
            context = nil
            if previous != nil, let call { watchOffline(call) }
            return
        }
        if let previous, previous.connectionID == next.connectionID, previous.serverKey == next.serverKey,
           previous.head == next.head, previous.projectID == next.projectID { return }
        context = next
        if let call {
            call.offlineWatch?.cancel()
            call.offlineWatch = nil
            let reconnected = call.context.connectionID != next.connectionID
            if reconnected, call.context.serverKey != next.serverKey {
                end(.serverChanged)
            } else if call.head != next.head {
                end(.headChanged)
            } else {
                call.context = next
                call.desk?.server = next.server
                if reconnected { eventsRestarted() }
            }
        }
        if let target = lastTarget, target.serverKey != next.serverKey || target.head != next.head {
            settings = nil
            if call == nil { show(.idle) }
        } else if lastTarget == nil, call == nil {
            show(.idle)
        }
        lastTarget = (next.serverKey, next.head)
    }

    /// 이벤트 흐름이 끊겼다 이어졌다. 놓친 답과 허락·질문을 조회해 맞춘다.
    func eventsRestarted() {
        guard let call, let desk = call.desk else { return }
        Task { await desk.recover() }
        Task { await self.syncAttention(call, topicID: desk.topicID) }
    }

    /// 보안 입력 카드가 생기거나 없어졌다. 서버 이벤트가 없어 목록을 읽는 쪽이 알린다.
    /// `topicID`가 `nil`이고 `open`이 거짓이면 목록 읽기를 멈춘 것이라 닫힌 것으로 본다.
    func secureInputsChanged(topicID: String?, open: Bool) {
        if open { secureTopicID = topicID } else if topicID == nil || topicID == secureTopicID { secureTopicID = nil }
        guard let call, let current = call.desk?.topicID else { return }
        guard topicID == current || (topicID == nil && !open) else { return }
        guard call.attention.secureInput != open else { return }
        call.attention.secureInput = open
        attentionChanged(call)
    }

    func terminalClosed() {
        if !preferences.keepsWhenClosed { end(.terminalClosed) }
    }

    func voiceTurnedOff() {
        end(.turnedOff)
        settings = nil
        show(.idle)
    }

    /// 앱 종료 직전. 엔진에 끝내라는 명령은 이 함수 안에서 나가고 나머지 정리는 이어서 한다.
    func shutDown() { end(.appQuit) }

    // MARK: 서버 이벤트

    func handle(_ event: HejoEvent) {
        if case .topicUpdated(let data) = event { noteCreated(data) }
        guard let call, let desk = call.desk, event.voiceTopicID == desk.topicID else { return }
        desk.handle(event)
        call.attention.apply(event, topicID: desk.topicID, head: call.head)
        attentionChanged(call)
    }

    func quiets(_ event: HejoEvent) -> Bool {
        VoiceQuietRules.quiets(event, inCall: call != nil, topicID: call?.desk?.topicID)
    }

    // MARK: 통화 열기

    private func open(_ call: Call) async {
        do {
            guard isCurrent(call) else { return }
            let voice = try await call.context.server.check(head: call.head)
            guard isCurrent(call) else { return }
            settings = voice
            // 관제실 번호가 없는 응답은 옛 플러그인이다.
            guard let projectID = call.context.projectID else { throw VoiceSessionBlock.unsupported }
            let topic = try await prepareTopic(call, projectID: projectID)
            guard isCurrent(call) else { return }
            topicID = topic.id
            topicServerKey = call.context.serverKey
            call.desk = makeDesk(call, topicID: topic.id)
            call.attention.secureInput = secureTopicID == topic.id
            var history: [VoiceHistoryItem] = []
            if !topic.isNew {
                await syncAttention(call, topicID: topic.id)
                // 최근 글은 통화의 참고일 뿐이라 읽지 못해도 통화를 연다.
                history = Self.history(from: (try? await call.context.server.recentMessages(topicID: topic.id)) ?? [], head: call.head)
                guard isCurrent(call) else { return }
            }
            let engine = makeEngine()
            call.engine = engine
            engine.onMessage = { [weak self, weak call] message in
                guard let self, let call else { return .refused(code: "ended") }
                return await self.receive(message, from: call)
            }
            try await engine.start(greeting: preferences.greeting, history: history)
            // 여는 사이 끊겼으면 이제 막 열린 마이크가 남지 않게 다시 닫는다.
            guard isCurrent(call) else { return await engine.stop() }
            call.engineReady = true
            if let on = call.muteWanted { send(.mute(on), to: call) }
            if deepNext { send(.deepNext(true), to: call) }
            attentionChanged(call)
            if call.connectedAt == nil {
                noteActivity(call)
                watchIdle(call)
            }
        } catch {
            guard isCurrent(call) else {
                await call.engine?.stop()
                return
            }
            refuse(call, error)
        }
    }

    private func isCurrent(_ call: Call) -> Bool { self.call === call }

    /// 같은 서버·같은 날·같은 관제실의 살아 있는 음성 주제면 이어 쓰고, 아니면 새로 만든다.
    private func prepareTopic(_ call: Call, projectID: String) async throws -> (id: String, isNew: Bool) {
        let now = clock.date()
        let day = VoiceTopicName.day(now, calendar: calendar)
        let key = call.context.serverKey
        if let last = preferences.lastTopic, last.serverKey == key, last.day == day {
            do {
                let topic = try await call.context.server.topic(id: last.topicID)
                if !topic.archived, topic.projectID == projectID { return (topic.id, false) }
            } catch HejoError.notFound {
                // 지워졌다. 다른 실패는 주제가 있는지 모르므로 새로 만들지 않고 시작을 멈춘다.
            }
        }
        let title = VoiceTopicName.title(now, calendar: calendar)
        // 앞 통화가 만들던 것이 아직 끝나지 않았으면 그 결과를 함께 기다린다.
        if let running = creation, let task = running.task, running.serverKey == key, running.projectID == projectID, running.day == day {
            return (try await task.value, true)
        }
        let creation = TopicCreation(serverKey: key, projectID: projectID, title: title, day: day)
        self.creation = creation
        let server = call.context.server
        let task = Task { () throws -> String in
            defer { creation.task = nil }
            do {
                let topic = try await server.createVoiceTopic(projectID: projectID, title: title)
                self.remember(topic.id, creation)
                return topic.id
            } catch {
                if let found = creation.foundID { return found }
                // 만들어졌는지 모르면 기억해 두고, 뒤늦은 이벤트로 알게 되면 다음 통화가 그 주제를 쓴다.
                if !HeadRebuildRequests.outcomeUnknown(error), self.creation === creation { self.creation = nil }
                throw error
            }
        }
        creation.task = task
        return (try await task.value, true)
    }

    private func remember(_ id: String, _ creation: TopicCreation) {
        preferences.lastTopic = .init(serverKey: creation.serverKey, topicID: id, day: creation.day)
        if self.creation === creation { self.creation = nil }
    }

    private func noteCreated(_ data: TopicUpdatedData) {
        guard let creation, data.reason == .created, !data.topic.archived, creation.serverKey == context?.serverKey,
              data.topic.projectID == creation.projectID, data.topic.title == creation.title else { return }
        creation.foundID = data.topic.id
        remember(data.topic.id, creation)
    }

    private func makeDesk(_ call: Call, topicID: String) -> VoiceTurnDesk {
        VoiceTurnDesk(
            topicID: topicID, head: call.head, server: call.context.server, clock: clock, makeMessageID: makeMessageID,
            post: { [weak self, weak call] update in
                guard let self, let call, self.isCurrent(call) else { return }
                self.send(.turn(update), to: call)
            },
            onWork: { [weak self, weak call] in
                if let self, let call { self.noteActivity(call) }
            })
    }

    /// 이 주제에서 나눈 끝난 글만, 뒤에서부터 정해진 만큼.
    static func history(from messages: [Message], head: String) -> [VoiceHistoryItem] {
        messages.compactMap { message -> VoiceHistoryItem? in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard message.state == .completed, !text.isEmpty,
                  message.authorKind == .user || message.authorProfile == head else { return nil }
            return VoiceHistoryItem(
                role: message.authorKind == .user ? .user : .assistant, text: String(text.prefix(historyCharacters)))
        }.suffix(historyCount)
    }

    // MARK: 통화 끝내기

    private func end(_ reason: VoiceEndReason) {
        if let call { finish(call, reason: reason, phase: .idle) }
    }

    /// 통화를 놓는다. 이 함수가 돌아온 뒤 온 메시지·이벤트·늦은 응답은 이 통화에 아무 영향이 없다.
    private func finish(_ call: Call, reason: VoiceEndReason, phase next: VoicePhase) {
        guard isCurrent(call) else { return }
        self.call = nil
        call.idleWatch?.cancel()
        call.offlineWatch?.cancel()
        call.desk?.close()
        if let engine = call.engine {
            if call.engineReady { engine.send(.end) }
            let before = closing
            closing = Task {
                await engine.stop()
                await before?.value
            }
        }
        if let connectedAt = call.connectedAt, let topicID = call.desk?.topicID {
            lastEnded = VoiceEndedRecord(
                topicID: topicID, endedAt: clock.date(), duration: max(0, clock.uptime() - connectedAt), reason: reason)
        }
        startedAt = nil
        muted = false
        deepNext = false
        caption = nil
        show(next)
    }

    private func show(_ next: VoicePhase) {
        if phase != next { phase = next }
    }

    /// 막힌 통화를 끝내고 이유를 보인다. 자동으로 다시 시도하지 않는다.
    private func refuse(_ call: Call, _ error: any Error) {
        let next = Self.refusal(error).phase
        finish(call, reason: .connectionLost, phase: next)
        guard next == .needsSetup(.enable) else { return }
        // 켜기 안내에 지금 계정 방식을 보이려고 읽기만 한다.
        let context = call.context
        Task {
            guard let voice = try? await context.server.settings(), self.context?.serverKey == context.serverKey,
                  self.context?.head == context.head else { return }
            self.settings = voice
        }
    }

    /// 실패를 화면 상태와, 웹 보기에 줄 짧은 코드로 바꾼다. 오류 원문은 어느 쪽에도 싣지 않는다.
    static func refusal(_ error: any Error) -> (phase: VoicePhase, code: String) {
        if let error = error as? VoiceEngineError {
            return switch error {
            case .microphoneDenied: (.needsSetup(.microphoneDenied), "microphone_denied")
            case .microphoneTimeout: (.failed(.microphoneTimeout), "microphone_timeout")
            case .loadFailed: (.failed(.startFailed), "start_failed")
            }
        }
        let block: VoiceSessionBlock
        if let known = error as? VoiceSessionBlock {
            block = known
        } else if let error = error as? HejoError, error.serverMessage?.code == "head_not_assigned" {
            block = .headMissing
        } else if let error = error as? HejoError, error.isUnsupportedByServer {
            block = .unsupported
        } else {
            block = .failed
        }
        return switch block {
        case .headMissing: (.needsSetup(.headMissing), "head_missing")
        case .headChanged: (.failed(.startFailed), "head_changed")
        case .notEnabled: (.needsSetup(.enable), "not_enabled")
        case .unsupported: (.needsSetup(.unsupported), "unsupported")
        case .signIn: (.needsSetup(.signIn), "sign_in")
        case .costProtection: (.failed(.costProtection), "cost_protection")
        case .quota: (.failed(.quota), "quota")
        case .failed: (.failed(.startFailed), "start_failed")
        }
    }

    // MARK: 엔진 메시지

    private func receive(_ message: VoiceEngineMessage, from call: Call) async -> VoiceEngineReply {
        guard isCurrent(call) else { return .refused(code: "ended") }
        switch message {
        case .session(let sdp, let history):
            do {
                let answer = try await call.context.server.openSession(head: call.head, sdp: sdp, history: history)
                guard isCurrent(call) else { return .refused(code: "ended") }
                return .session(sdp: answer.sdp, protocol: answer.protocol)
            } catch {
                guard isCurrent(call) else { return .refused(code: "ended") }
                refuse(call, error)
                return .refused(code: Self.refusal(error).code)
            }
        case .delegate(let prompt, let context, let route, let action):
            guard let desk = call.desk else { return .refused(code: "ended") }
            if route == .deep { deepNext = false }
            return await desk.delegate(prompt: prompt, context: context, route: route, action: action)
        case .cancel(let turnID):
            await call.desk?.cancel(turnID: turnID)
        case .phase(let name, let deep):
            enginePhaseChanged(call, name: name, deep: deep)
        case .muted(let on):
            muted = on
            if call.muteWanted == on { call.muteWanted = nil }
        case .caption(let line):
            caption = line.text.isEmpty ? nil : line
            noteActivity(call)
        case .ended(let reason, let code):
            ended(call, reason: reason, code: code)
        }
        return .none
    }

    private func enginePhaseChanged(_ call: Call, name: String, deep: Bool) {
        switch name {
        case "listening": call.enginePhase = .listening
        case "thinking": call.enginePhase = .thinking(deep: deep)
        case "speaking": call.enginePhase = .speaking(deep: deep)
        case "asking": break  // 열린 허락·질문은 앱이 직접 센다
        default: return
        }
        noteActivity(call)
        if call.connectedAt == nil {
            call.connectedAt = clock.uptime()
            startedAt = clock.date()
            watchIdle(call)
        }
        showCallPhase(call)
    }

    private func ended(_ call: Call, reason: VoiceEngineMessage.EndReason, code: String?) {
        switch (reason, code) {
        case (.user, _): finish(call, reason: .user, phase: .idle)
        case (.voice, _): finish(call, reason: .spoken, phase: .idle)
        case (.error, "microphone_denied"): finish(call, reason: .connectionLost, phase: .needsSetup(.microphoneDenied))
        case (.error, "microphone_timeout"): finish(call, reason: .connectionLost, phase: .failed(.microphoneTimeout))
        case (.error, _):
            // 연결된 뒤의 실패는 코드와 관계없이 '끊김'이다.
            let lost = code == "connection_lost" || call.connectedAt != nil
            finish(call, reason: .connectionLost, phase: .failed(lost ? .connectionLost : .startFailed))
        }
    }

    private func send(_ command: VoiceEngineCommand, to call: Call) {
        if call.engineReady { call.engine?.send(command) }
    }

    // MARK: 허락·질문

    private func attentionChanged(_ call: Call) {
        let open = call.attention.isOpen
        if call.engineReady, open != call.attentionSent {
            call.attentionSent = open
            noteActivity(call)
            send(.attention(open: open), to: call)
        }
        showCallPhase(call)
    }

    private func showCallPhase(_ call: Call) {
        guard isCurrent(call), call.connectedAt != nil else { return }
        show(call.attention.isOpen ? .asking : call.enginePhase)
    }

    /// 주제에 열려 있는 허락·질문을 조회해 맞춘다. 조회하는 사이 이벤트가 왔으면 낡은 답일 수 있어 다시 읽는다.
    private func syncAttention(_ call: Call, topicID: String) async {
        for _ in 0..<3 {
            let revision = call.attention.revision
            guard let topic = try? await call.context.server.topic(id: topicID), isCurrent(call) else { return }
            guard revision == call.attention.revision else { continue }
            call.attention.sync(topic)
            return attentionChanged(call)
        }
    }

    // MARK: 자동 끊기

    private func noteActivity(_ call: Call) { call.lastActivity = clock.uptime() }

    private func watchIdle(_ call: Call) {
        call.idleWatch?.cancel()
        call.idleWatch = Task { [weak self, weak call, clock] in
            while !Task.isCancelled {
                guard let call, let wait = self?.nextIdleCheck(call) else { return }
                do { try await clock.sleep(wait) } catch { return }
            }
        }
    }

    /// 다음에 볼 때까지의 초. 끊었으면 `nil`.
    private func nextIdleCheck(_ call: Call) -> TimeInterval? {
        guard isCurrent(call) else { return nil }
        let connected = call.connectedAt != nil
        if connected, isBusy(call) { noteActivity(call) }
        let remaining = call.lastActivity + (connected ? call.idleLimit : Self.connectLimit) - clock.uptime()
        if remaining > 0 { return remaining }
        finish(call, reason: .idle, phase: connected ? .idle : .failed(.startFailed))
        return nil
    }

    /// 말하거나 일하거나 사용자의 답을 기다리는 중인가. 이때는 조용해도 끊지 않는다.
    private func isBusy(_ call: Call) -> Bool {
        if call.attention.isOpen || call.desk?.isWorking == true { return true }
        switch call.enginePhase {
        case .thinking, .speaking: return true
        default: return false
        }
    }

    private func watchOffline(_ call: Call) {
        call.offlineWatch?.cancel()
        call.offlineWatch = Task { [weak self, weak call, clock] in
            do { try await clock.sleep(Self.offlineLimit) } catch { return }
            guard !Task.isCancelled, let self, let call, self.context == nil else { return }
            self.finish(call, reason: .connectionLost, phase: .failed(.connectionLost))
        }
    }
}

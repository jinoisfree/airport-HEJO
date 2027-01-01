// 통화 하나가 헤드에게 넘긴 요청과 그 답. 서버의 전달·메시지 id는 여기서만 알고, 웹 보기에는 `t1`부터 매긴 번호만 나간다.
import Foundation
import HejoCore

@MainActor
final class VoiceTurnDesk {
    /// 답 글을 묶어 보내는 간격. 새 턴의 첫 소식이 `delegate`의 답보다 먼저 닿지 않게 하는 여유이기도 하다.
    static let flushInterval: TimeInterval = 0.08
    /// 결과를 모르는 전송을 같은 번호로 한 번 더 보내기 전에 기다리는 시간.
    static let retryDelay: TimeInterval = 1
    /// 답이 끝났는데 끼워 넣은 전달의 끝 소식이 없을 때 기다리는 시간(서버는 끼워 넣기 실패를 이벤트로 알리지 않는다).
    static let steerGrace: TimeInterval = 3
    static let recoverDelay: TimeInterval = 2
    private static let recoverAttempts = 3
    private static let earlyLimit = 4000

    private final class Turn {
        struct Reply {
            let messageID: String
            var text = VoiceReplyText()
        }

        let id: String
        /// 아직 끝나지 않은 전달 id → 진행 중인 답에 끼워 넣은 것인가.
        var deliveries: [String: Bool]
        /// 이 턴의 답 메시지들. 끼워 넣은 말이 따로 답을 받으면 둘 이상이다.
        var replies: [Reply] = []
        var state = VoiceTurnUpdate.State.queued
        /// 마지막 답이 끝난 결과.
        var outcome: VoiceTurnUpdate.State?
        var activities: [(id: String, kind: String)] = []
        /// 이 턴에 덧붙이는 전송이 나가 있는 동안은 답이 끝나도 닫지 않는다.
        var holds = 0
        var lastSent: VoiceTurnUpdate?

        init(id: String, deliveryID: String) {
            self.id = id
            deliveries = [deliveryID: false]
        }

        var started: Bool { !replies.isEmpty }

        var update: VoiceTurnUpdate {
            VoiceTurnUpdate(
                id: id, state: state,
                text: replies.map(\.text.text).filter { !$0.isEmpty }.joined(separator: "\n\n"),
                activity: state == .running ? activities.last?.kind : nil)
        }
    }

    let topicID: String
    let head: String
    /// 같은 서버에 다시 연결되면 새 연결로 바뀐다.
    var server: any VoiceCallServer

    private let clock: VoiceCallClock
    private let makeMessageID: () -> String
    private let post: (VoiceTurnUpdate) -> Void
    /// 헤드의 일이 시작되거나 끝났을 때.
    private let onWork: () -> Void

    private var turns: [Turn] = []
    private var turnCount = 0
    /// 시작 전에 취소한 전달. 시작하면 멈춘다.
    private var abandoned: Set<String> = []
    private var work = HeadDeliveryWatch()
    private var sending = false
    /// 보내는 동안 먼저 도착한, 주인을 모르는 이벤트.
    private var early: [HejoEvent] = []
    private var missedWhileSending = false
    private var outbox: [Turn] = []
    private var flushTask: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var closed = false

    init(
        topicID: String, head: String, server: any VoiceCallServer, clock: VoiceCallClock,
        makeMessageID: @escaping () -> String, post: @escaping (VoiceTurnUpdate) -> Void, onWork: @escaping () -> Void
    ) {
        self.topicID = topicID
        self.head = head
        self.server = server
        self.clock = clock
        self.makeMessageID = makeMessageID
        self.post = post
        self.onWork = onWork
        work.reset(profile: head)
    }

    /// 헤드가 이 주제에서 일하는 중인가(글로 보낸 일 포함).
    var isWorking: Bool { sending || !turns.isEmpty || work.activeTopicID != nil }

    /// 통화가 끝났다. 진행 중인 답은 멈추지 않고(글로 남는다) 웹 보기에는 더 알리지 않는다.
    func close() {
        closed = true
        flushTask?.cancel()
        flushTask = nil
        outbox = []
    }

    // MARK: 웹 보기의 요청

    func delegate(
        prompt: String, context: String, route: VoiceRoute, action: VoiceEngineMessage.Action
    ) async -> VoiceEngineReply {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .refused(code: "empty") }
        return await inOrder {
            await self.submit(text, voice: VoiceSend(route: route, context: context), action: action)
        }
    }

    func cancel(turnID: String) async {
        await inOrder {
            guard !self.closed, let turn = self.turns.first(where: { $0.id == turnID }) else { return }
            await self.stop([turn])
        }
    }

    /// 중단은 전달이 아니라 헤드 전체에 걸리므로, 보내기와 중단이 엇갈려 새 답을 멈추지 않게 온 순서대로 하나씩 한다.
    private func inOrder<T: Sendable>(_ body: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await body()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    private func submit(_ text: String, voice: VoiceSend, action: VoiceEngineMessage.Action) async -> VoiceEngineReply {
        guard !closed else { return .refused(code: "ended") }
        if action == .replace { await stop(turns) }
        guard !closed else { return .refused(code: "ended") }  // 앞의 답을 멈추는 사이 끊었다.
        let target = action == .append ? turns.last : nil
        target?.holds += 1
        sending = true
        onWork()
        let result = await send(text, voice: voice, steer: target != nil)
        sending = false
        guard !closed else { return .refused(code: "send_failed") }  // 끊은 통화의 턴은 더 잇지 않는다.
        target?.holds -= 1
        let waiting = early
        early = []
        defer { onWork() }

        let delivery = result?.deliveries.first { $0.recipientProfile == head }
        var turn: Turn?
        if let target {
            if let delivery, delivery.state == .running, let replyID = delivery.replyMessageID,
               target.replies.last.map({ $0.messageID == replyID }) ?? true {
                target.deliveries[delivery.id] = true
                begin(target, messageID: replyID)
                turn = target
            }
            settle(target)
        }
        guard let delivery else { return .refused(code: "send_failed") }
        // 새 턴의 첫 소식이 이 요청의 답보다 앞서지 않게, 밀린 것은 지금 보내고 간격을 새로 잰다.
        flushNow()
        if turn == nil {
            turnCount += 1
            let fresh = Turn(id: "t\(turnCount)", deliveryID: delivery.id)
            turns.append(fresh)
            push(fresh)
            turn = fresh
        }
        guard let turn else { return .refused(code: "send_failed") }
        for event in waiting { route(event, keepUnknown: false) }
        if missedWhileSending {
            missedWhileSending = false
            Task { await self.recover() }
        }
        return .turn(id: turn.id)
    }

    /// 끼워 넣기가 거절되면 새 글로 보낸다. 결과를 모르는 실패는 같은 번호로 한 번만 더 보낸다(서버가 처음 응답을 돌려준다).
    private func send(_ text: String, voice: VoiceSend, steer: Bool) async -> SendResult? {
        let id = makeMessageID()
        for attempt in 0...1 {
            do {
                return try await server.send(
                    topicID: topicID, head: head, text: text, clientMessageID: id, voice: voice, mode: steer ? .steer : nil)
            } catch {
                guard !closed else { return nil }  // 기다리는 사이 끊었으면 새 글로도 다시 보내지 않는다.
                guard HeadRebuildRequests.outcomeUnknown(error) else {
                    return steer ? await send(text, voice: voice, steer: false) : nil
                }
                if attempt == 0 { try? await clock.sleep(Self.retryDelay) }
                guard !closed else { return nil }
            }
        }
        return nil
    }

    /// 시작한 답은 중단을 보내고 서버의 끝 소식을 기다린다. 아직 대기 중인 것은 서버가 멈추지 못해 시작할 때 멈춘다.
    private func stop(_ list: [Turn]) async {
        for turn in list where !turn.started {
            abandoned.formUnion(turn.deliveries.keys)
            finish(turn, .cancelled)
        }
        if list.contains(where: \.started) { try? await server.interrupt(topicID: topicID, head: head) }
    }

    // MARK: 이벤트

    /// 이 주제의 이벤트만 받는다.
    func handle(_ event: HejoEvent) {
        guard !closed else { return }
        let working = isWorking
        work.observe(event)
        route(event, keepUnknown: sending)
        if working != isWorking { onWork() }
    }

    private func route(_ event: HejoEvent, keepUnknown: Bool) {
        switch event {
        case .messageCreated(let data):
            let message = data.message
            guard !message.replyPart, message.authorKind == .agent, message.authorProfile == head, let deliveryID = message.deliveryID else { return }
            if abandoned.contains(deliveryID) { return stopAbandoned(deliveryID) }
            guard let turn = turn(deliveryID: deliveryID, messageID: message.id) else { return keep(event, keepUnknown) }
            begin(turn, messageID: message.id)
        case .messageDelta(let data):
            guard data.authorProfile == head else { return }
            guard let turn = turn(deliveryID: data.deliveryID, messageID: data.messageID) else { return keep(event, keepUnknown) }
            begin(turn, messageID: data.messageID)
            edit(turn, data.messageID) { $0.add(index: data.index, text: data.text) }
        case .messageActivity(let data):
            guard data.authorProfile == head else { return }
            guard let turn = turn(deliveryID: data.deliveryID, messageID: data.messageID) else { return keep(event, keepUnknown) }
            begin(turn, messageID: data.messageID)
            turn.activities.removeAll { $0.id == data.activity.id }
            if data.activity.state == .running { turn.activities.append((data.activity.id, data.activity.kind.rawValue)) }
            push(turn)
        case .messageCompleted(let data):
            guard data.message.state != .streaming, !data.message.replyPart, data.delivery.recipientProfile == head else { return }
            abandoned.remove(data.delivery.id)
            guard let turn = turn(deliveryID: data.delivery.id, messageID: data.message.id) else { return keep(event, keepUnknown) }
            complete(turn, message: data.message, deliveryID: data.delivery.id)
        default:
            break
        }
    }

    private func keep(_ event: HejoEvent, _ wanted: Bool) {
        if wanted, early.count < Self.earlyLimit { early.append(event) }
    }

    private func turn(deliveryID: String, messageID: String) -> Turn? {
        turns.first { $0.deliveries[deliveryID] != nil || $0.replies.contains { $0.messageID == messageID } }
    }

    /// 취소한 전달이 시작됐다. 뒤따라온 끝 소식이 있으면(다시 받은 이벤트) 멈출 것이 없다.
    private func stopAbandoned(_ deliveryID: String) {
        Task {
            guard self.abandoned.remove(deliveryID) != nil, !self.closed else { return }
            try? await self.server.interrupt(topicID: self.topicID, head: self.head)
        }
    }

    /// 답이 시작됐다. 끼워 넣은 말이 따로 답을 받기 시작하면 같은 턴의 다음 글로 잇는다.
    private func begin(_ turn: Turn, messageID: String) {
        guard !turn.replies.contains(where: { $0.messageID == messageID }) else { return }
        turn.replies.append(.init(messageID: messageID))
        turn.outcome = nil
        turn.state = .running
        push(turn)
    }

    private func edit(_ turn: Turn, _ messageID: String, _ change: (inout VoiceReplyText) -> Void) {
        guard let index = turn.replies.firstIndex(where: { $0.messageID == messageID }) else { return }
        change(&turn.replies[index].text)
        push(turn)
    }

    private func complete(_ turn: Turn, message: Message, deliveryID: String?) {
        begin(turn, messageID: message.id)
        edit(turn, message.id) { $0.complete(message.text) }
        for id in [deliveryID, message.deliveryID].compactMap(\.self) { turn.deliveries[id] = nil }
        if turn.replies.last?.messageID == message.id {
            turn.activities = []
            turn.outcome = switch message.state {
            case .failed: .failed
            case .cancelled: .cancelled
            case .completed, .streaming: .done
            }
        }
        settle(turn)
    }

    /// 남은 전달이 없으면 턴을 닫는다. 끼워 넣은 전달만 남았으면 따로 답이 시작되는지 잠깐 본다.
    private func settle(_ turn: Turn) {
        guard turn.holds == 0, let outcome = turn.outcome, turns.contains(where: { $0 === turn }) else { return }
        if turn.deliveries.isEmpty { return finish(turn, outcome) }
        guard turn.deliveries.values.allSatisfy(\.self) else { return }
        let replies = turn.replies.count
        Task { [weak self] in
            try? await self?.clock.sleep(Self.steerGrace)
            guard let self, !self.closed, turn.holds == 0, turn.replies.count == replies,
                  let outcome = turn.outcome, self.turns.contains(where: { $0 === turn }) else { return }
            self.finish(turn, outcome)
        }
    }

    private func finish(_ turn: Turn, _ state: VoiceTurnUpdate.State) {
        turn.state = state
        turns.removeAll { $0 === turn }
        push(turn)
        onWork()
    }

    // MARK: 놓친 이벤트

    /// 이벤트가 끊겼다 이어졌다. 진행 중인 턴을 최근 글과 맞춘다.
    func recover() async {
        if sending { missedWhileSending = true }
        for attempt in 1...Self.recoverAttempts {
            guard !closed else { return }
            for turn in turns { for index in turn.replies.indices { turn.replies[index].text.willFetch() } }
            if let messages = try? await server.recentMessages(topicID: topicID) {
                if !closed { apply(messages.filter { $0.authorKind == .agent && $0.authorProfile == head }) }
                return
            }
            if attempt < Self.recoverAttempts { try? await clock.sleep(Self.recoverDelay) }
        }
    }

    private func apply(_ messages: [Message]) {
        for message in messages where !message.replyPart {
            guard let turn = turn(deliveryID: message.deliveryID ?? "", messageID: message.id) else { continue }
            if message.state == .streaming {
                begin(turn, messageID: message.id)
                edit(turn, message.id) { $0.fetched(message.text) }
            } else {
                complete(turn, message: message, deliveryID: message.deliveryID)
            }
        }
        work.reset(profile: head)
        if messages.contains(where: { $0.state == .streaming }) { work.seed(topicIDs: [topicID]) }
        onWork()
    }

    // MARK: 웹 보기로 보내기

    private func push(_ turn: Turn) {
        guard !closed else { return }
        if !outbox.contains(where: { $0 === turn }) { outbox.append(turn) }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self, clock] in
            do { try await clock.sleep(Self.flushInterval) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flushNow()
        }
    }

    private func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        let ready = outbox
        outbox = []
        guard !closed else { return }
        for turn in ready {
            let update = turn.update
            guard update != turn.lastSent else { continue }
            turn.lastSent = update
            post(update)
        }
    }
}

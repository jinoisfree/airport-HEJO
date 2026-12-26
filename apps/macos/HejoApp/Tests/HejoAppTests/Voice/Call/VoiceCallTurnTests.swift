// 요청 넘기기, 이벤트 → 답 글, 허락·질문·보안 입력, 알림 억제, 웹 보기로 새면 안 되는 값(T-06).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 중단 요청도 붙잡을 수 있는 서버. 나머지는 `FakeVoiceServer`에 넘긴다.
@MainActor
private final class HeldStopServer: VoiceCallServer {
    let base = FakeVoiceServer()
    var stopGate: VoiceTestGate?

    func settings() async throws -> HeadVoice { try await base.settings() }
    func enable() async throws -> HeadVoice { try await base.enable() }
    func check(head: String) async throws -> HeadVoice { try await base.check(head: head) }
    func openSession(head: String, sdp: String, history: [VoiceHistoryItem]) async throws -> VoiceSessionAnswer {
        try await base.openSession(head: head, sdp: sdp, history: history)
    }
    func topic(id: String) async throws -> Topic { try await base.topic(id: id) }
    func createVoiceTopic(projectID: String, title: String) async throws -> Topic {
        try await base.createVoiceTopic(projectID: projectID, title: title)
    }
    func recentMessages(topicID: String) async throws -> [Message] { try await base.recentMessages(topicID: topicID) }
    func send(
        topicID: String, head: String, text: String, clientMessageID: String, voice: VoiceSend, mode: SendMode?
    ) async throws -> SendResult {
        try await base.send(topicID: topicID, head: head, text: text, clientMessageID: clientMessageID, voice: voice, mode: mode)
    }
    func interrupt(topicID: String, head: String) async throws {
        try await base.interrupt(topicID: topicID, head: head)
        await stopGate?.pass()
    }
}

/// 통화 모델 없이 `VoiceTurnDesk`만 세워, 서버를 기다리는 사이에 끊어 본다.
@MainActor
private final class DeskBench {
    let time = ManualVoiceClock()
    let server = HeldStopServer()
    private(set) var desk: VoiceTurnDesk!
    private(set) var updates: [VoiceTurnUpdate] = []
    private(set) var work = 0
    /// 끊을 때 기다리던 요청이 받은 답.
    private(set) var reply: VoiceEngineReply?
    private let gate = VoiceTestGate()

    init() { desk = makeDesk() }

    func makeDesk() -> VoiceTurnDesk {
        VoiceTurnDesk(
            topicID: "MARK-topic-1", head: VoiceBench.head, server: server, clock: time.clock,
            makeMessageID: { UUID().uuidString }, post: { [unowned self] in updates.append($0) }, onWork: { [unowned self] in work += 1 })
    }

    /// 첫 요청의 답이 시작된 데까지 간다.
    func begin() async {
        #expect(await desk.delegate(prompt: "하나", context: "", route: .fast, action: .new) == .turn(id: "t1"))
        desk.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
    }

    /// '옛말'을 넘기고 서버를 기다리는 사이에 끊는다.
    func hangUp(during waiting: VoiceCallTurnTests.Waiting) async {
        await begin()
        if waiting == .stop { server.stopGate = gate } else { server.base.sendGate = gate }
        server.base.sendResults = switch waiting {
        case .stop: []
        case .refusedSteer: [.failure(HejoError.invalidRequest(ServerMessage(code: "invalid_request")))]
        case .unsureSteer, .retry: [.failure(HejoError.connectionFailed(.timeout))]
        case .acceptedSteer: [.success(VoiceBench.sent("MARK-steer", state: .running, reply: "MARK-m"))]
        }
        let action: VoiceEngineMessage.Action = switch waiting {
        case .stop: .replace
        case .refusedSteer, .unsureSteer, .acceptedSteer: .append
        case .retry: .new
        }
        Task { reply = await desk.delegate(prompt: "옛말", context: "", route: .fast, action: action) }
        #expect(await waitUntil { self.gate.arrivals == 1 })
        if waiting == .retry {
            gate.open()
            #expect(await waitUntil { self.time.isSleeping(atLeast: VoiceTurnDesk.retryDelay) })
        }
        // 기다리는 사이 앞 답이 끝나도, 끊은 뒤에 턴을 닫으며 알리지 않아야 한다.
        desk.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "첫 답"))
        desk.close()
    }

    /// 기다리던 것을 풀고 그 요청이 끝날 때까지 시계를 돌린다.
    func release() async -> Bool {
        gate.open()
        return await waitUntil {
            self.time.advance(VoiceTurnDesk.retryDelay)
            return self.reply != nil
        }
    }
}

@MainActor
struct VoiceCallTurnTests {
    private func connected() async -> VoiceBench {
        let bench = VoiceBench()
        await bench.connect()
        return bench
    }

    private func done(_ bench: VoiceBench, _ id: String) -> VoiceTurnUpdate? {
        bench.engine.turns.last { $0.id == id }
    }

    // MARK: 보내기

    @Test("새 요청은 앱이 매긴 번호로 답하고 음성 표시와 전송 번호를 붙인다")
    func newRequest() async {
        let bench = await connected()
        #expect(await bench.delegate(" 오늘 일정 ", route: .deep) == .turn(id: "t1"))
        #expect(bench.server.sent == [.init(
            topicID: "MARK-topic-1", head: VoiceBench.head, text: "오늘 일정", clientMessageID: "cmid-1",
            voice: VoiceSend(route: .deep, context: "사용자: 안녕"), mode: nil)])
        #expect(await bench.delegate("다음") == .turn(id: "t2"))
        #expect(await bench.delegate("  ") == .refused(code: "empty"))
    }

    @Test("조각을 번호 순서로 모아 누적 글로 묶어 보내고 완료 본문으로 확정한다")
    func streaming() async {
        let bench = await connected()
        await bench.delegate()
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.activity(.running, kind: .tool, "MARK-m", delivery: "MARK-dlv-1"))
        #expect(bench.engine.turns.isEmpty)
        #expect(await bench.settle { bench.engine.turns.last == .init(id: "t1", state: .running, text: "", activity: "tool") })
        bench.model.handle(VoiceBench.activity(.done, kind: .tool, "MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.delta(1, "일정은 ", "MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.delta(0, "오늘 ", "MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.delta(0, "오늘 ", "MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.delta(2, "둘", "MARK-m", delivery: "MARK-dlv-1"))
        #expect(await bench.settle { bench.engine.turns.last == .init(id: "t1", state: .running, text: "오늘 일정은 둘", activity: nil) })
        #expect(bench.engine.turns.count == 2)  // 조각 셋이 한 번으로 묶였다
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "오늘 일정은 둘이에요."))
        #expect(await bench.settle { bench.engine.turns.last == .init(id: "t1", state: .done, text: "오늘 일정은 둘이에요.", activity: nil) })
    }

    @Test("실패와 취소도 알리고 오류 글은 싣지 않는다")
    func failures() async {
        let bench = await connected()
        await bench.delegate()
        bench.model.handle(VoiceBench.completed("MARK-a", delivery: "MARK-dlv-1", text: "하다가", state: .failed))
        #expect(await bench.settle { bench.engine.turns.last == .init(id: "t1", state: .failed, text: "하다가", activity: nil) })
        await bench.delegate()
        bench.model.handle(VoiceBench.completed("MARK-b", delivery: "MARK-dlv-2", text: "", state: .cancelled))
        #expect(await bench.settle { bench.engine.turns.last?.id == "t2" && bench.engine.turns.last?.state == .cancelled })
    }

    @Test("다른 주제·다른 직원·이 통화가 보내지 않은 전달의 답은 쓰지 않는다")
    func ignoresOthers() async {
        let bench = await connected()
        await bench.delegate()
        bench.model.handle(VoiceBench.began("MARK-x", delivery: "MARK-dlv-1", topic: "MARK-elsewhere"))
        bench.model.handle(VoiceBench.delta(0, "남의 글", "MARK-x", delivery: "MARK-dlv-1", topic: "MARK-elsewhere"))
        bench.model.handle(VoiceBench.delta(0, "남의 글", "MARK-y", delivery: "MARK-dlv-1", author: "MARK-other"))
        bench.model.handle(VoiceBench.delta(0, "남의 글", "MARK-z", delivery: "MARK-typed"))
        bench.model.handle(VoiceBench.completed("MARK-z", delivery: "MARK-typed", text: "남의 글"))
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "내 답"))
        #expect(await bench.settle { bench.engine.turns.last?.state == .done })
        #expect(bench.engine.turns.allSatisfy { $0.id == "t1" && !$0.text.contains("남의") })
    }

    @Test("보내는 동안 먼저 온 답 이벤트를 잃지 않고, 답 번호보다 먼저 알리지도 않는다")
    func eventsBeforeResponse() async {
        let bench = await connected()
        let gate = VoiceTestGate()
        bench.server.sendGate = gate
        let engine = bench.engine
        let asked = Task { await engine.post(.delegate(prompt: "질문", context: "", route: .fast, action: .new)) }
        #expect(await waitUntil { gate.arrivals == 1 })
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.delta(0, "빠른 답", "MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "빠른 답."))
        gate.open()
        #expect(await asked.value == .turn(id: "t1"))
        #expect(engine.turns.isEmpty)
        #expect(await bench.settle { engine.turns.last == .init(id: "t1", state: .done, text: "빠른 답.", activity: nil) })
    }

    @Test("결과를 모르는 전송은 같은 번호로 한 번만 더 보낸다")
    func retryOnce() async {
        let bench = await connected()
        bench.server.sendResults = [.failure(HejoError.connectionFailed(.timeout))]
        let engine = bench.engine
        let asked = Task { await engine.post(.delegate(prompt: "질문", context: "", route: .fast, action: .new)) }
        #expect(await waitUntil { bench.server.sent.count == 1 && bench.time.isSleeping(atLeast: VoiceTurnDesk.retryDelay) })
        // 시계의 잠이 자동 끊기의 것일 수 있어 두 번째 전송까지 나아간다.
        #expect(await bench.settle { bench.server.sent.count == 2 })
        #expect(await asked.value == .turn(id: "t1"))
        #expect(bench.server.sent.map(\.clientMessageID) == ["cmid-1", "cmid-1"])
        bench.server.sendResults = [.failure(HejoError.conflict(.topicArchived, ServerMessage(message: "MARK-host")))]
        #expect(await bench.delegate() == .refused(code: "send_failed"))
        #expect(bench.server.sent.count == 3)
    }

    // MARK: 바꾸기·덧붙이기·취소

    @Test("바꾸기는 진행 중인 답을 멈춘 뒤 보낸다")
    func replace() async {
        let bench = await connected()
        await bench.delegate("하나")
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        #expect(await bench.delegate("둘", action: .replace) == .turn(id: "t2"))
        #expect(bench.server.log.suffix(3) == ["send", "interrupt", "send"])
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "하다 만", state: .cancelled))
        #expect(await bench.settle { done(bench, "t1")?.state == .cancelled })
        // 진행 중인 것이 없으면 멈추지 않는다.
        bench.model.handle(VoiceBench.completed("MARK-n", delivery: "MARK-dlv-2", text: "끝"))
        await bench.delegate("셋", action: .replace)
        #expect(bench.server.count("interrupt") == 1)
    }

    @Test("덧붙이기는 진행 중인 답에 끼워 넣고 같은 번호로 잇는다")
    func append() async {
        let bench = await connected()
        await bench.delegate("하나")
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.server.sendResults = [.success(VoiceBench.sent("MARK-steer", state: .running, reply: "MARK-m"))]
        #expect(await bench.delegate("그것도", action: .append) == .turn(id: "t1"))
        #expect(bench.server.sent.last?.mode == .steer)
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "둘 다 했어요"))
        #expect(await bench.settle { done(bench, "t1")?.text == "둘 다 했어요" })
        #expect(done(bench, "t1")?.state == .running)  // 끼워 넣은 전달이 아직 남았다
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-steer", text: "둘 다 했어요", primary: "MARK-dlv-1"))
        #expect(await bench.settle { done(bench, "t1")?.state == .done })
    }

    @Test("끼워 넣은 말이 따로 답을 받으면 같은 번호의 글 뒤에 잇고, 소식이 없으면 잠시 뒤 닫는다")
    func appendAnsweredLater() async {
        let bench = await connected()
        for (number, answered) in [(1, true), (2, false)] {
            let first = "MARK-first-\(number)", steer = "MARK-steer-\(number)", id = "t\(number)"
            bench.server.sendResults = [
                .success(VoiceBench.sent(first)), .success(VoiceBench.sent(steer, state: .running, reply: "MARK-m\(number)")),
            ]
            await bench.delegate("하나")
            bench.model.handle(VoiceBench.began("MARK-m\(number)", delivery: first))
            await bench.delegate("그것도", action: .append)
            bench.model.handle(VoiceBench.completed("MARK-m\(number)", delivery: first, text: "첫 답"))
            if answered {
                bench.model.handle(VoiceBench.began("MARK-n", delivery: steer))
                bench.model.handle(VoiceBench.completed("MARK-n", delivery: steer, text: "둘째 답"))
            }
            #expect(await bench.settle { done(bench, id)?.state == .done })
            #expect(done(bench, id)?.text == (answered ? "첫 답\n\n둘째 답" : "첫 답"))
        }
    }

    @Test("끼워 넣기가 거절되거나 이미 끝났으면 새로 보낸다")
    func appendFallsBack() async {
        let bench = await connected()
        await bench.delegate("하나")
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.server.sendResults = [.failure(HejoError.invalidRequest(ServerMessage(code: "invalid_request", message: "MARK-host")))]
        #expect(await bench.delegate("그것도", action: .append) == .turn(id: "t2"))
        #expect(bench.server.sent.map(\.mode) == [nil, .steer, nil])
        #expect(Set(bench.server.sent.map(\.clientMessageID)).count == 3)

        let late = await connected()
        #expect(await late.delegate("혼자", action: .append) == .turn(id: "t1"))
        #expect(late.server.sent.last?.mode == nil)  // 진행 중인 답이 없다
        let gate = VoiceTestGate()
        late.server.sendGate = gate
        let engine = late.engine
        let asked = Task { await engine.post(.delegate(prompt: "또", context: "", route: .fast, action: .append)) }
        #expect(await waitUntil { gate.arrivals == 1 })
        // 보내는 사이 앞 답이 끝났고 서버는 새 전달로 받았다.
        late.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "끝"))
        gate.open()
        #expect(await asked.value == .turn(id: "t2"))
        #expect(await late.settle { done(late, "t1")?.state == .done && done(late, "t2")?.state == .queued })
    }

    @Test("취소는 시작한 답을 멈추고, 대기 중인 것은 시작할 때 멈춘다")
    func cancel() async {
        let bench = await connected()
        await bench.delegate("하나")
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        await bench.delegate("둘")
        await bench.engine.post(.cancel(turnID: "t2"))
        #expect(bench.server.count("interrupt") == 0)  // 지금 도는 것은 첫 요청이다
        #expect(await bench.settle { done(bench, "t2")?.state == .cancelled })
        await bench.engine.post(.cancel(turnID: "t1"))
        #expect(bench.server.count("interrupt") == 1)
        bench.model.handle(VoiceBench.began("MARK-n", delivery: "MARK-dlv-2"))
        #expect(await waitUntil { bench.server.count("interrupt") == 2 })
        await bench.engine.post(.cancel(turnID: "t9"))
        #expect(bench.server.count("interrupt") == 2)
    }

    // MARK: 놓친 이벤트

    @Test("이벤트가 다시 이어지면 놓친 글과 끝난 답을 메운다")
    func recovers() async {
        let bench = await connected()
        await bench.delegate("하나")
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.delta(0, "가", "MARK-m", delivery: "MARK-dlv-1"))
        bench.server.messages = [VoiceBench.reply("MARK-m", delivery: "MARK-dlv-1", text: "가나다")]
        bench.model.eventsRestarted()
        #expect(await bench.settle { done(bench, "t1")?.text == "가나다" })
        bench.model.handle(VoiceBench.delta(3, "라", "MARK-m", delivery: "MARK-dlv-1"))
        #expect(await bench.settle { done(bench, "t1")?.text == "가나다라" })
        bench.server.messages = [VoiceBench.reply("MARK-m", delivery: "MARK-dlv-1", text: "가나다라마", state: .completed)]
        bench.model.eventsRestarted()
        #expect(await bench.settle { done(bench, "t1") == .init(id: "t1", state: .done, text: "가나다라마", activity: nil) })
    }

    @Test("놓친 조각과 조회한 글이 겹쳐도 두 번 들어가지 않는다")
    func replyText() {
        var text = VoiceReplyText()
        text.add(index: 0, text: "하나 ")
        text.add(index: 4, text: "다섯 ")
        #expect(text.text == "하나 ")  // 빠진 조각 앞까지만
        text.willFetch()
        text.add(index: 5, text: "여섯 ")
        text.add(index: 6, text: "일곱 ")
        text.fetched("하나 둘 셋 넷 다섯 여섯 ")
        #expect(text.text == "하나 둘 셋 넷 다섯 여섯 일곱 ")
        text.add(index: 9, text: "열 ")
        #expect(text.text == "하나 둘 셋 넷 다섯 여섯 일곱 ")
        text.willFetch()
        text.fetched("하나 둘 셋 넷 다섯 여섯 일곱 여덟 아홉 열 ")
        text.add(index: 10, text: "끝")
        #expect(text.text == "하나 둘 셋 넷 다섯 여섯 일곱 여덟 아홉 열 끝")
        text.complete("확정")
        text.add(index: 11, text: "늦음")
        #expect(text.text == "확정")
    }

    // MARK: 허락·질문·보안 입력

    @Test("허락과 질문이 모두 풀려야 원래 상태로 돌아온다")
    func attention() async {
        let bench = await connected()
        await bench.engine.post(.phase(name: "thinking", deep: true))
        bench.model.handle(VoiceBench.approval("MARK-other", profile: "MARK-someone"))
        bench.model.handle(VoiceBench.approval("MARK-far", topic: "MARK-elsewhere"))
        #expect(bench.model.phase == .thinking(deep: true) && bench.engine.attention.isEmpty)
        bench.model.handle(VoiceBench.approval("MARK-a"))
        bench.model.handle(VoiceBench.question("MARK-q"))
        #expect(bench.model.phase == .asking && bench.engine.attention == [true])
        await bench.engine.post(.phase(name: "asking", deep: false))
        bench.model.handle(VoiceBench.approved("MARK-a"))
        #expect(bench.model.phase == .asking && bench.engine.attention == [true])
        bench.model.handle(VoiceBench.answered("MARK-q"))
        #expect(bench.model.phase == .thinking(deep: true) && bench.engine.attention == [true, false])
    }

    @Test("통화를 걸기 전에 떠 있던 보안 입력도 처음부터 알리고, 그사이 닫힌 것은 알리지 않는다")
    func secureInputBeforeCall() async {
        let open = VoiceBench()
        open.model.secureInputsChanged(topicID: "MARK-topic-1", open: true)
        await open.connect()
        #expect(open.model.phase == .asking && open.engine.attention == [true])
        open.model.secureInputsChanged(topicID: "MARK-topic-1", open: false)
        #expect(open.model.phase == .listening && open.engine.attention == [true, false])

        let closed = VoiceBench()
        closed.model.secureInputsChanged(topicID: "MARK-topic-1", open: true)
        closed.model.secureInputsChanged(topicID: "MARK-topic-1", open: false)
        await closed.connect()
        #expect(closed.model.phase == .listening && closed.engine.attention.isEmpty)
    }

    @Test("보안 입력은 허락·질문과 따로 세고, 다른 주제의 것은 무시한다")
    func secureInputs() async {
        let bench = VoiceBench()
        bench.model.secureInputsChanged(topicID: "MARK-elsewhere", open: true)
        await bench.connect()
        #expect(bench.model.phase == .listening && bench.engine.attention.isEmpty)
        bench.model.secureInputsChanged(topicID: "MARK-elsewhere", open: true)
        #expect(bench.model.phase == .listening && bench.engine.attention.isEmpty)
        bench.model.secureInputsChanged(topicID: "MARK-topic-1", open: true)
        bench.model.secureInputsChanged(topicID: "MARK-topic-1", open: true)
        #expect(bench.model.phase == .asking && bench.engine.attention == [true])
        bench.model.handle(VoiceBench.approval("MARK-a"))
        bench.model.handle(VoiceBench.question("MARK-q"))
        bench.model.secureInputsChanged(topicID: "MARK-elsewhere", open: false)
        bench.model.handle(VoiceBench.approved("MARK-a"))
        bench.model.handle(VoiceBench.answered("MARK-q"))
        #expect(bench.model.phase == .asking && bench.engine.attention == [true])
        bench.model.secureInputsChanged(topicID: "MARK-topic-1", open: false)
        #expect(bench.model.phase == .listening && bench.engine.attention == [true, false])
        bench.model.handle(VoiceBench.approval("MARK-b"))
        bench.model.secureInputsChanged(topicID: "MARK-topic-1", open: true)
        bench.model.secureInputsChanged(topicID: nil, open: false)
        #expect(bench.model.phase == .asking && bench.engine.attention == [true, false, true])
    }

    @Test("이어 쓰는 주제에 이미 열린 허락이 있으면 처음부터 알리고, 놓친 풀림도 맞춘다")
    func attentionFromTopic() async {
        let bench = VoiceBench()
        bench.preferences.lastTopic = .init(serverKey: "MARK-server", topicID: "MARK-topic-1", day: "2026-12-22")
        bench.server.topics["MARK-topic-1"] = VoiceBench.topic("MARK-topic-1", status: .holding, pending: 1)
        await bench.connect()
        #expect(bench.model.phase == .asking && bench.engine.attention == [true])
        bench.server.topics["MARK-topic-1"] = VoiceBench.topic("MARK-topic-1", status: .boarding)
        bench.model.eventsRestarted()
        #expect(await waitUntil { bench.model.phase == .listening })
        #expect(bench.engine.attention == [true, false])
    }

    // MARK: 끊은 뒤

    @Test("끊어도 진행 중인 답은 멈추지 않고, 끊은 통화에는 더 알리지 않는다")
    func hangUpKeepsReply() async {
        let bench = await connected()
        await bench.delegate()
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.model.hangUp()
        let count = bench.engine.commands.count
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "늦은 답"))
        bench.time.advance(10)
        #expect(bench.server.count("interrupt") == 0 && bench.engine.commands.count == count)
        #expect(bench.model.topicID == "MARK-topic-1")
        #expect(await bench.delegate() == .refused(code: "ended"))
    }

    /// 끊는 순간에 기다리던 것.
    enum Waiting: CaseIterable {
        /// 앞의 답을 멈추는 중
        case stop
        /// 끼워 넣는 중. 끊은 뒤 거절·모르는 실패·성공으로 끝난다
        case refusedSteer, unsureSteer, acceptedSteer
        /// 결과를 모르는 전송을 다시 보내기 전
        case retry
    }

    @Test("서버를 기다리는 사이 끊으면 더 보내지도 알리지도 않고, 바로 건 새 통화에는 새 말만 나간다", arguments: Waiting.allCases)
    func hangUpWhileWaiting(_ waiting: Waiting) async {
        let bench = DeskBench()
        await bench.hangUp(during: waiting)
        let sent = bench.server.base.sent.map(\.text), updates = bench.updates.count, work = bench.work
        #expect(sent == (waiting == .stop ? ["하나"] : ["하나", "옛말"]))
        let next = bench.makeDesk()

        #expect(await bench.release())
        #expect(bench.server.base.sent.map(\.text) == sent)
        #expect(bench.updates.count == updates && bench.work == work)
        #expect(bench.reply == .refused(code: waiting == .stop ? "ended" : "send_failed"))

        #expect(await next.delegate(prompt: "새말", context: "", route: .fast, action: .new) == .turn(id: "t1"))
        #expect(bench.server.base.sent.map(\.text) == sent + ["새말"])
    }

    @Test("끊은 뒤에는 기다리던 턴을 닫거나 늦은 이벤트를 알리지 않는다")
    func hangUpBeforeTurnCloses() async {
        let bench = DeskBench()
        await bench.begin()
        bench.server.base.sendResults = [.success(VoiceBench.sent("MARK-steer", state: .running, reply: "MARK-m"))]
        #expect(await bench.desk.delegate(prompt: "그것도", context: "", route: .fast, action: .append) == .turn(id: "t1"))
        bench.desk.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "첫 답"))
        #expect(await waitUntil { bench.time.isSleeping(atLeast: VoiceTurnDesk.steerGrace) })
        bench.desk.close()
        let updates = bench.updates.count, work = bench.work
        bench.time.advance(VoiceTurnDesk.steerGrace)
        #expect(!(await waitUntil(timeout: .milliseconds(300)) { bench.work != work }))
        bench.desk.handle(VoiceBench.completed("MARK-m", delivery: "MARK-steer", text: "늦은 답", primary: "MARK-dlv-1"))
        #expect(bench.updates.count == updates && bench.work == work)
    }

    // MARK: 알림 억제

    @Test("통화 중인 음성 주제의 완료·이륙만 빼고, 소리로 읽지 않는 후속 답은 알린다")
    func quiets() async {
        let finished = VoiceBench.completed("MARK-m", delivery: "MARK-d", text: "끝")
        let takeoff = VoiceBench.updated(VoiceBench.topic("MARK-topic-1"), takeoff: true)
        var late = VoiceBench.reply("MARK-late", delivery: "MARK-auto", text: "백그라운드 작업이 끝났어요", state: .completed)
        late.followUp = true  // 통화가 맡은 턴이 아니라 소리로 읽지 않는다
        let kept: [HejoEvent] = [
            .messageCompleted(.init(topicID: "MARK-topic-1", message: late, delivery: VoiceBench.delivery("MARK-auto", state: .done, reply: "MARK-late"))),
            VoiceBench.completed("MARK-m", delivery: "MARK-d", text: "", state: .failed),
            VoiceBench.completed("MARK-m", delivery: "MARK-d", text: "끝", topic: "MARK-elsewhere"),
            VoiceBench.updated(VoiceBench.topic("MARK-elsewhere"), takeoff: true),
            VoiceBench.updated(VoiceBench.topic("MARK-topic-1", status: .holding, pending: 1)),
            VoiceBench.updated(VoiceBench.topic("MARK-topic-1", status: .delayed)),
            VoiceBench.approval("MARK-a"), VoiceBench.question("MARK-q"),
        ]
        let bench = VoiceBench()
        #expect(!bench.model.quiets(finished) && !bench.model.quiets(takeoff))
        await bench.connect()
        #expect(bench.model.quiets(finished) && bench.model.quiets(takeoff))
        for event in kept { #expect(!bench.model.quiets(event), "\(event.name)") }
        bench.model.hangUp()
        #expect(!bench.model.quiets(finished) && !bench.model.quiets(takeoff))
    }

    // MARK: 새면 안 되는 값

    @Test("웹 보기로 가는 명령과 답 어디에도 서버 주소·쿠키·토큰·프로필·서버 id가 없다")
    func nothingLeaks() async {
        let bench = VoiceBench()
        bench.server.topics["MARK-topic-1"] = VoiceBench.topic("MARK-topic-1", pending: 1)
        bench.preferences.lastTopic = .init(serverKey: "MARK-server", topicID: "MARK-topic-1", day: "2026-12-22")
        bench.server.messages = [VoiceBench.reply("MARK-old", delivery: "MARK-old", text: "지난 답", state: .completed)]
        await bench.connect()
        bench.model.toggleMute()
        bench.model.toggleDeepNext()
        await bench.delegate("하나")
        bench.model.handle(VoiceBench.began("MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.activity(.running, kind: .skill, "MARK-m", delivery: "MARK-dlv-1"))
        bench.model.handle(VoiceBench.approval("MARK-a"))
        #expect(await bench.settle { done(bench, "t1")?.activity == "skill" })
        bench.model.handle(VoiceBench.updated(VoiceBench.topic("MARK-topic-1", status: .boarding)))
        bench.server.sendResults = [.failure(HejoError.internalError(ServerMessage(code: "MARK-code", message: "http://MARK-host 쿠키 MARK-token")))]
        let engine = bench.engine
        let retried = Task { await engine.post(.delegate(prompt: "둘", context: "", route: .deep, action: .append)) }
        #expect(await bench.settle { bench.server.sent.count >= 3 })
        _ = await retried.value
        bench.server.sendResults = [.failure(HejoError.invalidRequest(ServerMessage(code: "MARK-code", message: "MARK-token")))]
        await bench.delegate("셋")
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "멈춤", state: .failed))
        #expect(await bench.settle { done(bench, "t1")?.state == .failed })
        bench.server.sessionResult = .failure(HejoError.http(status: 502, ServerMessage(message: "MARK-token")))
        await engine.post(.session(sdp: "v=0", history: engine.history))

        #expect(bench.engine.attention == [true, false])
        #expect(engine.commands.contains(.end) && engine.commands.contains(.mute(true)) && engine.commands.contains(.deepNext(true)))
        #expect(engine.replies.contains(.refused(code: "send_failed")) && engine.replies.last == .refused(code: "start_failed"))
        #expect(engine.history == [.init(role: .assistant, text: "지난 답")])
        let everything = String(reflecting: engine.commands) + String(reflecting: engine.replies) + String(reflecting: engine.history)
        #expect(!everything.contains("MARK"), "\(everything)")
    }
}

// 헤드 통화의 펫 말풍선(handoff 8절 T-07b): 통화 말풍선과 버튼이 실제 통화 동작을 부르는지, 허락·질문·인증·오류가 통화보다 앞서는지,
// 다른 주제의 알림이 남는지, 끊으면 바로 사라지는지, 통화가 없으면 아무것도 달라지지 않는지 본다. 통화는 가짜(`FakeCalling`)다.
import AppKit
import HejoCore
import Observation
import Testing
@testable import HejoApp

// MARK: 모의 부품

@MainActor @Observable private final class FakeCalling: VoiceCalling {
    var phase: VoicePhase = .idle
    var topicID: String? = "voice"
    var startedAt: Date?
    var muted = false
    var deepNext = false
    var caption: VoiceCaption?
    var lastEnded: VoiceEndedRecord?
    var settings: HeadVoice?
    var enabling = false
    @ObservationIgnored var calls: [String] = []

    func start() { calls.append("start") }
    func hangUp() { calls.append("hangUp"); phase = .idle; startedAt = nil }
    func toggleMute() { calls.append("toggleMute"); muted.toggle() }
    func stopSpeaking() { calls.append("stopSpeaking"); phase = .listening }
    func cancelTurn() { calls.append("cancelTurn"); phase = .listening }
    func toggleDeepNext() { calls.append("toggleDeepNext") }
    func openTopic() { calls.append("openTopic") }
    func enable() { calls.append("enable") }
    func dismiss() { calls.append("dismiss") }
    func handle(_ event: HejoEvent) {}
    func quiets(_ event: HejoEvent) -> Bool { false }
}

@MainActor private final class CallFixture: PetTerminalHost, PetStateSource, PetActions {
    var isVisible = false
    var frame = CGRect(x: 100, y: 100, width: 900, height: 700)
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { isVisible = true }
    func hide() { isVisible = false }
    var responded: [String] = []
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { responded.append(pendingID); return true }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }

    var petSnapshot = PetFixtures.snapshot(last: PetFixtures.message("old"))
    var time: TimeInterval = 0
    static let started = Date(timeIntervalSince1970: 1_000_000)
    var date = CallFixture.started
}

private let started = Date(timeIntervalSince1970: 1_000_000)

private func call(_ phase: VoicePhase = .listening, topic: String? = "voice", muted: Bool = false, deepNext: Bool = false,
                  caption: VoiceCaption? = nil) -> PetCallStatus {
    PetCallStatus(phase: phase, topicID: topic, startedAt: started, muted: muted, deepNext: deepNext, caption: caption)
}

// MARK: 알림 고르기

@Suite struct PetCallNoticeTests {
    private func step(_ engine: inout PetNoticeEngine, _ snapshot: PetSnapshot, call: PetCallStatus?, now: TimeInterval = 0,
                      paused: Bool = false, terminalOpen: Bool = false) -> PetNotice {
        var snapshot = snapshot
        snapshot.call = call
        engine.update(snapshot, now: now, paused: paused, terminalOpen: terminalOpen, date: started.addingTimeInterval(now))
        return engine.notice
    }

    private func line(_ status: PetCallStatus, after seconds: TimeInterval = 0) -> PetCallLine {
        PetCallLine(status, date: started.addingTimeInterval(seconds))
    }

    // 규칙: 상태마다 문구·색·버튼이 시안과 같다.
    @Test func linesFollowThePhase() {
        let mine = VoiceCaption(role: .user, text: "회의 자료는\n고급 모델로", final: false)
        let head = VoiceCaption(role: .assistant, text: "자료를 정리했어요", final: false)
        #expect(line(call(.connecting)).status == "연결하는 중")

        let listening = line(call(caption: mine), after: 31)
        #expect(listening.status == "듣는 중" && listening.detail == "회의 자료는 고급 모델로" && listening.live)
        #expect(listening.clock == "00:31" && listening.tone == .listening && listening.motion == .wave)
        #expect(listening.buttons == [.mute, .open, .hangUp])
        // 헤드의 지난 자막을 내 말처럼 보이지 않는다.
        #expect(line(call(caption: head)).detail == "헤드와 통화 중")
        #expect(line(call(deepNext: true, caption: mine)).detail == "다음 요청은 고급 모델로 답해요")

        let muted = line(call(muted: true, caption: mine))
        #expect(muted.status == "음소거됨" && !muted.live && muted.motion == .still)
        #expect(muted.buttons == [.unmute, .open, .hangUp] && muted.stripButtons == [.unmute, .hangUp])

        #expect(line(call(.thinking(deep: false))).status == "답을 준비하는 중")
        #expect(line(call(.thinking(deep: false))).buttons == [.mute, .open, .hangUp])
        let deep = line(call(.thinking(deep: true)))
        #expect(deep.status == "고급 모델로 생각하는 중" && deep.tone == .deep && deep.buttons.first == .cancelTurn)

        let speaking = line(call(.speaking(deep: false), caption: head))
        #expect(speaking.status == "말하는 중" && speaking.detail == "자료를 정리했어요" && speaking.live)
        #expect(speaking.buttons == [.stopSpeaking, .mute, .open, .hangUp])

        #expect(line(call(.asking)).status == "화면에서 확인해 주세요")
    }

    @Test func clockCountsFromTheConnection() {
        #expect(PetCallLine.clock(-3) == "00:00")
        #expect(PetCallLine.clock(96.9) == "01:36")
        #expect(PetCallLine.clock(3696) == "1:01:36")
        var connecting = call(.connecting)
        connecting.startedAt = nil
        #expect(line(connecting).clock == nil)
    }

    // 규칙: 쉬기 > 연결 끊김 > 허락·질문 > 인증 > 오류 > 통화. 앞선 말풍선에는 통화 줄이 붙고, 풀리면 통화로 돌아온다.
    @Test func heavierNoticesComeBeforeTheCall() {
        var engine = PetNoticeEngine()
        let calm = PetFixtures.snapshot()
        #expect(step(&engine, calm, call: call()).kind == .call)

        let approval = step(&engine, PetFixtures.snapshot(pending: [PetFixtures.approval(topic: "voice")]), call: call(.asking), now: 96)
        #expect(approval.kind == .approval && approval.id == "p1" && approval.actions.count == 3)
        #expect(approval.call?.clock == "01:36" && approval.call?.stripButtons == [.mute, .hangUp])
        #expect(step(&engine, PetFixtures.snapshot(pending: [PetFixtures.question(topic: "voice")]), call: call(.asking)).id == "q1")

        var secure = calm
        secure.secureInputs = [SecureInputRequest(id: "sin", mode: .keypad, label: "인증", origin: "https://example.com",
                                                  expires: Int(started.timeIntervalSince1970) + 600)]
        #expect(step(&engine, secure, call: call(.asking)).id == "secure-input:sin")

        let failed = step(&engine, PetFixtures.snapshot(projects: [PetFixtures.project(.delayed)]), call: call())
        #expect(failed.kind == .failure && failed.call != nil && failed.held)

        #expect(step(&engine, calm, call: call()).kind == .call)

        let resting = step(&engine, calm, call: call(), paused: true)
        #expect(resting.headline == "쉬고 있어요" && resting.call == nil && !resting.held)
        #expect(step(&engine, PetFixtures.snapshot(connected: false), call: call()) == .idle)
    }

    // 규칙: 작성 중·도는 작업 말풍선은 통화 말풍선이 대신한다.
    @Test func callReplacesWritingAndRunning() {
        var engine = PetNoticeEngine()
        let writing = PetFixtures.snapshot(projects: [PetFixtures.project(.boarding, boarding: ["헤드"])],
                                           last: PetFixtures.message("m1", topic: "voice", state: .streaming), streaming: true)
        #expect(step(&engine, writing, call: nil).kind == .writing)
        #expect(step(&engine, writing, call: call(.thinking(deep: false))).kind == .call)
        #expect(step(&engine, PetFixtures.snapshot(projects: [PetFixtures.project(.boarding)]), call: call()).kind == .call)
    }

    // 규칙: 음성 주제의 답장은 통화 중에도, 끊은 뒤에도 알림이 되지 않는다. 통화 전에 떠 있던 그 주제의 답장도 통화가 대신한다.
    @Test func voiceTopicRepliesStayQuiet() {
        var engine = PetNoticeEngine()
        func reply(_ id: String) -> PetSnapshot { PetFixtures.snapshot(last: PetFixtures.message(id, topic: "voice")) }
        _ = step(&engine, reply("m1"), call: nil)
        #expect(step(&engine, reply("m2"), call: nil, now: 1).id == "m2")
        #expect(step(&engine, reply("m2"), call: call(), now: 2).kind == .call)
        #expect(step(&engine, reply("m3"), call: call(), now: 3).kind == .call)
        #expect(step(&engine, reply("m3"), call: nil, now: 4) == .idle)
        // 끊은 뒤에 온 답은 여느 답장처럼 알린다.
        #expect(step(&engine, reply("m4"), call: nil, now: 5).id == "m4")
    }

    // 규칙: 통화가 읽어 주지 않는 후속 답은 음성 주제여도 다른 답장처럼 정해진 시간만 보이고 통화로 돌아온다.
    @Test func followUpRepliesInTheVoiceTopicAreShown() {
        var engine = PetNoticeEngine()
        _ = step(&engine, PetFixtures.snapshot(last: PetFixtures.message("m1", topic: "voice")), call: call())
        var late = PetFixtures.message("m2", topic: "voice")
        late.followUp = true
        let snapshot = PetFixtures.snapshot(last: late)
        #expect(step(&engine, snapshot, call: call(), now: 1).id == "m2")
        #expect(step(&engine, snapshot, call: call(), now: 5).id == "m2")
        #expect(step(&engine, snapshot, call: call(), now: 9).kind == .call)
    }

    // 규칙: 다른 주제의 답장·이륙·완료 알림은 정해진 시간만 먼저 보이고(통화 줄과 함께) 통화로 돌아온다.
    @Test func otherTopicNoticesShowFirstThenTheCallReturns() {
        var engine = PetNoticeEngine()
        _ = step(&engine, PetFixtures.snapshot(last: PetFixtures.message("m1")), call: call())
        let second = PetFixtures.snapshot(last: PetFixtures.message("m2"))
        let reply = step(&engine, second, call: call(), now: 10)
        #expect(reply.id == "m2" && reply.replyBody != nil && reply.call?.clock == "00:10")
        #expect(step(&engine, second, call: call(), now: 17.9).id == "m2")
        #expect(step(&engine, second, call: call(), now: 18).kind == .call)

        var departed = second
        departed.takeoff = .init(id: 1, flightCode: "HJ102")
        #expect(step(&engine, departed, call: call(), now: 20).headline == "HJ102 · 이륙")
        #expect(step(&engine, departed, call: call(), now: 32).kind == .call)

        let posted = engine.post(id: "completed:x", headline: "완료", detail: "끝났어요", now: 40)
        #expect(posted)
        #expect(step(&engine, departed, call: call(), now: 40).headline == "완료")
        engine.dismiss()
        #expect(step(&engine, departed, call: call(), now: 41).kind == .call)
    }
}

// MARK: 펫 패널과 묶은 시험

@Suite(.serialized, .oneWindow) @MainActor struct PetCallBubbleTests {
    private func withPanel(calling: FakeCalling?, _ check: (CallFixture, PetController) async throws -> Void) async throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-call"); defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let source = CallFixture()
        let controller = try PetController(host: source, source: source, actions: source, settings: settings,
                                           atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        defer { controller.tearDown() }
        controller.uptime = { source.time }
        controller.wallClock = { source.date }
        controller.reducedMotion = { true }
        controller.flow.reducedMotion = { true }
        controller.displays = { [PetDisplay(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 870))] }
        controller.pet.animationsAllowed = false
        controller.pet.pointerLocation = { CGPoint(x: -10000, y: -10000) }
        controller.placePet(at: CGPoint(x: 700, y: 60))
        controller.panel.alphaValue = 0
        controller.panel.orderFrontRegardless()
        controller.voiceCalling = calling
        controller.refresh()
        try await check(source, controller)
    }

    private func talking(_ phase: VoicePhase = .listening) -> FakeCalling {
        let calling = FakeCalling()
        calling.phase = phase
        calling.startedAt = CallFixture.started
        return calling
    }

    /// 버튼의 실제 target·action을 부른다. `performClick`은 안에서 실행 고리를 돌려 시험 실행기의 메인 고리까지 멈출 수 있어(시험 도중 종료 코드 0) 쓰지 않는다.
    private func press(_ title: String, in buttons: [BubbleActionButton]) throws {
        let button = try #require(buttons.first { $0.title == title })
        #expect(button.isEnabled)
        #expect(button.sendAction(button.action, to: button.target))
    }

    // 규칙: 통화 중에는 말풍선이 계속 보이고, 버튼이 실제 통화 동작을 부르며, 상태가 바뀌면 다시 그려진다(직접 새로 읽지 않는다).
    @Test func buttonsDriveTheCallAndObservationRedraws() async throws {
        let calling = talking(.speaking(deep: false))
        try await withPanel(calling: calling) { source, controller in
            let bubble = controller.pet.foldedBubble
            #expect(controller.pet.bubbleShown && bubble.kind == .call && bubble.headline == "말하는 중")
            #expect(bubble.buttons.map(\.title) == ["멈추기", "음소거", "열기", "끊기"])
            #expect(bubble.stripButtons.isEmpty)
            let end = try #require(bubble.buttons.last)

            try press("멈추기", in: bubble.buttons)
            #expect(await waitUntil { bubble.headline == "듣는 중" })
            #expect(bubble.buttons.map(\.title) == ["음소거", "열기", "끊기"])
            // 상태가 바뀌어도 누르던 끊기 버튼은 같은 버튼이다.
            #expect(bubble.buttons.last === end)

            try press("음소거", in: bubble.buttons)
            #expect(await waitUntil { bubble.headline == "음소거됨" })
            try press("음소거 해제", in: bubble.buttons)
            #expect(await waitUntil { bubble.headline == "듣는 중" })

            calling.phase = .thinking(deep: true)
            #expect(await waitUntil { bubble.headline == "고급 모델로 생각하는 중" })
            try press("취소", in: bubble.buttons)
            #expect(await waitUntil { bubble.headline == "듣는 중" })

            source.date = CallFixture.started.addingTimeInterval(65)
            controller.refresh()
            #expect(bubble.call?.clock == "01:05")

            try press("끊기", in: bubble.buttons)
            #expect(await waitUntil { !controller.pet.bubbleShown })
            #expect(bubble.call == nil && bubble.buttons.isEmpty && controller.pet.bubbleNotice == .idle)
            #expect(calling.calls == ["stopSpeaking", "toggleMute", "toggleMute", "cancelTurn", "hangUp"])
        }
    }

    // 규칙: '열기'와 말풍선 누르기는 터미널을 펼치고 음성 주제를 연다.
    @Test(arguments: [true, false])
    func openShowsTheTerminalAndTheVoiceTopic(byButton: Bool) async throws {
        let calling = talking()
        try await withPanel(calling: calling) { source, controller in
            if byButton { try press("열기", in: controller.pet.foldedBubble.buttons) } else { controller.pet.onBubbleOpen?() }
            #expect(source.isVisible)
            #expect(calling.calls == ["openTopic"])
        }
    }

    // 규칙: 허락이 통화보다 앞서고 아래에 통화 줄이 붙는다. 허락·통화 버튼이 모두 듣고, 허락이 풀리면 통화 말풍선과 원래 크기로 돌아온다.
    @Test func approvalTakesOverWithACallStripAndGivesBack() async throws {
        let calling = talking(.asking)
        try await withPanel(calling: calling) { source, controller in
            let bubble = controller.pet.foldedBubble
            let height = try #require(controller.placementTarget?.globalBubble.height)
            let calm = source.petSnapshot
            source.petSnapshot = PetFixtures.snapshot(pending: [PetFixtures.approval(topic: "voice")])
            controller.refresh()
            bubble.layoutSubtreeIfNeeded()
            #expect(bubble.kind == .approval && bubble.buttons.map(\.title) == ["허락", "항상 허락", "거절"])
            #expect(bubble.stripButtons.map(\.title) == ["음소거", "끊기"])
            #expect(controller.placementTarget?.globalBubble.height == height + bubble.callStripHeight)
            for button in bubble.stripButtons {
                #expect(bubble.buttons.allSatisfy { $0.frame.maxY <= button.frame.minY } && bubble.bounds.contains(button.frame))
            }
            try press("음소거", in: bubble.stripButtons)
            #expect(await waitUntil { bubble.stripButtons.map(\.title) == ["음소거 해제", "끊기"] })
            try press("허락", in: bubble.buttons)
            #expect(await waitUntil { source.responded == ["p1"] })

            source.petSnapshot = calm
            controller.refresh()
            #expect(bubble.kind == .call && bubble.stripButtons.isEmpty)
            #expect(controller.placementTarget?.globalBubble.height == height)
            #expect(calling.calls == ["toggleMute"])
        }
    }

    // 규칙: 버튼 수가 같은 말풍선(오류)으로 바뀌어도 통화 줄 자리가 생기고, 통화가 끝나면 그 자리도 사라진다.
    @Test func stripFollowsTheCallUnderAFailure() async throws {
        let calling = talking()
        try await withPanel(calling: calling) { source, controller in
            let bubble = controller.pet.foldedBubble
            source.petSnapshot = PetFixtures.snapshot(projects: [PetFixtures.project(.delayed)])
            controller.refresh()
            #expect(bubble.kind == .failure && controller.pet.bubbleShown)
            #expect(controller.placementTarget?.globalBubble.height == 90 + bubble.callStripHeight && bubble.callStripHeight > 0)
            try press("끊기", in: bubble.stripButtons)
            #expect(await waitUntil { bubble.stripButtons.isEmpty })
            #expect(bubble.kind == .failure && controller.placementTarget?.globalBubble.height == 90)
        }
    }

    // 규칙: 다른 주제의 답장 말풍선에서도 본문·버튼·통화 줄이 겹치지 않는다.
    @Test func otherTopicReplyKeepsItsBodyAboveTheStrip() async throws {
        try await withPanel(calling: talking()) { source, controller in
            let bubble = controller.pet.foldedBubble
            source.petSnapshot = PetFixtures.snapshot(last: PetFixtures.message("new", text: "다른 주제의 답\n둘째 줄"))
            controller.refresh()
            bubble.layoutSubtreeIfNeeded()
            #expect(controller.pet.bubbleNotice.id == "new" && bubble.kind == .reply)
            for button in bubble.buttons {
                #expect(bubble.replyBody.frame.maxY <= button.frame.minY)
                #expect(bubble.stripButtons.allSatisfy { button.frame.maxY <= $0.frame.minY })
            }
            #expect(bubble.stripButtons.count == 2 && bubble.stripButtons.allSatisfy { bubble.bounds.contains($0.frame) })
            source.time = 8
            controller.refresh()
            #expect(bubble.kind == .call)
        }
    }

    // 규칙: 버튼 글자가 말풍선 폭 안에서 잘리지 않는다(가장 넓은 네 버튼).
    @Test func widestButtonRowFits() async throws {
        let calling = talking(.speaking(deep: false))
        calling.muted = true
        try await withPanel(calling: calling) { _, controller in
            let bubble = controller.pet.foldedBubble
            bubble.layoutSubtreeIfNeeded()
            #expect(bubble.buttons.map(\.title) == ["멈추기", "음소거 해제", "열기", "끊기"])
            for button in bubble.buttons { #expect(button.frame.width >= button.naturalWidth - 1) }
            #expect(bubble.buttons.last.map { $0.frame.maxX <= bubble.bounds.width - 11 } == true)
        }
    }

    // 규칙: 통화가 없거나(`nil`) 통화 중이 아니면(준비 필요·실패 포함) 말풍선·크기·버튼이 통화 기능이 없을 때와 같다.
    @Test func withoutACallNothingChanges() async throws {
        let scenes: [PetSnapshot] = [
            PetFixtures.snapshot(),
            PetFixtures.snapshot(pending: [PetFixtures.approval()]),
            PetFixtures.snapshot(projects: [PetFixtures.project(.delayed)]),
            PetFixtures.snapshot(projects: [PetFixtures.project(.boarding, boarding: ["직원 A"])]),
            PetFixtures.snapshot(last: PetFixtures.message("m9", topic: "voice")),
            PetFixtures.snapshot(connected: false),
        ]
        struct Seen: Equatable { var notice: PetNotice; var shown: Bool; var titles: [String]; var bubble: CGRect? }
        func walk(_ calling: FakeCalling?) async throws -> [Seen] {
            var seen: [Seen] = []
            try await withPanel(calling: calling) { source, controller in
                source.petSnapshot = PetFixtures.snapshot(last: PetFixtures.message("old", topic: "voice"))
                controller.refresh()
                for scene in scenes {
                    source.petSnapshot = scene
                    source.time += 1
                    controller.refresh()
                    let bubble = controller.pet.foldedBubble
                    #expect(bubble.call == nil && bubble.stripButtons.isEmpty && controller.snapshot.call == nil)
                    seen.append(Seen(notice: controller.pet.bubbleNotice, shown: controller.pet.bubbleShown,
                                     titles: bubble.buttons.map(\.title), bubble: controller.placementTarget?.globalBubble))
                }
            }
            return seen
        }
        let plain = try await walk(nil)
        #expect(plain.map(\.notice.kind) == [.idle, .approval, .failure, .writing, .reply, .idle])
        for phase in [VoicePhase.idle, .needsSetup(.enable), .failed(.connectionLost)] {
            let calling = FakeCalling()
            calling.phase = phase
            #expect(try await walk(calling) == plain)
        }
    }

    // 규칙: 통화 객체를 떼면 말풍선이 사라지고, 뗀 객체가 바뀌어도 다시 나타나지 않는다.
    @Test func detachedCallIsForgotten() async throws {
        let calling = talking()
        try await withPanel(calling: calling) { _, controller in
            #expect(controller.pet.bubbleNotice.kind == .call)
            controller.voiceCalling = nil
            #expect(controller.pet.bubbleNotice == .idle)
            calling.muted = true
            await Task.yield()
            #expect(controller.pet.bubbleNotice == .idle)
        }
    }
}

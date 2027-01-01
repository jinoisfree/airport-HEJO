// HEJO v1 7단계(갈래 D). 설정 창 값(S13–S16·S5)을 바꾸면 터미널이 실제로 달라지는 것을 단정한다.
// 임시 `UserDefaults`와 전용 알림 센터만 쓴다(실제 설정·키체인·서버에 의존하지 않는다).
import Foundation
import HejoCore
import Observation
import Testing

@testable import HejoApp

private func event(
    _ key: ComposerKey, shift: Bool = false, option: Bool = false, command: Bool = false, composing: Bool = false
) -> ComposerKeyEvent {
    ComposerKeyEvent(key: key, shift: shift, option: option, command: command, hasMarkedText: composing)
}

private let idle = ComposerKeyContext(mentionOpen: false, running: false, draftIsEmpty: false, browsingHistory: false)
private let running = ComposerKeyContext(mentionOpen: false, running: true, draftIsEmpty: false, browsingHistory: false)
private let mention = ComposerKeyContext(mentionOpen: true, running: false, draftIsEmpty: false, browsingHistory: false)

@Suite @MainActor struct ChatSettingsEffectTests {
    @Test(arguments: [0,1,2]) func fourthFirstSend(kind:Int) async throws {
        var gate:MockGate?
        let path = "/topics/topic_a/messages"
        let h = await TerminalHarness.make(ready:kind != 0) { server in
            server.plugin("GET","/health",.ok(Fixture.health(epoch:server.epoch,split:kind == 1 ? nil : true)))
            runningScene(server)
            if kind == 0 { gate = server.gate("GET",path) }
            server.plugin("POST",path,.created(Fixture.sendResult(message:Fixture.message("u",seq:9,user:true,text:"확인"),deliveries:[Fixture.delivery("d",message:"u",state:"queued")])))
        }
        let m = h.model
        defer { gate?.open(); m.shutdown(); h.cleanup() }
        if kind == 0 {
            try #require(await waitUntil { h.server.sent("GET",path).count == 1 && m.selectedTopicID == "topic_a" })
            #expect(!m.messages.hasLoadedInitialPage)
            #expect(m.settingsStore.supportsSplitReplies)
            #expect(m.selectedTopic?.status == .boarding)
        } else {
            let before = m.messages.generation
            h.server.plugin("GET","/health",.ok(Fixture.health(epoch:h.server.epoch,split:kind == 1 ? true : nil)))
            h.server.endEventStream()
            try #require(await waitUntil(timeout:.seconds(7)) { m.eventStream == .live && m.messages.generation > before })
        }
        m.setDraftText("확인")
        try #require(m.canSendDraft)
        try #require(await m.sendDraft())
        let modes = h.server.sent("POST",path).map { $0.json["mode"] }
        print("FIRSTSEND",kind,m.settingsStore.supportsSplitReplies,m.messages.hasLoadedInitialPage,h.server.sent("GET","/health").count,modes)
        #expect(modes == [.string(kind == 2 ? "queue" : "steer")])
    }

    @Test(arguments: [nil,false,true] as [Bool?]) func fourthStartup(flag: Bool?) async throws {
        var gate: MockGate?
        let h = await TerminalHarness.make(ready:false) { server in
            server.plugin("GET","/health",.ok(Fixture.health(epoch:server.epoch,split:flag)))
            gate = server.gate("GET","/health")
            runningScene(server)
            server.plugin("POST","/topics/topic_a/messages",.created(Fixture.sendResult(message:Fixture.message("u",seq:9,user:true,text:"확인"),deliveries:[Fixture.delivery("d",message:"u",state:"queued")])))
        }
        let m = h.model
        defer { gate?.open(); m.shutdown(); h.cleanup() }
        try #require(await waitUntil { h.server.sent("GET","/health").count == 1 })
        #expect(!m.settingsStore.supportsSplitReplies)
        #expect(m.chatPreferences.defaultSendMode == .queue)
        #expect(m.selectedTopicID == nil)
        m.setDraftText("대기")
        #expect(await m.sendDraft() == false)
        #expect(h.server.sent("POST","/topics/topic_a/messages").isEmpty)
        gate?.open()
        await h.waitReady()
        m.setDraftText("확인")
        #expect(await m.sendDraft())
        let modes = h.server.sent("POST","/topics/topic_a/messages").map { $0.json["mode"] }
        print("STARTUP",flag as Any,modes)
        #expect(modes == [.string(flag == true ? "steer" : "queue")])
        #expect(h.server.sent("GET","/health").count == 1)
    }

    @Test func splitBeforeListUsesTheSameKeysAndButton() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/health", .ok(Fixture.health(epoch: $0.epoch, split: true)))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(m.chatPreferences.resolve(event(.returnKey), context: idle) == .send(.steer))
        #expect(ComposerSendHints.buttonMode(m.chatPreferences, running: false) == .steer)
        #expect(m.chatPreferences.resolve(event(.returnKey, option: true), context: idle) == .send(.queue))
        h.change(ChatPreferences.Keys.defaultSendMode, to: "queue")
        #expect(m.chatPreferences.resolve(event(.returnKey), context: idle) == .send(.queue))
        #expect(ComposerSendHints.buttonMode(m.chatPreferences, running: false) == .queue)
    }

    @Test func reconnectHealthFailurePreservesSupportAndSpacesRetries() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/health", .ok(Fixture.health(epoch: $0.epoch, split: true)))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let server = h.server
        server.plugin("GET", "/health", .failure(.timedOut))
        server.endEventStream()
        try #require(await waitUntil(timeout: .seconds(7)) {
            server.sent("GET", "/health").count == 2 && h.model.eventStream == .live
        })
        let checked = ContinuousClock.now
        #expect(h.model.settingsStore.supportsSplitReplies)
        server.plugin("GET", "/health", .ok(Fixture.health(epoch: server.epoch, split: false)))
        server.endEventStream()
        try #require(await waitUntil(timeout: .seconds(7)) {
            server.sent("GET", "/health").count == 3 && h.model.eventStream == .live
        })
        #expect(ContinuousClock.now - checked >= .milliseconds(1700))
        #expect(!h.model.settingsStore.supportsSplitReplies)
    }

    @Test func splitHealthAcrossConnections() async throws {
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/health", .ok(Fixture.health(epoch: server.epoch, split: true)))
        }
        let m = h.model
        defer { m.shutdown(); h.cleanup() }
        #expect(m.chatPreferences.defaultSendMode == .steer)
        #expect(h.server.sent("GET", "/health").count == 1)
        h.server.plugin("GET", "/health", .failure(.timedOut))
        await m.connectAndLoad()
        #expect(m.settingsStore.supportsSplitReplies)
        for flag in [false, true, nil] as [Bool?] {
            h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: h.server.epoch, split: flag)))
            await m.connectAndLoad()
            #expect(m.settingsStore.supportsSplitReplies == (flag == true))
        }
        await h.waitReady()
        let current = Fixture.message("msg_run", seq: 3, text: "", state: "streaming", delivery: "dlv_run")
        let running = Fixture.delivery("dlv_run", message: "msg_u1", state: "running", reply: "msg_run")
        h.server.emit("message.completed", id: "aa-1", data: EventJSON.completed(message: current, delivery: running))
        try #require(await waitUntil { m.messages.items.contains { $0.id == "msg_run" } })
        #expect(m.chatPreferences.defaultSendMode == .queue)
        #expect(h.server.sent("GET", "/health").count == 5)

        let other = MockHejoServer()
        Fixture.installStandard(other)
        other.plugin("GET", "/health", .ok(Fixture.health(epoch: "b2c3", split: true)))
        let connector = HejoConnector(baseURL: URL(string: "http://127.0.0.1:9120")!, transport: other,
                                      credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        m.adopt(await connector.connect())
        #expect(m.settingsStore.supportsSplitReplies)
        #expect(other.sent("GET", "/health").count == 1)
        await m.connectAndLoad()
        #expect(!m.settingsStore.supportsSplitReplies)
    }

    // 대기 설정은 6단계의 `ComposerKeyPolicy`와 같은 결정을 낸다.
    @Test func queueDecidesExactlyLikeComposerKeyPolicy() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        #expect(h.model.chatPreferences.defaultSendMode == .queue)
        h.change(ChatPreferences.Keys.defaultSendMode, to: "queue")
        let prefs = h.model.chatPreferences
        #expect(prefs.sendKey == .enter && prefs.defaultSendMode == .queue && prefs.toolDisplay == .detailed && prefs.showsMessageButtons)
        let keys: [ComposerKey] = [.returnKey, .escape, .up, .down, .tab, .slash, .other]
        for key in keys {
            for bits in 0..<16 {
                let e = event(key, shift: bits & 1 != 0, option: bits & 2 != 0, command: bits & 4 != 0)
                var withControl = e
                withControl.control = bits & 8 != 0
                for context in [idle, running, mention] {
                    #expect(prefs.resolve(withControl, context: context) == ComposerKeyPolicy.decide(withControl, context: context))
                }
            }
        }
    }

    // S13: 보내기 키를 ⌘↩로 바꾸면 Enter는 줄바꿈이 되고 ⌘↩가 보낸다. 되돌리면 원래대로.
    @Test func s13_sendKeyChangesComposerKeyHandling() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let m = h.model
        #expect(m.chatPreferences.resolve(event(.returnKey), context: idle) == .send(.queue))
        #expect(m.chatPreferences.resolve(event(.returnKey, shift: true), context: idle) == .insertNewline)

        h.change(ChatPreferences.Keys.sendKey, to: "commandEnter")
        #expect(m.chatPreferences.sendKey == .commandEnter)
        #expect(m.chatPreferences.resolve(event(.returnKey), context: idle) == .insertNewline)
        #expect(m.chatPreferences.resolve(event(.returnKey, command: true), context: idle) == .send(.queue))
        #expect(m.chatPreferences.resolve(event(.returnKey, shift: true), context: idle) == .insertNewline)
        // @ 목록이 열려 있으면 Enter는 여전히 후보를 고른다. 입력기 조합 중에는 가로채지 않는다.
        #expect(m.chatPreferences.resolve(event(.returnKey), context: mention) == .acceptMention)
        #expect(m.chatPreferences.resolve(event(.returnKey, composing: true), context: idle) == .passThrough)
        #expect(m.chatPreferences.resolve(event(.returnKey, command: true, composing: true), context: idle) == .passThrough)

        h.change(ChatPreferences.Keys.sendKey, to: "enter")
        #expect(m.chatPreferences.resolve(event(.returnKey), context: idle) == .send(.queue))
    }

    // S13: 보내기 버튼 도움말도 보내기 키를 따른다.
    @Test func s13_sendButtonHelpFollowsSendKey() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        #expect(ComposerSendHints.help(h.model.chatPreferences, running: false) == "보내기 (↩)")
        h.change(ChatPreferences.Keys.sendKey, to: "commandEnter")
        #expect(ComposerSendHints.help(h.model.chatPreferences, running: false) == "보내기 (⌘↩)")
        #expect(ComposerSendHints.help(h.model.chatPreferences, running: true, steer: .interrupts) == "대기열에 보내기 (⌘↩, ⌥↩ 현재 답을 멈추고 새로 시작)")
    }

    // S14: 답하는 중에 보낼 때의 기본 mode와 ⌥↩ 반대 mode.
    @Test func s14_defaultSendModeChangesKeyActionAndButtonMode() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let m = h.model
        #expect(m.chatPreferences.resolve(event(.returnKey), context: running) == .send(.queue))
        #expect(m.chatPreferences.resolve(event(.returnKey, option: true), context: running) == .send(.steer))
        #expect(ComposerSendHints.buttonMode(m.chatPreferences, running: true) == .queue)
        #expect(ComposerSendHints.help(m.chatPreferences, running: true, steer: .interrupts) == "대기열에 보내기 (⌥↩ 현재 답을 멈추고 새로 시작)")
        #expect(ComposerSendHints.help(m.chatPreferences, running: true, steer: .steers) == "대기열에 보내기 (⌥↩ 끼워 넣어 보내기)")

        h.change(ChatPreferences.Keys.defaultSendMode, to: "steer")
        #expect(m.chatPreferences.resolve(event(.returnKey), context: running) == .send(.steer))
        #expect(m.chatPreferences.resolve(event(.returnKey, option: true), context: running) == .send(.queue))
        #expect(m.chatPreferences.resolve(event(.returnKey, command: true), context: running) == .send(.steer))
        #expect(ComposerSendHints.buttonMode(m.chatPreferences, running: true) == .steer)
        #expect(ComposerSendHints.help(m.chatPreferences, running: true, steer: .steers) == "끼워 넣어 보내기 (⌥↩ 대기열)")
        #expect(ComposerSendHints.help(m.chatPreferences, running: true, steer: .interrupts) == "현재 답을 멈추고 새로 시작 (⌥↩ 대기열)")
        // 진행 중이 아니면 설정과 무관하게 평소처럼 보낸다.
        #expect(m.chatPreferences.resolve(event(.returnKey), context: idle) == .send(.queue))
        #expect(ComposerSendHints.buttonMode(m.chatPreferences, running: false) == .queue)
    }

    // S14: 모델이 방식을 정하지 않고 보내면 설정의 기본이 요청 `mode`로 나간다. 명시한 mode는 그대로.
    @Test func s14_sendDraftWithoutModeUsesPreferenceAsRequestMode() async {
        let reply = Fixture.sendResult(
            message: Fixture.message("msg_u9", seq: 9, user: true, text: "안녕"),
            deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "queued")])
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/health", .ok(Fixture.health(epoch: $0.epoch, split: true)))
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/messages", .created(reply))
        }
        defer { h.cleanup() }
        let m = h.model
        func sentModes() -> [JSONValue?] { h.server.sent("POST", "/topics/topic_a/messages").map { $0.json["mode"] } }

        #expect(m.chatPreferences.defaultSendMode == .steer)
        m.setDraftText("하나")
        #expect(await m.sendDraft() == true)
        h.change(ChatPreferences.Keys.defaultSendMode, to: "queue")
        m.setDraftText("둘")
        #expect(await m.sendDraft() == true)
        m.setDraftText("셋")
        #expect(await m.sendDraft(mode: .steer) == true)            // 명시한 mode가 우선
        #expect(sentModes() == [.string("steer"), .string("queue"), .string("steer")])
    }

    // S14: 진행 중이 아니면 설정이 steer여도 mode를 보내지 않는다(서버 규칙에 맡긴다).
    @Test func s14_idleSendOmitsModeEvenWhenPreferenceIsSteer() async {
        let reply = Fixture.sendResult(
            message: Fixture.message("msg_u9", seq: 9, user: true, text: "안녕"),
            deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])
        let h = await TerminalHarness.make { $0.plugin("POST", "/topics/topic_a/messages", .created(reply)) }
        defer { h.cleanup() }
        h.change(ChatPreferences.Keys.defaultSendMode, to: "steer")
        h.model.setDraftText("안녕")
        #expect(await h.model.sendDraft() == true)
        #expect(h.server.sent("POST", "/topics/topic_a/messages")[0].json["mode"] == nil)
    }

    // S15: 자세히·요약·끔이 작업 줄 글과 사용 목록(줄·펼친 항목)을 바꾼다.
    @Test func s15_toolDisplayChangesWorkLineAndUsageList() async {
        let h = await TerminalHarness.make {
            runningScene($0)
        }
        defer { h.cleanup() }
        let m = h.model
        h.server.emit("message.activity", id: "e-1", data: EventJSON.activity(
            message: "msg_run", Fixture.activity("act_t", name: "web_search", context: "레퍼런스 검색", state: "running", ended: nil)))
        #expect(await waitUntil { m.messages.items.first { $0.id == "msg_run" }?.activities.count == 1 })
        let activities = m.messages.items.first { $0.id == "msg_run" }?.activities ?? []
        let finished = [
            Activity(id: "a", kind: .tool, name: "web_search", label: "web_search", context: "경쟁 사이트 비교", state: .done, startedAt: "2026-01-01T00:00:01Z", endedAt: "2026-01-01T00:00:03Z"),
            Activity(id: "b", kind: .skill, name: "skill_view", label: "skill_view", context: nil, state: .done, startedAt: "2026-01-01T00:00:04Z", endedAt: "2026-01-01T00:00:05Z"),
            Activity(id: "c", kind: .thinking, name: "thinking", label: "", context: nil, state: .done, startedAt: "2026-01-01T00:00:06Z", endedAt: "2026-01-01T00:00:07Z"),
        ]

        // 자세히(기본): 6단계와 같은 글.
        #expect(m.chatPreferences.workLine(activities: activities, hasText: false) == "도구 사용 중 · web_search · 레퍼런스 검색")
        #expect(m.chatPreferences.workLine(activities: activities, hasText: false) == ActivityText.workLine(activities: activities, hasText: false))
        #expect(m.chatPreferences.usageLine(finished) == "도구 1개 · 스킬 1개 사용")
        #expect(m.chatPreferences.listedActivities(finished).map(\.id) == ["a", "b", "c"])

        // 요약: 요약 글(context)과 생각 항목을 뺀다.
        h.change(ChatPreferences.Keys.toolDisplay, to: "summary")
        #expect(m.chatPreferences.workLine(activities: activities, hasText: false) == "도구 사용 중 · web_search")
        #expect(m.chatPreferences.usageLine(finished) == "도구 1개 · 스킬 1개 사용")
        #expect(m.chatPreferences.listedActivities(finished).map(\.id) == ["a", "b"])
        #expect(m.chatPreferences.workLine(activities: [], hasText: true) == "답변을 작성하고 있습니다")

        // 끔: 도구 이름을 드러내지 않고 진행 안내만, 사용 줄·목록은 없다.
        h.change(ChatPreferences.Keys.toolDisplay, to: "off")
        #expect(m.chatPreferences.workLine(activities: activities, hasText: false) == "답변을 준비하고 있습니다")
        #expect(m.chatPreferences.workLine(activities: activities, hasText: true) == "답변을 작성하고 있습니다")
        #expect(m.chatPreferences.usageLine(finished) == nil)
        #expect(m.chatPreferences.listedActivities(finished).isEmpty)
        #expect(activities.compactMap { m.chatPreferences.activityLine(for: $0) }.isEmpty)

        h.change(ChatPreferences.Keys.toolDisplay, to: "detailed")
        #expect(m.chatPreferences.usageLine(finished) == "도구 1개 · 스킬 1개 사용")
    }

    // S15: 저장된(끝난) 답의 활동도 같은 규칙을 따른다 — 표준 장면의 msg_a1.
    @Test func s15_storedAnswerListFollowsPreference() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let stored = m.messages.items.first { $0.id == "msg_a1" }?.activities ?? []
        #expect(m.chatPreferences.listedActivities(stored).count == 2)
        #expect(m.chatPreferences.listedActivities(stored).first?.context == "경쟁 사이트 비교")
        h.change(ChatPreferences.Keys.toolDisplay, to: "off")
        #expect(m.chatPreferences.usageLine(stored) == nil)
        #expect(m.chatPreferences.listedActivities(stored).isEmpty)
    }

    // S16: 10단계부터 메시지 버튼은 '다시 시도'뿐이다(메시지별 복사 버튼은 없앴다). 설정이 끄면 '다시 시도'만 숨고, 복사 버튼은 켜도 나타나지 않는다.
    @Test func s16_messageButtonsFollowPreference() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let m = h.model
        func message(
            _ id: String, user: Bool = false, text: String = "본문", state: MessageState = .completed, delivery: String? = "dlv_1"
        ) -> Message {
            Message(
                id: id, topicID: "topic_a", seq: 1, authorKind: user ? .user : .agent, authorProfile: user ? nil : "atlas",
                deliveryID: delivery, text: text, state: state, createdAt: "2026-01-01T00:00:00Z")
        }
        let done = message("m1"), mine = message("m2", user: true, delivery: nil)
        let failed = message("m3", text: "", state: .failed), streaming = message("m4", text: "쓰는 중", state: .streaming)
        let failedNoDelivery = message("m5", text: "", state: .failed, delivery: nil)
        let cancelled = message("m7", text: "여기까지", state: .cancelled)

        // 가능한 버튼(설정 무관): 실패한 직원 답에 전달 id가 있을 때의 '다시 시도'뿐. 복사 버튼은 어떤 메시지에도 없다.
        #expect(MessageButtonRules.available(for: done).isEmpty)
        #expect(MessageButtonRules.available(for: mine).isEmpty)
        #expect(MessageButtonRules.available(for: failed) == [.retry])
        #expect(MessageButtonRules.available(for: message("m6", text: "일부", state: .failed)) == [.retry])
        #expect(MessageButtonRules.available(for: failedNoDelivery).isEmpty)
        #expect(MessageButtonRules.available(for: streaming).isEmpty)
        #expect(MessageButtonRules.available(for: cancelled).isEmpty)   // 중지된 답의 '되돌리기 요청'(H8)은 이 규칙 밖(항상 보임)
        for sample in [done, mine, failed, streaming, failedNoDelivery, cancelled, message("m6", text: "일부", state: .failed)] {
            #expect(!MessageButtonRules.available(for: sample).contains(.copy))
        }

        // 기본(켬): 6단계와 같이 다시 시도가 보인다.
        #expect(MessageButtonRules.visible(for: failed, preferences: m.chatPreferences) == [.retry])
        #expect(MessageButtonRules.visible(for: done, preferences: m.chatPreferences).isEmpty)
        // 끔: 다시 시도가 숨는다.
        h.change(ChatPreferences.Keys.messageButtons, to: false)
        #expect(MessageButtonRules.visible(for: failed, preferences: m.chatPreferences).isEmpty)
        #expect(MessageButtonRules.visible(for: done, preferences: m.chatPreferences).isEmpty)
        #expect(MessageButtonRules.visible(for: mine, preferences: m.chatPreferences).isEmpty)
        h.change(ChatPreferences.Keys.messageButtons, to: true)
        #expect(MessageButtonRules.visible(for: failed, preferences: m.chatPreferences) == [.retry])
        #expect(MessageButtonRules.visible(for: done, preferences: m.chatPreferences).isEmpty)   // 켜도 복사 버튼은 없다
    }

    // 계약 5절 `follow_up`: 실패한 후속 답에는 '다시 시도'가 없고, 실패한 일반 답에는 그대로 있다.
    @Test func failedFollowUpAnswerHasNoRetryButton() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let normal = Message(
            id: "m1", topicID: "topic_a", seq: 1, authorKind: .agent, authorProfile: "atlas", deliveryID: "dlv_1",
            text: "", state: .failed, createdAt: "2026-01-01T00:00:00Z")
        var followUp = normal
        followUp.followUp = true
        #expect(MessageButtonRules.available(for: followUp).isEmpty)
        #expect(MessageButtonRules.visible(for: followUp, preferences: h.model.chatPreferences).isEmpty)
        #expect(MessageButtonRules.available(for: normal) == [.retry])
        #expect(MessageButtonRules.visible(for: normal, preferences: h.model.chatPreferences) == [.retry])
    }

    // S16: 메시지 아래 '복사' 버튼 뷰가 소스에 없고(접근성 이름 `message.copy` 포함), 되돌리기 요청(H8)은 S16과 무관하게 항상 그려진다.
    @Test func s16_noCopyButtonViewAndUndoStaysAlways() async throws {
        let chat = try SourceFiles.terminalView("ChatView.swift")
        #expect(!chat.contains("message.copy"))
        #expect(!chat.contains("copyButton"))
        #expect(!chat.contains("\"복사\", icon"))
        #expect(chat.contains("message.retry") && chat.contains("message.undo"))
        // 우클릭 메뉴의 '복사'(H6)는 그대로다.
        #expect(chat.contains("Button(\"복사\") { model.submit(.copyMessage(messageID: message.id)) }"))
        // 설정을 꺼도 '되돌리기 요청'이 가리키는 조건(중지된 답)은 설정을 읽지 않는다.
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        h.change(ChatPreferences.Keys.messageButtons, to: false)
        let cancelled = Message(id: "m1", topicID: "topic_a", seq: 1, authorKind: .agent, authorProfile: "atlas", deliveryID: "dlv_1", text: "일부", state: .cancelled, createdAt: "2026-01-01T00:00:00Z")
        #expect(MessageButtonRules.visible(for: cancelled, preferences: h.model.chatPreferences).isEmpty)   // 메시지 버튼 규칙에는 없다
        #expect(!chat.contains("shown.contains(.undo)"))   // 되돌리기 요청은 `message.state == .cancelled`만 본다
    }

    // S16: 복사 동작(우클릭 메뉴 H6)은 설정과 무관하게 동작한다.
    @Test func s16_copyActionStillWorksWhenButtonsAreOff() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let clipboard = RecordingClipboard()
        h.model.clipboard = clipboard
        h.change(ChatPreferences.Keys.messageButtons, to: false)
        await h.model.perform(.copyMessage(messageID: "msg_a1"))
        #expect(clipboard.copied == ["표로 정리했어요"])
    }

    // S5: 동작 줄이기 설정(시스템 따름·항상 켬)이 터미널의 판단을 바꾼다.
    @Test func s5_reduceMotionSettingChangesTerminalDecision() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let m = h.model
        #expect(!m.isMotionReduced(system: false) && m.isMotionReduced(system: true))      // 시스템 따름(기본)
        h.change(SettingsKeys.reduceMotion, to: "alwaysOn")
        #expect(m.isMotionReduced(system: false) && m.isMotionReduced(system: true))
        h.change(SettingsKeys.reduceMotion, to: "followSystem")
        #expect(!m.isMotionReduced(system: false) && m.isMotionReduced(system: true))
    }

    // 설정이 바뀌면 관찰 중인 화면이 다시 그려진다(`settingsRevision`이 올라 `withObservationTracking`이 깨어난다).
    @Test func settingsChangeNotificationInvalidatesObservedViews() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let m = h.model
        let before = m.settingsRevision
        final class Flag: @unchecked Sendable { var fired = 0 }
        let chat = Flag(), motion = Flag()
        withObservationTracking { _ = m.chatPreferences.toolDisplay } onChange: { chat.fired += 1 }
        withObservationTracking { _ = m.isMotionReduced(system: false) } onChange: { motion.fired += 1 }
        h.change(ChatPreferences.Keys.toolDisplay, to: "off")
        #expect(m.settingsRevision == before + 1)
        #expect(chat.fired == 1 && motion.fired == 1)
    }

    // 다른 센터에서 온 알림은 무시한다(이 시험 전용 센터만 듣는다).
    @Test func settingsChangeFromAnotherCenterIsIgnored() async {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let before = h.model.settingsRevision
        NotificationCenter().post(name: .hejoSettingsDidChange, object: nil, userInfo: ["key": "x"])
        #expect(h.model.settingsRevision == before)
    }
}

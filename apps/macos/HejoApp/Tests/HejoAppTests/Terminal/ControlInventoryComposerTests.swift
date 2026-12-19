// controls.md I1–I10·I4+·I9+(입력창) 동작 시험. 모의 서버에 나간 요청의 메서드·경로·본문과 화면 모델(입력창) 상태를 단정한다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

private let sendReply = Fixture.sendResult(
    message: Fixture.message("msg_u9", seq: 9, user: true, text: "안녕"),
    deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])

private func png(_ name: String = "그림.png", bytes: Int = 4) -> PendingFile {
    PendingFile(name: name, mime: "image/png", data: Data(count: bytes))
}

private func uploadRoute(_ server: MockHejoServer) {
    server.plugin("POST", "/topics/topic_a/attachments") { request in
        guard case .string(let name)? = request.json["name"], case .string(let mime)? = request.json["mime"] else { return .error(400, code: "invalid_request") }
        return .created(#"{"id":"att_\#(name)","name":"\#(name)","mime":"\#(mime)","size":4,"kind":"\#(mime.hasPrefix("image/") ? "image" : "file")"}"#)
    }
}

/// I6용 모델 목록(`GET /models?agent=atlas`).
private func i6Models(current: (String, String), _ models: [(String, String)]) -> String {
    let items = models.map { #"{"provider":"\#($0.0)","provider_name":"\#($0.0)","id":"\#($0.1)","label":"\#($0.1)","context_window":null,"subscription_route":true}"# }
    return #"{"agent":"atlas","current":{"provider":"\#(current.0)","id":"\#(current.1)"},"models":[\#(items.joined(separator: ","))]}"#
}

/// I6용 직원 설정(`Fixture.settings`와 같은 모양, 제공자를 고를 수 있다).
private func i6Settings(provider: String, model: String, reasoning: String = "High", permission: String = "Ask", permissionApplied: Bool = true) -> String {
    #"{"topic_id":"topic_a","profile":"atlas","model":{"value":{"provider":"\#(provider)","id":"\#(model)"},"applied":true},"reasoning":{"value":"\#(reasoning)","applied":true},"permission":{"value":"\#(permission)","applied":\#(permissionApplied)},"updated_at":"2026-01-01T00:00:00Z"}"#
}

/// 시험 중에 바꾸는 `GET /models` 응답 단계.
private final class ModelListPhase: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Suite @MainActor struct ControlInventoryComposerTests {
    // I1: 입력 + Enter → 보내기. Shift+Enter는 줄바꿈, ⌘↩은 항상 보내기, 한글 입력기 조합 중에는 보내지 않는다.
    @Test func i1_enterSendsShiftEnterNewlineCommandReturnSendsAndComposingNeverSends() async {
        let h = await TerminalHarness.make { $0.plugin("POST", "/topics/topic_a/messages", .created(sendReply)) }
        let m = h.model
        let idle = ComposerKeyContext(mentionOpen: false, running: false, draftIsEmpty: false, browsingHistory: false)
        func key(_ key: ComposerKey, shift: Bool = false, option: Bool = false, command: Bool = false, composing: Bool = false) -> ComposerKeyAction {
            ComposerKeyPolicy.decide(ComposerKeyEvent(key: key, shift: shift, option: option, command: command, hasMarkedText: composing), context: idle)
        }
        #expect(key(.returnKey) == .send(.queue))
        #expect(key(.returnKey, shift: true) == .insertNewline)
        #expect(key(.returnKey, command: true) == .send(.queue))
        #expect(key(.returnKey, composing: true) == .passThrough)     // 입력기 조합 확정에 쓰이는 Enter
        #expect(key(.returnKey, command: true, composing: true) == .passThrough)

        m.setDraftText("안녕")
        // 조합 중 Enter는 아무것도 보내지 않는다.
        if case .send = key(.returnKey, composing: true) { Issue.record("조합 중에 보내기로 해석됨") }
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)

        guard case .send(let mode) = key(.returnKey) else { Issue.record("보내기가 아님"); return }
        #expect(await m.perform(.sendDraft(mode)) == nil)
        let post = h.server.sent("POST", "/topics/topic_a/messages")
        #expect(post.count == 1)
        #expect(post[0].json["text"] == .string("안녕"))
        #expect(post[0].json["to"] == nil && post[0].json["mode"] == nil)   // 멘션이 없고 진행 중이 아니면 받는 직원·방식은 서버 규칙에 맡긴다
        if case .string(let id)? = post[0].json["client_message_id"] { #expect(UUID(uuidString: id) != nil) } else { Issue.record("client_message_id 없음") }
        #expect(m.draft.text.isEmpty)                                   // 보낸 뒤 입력창이 비워진다
        #expect(await waitUntil { m.messages.items.last?.id == "msg_u9" })
    }

    // I1: 같은 시도의 재시도는 같은 client_message_id를, 글을 고치면 새 값을 쓴다. 실패하면 글이 남는다.
    @Test func i1_retryReusesClientMessageIDAndEditChangesIt() async {
        let failing = LockedFlag()
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/topics/topic_a/messages") { _ in failing.value ? .failure(.timedOut) : .created(sendReply) }
        }
        let m = h.model
        failing.value = true
        m.setDraftText("안녕")
        #expect(await m.perform(.sendDraft(.queue)) != nil)
        #expect(m.draft.text == "안녕" && m.notice?.contains("보내지 못했어요") == true)
        failing.value = false
        #expect(await m.perform(.sendDraft(.queue)) == nil)
        let ids = h.server.sent("POST", "/topics/topic_a/messages").compactMap { $0.json["client_message_id"] }
        #expect(ids.count == 2 && ids[0] == ids[1])

        m.setDraftText("다음 글")
        #expect(await m.perform(.sendDraft(.queue)) == nil)
        let all = h.server.sent("POST", "/topics/topic_a/messages").compactMap { $0.json["client_message_id"] }
        #expect(all.count == 3 && all[2] != all[1])
    }

    // I2: @ 입력 → 멤버 자동완성(이메일 모양 제외), 선택하면 멘션 토큰이 되어 to로 나간다.
    @Test func i2_mentionAutocompleteInsertsTokenAndSendsTo() async {
        let h = await TerminalHarness.make { $0.plugin("POST", "/topics/topic_a/messages", .created(sendReply)) }
        let m = h.model
        m.setDraftText("@mi")
        let query = MentionQuery.detect(text: "@mi", caret: 3)
        #expect(query == MentionQuery(start: 0, length: 3, query: "mi"))
        let names = MentionQuery.suggestions(for: "mi", members: m.crew).map(\.profile)
        #expect(names == ["mira"])
        #expect(MentionQuery.detect(text: "문의는 user@example.com", caret: 18) == nil)   // 이메일 모양은 멘션이 아니다
        #expect(MentionQuery.suggestions(for: "", members: m.crew).count == 3)
        // 키: 목록이 열려 있으면 ↑↓·Enter·Tab·Esc는 목록을 다룬다.
        let open = ComposerKeyContext(mentionOpen: true, running: true, draftIsEmpty: false, browsingHistory: false)
        func key(_ k: ComposerKey) -> ComposerKeyAction { ComposerKeyPolicy.decide(ComposerKeyEvent(key: k), context: open) }
        #expect([key(.up), key(.down), key(.returnKey), key(.tab), key(.escape)] == [.mentionPrevious, .mentionNext, .acceptMention, .acceptMention, .closeMention])

        let caret = m.applyMention(m.crew.first { $0.profile == "mira" }!, query: query!)
        #expect(m.draft.text == "@mira " && caret == 6)
        m.setDraftText("@mira 이 문장 다듬어 줘")
        #expect(m.composerRecipient.explicitRecipients == ["mira"])
        #expect(await m.perform(.sendDraft(.queue)) == nil)
        let post = h.server.sent("POST", "/topics/topic_a/messages")
        #expect(post.count == 1 && post[0].json["to"] == .array([.string("mira")]))
        #expect(post[0].json["text"] == .string("@mira 이 문장 다듬어 줘"))
    }

    // I3: 보내기 버튼 → I1과 같은 요청(같은 키 집합). 받는 직원·본문이 없으면 보내지 않는다.
    @Test func i3_sendButtonPostsSameRequestShapeAsEnter() async {
        let h = await TerminalHarness.make { $0.plugin("POST", "/topics/topic_a/messages", .created(sendReply)) }
        let m = h.model
        #expect(!m.canSendDraft)
        #expect(await m.perform(.sendDraft(.queue)) != nil)           // 빈 글은 보내지 않는다
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
        m.setDraftText("버튼으로 보내기")
        #expect(m.canSendDraft)
        #expect(await m.perform(.sendDraft(.queue)) == nil)
        let post = h.server.sent("POST", "/topics/topic_a/messages")
        #expect(post.count == 1)
        #expect(Set(post[0].json.keys) == ["text", "client_message_id"])
    }

    // I4: 진행 중이면 보내기 자리가 정지가 되고(Esc도 같다), 중단 요청 POST /interrupt {}가 나가며 쓰던 글(초안)은 그대로다.
    @Test func i4_stopRequestsInterruptKeepsDraft() async {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/interrupt", .ok(#"{"interrupted":["dlv_run"]}"#))
        }
        let m = h.model
        m.setDraftText("쓰던 글")
        #expect(m.isRunning)
        let running = ComposerKeyContext(running: true)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .escape), context: running) == .stop)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .escape), context: ComposerKeyContext(running: false)) == .passThrough)

        #expect(await m.perform(.stopAll) == nil)
        let post = h.server.sent("POST", "/topics/topic_a/interrupt")
        #expect(post.count == 1 && post[0].json.isEmpty)                 // 전체 중단은 profiles 없이 `{}`
        #expect(m.draft.text == "쓰던 글")
        #expect(m.isStopRequested("atlas"))
    }

    @Test func unrelatedCompletionPreservesCurrentTurnNotices() async {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/interrupt", .ok(#"{"interrupted":["dlv_run"]}"#))
            $0.plugin("PUT", "/topics/topic_a/agents/atlas/settings", .ok(Fixture.settings(reasoning: "Low")))
        }
        defer { h.cleanup() }
        let m = h.model
        await h.loadComposer()
        await m.updateSettings(SettingsUpdate(reasoning: .low))
        await m.stopAll()
        #expect(m.isStopRequested("atlas") && m.settingsChangedWhileRunning)

        h.server.emit("message.completed", id: "e-1", data: EventJSON.completed(
            topic: "topic_b", message: Fixture.message("msg_b", topic: "topic_b", seq: 2, text: "다른 답"),
            delivery: Fixture.delivery("dlv_msg_b", message: "msg_ub", state: "done")))
        // 같은 스트림의 다음 활동까지 적용되면 앞선 완료 처리가 끝난 것이다.
        h.server.emit("message.activity", id: "e-2", data: EventJSON.activity(
            message: "msg_run", Fixture.activity("act_1", name: "web_search", state: "done")))
        #expect(await waitUntil { m.messages.items.last?.activities.count == 1 })
        #expect(m.isStopRequested("atlas"))
        #expect(m.settingsChangedWhileRunning)

        h.server.emit("message.completed", id: "e-3", data: EventJSON.completed(
            message: Fixture.message("msg_run", seq: 2, text: "여기까지", state: "cancelled", delivery: "dlv_run"),
            delivery: Fixture.delivery("dlv_run", message: "msg_u1", state: "failed")))
        #expect(await waitUntil { !m.isStopRequested("atlas") && !m.settingsChangedWhileRunning })
    }

    @Test(arguments: [true, false])
    func lateSettingsResponseStaysWithOriginalTopic(success: Bool) async {
        let path = "/topics/topic_a/agents/atlas/settings"
        let h = await TerminalHarness.make {
            let reply: MockReply = success ? .ok(Fixture.settings(reasoning: "Low"))
                : .error(500, code: "internal_error", message: "저장 실패")
            $0.plugin("PUT", path, reply)
        }
        defer { h.cleanup() }
        await h.loadComposer()
        let m = h.model
        let gate = h.server.gate("PUT", path)
        defer { gate.open() }
        let saving = Task { await m.updateSettings(SettingsUpdate(reasoning: .low)) }
        #expect(await waitUntil { h.server.sent("PUT", path).count == 1 })
        m.selectTopic("topic_b")
        await h.loadComposer()
        gate.open()
        await saving.value
        #expect(m.composer.settings?.topicID == "topic_b")
        #expect(m.composer.settings?.reasoning.value == .high)
        #expect(m.composer.failure == nil)
    }

    // I4+: 정지 뒤 '중지를 요청했어요'는 중지 이벤트(message.completed cancelled)가 올 때까지 보이고, 오면 사라진다.
    @Test func i4plus_stopRequestedNoticeStaysUntilCancelledEvent() async {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/interrupt", .ok(#"{"interrupted":["dlv_run"]}"#))
        }
        let m = h.model
        await m.perform(.stopAll)
        #expect(m.isStopRequested("atlas"))
        // 다른 활동 이벤트가 와도 표시는 유지된다.
        h.server.emit("message.activity", id: "e-1", data: EventJSON.activity(message: "msg_run", Fixture.activity("act_1", name: "web_search", state: "failed")))
        #expect(await waitUntil { m.messages.items.last?.activities.count == 1 })
        #expect(m.isStopRequested("atlas"))

        h.server.emit("message.completed", id: "e-2", data: EventJSON.completed(
            message: Fixture.message("msg_run", seq: 2, text: "여기까지", state: "cancelled", delivery: "dlv_run"),
            delivery: Fixture.delivery("dlv_run", message: "msg_u1", state: "failed")))
        #expect(await waitUntil { !m.isStopRequested("atlas") })
        #expect(m.messages.items.last?.state == .cancelled && !m.isRunning)
    }

    // I5: 진행 중에 보내기 → 기본은 대기(mode:"queue"), ⌥↩는 끼워 넣기(mode:"steer"), 응답의 전달 상태가 보인다.
    @Test func i5_sendWhileRunningQueuesByDefaultAndOptionReturnSteers() async {
        let queued = Fixture.sendResult(message: Fixture.message("msg_u8", seq: 8, user: true, text: "다음 질문"), deliveries: [Fixture.delivery("dlv_q", message: "msg_u8", state: "queued")])
        let steered = Fixture.sendResult(message: Fixture.message("msg_u9", seq: 9, user: true, text: "방향 바꿔줘"), deliveries: [Fixture.delivery("dlv_s", message: "msg_u9", state: "running", reply: "msg_run")])
        let replies = LockedCounter()
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/messages") { _ in .created(replies.next() == 0 ? queued : steered) }
        }
        let m = h.model
        let running = ComposerKeyContext(running: true, draftIsEmpty: false)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .returnKey), context: running) == .send(.queue))
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .returnKey, option: true), context: running) == .send(.steer))

        m.setDraftText("다음 질문")
        #expect(await m.perform(.sendDraft(.queue)) == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages")[0].json["mode"] == .string("queue"))
        #expect(DeliveryStatusText.lines(deliveries: m.draft.deliveries, mode: m.draft.deliveryMode, members: m.crew) == ["Atlas · 앞의 답이 끝나면 시작해요 (대기)"])

        m.setDraftText("방향 바꿔줘")
        #expect(await m.perform(.sendDraft(.steer)) == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages")[1].json["mode"] == .string("steer"))
        #expect(DeliveryStatusText.lines(deliveries: m.draft.deliveries, mode: m.draft.deliveryMode, members: m.crew, steer: .steers) == ["Atlas · 진행 중인 답에 끼워 넣었어요"])
        #expect(DeliveryStatusText.lines(deliveries: m.draft.deliveries, mode: m.draft.deliveryMode, members: m.crew, steer: .interrupts) == ["Atlas · 현재 답을 멈추고 새로 시작했어요"])
    }

    // I6: 모델·추론·허용 칩 단축키(⌘/ · ⌘⇧/ · ⇧Tab) → PUT .../settings 부분 저장, 미적용 표시, 진행 중 변경은 다음 턴부터.
    // ⌘/는 보이는 최신 모델(anthropic·openai-codex)만 돈다. 모델 이름은 가상의 시험 입력이다.
    @Test func i6_chipShortcutsPutPartialSettingsAndShowUnapplied() async {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("GET", "/models", .ok(i6Models(
                current: ("anthropic", "claude-opus-5-5"),
                [("anthropic", "claude-opus-5-5"), ("anthropic", "claude-opus-5-1"), ("anthropic", "claude-sonnet-5-5")])))
            $0.plugin("GET", "/topics/topic_a/agents/atlas/settings", .ok(i6Settings(provider: "anthropic", model: "claude-opus-5-5")))
            $0.plugin("PUT", "/topics/topic_a/agents/atlas/settings") { request in
                var provider = "anthropic", model = "claude-opus-5-5"
                if case .object(let ref)? = request.json["model"], case .string(let p)? = ref["provider"], case .string(let id)? = ref["id"] { provider = p; model = id }
                var reasoning = "High", permission = "Ask"
                if case .string(let value)? = request.json["reasoning"] { reasoning = value }
                if case .string(let value)? = request.json["permission"] { permission = value }
                return .ok(i6Settings(provider: provider, model: model, reasoning: reasoning, permission: permission, permissionApplied: permission == "Ask"))
            }
        }
        let m = h.model
        await h.loadComposer()
        func key(_ k: ComposerKey, shift: Bool = false, command: Bool = false) -> ComposerKeyAction {
            ComposerKeyPolicy.decide(ComposerKeyEvent(key: k, shift: shift, command: command), context: ComposerKeyContext())
        }
        #expect(key(.slash, command: true) == .cycleModel && key(.slash, shift: true, command: true) == .cycleReasoning && key(.tab, shift: true) == .cyclePermission)

        #expect(!m.settingsChangedWhileRunning)
        await m.perform(.cycleModel)
        let modelPuts = h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings")
        #expect(modelPuts.count == 1)   // 정확히 한 번, 다음 최신 모델(이전 모델 claude-opus-5-1은 건너뜀)
        #expect(modelPuts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-sonnet-5-5")])])
        #expect(m.composer.settings?.model.value == ModelRef(provider: "anthropic", id: "claude-sonnet-5-5"))

        await m.perform(.cycleReasoning)
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings")[1].json == ["reasoning": .string("Max")])
        #expect(m.composer.settings?.reasoning.value == .max)

        #expect(m.isRunning && m.settingsChangedWhileRunning)           // 진행 중 변경은 다음 턴부터라는 안내
        await m.perform(.cyclePermission)
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings")[2].json == ["permission": .string("Accept edits")])
        #expect(m.composer.settings?.permission.value == .acceptEdits && m.composer.settings?.permission.applied == false)   // (미적용) 표시
    }

    // I6: 목록이 제외 제공자 모델뿐이면 ⌘/는 아무것도 보내지 않는다.
    @Test func i6_cycleModelSendsNothingWhenOnlyExcludedProviders() async {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("PUT", "/topics/topic_a/agents/atlas/settings", .ok(Fixture.settings(model: "model-example-2")))
        }
        let m = h.model
        await h.loadComposer()
        #expect(m.composer.models?.models.map(\.provider) == ["example-provider", "example-provider"])
        await m.perform(.cycleModel)
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings").isEmpty)
        #expect(m.composer.settings?.model.value?.id == "model-example-1")
    }

    // I6: 모델 목록 다시 읽기 — 성공하면 목록·분류·⌘/ 대상이 새 목록을 따르고, 실패하면 앞 목록을 그대로 둔다.
    @Test func i6_reloadComposerModelsReplacesListOrKeepsPreviousOnFailure() async {
        let phase = ModelListPhase()
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/agents/atlas/settings", .ok(i6Settings(provider: "anthropic", model: "claude-opus-5-5")))
            $0.plugin("GET", "/models") { _ in
                switch phase.value {
                case 0: return .ok(i6Models(current: ("anthropic", "claude-opus-5-5"), [("anthropic", "claude-opus-5-5"), ("anthropic", "claude-opus-5-1")]))
                case 1: return .ok(i6Models(current: ("anthropic", "claude-opus-5-5"),
                                            [("anthropic", "claude-opus-5-6"), ("anthropic", "claude-opus-5-5"), ("anthropic", "claude-sonnet-5-5")]))
                default: return .error(500, code: "internal_error")
                }
            }
            $0.plugin("PUT", "/topics/topic_a/agents/atlas/settings", .ok(i6Settings(provider: "anthropic", model: "claude-opus-5-6")))
        }
        let m = h.model
        await h.loadComposer()
        #expect(m.composerModelCatalog?.latestEntries.map(\.modelID) == ["claude-opus-5-5"])
        await m.perform(.cycleModel)   // 최신이 하나뿐이라 보내지 않는다
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings").isEmpty)

        phase.value = 1
        #expect(await m.reloadComposerModels())
        // AC-11: 최초 읽기와 목록 재조회에서 직원 설정도 각각 한 번 읽는다.
        #expect(h.server.sent("GET", "/agents/atlas/config").count == 2)
        #expect(h.server.sent("GET", "/models").last?.query["agent"] == "atlas")
        #expect(m.composer.models?.models.map(\.id) == ["claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-5"])
        let catalog = m.composerModelCatalog
        #expect(catalog?.latestEntries.map(\.modelID) == ["claude-opus-5-6", "claude-sonnet-5-5"])
        #expect(catalog?.sections.first?.previous.map(\.modelID) == ["claude-opus-5-5"] && catalog?.currentEntry?.isLatest == false)
        await m.perform(.cycleModel)   // 현재가 이전 모델이 되었으므로 첫 최신 모델로
        #expect(h.server.sent("PUT", "/topics/topic_a/agents/atlas/settings").map(\.json)
                == [["model": .object(["provider": .string("anthropic"), "id": .string("claude-opus-5-6")])]])

        phase.value = 2
        let before = m.composer.models
        #expect(await m.reloadComposerModels() == false)
        #expect(m.composer.models == before && m.composerModelCatalog?.latestEntries.map(\.modelID) == ["claude-opus-5-6", "claude-sonnet-5-5"])
    }

    // I7: 첨부(＋·붙여넣기·끌어 놓기) → POST /attachments, 칩 표시·제거, 보낼 때 attachments id. 업로드 끝나기 전에는 보내기 비활성, 한도 초과는 올리지 않는다.
    @Test func i7_attachUploadsChipsBlockSendWhileUploadingAndEnforceLimits() async {
        let h = await TerminalHarness.make {
            uploadRoute($0)
            $0.plugin("POST", "/topics/topic_a/messages", .created(sendReply))
        }
        let m = h.model
        let gate = h.server.gate("POST", "/topics/topic_a/attachments")
        m.setDraftText("그림 봐 줘")
        let upload = Task { await m.perform(.attach([png("a.png")])) }
        #expect(await waitUntil { m.draft.hasUploading })
        #expect(m.draft.attachments.map(\.name) == ["a.png"] && !m.canSendDraft)   // 업로드 중 보내기 비활성
        gate.open()
        await upload.value
        #expect(m.draft.attachments.first?.uploadedID == "att_a.png" && m.canSendDraft)
        let body = h.server.sent("POST", "/topics/topic_a/attachments")[0].json
        #expect(body["name"] == .string("a.png") && body["mime"] == .string("image/png") && body["data_base64"] == .string(Data(count: 4).base64EncodedString()))

        #expect(await m.perform(.sendDraft(.queue)) == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages")[0].json["attachments"] == .array([.string("att_a.png")]))
        #expect(m.draft.attachments.isEmpty)   // 보낸 뒤 칩이 비워진다

        // 제거: 칩을 지우면 보내는 목록에서 빠진다.
        await m.perform(.attach([png("b.png")]))
        let chip = m.draft.attachments[0]
        await m.perform(.removeAttachment(chipID: chip.id))
        #expect(m.draft.attachments.isEmpty)

        // 한도: 개당 16MB 초과는 올리지 않고, 이미지는 10개까지.
        let before = h.server.sent("POST", "/topics/topic_a/attachments").count
        await m.perform(.attach([png("큰.png", bytes: ContractConstants.attachmentMaxBytes + 1)]))
        #expect(h.server.sent("POST", "/topics/topic_a/attachments").count == before && m.notice?.contains("16MB") == true)
        await m.perform(.attach((1...11).map { png("i\($0).png") }))
        #expect(m.draft.attachments.count == ContractConstants.attachmentMaxImages)
        #expect(h.server.sent("POST", "/topics/topic_a/attachments").count == before + 10)
        #expect(m.notice?.contains("이미지는") == true)
    }

    // I7: 올리다 실패한 칩은 오류를 보이고 보내기를 막는다(지우면 다시 보낼 수 있다).
    @Test func i7_failedUploadBlocksSendUntilRemoved() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/topics/topic_a/attachments", .error(413, code: "attachment_too_large", message: "너무 큼"))
        }
        let m = h.model
        m.setDraftText("파일")
        await m.perform(.attach([png("x.png")]))
        #expect(m.draft.hasFailedAttachment && !m.canSendDraft)
        #expect(m.notice?.contains("16MB") == true)
        await m.perform(.removeAttachment(chipID: m.draft.attachments[0].id))
        #expect(m.canSendDraft)
    }

    // I8: 빈 입력에서 ↑ → 이 주제에서 보낸 지난 메시지를 최근 것부터 불러오고(↓로 되돌아옴), 요청은 없다. 고치면 불러오기가 끝난다.
    @Test func i8_historyBrowsesSentMessagesFromMemory() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "첫 번째"), Fixture.message("msg_a1", seq: 2, text: "답"),
                Fixture.message("msg_u2", seq: 3, user: true, text: "두 번째"),
            ])))
        }
        let m = h.model
        let before = h.server.requests.count
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .up), context: ComposerKeyContext(draftIsEmpty: true)) == .historyOlder)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .up), context: ComposerKeyContext(draftIsEmpty: false)) == .passThrough)
        await m.perform(.historyOlder)
        #expect(m.draft.text == "두 번째" && m.draft.isBrowsingHistory)
        await m.perform(.historyOlder)
        #expect(m.draft.text == "첫 번째")
        await m.perform(.historyOlder)
        #expect(m.draft.text == "첫 번째")
        await m.perform(.historyNewer)
        #expect(m.draft.text == "두 번째")
        await m.perform(.historyNewer)
        #expect(m.draft.text == "" && !m.draft.isBrowsingHistory)
        await m.perform(.historyOlder)
        m.setDraftText("두 번째 고침")
        #expect(!m.draft.isBrowsingHistory)
        #expect(h.server.requests.count == before)
    }

    // I9: 컨텍스트 원 → 사용/한도 팝오버, 모르는 값은 '알 수 없음'. GET .../context로 읽는다.
    @Test func i9_contextPopoverShowsUsageOrUnknown() async {
        let h = await TerminalHarness.make()
        await h.loadComposer()
        #expect(h.server.sent("GET", "/topics/topic_a/agents/atlas/context").count == 1)
        let known = ContextSummary.make(context: h.model.composer.context)
        #expect(known.usageText == "12.8K / 200K 토큰" && known.percentText == "6%" && known.percent == 6)

        let unknownServer = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/agents/atlas/context", .ok(Fixture.context(used: "null", limit: "null", percent: "null")))
        }
        await unknownServer.loadComposer()
        let unknown = ContextSummary.make(context: unknownServer.model.composer.context)
        #expect(unknown.usageText == "알 수 없음" && unknown.percentText == "알 수 없음" && unknown.percent == nil)
        #expect(ContextSummary.make(context: nil).usageText == "알 수 없음")
    }

    // I9+: 컨텍스트 팝오버 '대화 압축' → POST /topics/{id}/agents/{profile}/compress, 끝나면 사용량 갱신. 진행 중이면 요청하지 않고, 409 agent_busy는 문구.
    @Test func i9plus_compressRequestsAndRefreshesUsageButNotWhileRunning() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/topics/topic_a/agents/atlas/compress", .ok(#"{"topic_id":"topic_a","profile":"atlas","compressed":true,"used":5000,"limit":200000,"percent":3,"estimated":false,"source":"hermes_usage","updated_at":"2026-01-01T00:20:00Z"}"#))
        }
        let m = h.model
        await h.loadComposer()
        #expect(m.composer.context?.used == 12840)
        #expect(await m.perform(.compressContext) == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/agents/atlas/compress").count == 1)
        #expect(m.composer.context?.used == 5000 && ContextSummary.make(context: m.composer.context).percentText == "3%")

        h.server.plugin("POST", "/topics/topic_a/agents/atlas/compress", .error(409, code: "agent_busy", message: "진행 중"))
        let busy = await m.perform(.compressContext)
        #expect(busy?.contains("압축할 수 없어요") == true)
        #expect(m.composer.context?.used == 5000)

        // 진행 중에는 버튼이 비활성이고 모델도 요청하지 않는다.
        let running = await TerminalHarness.make { runningScene($0) }
        await running.loadComposer()
        #expect(running.model.isRunning)
        #expect(await running.model.perform(.compressContext) != nil)
        #expect(running.server.sent("POST", "/topics/topic_a/agents/atlas/compress").isEmpty)
    }

    // I10: 주제 전환 → 주제별 초안이 유지된다(메모리만). 디스크(UserDefaults)에 본문이 남지 않고 전송 요청도 없다.
    @Test func i10_draftsAreKeptPerTopicInMemoryOnly() async {
        let h = await TerminalHarness.make()
        let m = h.model
        m.setDraftText("A 주제 초안 i10-고유문구")
        await m.perform(.selectTopic("topic_b"))
        #expect(m.draft.text.isEmpty)
        m.setDraftText("B 주제 초안 i10-고유문구")
        await m.perform(.selectTopic("topic_a"))
        #expect(m.draft.text == "A 주제 초안 i10-고유문구")
        await m.perform(.selectTopic("topic_b"))
        #expect(m.draft.text == "B 주제 초안 i10-고유문구")
        #expect(h.server.writes.isEmpty)
        let stored = UserDefaults.standard.dictionaryRepresentation().description
        #expect(!stored.contains("i10-고유문구"))
        // 보내지 않은 초안은 비우면 사라진다.
        m.setDraftText("")
        #expect(m.drafts["topic_b"] == nil)
    }
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
}

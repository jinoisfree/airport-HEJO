// 펫 버튼·클릭 동작 시험(controls.md P1–P4). 모든 시험은 '실제로 일어난 일'을 단정한다:
// P1 터미널 창이 실제로 보였다/숨었다, P2·P3 모의 서버에 나간 요청의 메서드·경로·본문, P4 UserDefaults에 저장된 값과 즉시 반영·위치 기본값.
// 시험 이름에 P1·P2·P3·P4가 들어 있다(ControlInventoryTests가 이름으로 대응표를 만든다). 임시 UserDefaults 도메인과 모의 서버만 쓴다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

// MARK: 모의 부품

@MainActor private final class ActionHost: PetTerminalHost {
    var isVisible = false
    var frame = CGRect(x: 100, y: 100, width: 1280, height: 800)
    var onCloseRequested: (() -> Void)?
    var shows = 0, hides = 0
    func show(makeKey: Bool) { isVisible = true; shows += 1 }
    func hide() { isVisible = false; hides += 1 }
}

private final class ActionReader: ThreeTapReading, @unchecked Sendable {
    var onHealth: ((ThreeTapHealth) -> Void)?
    var onTap: (() -> Void)?
    var starts = 0, stops = 0
    func start() { starts += 1 }
    func stop() { stops += 1 }
    func reconnect() {}
}

@MainActor private final class ActionSource: PetStateSource {
    var petSnapshot = PetSnapshot()
}

/// 아무 요청도 하지 않는 동작 틀(P1·P4 시험).
@MainActor private final class NoRemoteActions: PetActions {
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
}

private func temporarySettings() -> (PetSettings, UserDefaults, () -> Void) {
    let (defaults, _, cleanup) = TestDefaults.make("pet-action")
    return (PetSettings(defaults: defaults), defaults, cleanup)
}

/// 터미널 창 토글 모의: 실제 `PetTerminalFlow`가 모의 창을 보이고 숨긴다(동작 줄이기로 변형 없이 바로).
@MainActor private struct TerminalRig {
    let host = ActionHost()
    let flow: PetTerminalFlow
    init() { flow = PetTerminalFlow(host: host, clock: { 0 }, reducedMotion: { true }) }
}

// MARK: 대응표

@Suite struct PetControlMapTests {
    // 규칙: controls.md의 펫 항목은 P1–P4 네 개이고, 모든 동작 종류는 대응표에 한 번씩(번호 없는 말풍선 버튼은 따로) 나온다.
    @Test func controlMapCoversEveryActionKind() {
        #expect(PetControls.ids == ["P1", "P2", "P3", "P4"])
        let mapped = PetControls.actions.values.flatMap { $0 } + PetControls.unnumbered
        #expect(Set(mapped) == Set(PetAction.Kind.allCases))
        #expect(mapped.count == PetAction.Kind.allCases.count)
    }

    // 규칙: 말풍선 버튼은 이름 있는 동작으로 바뀐다(허락 세 가지·질문 선택지·링크·대화 열기·닫기).
    @Test func bubbleButtonsMapToActions() {
        #expect(PetAction(.approve(pendingID: "p", choice: .deny)) == .approve(pendingID: "p", choice: .deny))
        #expect(PetAction(.answer(pendingID: "p", qid: "q", choice: "예")) == .answer(pendingID: "p", qid: "q", choice: "예"))
        #expect(PetAction(.openTerminal) == .openTerminal && PetAction(.dismiss) == .dismissBubble)
        let url = URL(string: "https://example.com")!
        #expect(PetAction(.link(url)) == .openLink(url))
        #expect(PetAction.approve(pendingID: "p", choice: .deny).isRemote && PetAction.reply(topicID: "t", text: "a", to: nil, clientMessageID: "c").isRemote)
        #expect(!PetAction.toggleTerminal(.click).isRemote && !PetAction.resetPosition.isRemote)
    }
}

// MARK: P1 클릭 · 세 손가락 탭

@Suite @MainActor struct PetP1Tests {
    private func runner(_ rig: TerminalRig, settings: PetSettings, threeTap: ThreeTapController? = nil,
                        allowed: @escaping () -> Bool = { true }) -> PetActionRunner {
        var effects = PetActionRunner.Effects()
        effects.toggleTerminal = { rig.flow.toggle() }
        effects.openTerminal = { rig.flow.open() }
        effects.gestureAllowed = allowed
        return PetActionRunner(actions: NoRemoteActions(), settings: settings, threeTap: threeTap, effects: effects)
    }

    // 규칙(P1): 펫 클릭은 터미널 창을 펼치고, 다시 클릭하면 닫는다.
    @Test func p1_clickTogglesTerminal() {
        let (settings, _, cleanup) = temporarySettings(); defer { cleanup() }
        let rig = TerminalRig()
        let runner = runner(rig, settings: settings)
        #expect(runner.performLocal(.toggleTerminal(.click)))
        #expect(rig.host.isVisible && rig.host.shows == 1)
        #expect(runner.performLocal(.toggleTerminal(.click)))
        #expect(!rig.host.isVisible && rig.host.hides == 1)
    }

    // 규칙(P1): 세 손가락 탭(켬·트랙패드 준비됨)은 클릭과 같은 길로 터미널 창을 여닫는다.
    @Test func p1_threeFingerTapTogglesTerminalWhenOn() {
        let (settings, _, cleanup) = temporarySettings(); defer { cleanup() }
        let rig = TerminalRig()
        var now = 100.0
        let threeTap = ThreeTapController(settings: settings, live: true, reader: ActionReader(), now: { now })
        let runner = runner(rig, settings: settings, threeTap: threeTap)
        runner.bindThreeTap()
        threeTap.start(); threeTap.receive(.ready)
        threeTap.tapped()
        #expect(rig.host.isVisible)
        now += 1; threeTap.tapped()
        #expect(!rig.host.isVisible)
    }

    // 규칙(P1): 세 손가락 탭을 끄면(설정 체크 해제) 탭에 무반응이다. 클릭은 그대로 동작한다.
    @Test func p1_threeFingerTapOffIsSilentButClickStillWorks() async {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        let rig = TerminalRig()
        var now = 100.0
        let threeTap = ThreeTapController(settings: settings, live: true, reader: ActionReader(), now: { now })
        let runner = runner(rig, settings: settings, threeTap: threeTap)
        runner.bindThreeTap()
        threeTap.start(); threeTap.receive(.ready)
        #expect(await runner.perform(.setThreeTapEnabled(false)))
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") as? Bool == false)
        now += 1; threeTap.tapped()
        #expect(!rig.host.isVisible && rig.host.shows == 0 && rig.host.hides == 0)      // 무반응
        runner.dispatch(.toggleTerminal(.click))
        #expect(rig.host.isVisible)                                                      // 클릭은 그대로
    }

    // 규칙(P1): 펫이 숨었거나 쉬는 중이면 세 손가락 탭은 무반응이다(클릭은 펫이 보일 때만 가능하므로 따로 막지 않는다).
    @Test func p1_threeFingerTapIgnoredWhilePetHiddenOrPaused() {
        let (settings, _, cleanup) = temporarySettings(); defer { cleanup() }
        let rig = TerminalRig()
        var allowed = false
        let runner = runner(rig, settings: settings, allowed: { allowed })
        #expect(!runner.performLocal(.toggleTerminal(.threeFingerTap)))
        #expect(!rig.host.isVisible)
        allowed = true
        #expect(runner.performLocal(.toggleTerminal(.threeFingerTap)))
        #expect(rig.host.isVisible)
    }

    // 규칙(P1·말풍선 '대화 열기'): 열기는 창을 펼치기만 한다(이미 열려 있어도 닫지 않는다).
    @Test func p1_openTerminalFromBubbleOnlyOpens() {
        let (settings, _, cleanup) = temporarySettings(); defer { cleanup() }
        let rig = TerminalRig()
        let runner = runner(rig, settings: settings)
        runner.performLocal(.openTerminal); runner.performLocal(.openTerminal)
        #expect(rig.host.isVisible && rig.host.hides == 0)
    }
}

// MARK: P2 말풍선 허락·항상·거절

@Suite @MainActor struct PetP2Tests {
    private func rig() async throws -> (PetScriptedServer, TerminalModel, PetActionRunner) {
        let server = PetScriptedServer.withPending()
        let model = try await petConnectedModel(server, waitForPending: 3)
        let runner = PetActionRunner(actions: TerminalModelPetActions(model: model), settings: temporarySettings().0)
        return (server, model, runner)
    }

    // 규칙(P2): 허락 세 버튼은 각각 `POST /pending/{id}/respond {choice}`를 보내고 대기 항목이 사라진다.
    @Test func p2_approvalButtonsPostChoice() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        let wanted: [(String, ApprovalChoice, String)] = [("pnd_example_1", .allowOnce, "allow_once"),
                                                          ("pnd_example_2", .allowAlwaysTopic, "allow_always_topic")]
        for (id, choice, raw) in wanted {
            #expect(await runner.perform(.approve(pendingID: id, choice: choice)))
            let sent = try #require(server.posts.last)
            #expect(sent.method == "POST" && sent.path == "/api/plugins/hejo_app/pending/\(id)/respond")
            #expect(sent.json as? [String: String] == ["choice": raw])
            #expect(!model.pending.items.contains { $0.id == id })
        }
        #expect(server.posts.count == 2)
    }

    // 규칙(P2): 거절도 같은 경로에 `{"choice":"deny"}`.
    @Test func p2_denyPostsDeny() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        #expect(await runner.perform(.approve(pendingID: "pnd_example_1", choice: .deny)))
        let sent = try #require(server.posts.last)
        #expect(sent.path == "/api/plugins/hejo_app/pending/pnd_example_1/respond")
        #expect(sent.json as? [String: String] == ["choice": "deny"])
    }

    // 규칙(P2): 질문 선택지 버튼은 `{"answers":{qid: 선택}}`을 같은 경로로 보낸다.
    @Test func p2_questionButtonPostsAnswers() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        #expect(await runner.perform(.answer(pendingID: "pnd_example_3", qid: "q1", choice: "월별")))
        let sent = try #require(server.posts.last)
        #expect(sent.path == "/api/plugins/hejo_app/pending/pnd_example_3/respond")
        #expect((sent.json?["answers"] as? [String: String]) == ["q1": "월별"])
        #expect(!model.pending.items.contains { $0.id == "pnd_example_3" })
    }

    // 규칙(P2 = H1): 말풍선 버튼이 보낸 요청은 터미널 허락 카드(H1, 모델의 응답 함수)가 보낸 요청과 메서드·경로 모양·본문이 같다.
    @Test func p2_sameRequestAsTerminalCardH1() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        #expect(await runner.perform(.approve(pendingID: "pnd_example_1", choice: .allowOnce)))
        let item = try #require(model.pending.items.first { $0.id == "pnd_example_2" })
        await model.respond(to: item, choice: .allowOnce)
        let pet = server.posts[0], card = server.posts[1]
        #expect(pet.method == card.method)
        #expect(pet.path.replacingOccurrences(of: "pnd_example_1", with: "ID") == card.path.replacingOccurrences(of: "pnd_example_2", with: "ID"))
        #expect(pet.body == card.body)
    }

    // 규칙(P2): 이미 응답된 요청(409)이면 말풍선 항목도 사라진다(다시 누를 수 없다). 요청은 한 번만 나간다.
    @Test func p2_alreadyResolvedRemovesItem() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        server.override { r in
            r.method == "POST" ? (409, #"{"error":{"code":"already_resolved","message":"이미 응답된 요청입니다.","details":{"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}}}"#) : nil
        }
        _ = await runner.perform(.approve(pendingID: "pnd_example_1", choice: .allowOnce))
        #expect(server.posts.count == 1)
        #expect(!model.pending.items.contains { $0.id == "pnd_example_1" })
    }

    // 규칙(P2): 목록에 없는 대기 항목(이미 사라짐)은 요청을 보내지 않고 실패로 끝난다.
    @Test func p2_unknownPendingSendsNothing() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        #expect(await runner.perform(.approve(pendingID: "pnd_example_99", choice: .allowOnce)) == false)
        #expect(server.posts.isEmpty)
    }
}

// MARK: P3 바로 답하기

@Suite @MainActor struct PetP3Tests {
    @Test func p3_runningReplyUsesSteerAndKeepsClientID() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/health", .ok(Fixture.health(epoch: $0.epoch, split: true)))
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/messages", .created(Fixture.sendResult(
                message: Fixture.message("msg_u9", seq: 9, user: true, text: "추가"),
                deliveries: [Fixture.delivery("dlv_s", message: "msg_u9", state: "running", reply: "msg_run")])))
        }
        defer { h.cleanup() }
        #expect(h.model.chatPreferences.defaultSendMode == .steer)
        let actions = TerminalModelPetActions(model: h.model, plugin: { h.model.pluginClient })
        #expect(await actions.sendReply(topicID: "topic_a", text: "추가", to: ["atlas"], clientMessageID: "cmid_1"))
        let posts = h.server.sent("POST", "/topics/topic_a/messages")
        #expect(posts.count == 1)
        #expect(posts.first?.json["mode"] == .string("steer"))
        #expect(posts.first?.json["client_message_id"] == .string("cmid_1"))
    }

    private func rig(plugin: Bool = true, ids: [String] = []) async throws -> (PetScriptedServer, TerminalModel, PetActionRunner) {
        let server = PetScriptedServer()
        let model = try await petConnectedModel(server)
        // 터미널은 다른 주제를 보고 있다.
        model.selectTopic("topic_example_selected")
        try await petWait("선택 주제") { model.selectedTopicID == "topic_example_selected" }
        let client: PluginClient? = plugin ? petPluginClient(server) : nil
        let actions = TerminalModelPetActions(model: model, plugin: { client })
        var queue = ids
        let runner = PetActionRunner(actions: actions, settings: temporarySettings().0,
                                     makeClientMessageID: { queue.isEmpty ? UUID().uuidString : queue.removeFirst() })
        return (server, model, runner)
    }

    // 규칙(P3): 말풍선 답하기는 그 말풍선의 주제 경로로 `{text, to:[직원], client_message_id}`를 보낸다(터미널이 고른 주제와 달라도).
    @Test func p3_replySendsToBubbleTopic() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        let action = runner.replyAction(topicID: "topic_example_bubble", text: "지금 진행해 줘", to: ["atlas"])
        #expect(await runner.perform(action))
        let sent = try #require(server.posts.last)
        #expect(server.posts.count == 1)
        #expect(sent.method == "POST" && sent.path == "/api/plugins/hejo_app/topics/topic_example_bubble/messages")
        let body = try #require(sent.json)
        #expect(body["text"] as? String == "지금 진행해 줘")
        #expect(body["to"] as? [String] == ["atlas"])
        let clientID = try #require(body["client_message_id"] as? String)
        #expect(UUID(uuidString: clientID) != nil)
        #expect(Set(body.keys) == ["text", "to", "client_message_id"])                // 첨부·모드는 붙이지 않는다
        #expect(!server.requests.contains { $0.method == "POST" && $0.path.contains("topic_example_selected") })
        #expect(model.selectedTopicID == "topic_example_selected")                       // 터미널 선택은 그대로
    }

    // 규칙(P3): 말풍선 주제가 터미널이 고른 주제와 같으면 같은 경로로 간다.
    @Test func p3_replyToSelectedTopicUsesSamePath() async throws {
        let (server, model, runner) = try await rig(); defer { model.shutdown() }
        #expect(await runner.perform(runner.replyAction(topicID: "topic_example_selected", text: "응", to: nil)))
        let sent = try #require(server.posts.last)
        #expect(sent.path == "/api/plugins/hejo_app/topics/topic_example_selected/messages")
        #expect(sent.json?["to"] == nil)                                                 // 받는 사람이 없으면 키를 뺀다(서버가 정한다)
    }

    // 규칙(P3): 실패한 전송을 같은 글로 다시 보내면 같은 `client_message_id`(서버가 중복을 막는다). 성공하면 다음 글은 새 키.
    @Test func p3_retryKeepsClientMessageIDUntilSuccess() async throws {
        let (server, model, runner) = try await rig(ids: ["cmid_example_1", "cmid_example_2", "cmid_example_3"]); defer { model.shutdown() }
        server.override { r in r.method == "POST" ? (500, #"{"error":{"code":"internal","message":"x","details":{}}}"#) : nil }
        #expect(await runner.perform(runner.replyAction(topicID: "topic_example_bubble", text: "다시", to: ["atlas"])) == false)
        #expect(await runner.perform(runner.replyAction(topicID: "topic_example_bubble", text: "다시", to: ["atlas"])) == false)
        let failed = server.posts.compactMap { $0.json?["client_message_id"] as? String }
        #expect(failed == ["cmid_example_1", "cmid_example_1"])
        #expect(await runner.perform(runner.replyAction(topicID: "topic_example_bubble", text: "다시", to: ["beta"])) == false)
        #expect(server.posts.last?.json?["client_message_id"] as? String == "cmid_example_2")
        // 서버가 살아나면 같은 키로 성공하고, 그 뒤 새 글은 새 키를 쓴다.
        server.clearOverrides()
        let again = PetActionRunner(actions: TerminalModelPetActions(model: model, plugin: { petPluginClient(server) }),
                                    settings: temporarySettings().0, makeClientMessageID: { "cmid_example_9" })
        #expect(await again.perform(again.replyAction(topicID: "topic_example_bubble", text: "새 글", to: nil)))
        #expect(server.posts.last?.json?["client_message_id"] as? String == "cmid_example_9")
    }

    // 규칙(P3): 글이 바뀌면 새 키, 성공한 뒤에는 같은 글이라도 새 키.
    @Test func p3_replyAttemptKeys() {
        var count = 0
        var attempt = PetReplyAttempt(make: { count += 1; return "k\(count)" })
        #expect(attempt.clientMessageID(topicID: "t1", text: "a") == "k1")
        #expect(attempt.clientMessageID(topicID: "t1", text: "a") == "k1")
        #expect(attempt.clientMessageID(topicID: "t1", text: "b") == "k2")
        #expect(attempt.clientMessageID(topicID: "t2", text: "b") == "k3")
        attempt.succeeded()
        #expect(attempt.clientMessageID(topicID: "t2", text: "b") == "k4")
    }

    // 규칙(P3): 연결 클라이언트를 얻을 수 없는 구성에서는 지금 선택한 주제에만 보내고, 다른 주제 말풍선은 요청 없이 실패한다(조용히 엉뚱한 주제로 가지 않는다).
    @Test func p3_withoutClientNeverSendsToAnotherTopic() async throws {
        let (server, model, runner) = try await rig(plugin: false); defer { model.shutdown() }
        #expect(await runner.perform(runner.replyAction(topicID: "topic_example_bubble", text: "안 간다", to: nil)) == false)
        #expect(server.posts.isEmpty)
    }

    // 규칙(P3): 연결이 없으면(모델이 아직 연결 전) 어떤 요청도 나가지 않는다.
    @Test func p3_disconnectedSendsNothing() async {
        let model = TerminalModel(dependencies: TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") }))
        let runner = PetActionRunner(actions: TerminalModelPetActions(model: model, plugin: { nil }), settings: temporarySettings().0)
        #expect(await runner.perform(runner.replyAction(topicID: "t", text: "x", to: nil)) == false)
    }
}

// MARK: P4 펫 설정 창

@Suite @MainActor struct PetP4Tests {
    private func runner(_ settings: PetSettings, threeTap: ThreeTapController? = nil,
                        effects: PetActionRunner.Effects = PetActionRunner.Effects()) -> PetActionRunner {
        PetActionRunner(actions: NoRemoteActions(), settings: settings, threeTap: threeTap, effects: effects)
    }

    // 규칙(P4): 체크 3개 중 말풍선 두 개는 누르는 즉시 UserDefaults에 저장되고, 저장된 뒤에 화면 반영(applySettings)이 불린다.
    @Test func p4_bubbleChecksSaveThenApplyImmediately() async {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        var seen: [(always: Bool, reply: Bool)] = []
        var effects = PetActionRunner.Effects()
        effects.applySettings = { seen.append((settings.bubbleAlwaysShown, settings.bubbleReplyEnabled)) }
        let runner = runner(settings, effects: effects)
        #expect(await runner.perform(.setBubbleAlwaysShown(true)))
        #expect(defaults.object(forKey: "hejo.pet.bubbleAlwaysShown") as? Bool == true)
        #expect(await runner.perform(.setBubbleReplyEnabled(false)))
        #expect(defaults.object(forKey: "hejo.pet.bubbleReplyEnabled") as? Bool == false)
        #expect(seen.count == 2 && seen[0] == (true, true) && seen[1] == (true, false))   // 반영 시점에 새 값이 이미 저장돼 있다
        #expect(await runner.perform(.setBubbleAlwaysShown(false)))
        #expect(defaults.object(forKey: "hejo.pet.bubbleAlwaysShown") as? Bool == false)
        #expect(PetSettings(defaults: defaults).bubbleReplyEnabled == false)               // 다시 읽어도 그대로
    }

    // 규칙(P4): 세 손가락 탭 체크는 컨트롤러를 거쳐 저장되고 리더를 멈추거나 시작한다.
    @Test func p4_threeTapCheckPersistsAndTogglesReader() async {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        let reader = ActionReader()
        let threeTap = ThreeTapController(settings: settings, live: true, reader: reader)
        threeTap.start(); threeTap.receive(.ready)
        let runner = runner(settings, threeTap: threeTap)
        #expect(await runner.perform(.setThreeTapEnabled(false)))
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") as? Bool == false)
        #expect(!threeTap.isActive && reader.stops >= 1)
        #expect(await runner.perform(.setThreeTapEnabled(true)))
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") as? Bool == true)
        #expect(threeTap.isActive && reader.starts == 2)
    }

    // 규칙(P4): 이 Mac에서 세 손가락 탭을 쓸 수 없으면(실패 래치) 체크를 눌러도 저장값은 그대로다.
    @Test func p4_threeTapCheckUnavailableKeepsStoredValue() async {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        let threeTap = ThreeTapController(settings: settings, live: true, reader: ThreeTapReader(loadLibrary: { nil }))
        threeTap.start()
        #expect(threeTap.unavailable)
        _ = await runner(settings, threeTap: threeTap).perform(.setThreeTapEnabled(false))
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") == nil)
    }

    // 규칙(P4): 미리보기 두 버튼은 각각 동작 미리보기·마우스 따라보기 미리보기를 시작한다(서로 섞이지 않는다).
    @Test func p4_previewButtonsStartTheirPreviews() async {
        let (settings, _, cleanup) = temporarySettings(); defer { cleanup() }
        var log: [String] = []
        var effects = PetActionRunner.Effects()
        effects.previewMotion = { log.append("motion") }
        effects.previewPointer = { log.append("pointer") }
        let runner = runner(settings, effects: effects)
        #expect(await runner.perform(.previewMotion))
        #expect(await runner.perform(.previewPointer))
        #expect(log == ["motion", "pointer"])
        #expect(settings.position == nil && PetSettingsKeysSnapshot(settings).isDefault)  // 미리보기는 저장값을 바꾸지 않는다
    }

    // 규칙(P4): 위치 초기화는 저장된 자리를 지워 기본값(없음 = 화면 오른쪽 아래)으로 돌리고 펫을 기본 자리로 옮긴다.
    @Test func p4_resetPositionRestoresDefault() async {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        settings.position = CGPoint(x: 500, y: 400)
        #expect(defaults.object(forKey: "hejo.pet.x") as? Double == 500)
        var moved = 0
        var effects = PetActionRunner.Effects()
        effects.movePetToDefault = { moved += 1 }
        let runner = runner(settings, effects: effects)
        #expect(await runner.perform(.resetPosition))
        #expect(settings.position == nil && defaults.object(forKey: "hejo.pet.x") == nil && defaults.object(forKey: "hejo.pet.y") == nil)
        #expect(moved == 1)
    }

    // 규칙(P4, 설정 창 펫 탭): 펫 탭 모델의 체크 3개·미리보기 2개·위치 초기화가 러너를 거쳐 옛 창과 같은 저장·반영·효과를 낸다.
    @Test func p4_settingsTabControlsRunThroughSameRunner() async {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        let reader = ActionReader()
        let threeTap = ThreeTapController(settings: settings, live: true, reader: reader)
        threeTap.start(); threeTap.receive(.ready)
        var applied: [(always: Bool, reply: Bool)] = []
        var log: [String] = []
        var effects = PetActionRunner.Effects()
        effects.applySettings = { applied.append((settings.bubbleAlwaysShown, settings.bubbleReplyEnabled)) }
        effects.previewMotion = { log.append("motion") }
        effects.previewPointer = { log.append("pointer") }
        effects.movePetToDefault = { log.append("home") }
        let runner = runner(settings, threeTap: threeTap, effects: effects)
        let model = PetSettingsModel(settings: settings, onAction: { runner.dispatch($0) },
                                     threeTapStatus: { (threeTap.unavailable, threeTap.statusText) })

        model.setBubbleAlwaysShown(true)
        model.setBubbleReplyEnabled(false)
        #expect(defaults.object(forKey: "hejo.pet.bubbleAlwaysShown") as? Bool == true)
        #expect(defaults.object(forKey: "hejo.pet.bubbleReplyEnabled") as? Bool == false)
        #expect(applied.count == 2 && applied[0] == (true, true) && applied[1] == (true, false))   // 저장된 뒤에 반영
        #expect(model.bubbleAlwaysShown && !model.bubbleReplyEnabled)

        model.setThreeTapEnabled(false)
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") as? Bool == false)
        #expect(!threeTap.isActive && reader.stops >= 1 && !model.threeTapEnabled)
        model.setThreeTapEnabled(true)
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") as? Bool == true)
        #expect(threeTap.isActive && reader.starts == 2 && model.threeTapEnabled)

        settings.position = CGPoint(x: 500, y: 400)
        model.previewMotion(); model.previewPointer(); model.resetPosition()
        #expect(log == ["motion", "pointer", "home"])
        #expect(settings.position == nil && defaults.object(forKey: "hejo.pet.x") == nil && defaults.object(forKey: "hejo.pet.y") == nil)
    }

    // 규칙(P4, 설정 창 펫 탭): 이 Mac에서 세 손가락 탭을 쓸 수 없으면 펫 탭 체크는 꺼짐으로 보이고 눌러도 저장값은 그대로다.
    @Test func p4_settingsTabThreeTapUnavailableKeepsStoredValue() {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        let threeTap = ThreeTapController(settings: settings, live: true, reader: ThreeTapReader(loadLibrary: { nil }))
        threeTap.start()
        let runner = runner(settings, threeTap: threeTap)
        let model = PetSettingsModel(settings: settings, onAction: { runner.dispatch($0) },
                                     threeTapStatus: { (threeTap.unavailable, threeTap.statusText) })
        #expect(threeTap.unavailable && !model.threeTapEnabled)
        model.setThreeTapEnabled(false)
        #expect(defaults.object(forKey: "hejo.pet.threeTapEnabled") == nil)
    }

    // 규칙(P4, 설정 창 펫 탭): 옛 창이 직접 저장하던 이름·크기는 같은 키(`hejo.pet.name`·`hejo.pet.scalePercent`)에 저장되고 저장 즉시 화면 반영이 불린다.
    @Test func p4_settingsTabNameAndScaleSaveSameKeys() {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        var changed = 0
        let model = PetSettingsModel(settings: settings, onChange: { changed += 1 })
        #expect(model.commitName("  콩이  "))
        #expect(defaults.string(forKey: "hejo.pet.name") == "콩이" && changed == 1)
        #expect(!model.commitName("") && model.nameIsInvalid && model.nameHint == "펫 이름을 입력해 주세요.")
        #expect(defaults.string(forKey: "hejo.pet.name") == "콩이" && changed == 1)       // 규칙에 어긋나면 저장하지 않는다
        model.setScale(150)
        #expect(defaults.object(forKey: "hejo.pet.scalePercent") as? Double == 150 && changed == 2)
        model.setScale(900)
        #expect(PetSettings(defaults: defaults).scalePercent == 200)
    }

    // 규칙(P4, 설정 창 펫 탭): 컨트롤러가 만든 펫 탭 모델로 체크를 누르면 펫 화면이 즉시 바뀌고, '펫 설정…'은 설정 창의 펫 탭을 연다.
    @Test func p4_controllerSettingsTabAppliesToPetAndOpensPetTab() throws {
        let (settings, defaults, cleanup) = temporarySettings(); defer { cleanup() }
        let threeTap = ThreeTapController(settings: settings, live: false)
        let controller = try PetController(host: ActionHost(), source: ActionSource(), actions: NoRemoteActions(), settings: settings,
                                           atlas: sharedPetAtlas, threeTap: threeTap)
        defer { controller.tearDown() }
        var opened: [SettingsTab] = []
        controller.onOpenSettings = { opened.append($0) }
        controller.showSettings()
        #expect(opened == [.pet])
        let model = controller.makeSettingsModel()
        model.setBubbleAlwaysShown(true)
        #expect(controller.pet.bubbleAlwaysShown && defaults.object(forKey: "hejo.pet.bubbleAlwaysShown") as? Bool == true)
        model.setBubbleReplyEnabled(false)
        #expect(!controller.pet.bubbleReplyAllowed)
        #expect(model.commitName("콩이") && controller.pet.bubbleName == "콩이")
        model.setScale(50)
        #expect(abs(controller.pet.petScale - 0.5) < 0.0005)
    }

    // 규칙(P4): 기본 자리는 보이는 영역의 오른쪽 아래(오른쪽 30pt, 아래 25pt, 크기에 따라 몸 너비만큼 안쪽).
    @Test func p4_defaultOriginIsBottomRight() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 860)
        #expect(PetLayout.defaultOrigin(visible: visible, scale: 1) == CGPoint(x: 1440 - 192 - 30, y: 40 + 25))
        #expect(PetLayout.defaultOrigin(visible: visible, scale: 0.5) == CGPoint(x: 1440 - 96 - 30, y: 65))
    }
}

/// 펫 설정이 아무 값도 저장하지 않은 기본 상태인지(`hejo.pet.` 키가 없다).
private struct PetSettingsKeysSnapshot {
    let isDefault: Bool
    @MainActor init(_ settings: PetSettings) { isDefault = !settings.paused && settings.bubbleReplyEnabled && settings.threeTapEnabled && !settings.bubbleAlwaysShown }
}

// 통합 인증(갈래 PET) 펫 말풍선 시험. 기대값의 원본은 docs/changes/77a3c5cc-eae7-4ca5-a2af-a2138e983236/spec.md
// (사용자 결정 4, AC-UA-15·22)와 docs/api-contract.md 6절 **보안 입력 카드**("말풍선에는 값·그림을 싣지 않고,
// 완료·취소 동작은 `image`가 없는 `wait`에만 둔다")다. 대본 클라이언트(`ScriptedSecureInputs`)만 쓰고 실제 서버·키체인은 쓰지 않는다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

private enum SecureFixtures {
    /// 벽시계 기준점. 요청은 이 시각부터 299.5초 뒤에 만료된다.
    static let date = Date(timeIntervalSince1970: 1_899_996_100.5)
    static let expires = 1_899_996_400

    static func item(_ id: String = "sin_1", mode: SecureInputMode = .text, image: Bool = false,
                     expires: Int = SecureFixtures.expires) -> SecureInputRequest {
        SecureInputRequest(id: id, mode: mode, label: "2단계 인증번호", origin: "https://example.com", expires: expires, image: image)
    }

    static func snapshot(_ items: [SecureInputRequest], sending: Set<String> = [], pending: [Pending] = [],
                         projects: [PetSnapshot.Project] = [], last: PetSnapshot.Message? = nil,
                         topicStatus: TopicStatus? = nil) -> PetSnapshot {
        var value = PetFixtures.snapshot(projects: projects, pending: pending, last: last, topicStatus: topicStatus)
        value.secureInputs = items
        value.secureInputSending = sending
        value.secureInputTopicID = items.isEmpty ? nil : "topic_head"
        return value
    }

    static func notice(_ snapshot: PetSnapshot, date: Date = SecureFixtures.date, paused: Bool = false) -> PetNotice {
        var engine = PetNoticeEngine()
        engine.update(snapshot, now: 0, paused: paused, terminalOpen: false, date: date)
        return engine.notice
    }
}

@MainActor
@Suite struct PetSecureInputNoticeTests {
    // 규칙(AC-UA-15): 말풍선은 인증 종류·남은 시간(제목)과 목적·사이트(내용)를 보이고, 붙들려 있으며, 헤드 주제를 가리킨다.
    @Test func noticeContentPerMode() {
        let kinds: [(SecureInputMode, Bool, String)] = [
            (.text, false, "인증번호 입력"), (.keypad, false, "숫자판 입력"), (.picture, false, "그림 숫자판 입력"),
            (.wait, false, "인증 대기"), (.wait, true, "인증 대기"),
        ]
        for (mode, image, kind) in kinds {
            let notice = SecureFixtures.notice(SecureFixtures.snapshot([SecureFixtures.item(mode: mode, image: image)]))
            #expect(notice.headline == "\(kind) · 남은 시간 5:00")
            #expect(notice.detail == "2단계 인증번호 · example.com")
            #expect(notice.kind == .approval && notice.held)
            #expect(notice.id == "secure-input:sin_1")
            #expect(notice.topicID == "topic_head")
            #expect(notice.actionsEnabled)
        }
    }

    // 규칙: 남은 시간은 시각에 따라 줄고(1초마다 다시 읽는다), 만료된 요청은 말풍선에 보이지 않는다.
    @Test func remainingTimeTicksAndExpiredIsHidden() {
        let snapshot = SecureFixtures.snapshot([SecureFixtures.item()])
        let base = Double(SecureFixtures.expires)
        #expect(SecureFixtures.notice(snapshot, date: Date(timeIntervalSince1970: base - 61)).headline == "인증번호 입력 · 남은 시간 1:01")
        #expect(SecureFixtures.notice(snapshot, date: Date(timeIntervalSince1970: base - 60)).headline == "인증번호 입력 · 남은 시간 1:00")
        #expect(SecureFixtures.notice(snapshot, date: Date(timeIntervalSince1970: base)) == .idle)
        // 첫 항목이 만료됐으면 다음 대기 항목을 보인다.
        let two = SecureFixtures.snapshot([SecureFixtures.item("old", expires: 1_899_996_000), SecureFixtures.item("sin_2", mode: .keypad)])
        #expect(SecureFixtures.notice(two).id == "secure-input:sin_2")
    }

    // 규칙(AC-UA-15·22): 그림 없는 대기만 [완료, 취소]이고, 입력·숫자판·그림 숫자판·그림 있는 대기는 [대화 열기]만 있다(완료 없음).
    @Test func actionsPerMode() {
        let wait = SecureFixtures.notice(SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)]))
        #expect(wait.actions == [.finishSecureInput(id: "sin_1"), .cancelSecureInput(id: "sin_1")])
        #expect(wait.actions.map(\.title) == ["완료", "취소"])
        for (mode, image) in [(SecureInputMode.text, false), (.keypad, false), (.picture, false), (.wait, true)] {
            let notice = SecureFixtures.notice(SecureFixtures.snapshot([SecureFixtures.item(mode: mode, image: image)]))
            #expect(notice.actions == [.openTerminal], "\(mode) image=\(image)")
            #expect(!notice.actions.map(\.title).contains("완료"))
        }
    }

    // 규칙: 같은 요청을 보내는 중이면 버튼을 끄고 '보내는 중' 안내를 보인다.
    @Test func sendingDisablesButtons() {
        let notice = SecureFixtures.notice(SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)], sending: ["sin_1"]))
        #expect(!notice.actionsEnabled)
        #expect(notice.actions == [.finishSecureInput(id: "sin_1"), .cancelSecureInput(id: "sin_1")])
        #expect(notice.detail == PetNoticeEngine.secureInputSendingDetail)
    }

    // 규칙: 요청이 사라지면(다른 곳에서 답함·만료·연결 끊김) 말풍선도 사라지고 지난 버튼이 남지 않는다.
    @Test func removedItemClearsNotice() {
        var engine = PetNoticeEngine()
        engine.update(SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)]), now: 0, paused: false, terminalOpen: false,
                      date: SecureFixtures.date)
        #expect(engine.notice.id == "secure-input:sin_1")
        engine.update(SecureFixtures.snapshot([]), now: 1, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice == .idle && engine.notice.actions.isEmpty)
        engine.update(SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)]), now: 2, paused: false, terminalOpen: false,
                      date: SecureFixtures.date)
        var offline = SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)])
        offline.connected = false
        engine.update(offline, now: 3, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice == .idle)
    }

    // 규칙(우선순위): 허락·질문 > 인증 > 오류 > 답 대기 > 답장 알림. 허락 뒤에 가려진 인증도 배지('내 답 필요')에 세고 자세는 폰 흔들기다.
    @Test func orderingWithApproval() {
        let auth = [SecureFixtures.item(mode: .wait)]
        let both = SecureFixtures.snapshot(auth, pending: [PetFixtures.approval()])
        #expect(SecureFixtures.notice(both).headline == "직원 A · 허락이 필요해요")
        #expect(both.attentionCount == 2)
        let question = SecureFixtures.snapshot(auth, pending: [PetFixtures.question()])
        #expect(SecureFixtures.notice(question).headline == "직원 A · 답변이 필요해요")
        // 허락을 풀면 인증이 보인다.
        #expect(SecureFixtures.notice(SecureFixtures.snapshot(auth)).id == "secure-input:sin_1")
        // 오류·답 대기보다 앞선다.
        let failing = SecureFixtures.snapshot(auth, projects: [PetFixtures.project(.delayed)])
        #expect(SecureFixtures.notice(failing).id == "secure-input:sin_1")
        let waiting = SecureFixtures.snapshot(auth, projects: [PetFixtures.project(.boarding, boarding: ["직원 B"])],
                                              last: PetFixtures.message("u", fromUser: true), topicStatus: .boarding)
        #expect(SecureFixtures.notice(waiting).id == "secure-input:sin_1")
        // 답장 알림보다 앞선다.
        var engine = PetNoticeEngine()
        engine.update(SecureFixtures.snapshot([], last: PetFixtures.message("old")), now: 0, paused: false, terminalOpen: false)
        engine.update(SecureFixtures.snapshot(auth, last: PetFixtures.message("new", seq: 2)), now: 1, paused: false, terminalOpen: false,
                      date: SecureFixtures.date)
        #expect(engine.notice.id == "secure-input:sin_1")
        #expect(PetSignals(SecureFixtures.snapshot(auth)).asked)
        #expect(SecureFixtures.snapshot(auth).attentionCount == 1)
    }

    // 규칙: 쉬는 중이면 기존 설정대로 '쉬고 있어요'만 보인다(인증 말풍선을 따로 켜지 않는다).
    @Test func pausedRespectsSetting() {
        let notice = SecureFixtures.notice(SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)]), paused: true)
        #expect(notice.headline == "쉬고 있어요" && notice.actions.isEmpty)
    }

    // 규칙: 말풍선에서 누른 결과 안내는 요청이 남아 있으면 내용 줄에, 닫혔으면 결과 알림으로 12초 보인다.
    @Test func resultNoticeAfterBubbleAction() {
        var engine = PetNoticeEngine()
        let open = SecureFixtures.snapshot([SecureFixtures.item(mode: .wait)])
        engine.update(open, now: 0, paused: false, terminalOpen: false, date: SecureFixtures.date)
        engine.noteSecureInputResult(id: "sin_1", text: SecureInputCenter.cancelFailedNotice, now: 0)
        engine.update(open, now: 1, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice.id == "secure-input:sin_1" && engine.notice.detail == SecureInputCenter.cancelFailedNotice)
        engine.noteSecureInputResult(id: "sin_1", text: SecureInputCenter.doneNotice, now: 2)
        engine.update(SecureFixtures.snapshot([]), now: 3, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice.kind == .reply && engine.notice.headline == PetNoticeEngine.secureInputResultHeadline)
        #expect(engine.notice.detail == SecureInputCenter.doneNotice && engine.notice.actions == [.dismiss])
        engine.update(SecureFixtures.snapshot([]), now: 14, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice == .idle)
    }

    // 규칙: 말풍선 화면은 보내는 중이면 버튼을 끄고, 꺼진 버튼은 동작을 넘기지 않는다. 다시 켜면 누를 수 있다.
    @Test func bubbleViewDisablesButtonsWhileSending() {
        let view = FoldedBubbleView(frame: CGRect(x: 0, y: 0, width: 231, height: 90))
        var fired: [PetBubbleAction] = []
        view.onAction = { fired.append($0) }
        view.actionsEnabled = false
        view.actions = [.finishSecureInput(id: "sin_1"), .cancelSecureInput(id: "sin_1")]
        #expect(view.buttons.map(\.title) == ["완료", "취소"])
        #expect(view.buttons.map(\.isEnabled) == [false, false])
        view.buttons.forEach { $0.invoke?() }
        #expect(fired.isEmpty)
        view.actionsEnabled = true
        #expect(view.buttons.map(\.isEnabled) == [true, true])
        view.buttons.first?.invoke?()
        #expect(fired == [.finishSecureInput(id: "sin_1")])
    }

    // 규칙: 말풍선 버튼은 이름 있는 동작으로 바뀌고 서버를 거친다.
    @Test func bubbleButtonsMapToActions() {
        #expect(PetAction(.finishSecureInput(id: "s")) == .finishSecureInput(id: "s"))
        #expect(PetAction(.cancelSecureInput(id: "s")) == .cancelSecureInput(id: "s"))
        #expect(PetAction.finishSecureInput(id: "s").isRemote && PetAction.cancelSecureInput(id: "s").isRemote)
    }
}

// MARK: 터미널 모델·러너와 묶은 시험

@MainActor
@Suite(.serialized) struct PetSecureInputActionTests {
    /// 연결하지 않은 터미널 모델(보안 입력 상태만 쓴다).
    private func idleModel() -> (TerminalModel, () -> Void) {
        let (defaults, _, cleanup) = TestDefaults.make("pet-secure-input")
        let connector = HejoConnector(baseURL: PetScriptedServer.baseURL, transport: PetScriptedServer(),
                                      credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=\(PetScriptedServer.token)")))
        return (TerminalModel(dependencies: TerminalDependencies(connector: connector), settingsDefaults: defaults), cleanup)
    }

    private func loaded(_ center: SecureInputCenter, _ items: [SecureInputRequest]) async -> ScriptedSecureInputs {
        let client = ScriptedSecureInputs()
        center.now = { SecureFixtures.date }
        center.pollInterval = .seconds(3600)
        client.list = { items }
        center.start(client: client, topicID: "topic_head")
        let ready = await waitUntil { center.items == items }
        if !ready { Issue.record("첫 목록을 읽지 못했다") }
        return client
    }

    /// 모델의 펫 사본. 이 시험의 모델은 연결하지 않으므로 연결된 것으로 표시해 말풍선 고르기에 넘긴다.
    private func connectedSnapshot(_ model: TerminalModel) -> PetSnapshot {
        var snapshot = model.petSnapshot
        snapshot.connected = true
        return snapshot
    }

    private final class Recorder {
        var results: [(String, String)] = []
        var refreshes = 0
    }

    // 규칙: 펫 사본은 모델의 보안 입력 목록·보내는 중·주제만 담고, 펫 경로는 그림을 조회하지 않는다.
    @Test func snapshotReadsCenterWithoutPictures() async {
        let (model, cleanup) = idleModel(); defer { model.secureInputs.stop(); cleanup() }
        let items = [SecureInputRequest(id: "sin_p", mode: .picture, label: "그림 숫자판", origin: "https://example.com", expires: SecureFixtures.expires),
                     SecureInputRequest(id: "sin_w", mode: .wait, label: "앱 승인", origin: "https://example.com", expires: SecureFixtures.expires, image: true)]
        let client = await loaded(model.secureInputs, items)
        let snapshot = connectedSnapshot(model)
        #expect(snapshot.secureInputs == items)
        #expect(snapshot.secureInputTopicID == "topic_head")
        #expect(snapshot.secureInputSending.isEmpty)
        var engine = PetNoticeEngine()
        engine.update(snapshot, now: 0, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice.actions == [.openTerminal] && engine.notice.topicID == "topic_head")
        #expect(client.count("picture") == 0)
        #expect(!model.secureInputs.holdsPictureData)
    }

    // 규칙(AC-UA-15): 그림 없는 대기의 '완료'는 서버에 done을 한 번 보내고, 응답 뒤 말풍선이 닫히며 결과 안내를 띄운다. 그림은 읽지 않는다.
    @Test func finishFromBubble() async {
        let (model, cleanup) = idleModel(); defer { model.secureInputs.stop(); cleanup() }
        let item = SecureFixtures.item("sin_w", mode: .wait)
        let client = await loaded(model.secureInputs, [item])
        let recorder = Recorder()
        var effects = PetActionRunner.Effects()
        effects.secureInputResult = { recorder.results.append(($0, $1)) }
        effects.refresh = { recorder.refreshes += 1 }
        let (settings, _, settingsCleanup) = TestDefaults.make("pet-secure-input-settings"); defer { settingsCleanup() }
        let runner = PetActionRunner(actions: TerminalModelPetActions(model: model), settings: PetSettings(defaults: settings), effects: effects)
        #expect(await runner.perform(.finishSecureInput(id: "sin_w")))
        #expect(client.calls.filter { !$0.hasPrefix("list") } == ["finish:sin_w"])
        #expect(model.secureInputs.items.isEmpty)
        #expect(recorder.results.count == 1 && recorder.results.first?.0 == "sin_w"
                && recorder.results.first?.1 == SecureInputCenter.doneNotice)
        #expect(recorder.refreshes == 1)
        #expect(model.petSnapshot.secureInputs.isEmpty)
    }

    // 규칙: '취소'는 서버에 취소를 보낸다.
    @Test func cancelFromBubble() async {
        let center = SecureInputCenter()
        let (model, cleanup) = idleModel(); defer { center.stop(); cleanup() }
        let client = await loaded(center, [SecureFixtures.item("sin_w", mode: .wait)])
        let actions = TerminalModelPetActions(model: model, secureInputs: center)
        #expect(await actions.cancelSecureInput(id: "sin_w") == SecureInputCenter.cancelledNotice)
        #expect(client.calls.filter { !$0.hasPrefix("list") } == ["cancel:sin_w"])
        #expect(center.items.isEmpty)
    }

    // 규칙(AC-UA-22): 입력·숫자판·그림 숫자판·그림 있는 대기는 말풍선 동작으로 완료·취소를 보내지 않고, 그림도 읽지 않는다.
    // 사라진 요청은 보내지 않고 '이미 닫힘'을 안내한다.
    @Test func refusesNonBubbleModesAndGoneItems() async {
        let center = SecureInputCenter()
        let (model, cleanup) = idleModel(); defer { center.stop(); cleanup() }
        let items = [SecureFixtures.item("sin_t", mode: .text), SecureFixtures.item("sin_k", mode: .keypad),
                     SecureFixtures.item("sin_p", mode: .picture), SecureFixtures.item("sin_i", mode: .wait, image: true)]
        let client = await loaded(center, items)
        let actions = TerminalModelPetActions(model: model, secureInputs: center)
        for item in items {
            #expect(await actions.finishSecureInput(id: item.id) == SecureInputCenter.wrongActionNotice)
            #expect(await actions.cancelSecureInput(id: item.id) == SecureInputCenter.wrongActionNotice)
        }
        #expect(await actions.finishSecureInput(id: "sin_gone") == SecureInputCenter.replacedNotice)
        #expect(client.calls.allSatisfy { $0.hasPrefix("list") })
        #expect(center.items == items)
    }

    // 규칙: 보내는 중에는 말풍선 버튼이 꺼지고, 그래도 다시 누르면 서버에 두 번 보내지 않고 '보내는 중'을 안내한다.
    @Test func sendingBlocksSecondPress() async {
        let (model, cleanup) = idleModel(); defer { model.secureInputs.stop(); cleanup() }
        let item = SecureFixtures.item("sin_w", mode: .wait)
        let client = await loaded(model.secureInputs, [item])
        let gate = SecureInputGate()
        client.finish = { _ in await gate.wait() }
        let actions = TerminalModelPetActions(model: model)
        let first = Task { await actions.finishSecureInput(id: "sin_w") }
        #expect(await waitUntil { client.count("finish") == 1 })
        let snapshot = connectedSnapshot(model)
        #expect(snapshot.secureInputSending == ["sin_w"])
        var engine = PetNoticeEngine()
        engine.update(snapshot, now: 0, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(!engine.notice.actionsEnabled)
        #expect(await actions.finishSecureInput(id: "sin_w") == SecureInputCenter.sendingNotice)
        #expect(client.count("finish") == 1)
        gate.open()
        #expect(await first.value == SecureInputCenter.doneNotice)
        engine.update(connectedSnapshot(model), now: 1, paused: false, terminalOpen: false, date: SecureFixtures.date)
        #expect(engine.notice == .idle)
    }

    // 규칙: 모델의 목록이 멈추면(연결 끊김·헤드 변경) 펫 사본에서도 사라진다.
    @Test func stopClearsSnapshot() async {
        let (model, cleanup) = idleModel(); defer { cleanup() }
        _ = await loaded(model.secureInputs, [SecureFixtures.item(mode: .keypad)])
        #expect(model.petSnapshot.secureInputs.count == 1)
        model.secureInputs.stop()
        let snapshot = model.petSnapshot
        #expect(snapshot.secureInputs.isEmpty && snapshot.secureInputTopicID == nil && snapshot.attentionCount == 0)
    }
}

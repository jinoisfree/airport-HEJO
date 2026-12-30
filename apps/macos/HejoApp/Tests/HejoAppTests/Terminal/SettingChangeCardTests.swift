// head-settings T-4(AC-10): 헤드의 답 아래 설정 줄과 묶음 확인 카드. 기대값은 계약 5절 `SettingChange`와 6절 **헤드가 바꾸는 설정**에서 정한다.
// 모의 서버에 나간 요청과 모델 값만 본다. 실제 키체인·`UserDefaults.standard`를 쓰지 않는다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private func change(
    _ id: String, card: String? = "scd_1", state: SettingChangeState = .waiting, label: String = "승인 방식", target: String = "atlas",
    before: String = "항상 묻기", after: String = "스마트", area: String = "server", canUndo: Bool = false, macOnly: Bool = false,
    note: String? = nil
) -> SettingChange {
    SettingChange(
        id: id, cardID: card, key: "agent.example", label: label, targetLabel: target, beforeLabel: before, afterLabel: after,
        area: area, state: state, canUndo: canUndo, macOnly: macOnly, note: note, createdAt: Fixture.ts)
}

private func json(_ changes: [SettingChange]) -> String {
    String(decoding: try! JSONEncoder().encode(changes), as: UTF8.self)
}

/// 서버가 가진 설정 줄. 카드 답·되돌리기·메시지 조회가 함께 읽는다.
private final class SettingServer: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SettingChange]
    init(_ changes: [SettingChange]) { stored = changes }
    var changes: [SettingChange] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    static func topic(waiting: Bool) -> String {
        let topic = Fixture.topic("topic_a", title: "헤드라인 후보", no: 1)
        return waiting ? topic.dropLast() + #","setting_waiting":true}"# : topic
    }

    func page() -> String {
        let answer = Fixture.message("msg_s", seq: 2, text: "아래 카드를 눌러 주세요.")
        let list = changes.isEmpty ? answer : answer.dropLast() + #","setting_changes":\#(json(changes))}"#
        return Fixture.page([Fixture.message("msg_u1", seq: 1, user: true, text: "바꿔 줘"), list])
    }

    func result() -> String {
        #"{"changes":\#(json(changes)),"topic":\#(Self.topic(waiting: changes.contains { $0.state == .waiting }))}"#
    }
}

@MainActor
@Suite("헤드가 바꾼 설정 줄과 확인 카드(head-settings)")
struct SettingChangeCardTests {
    private static let cardPath = "/head/setting-cards/scd_1"
    private static let listPath = "/topics/topic_a/messages"

    private func harness(_ state: SettingServer) async -> TerminalHarness {
        await TerminalHarness.make { server in
            server.plugin("GET", Self.listPath) { _ in .ok(state.page()) }
            server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
        }
    }

    private func shown(_ model: TerminalModel) -> [SettingChange] {
        model.messages.items.first { $0.id == "msg_s" }?.settingChanges ?? []
    }

    private func answer(_ model: TerminalModel) throws -> (card: SettingCard, message: Message) {
        let message = try #require(model.messages.items.first { $0.id == "msg_s" })
        return (try #require(SettingCard.split(message.settingChanges ?? []).cards.first), message)
    }

    private func emitUpdate(_ h: TerminalHarness, id: String, waiting: Bool) {
        h.server.emit("topic.updated", id: id, data:
            #"{"topic":\#(SettingServer.topic(waiting: waiting)),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
    }

    // MARK: 묶기와 글

    @Test("같은 card_id의 기다리는 줄만 카드 하나로 묶고, 처리된 줄은 한 줄로 남는다")
    func splitsLinesAndCards() {
        let parts = SettingCard.split([
            change("a", card: nil, state: .applied), change("b"), change("c", state: .applied), change("d", macOnly: true),
            change("e", card: nil), change("f", state: .unknown),
        ])
        #expect(parts.lines.map(\.id) == ["a", "c", "e", "f"])
        #expect(parts.cards.map(\.id) == ["scd_1"])
        #expect(parts.cards.first?.changes.map(\.id) == ["b", "d"])
    }

    @Test("단추 글과 고른 줄: 뺀 줄이 없어도 화면에 보인 줄의 id를 모두 센다")
    func buttonTitles() {
        let one = SettingCard(id: "scd_1", changes: [change("a")])
        #expect(one.applyTitle(skipping: []) == "바꾸기" && one.picked(skipping: []) == ["a"])
        let two = SettingCard(id: "scd_1", changes: [change("a"), change("b")])
        #expect(two.applyTitle(skipping: ["other"]) == "모두 바꾸기" && two.picked(skipping: ["other"]) == ["a", "b"])
        #expect(two.applyTitle(skipping: ["a"]) == "고른 것만 바꾸기" && two.picked(skipping: ["a"]) == ["b"])
        #expect(two.picked(skipping: ["a", "b"]).isEmpty)
    }

    @Test("줄의 이름, 값, 상태 글")
    func lineTexts() {
        #expect(SettingChangeText.name(change("a")) == "승인 방식 (atlas)")
        #expect(SettingChangeText.name(change("a", label: "테마", target: "")) == "테마")
        #expect(SettingChangeText.values(change("a")) == "항상 묻기 → 스마트")
        let texts: [(SettingChangeState, String?)] = [
            (.applied, "바꿈"), (.sent, "맥 앱에 보냈어요"), (.denied, "취소함"), (.expired, "시간이 지나 취소됨"),
            (.stale, "그 사이 값이 바뀌어 적용하지 않음"), (.failed, "바꾸지 못함"), (.unconfirmed, "결과를 확인하지 못함"),
            (.undone, "되돌림"), (.unknown, nil),
        ]
        for (state, text) in texts { #expect(SettingChangeText.state(change("a", state: state)) == text) }
        #expect(SettingChangeText.values(change("a", before: "")) == "스마트")
        // 덧붙일 말은 바뀐 것이 없는 줄에만 남기지 않는다.
        let noted = { SettingChangeText.state(change("a", state: $0, note: "까닭.")) }
        #expect(noted(.failed) == "바꾸지 못함 · 까닭." && noted(.sent) == "맥 앱에 보냈어요 · 까닭.")
        #expect(noted(.unconfirmed) == "결과를 확인하지 못함 · 까닭." && noted(.applied) == "바꿈 · 까닭.")
        #expect(noted(.denied) == "취소함" && noted(.expired) == "시간이 지나 취소됨")
        #expect(noted(.stale) == "그 사이 값이 바뀌어 적용하지 않음" && noted(.undone) == "되돌림")
    }

    // MARK: 카드 답하기

    @Test("일부를 빼고 바꾸면 고른 줄과 이 맥의 id를 보내고, 응답으로 줄을 바꾼다")
    func appliesPickedLines() async throws {
        let other = change("x", card: nil, state: .applied, canUndo: true)
        let state = SettingServer([other, change("a"), change("b")])
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath) { _ in
            let answered = [change("a", state: .denied), change("b", state: .applied, canUndo: true)]
            // 메시지 조회에는 다른 줄도 남고, 답하기 응답에는 이 카드의 줄만 온다.
            state.changes = [other] + answered
            return .ok(SettingServer(answered).result())
        }
        emitUpdate(h, id: "e1", waiting: true)
        #expect(await waitUntil { h.model.attentionCount == 1 }, "기다리는 카드는 '내 답 필요'에 센다")

        let (card, message) = try answer(h.model)
        h.model.toggleSetting("a")
        await h.model.answerSettingCard(card, in: message, action: .apply)
        let body = try #require(h.server.sent("POST", Self.cardPath).first?.json)
        #expect(body["action"]?.stringValue == "apply" && body["only"] == .array([.string("b")]))
        #expect(body["device_id"]?.stringValue == h.settings.string(forKey: RemoteDevice.key))
        // 응답에 없는 줄은 그대로 두고 id로 맞춰 바꾼다.
        #expect(shown(h.model).map(\.id) == ["x", "a", "b"])
        #expect(shown(h.model).map(\.state) == [.applied, .denied, .applied])
        #expect(await h.model.messagesLoader?.state.items.last?.settingChanges?.map(\.state) == [.applied, .denied, .applied])
        #expect(h.model.attentionCount == 0 && h.model.settingsInFlight.isEmpty && h.model.notice == nil)
    }

    @Test("모두 바꾸기도 화면에 보인 줄만 적어 보낸다. 취소는 카드 전체이고, 모두 뺀 카드는 보내지 않는다")
    func appliesAllOrDenies() async throws {
        let state = SettingServer([change("a"), change("b")])
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath) { _ in .ok(state.result()) }
        let (card, message) = try answer(h.model)
        // 화면에 그린 뒤 서버의 같은 카드에 줄이 더해졌다. 보지 않은 `late`는 적용되면 안 된다.
        state.changes = [change("a"), change("b"), change("late")]
        await h.model.answerSettingCard(card, in: message, action: .apply)
        h.model.toggleSetting("a")
        h.model.toggleSetting("b")
        await h.model.answerSettingCard(card, in: message, action: .apply)
        await h.model.answerSettingCard(card, in: message, action: .deny)
        let bodies = h.server.sent("POST", Self.cardPath).map(\.json)
        #expect(bodies.map { $0["action"]?.stringValue } == ["apply", "deny"])
        #expect(bodies.map { $0["only"] } == [.array([.string("a"), .string("b")]), nil])
    }

    // MARK: 이벤트가 없는 변화

    private func listReads(_ h: TerminalHarness) -> [Int] {
        ["/projects", "/head", "/projects/proj_a/topics"].map { h.server.sent("GET", $0).count }
    }

    /// 목록 다시 읽기가 끝날 때까지 기다린다(마지막에 대기 목록을 읽는다).
    private func waitForReload(_ h: TerminalHarness, after reads: [Int], pending: Int) async -> Bool {
        await waitUntil {
            zip(listReads(h), reads).allSatisfy { $0 > $1 } && h.server.sent("GET", "/pending").count > pending
        }
    }

    @Test("카드가 이 주제를 지우면(topic이 null) 목록과 화면에서 빼고 목록을 다시 읽는다")
    func cardDeletesItsTopic() async throws {
        let state = SettingServer([change("a", label: "주제 삭제")])
        let h = await harness(state)
        defer { h.cleanup() }
        let server = h.server
        server.plugin("POST", Self.cardPath) { _ in
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([Fixture.topic("topic_b", title: "견적 정리", no: 2)])))
            return .ok(#"{"changes":\#(json([change("a", state: .applied)])),"topic":null}"#)
        }
        let reads = listReads(h), pending = h.server.sent("GET", "/pending").count
        let (card, message) = try answer(h.model)
        await h.model.answerSettingCard(card, in: message, action: .apply)
        #expect(h.model.selectedTopicID != "topic_a")
        #expect(!h.model.displayedTopics.contains { $0.id == "topic_a" })
        #expect(await waitForReload(h, after: reads, pending: pending))
        #expect(await waitUntil { h.model.topics.items.map(\.id) == ["topic_b"] })
        #expect(h.model.selectedTopicID != "topic_a" && h.model.notice == nil)
    }

    @Test("서버 설정이 바뀐 답과 카드에서만 프로젝트·주제·헤드 목록을 다시 읽는다")
    func reloadsListsAfterServerChange() async throws {
        let state = SettingServer([change("a")])
        let h = await harness(state)
        defer { h.cleanup() }
        let start = listReads(h)

        // 맥 앱 설정이나 바뀌지 않은 줄은 목록과 상관없다.
        func complete(_ changes: [SettingChange], id: String, seq: Int) {
            let message = Fixture.message("msg_\(id)", seq: seq, text: "바꿨어요.").dropLast() + #","setting_changes":\#(json(changes))}"#
            let delivery = Fixture.delivery("dlv_\(id)", message: "msg_u1", state: "done", reply: "msg_\(id)")
            h.server.emit("message.completed", id: id, data: #"{"topic_id":"topic_a","message":\#(message),"delivery":\#(delivery)}"#)
        }
        h.server.emit("message.created", id: "e0", data:
            #"{"topic_id":"topic_a","message":\#(Fixture.message("msg_e1", seq: 3, text: "", state: "streaming")),"deliveries":[]}"#)
        complete([change("t", card: nil, state: .sent, area: "app"), change("d", card: nil, state: .failed)], id: "e1", seq: 3)
        #expect(await waitUntil { h.model.messages.items.last?.settingChanges?.count == 2 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(listReads(h) == start, "지난 대화 불러오기와 맥 앱 설정으로는 읽지 않는다")

        // 카드 없이 바로 바꾼 설정(프로젝트 만들기 등)은 답이 끝날 때만 알 수 있다.
        var pending = h.server.sent("GET", "/pending").count
        complete([change("p", card: nil, state: .applied, label: "프로젝트 만들기")], id: "e2", seq: 4)
        #expect(await waitForReload(h, after: start, pending: pending))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(listReads(h)[1] == start[1] + 1, "답 하나에 한 번만 읽는다")

        // 웹앱에서 누른 카드는 topic.updated 뒤의 다시 읽기에서 안다.
        let reads = listReads(h)
        pending = h.server.sent("GET", "/pending").count
        state.changes = [change("a", state: .applied)]
        emitUpdate(h, id: "e3", waiting: false)
        #expect(await waitForReload(h, after: reads, pending: pending))
    }

    /// 설정 줄이 적용됨으로 바뀐 바로 다음 차례에 한 번 부른다.
    private func whenApplied(_ model: TerminalModel, _ action: @escaping @MainActor () -> Void) {
        withObservationTracking { _ = model.messages } onChange: {
            Task { @MainActor in
                if shown(model).first?.state == .applied { action() } else { whenApplied(model, action) }
            }
        }
    }

    @Test("다시 읽는 사이 새 읽기가 시작돼도 바뀐 서버 설정의 목록 다시 읽기를 빠뜨리지 않는다")
    func reloadsListsWhenTheReadIsReplaced() async throws {
        let choice = """
        {"id":"chc_1","question":"어떻게 할까요?","options":[{"id":"left","label":"왼쪽"},{"id":"right","label":"오른쪽"}],
         "state":"waiting","selected_id":null,"created_at":"2099-01-01T03:00:00Z","expires_at":"2099-01-02T03:00:00Z","resolved_at":null}
        """
        let respond = "/topics/topic_a/choice-cards/chc_1/respond"
        let state = SettingServer([change("a")])
        let page = { @Sendable in
            state.page().replacingOccurrences(of: #""setting_changes":"#, with: #""choice_cards":[\#(choice)],"setting_changes":"#)
        }
        let h = await TerminalHarness.make { server in
            server.plugin("GET", Self.listPath) { _ in .ok(page()) }
            server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
        }
        defer { h.cleanup() }
        let model = h.model
        let message = try #require(model.messages.items.first { $0.id == "msg_s" })
        let offered = try #require(message.choiceCards?.first)
        h.server.plugin("POST", respond, .failure(.timedOut))
        h.server.plugin("GET", Self.listPath, .failure(.notConnectedToInternet))
        await model.answerChoiceCard(offered, in: message, optionID: "left")
        #expect(model.unconfirmedChoices == ["chc_1"])

        // 바뀐 줄이 화면에 적힌 직후, 그 읽기가 끝나기 전에 새 읽기를 시작한다.
        var replaced = false
        whenApplied(model) {
            replaced = true
            Task { await model.checkChoiceCard(offered, in: message) }
        }
        let reads = listReads(h), pending = h.server.sent("GET", "/pending").count
        state.changes = [change("a", state: .applied)]
        h.server.plugin("GET", Self.listPath) { _ in .ok(page()) }
        emitUpdate(h, id: "e1", waiting: true)
        #expect(await waitForReload(h, after: reads, pending: pending))
        #expect(await waitUntil { model.unconfirmedChoices.isEmpty })
        #expect(replaced)
    }

    @Test("다른 곳에서 답해 맥 전용 줄만 남으면 그 줄만 카드로 남아 다시 누를 수 있다")
    func macOnlyLineStaysInCard() async throws {
        let state = SettingServer([change("a", state: .applied), change("m", label: "서버 전환", macOnly: true)])
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath) { _ in
            state.changes = [change("a", state: .applied), change("m", state: .sent, macOnly: true)]
            return .ok(state.result())
        }
        let (card, message) = try answer(h.model)
        #expect(card.changes.map(\.id) == ["m"] && card.applyTitle(skipping: []) == "바꾸기")
        await h.model.answerSettingCard(card, in: message, action: .apply)
        #expect(shown(h.model).map(\.state) == [.applied, .sent])
        #expect(SettingCard.split(shown(h.model)).cards.isEmpty)
    }

    @Test("응답을 기다리는 동안 다시 눌러도 한 번만 보낸다")
    func ignoresRepeatedPress() async throws {
        let state = SettingServer([change("a")])
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath) { _ in .ok(state.result()) }
        let gate = h.server.gate("POST", Self.cardPath)
        let (card, message) = try answer(h.model)
        let presses = [SettingCardAction.apply, .apply, .deny].map { action in
            Task { await h.model.answerSettingCard(card, in: message, action: action) }
        }
        #expect(await waitUntil { h.server.sent("POST", Self.cardPath).count >= 1 })
        #expect(h.model.settingsInFlight == ["scd_1"])
        // 막지 못했다면 나머지도 이 사이에 나간다.
        try? await Task.sleep(for: .milliseconds(200))
        #expect(h.server.sent("POST", Self.cardPath).count == 1)
        gate.open()
        for press in presses { await press.value }
        #expect(h.model.settingsInFlight.isEmpty)
    }

    @Test("실패하면 까닭을 보이고 다시 누를 수 있다. 404·409면 줄을 다시 읽는다")
    func retriesAfterFailure() async throws {
        let state = SettingServer([change("a")])
        let h = await harness(state)
        defer { h.cleanup() }
        let (card, message) = try answer(h.model)
        let reads = h.server.sent("GET", Self.listPath).count
        h.server.plugin("POST", Self.cardPath, .error(503, code: "db_unavailable", message: "지금은 저장할 수 없습니다."))
        await h.model.answerSettingCard(card, in: message, action: .apply)
        #expect(h.model.notice == "설정을 바꾸지 못했어요: 지금은 저장할 수 없습니다.")
        #expect(shown(h.model).map(\.state) == [.waiting] && h.model.settingsInFlight.isEmpty)
        #expect(h.server.sent("GET", Self.listPath).count == reads)

        h.server.plugin("POST", Self.cardPath, .error(404, code: "setting_not_found"))
        state.changes = [change("a", state: .expired)]
        await h.model.answerSettingCard(card, in: message, action: .apply)
        #expect(h.model.notice == "설정을 바꾸지 못했어요: 이 설정 변경을 찾지 못했어요.")
        #expect(await waitUntil { shown(h.model).map(\.state) == [.expired] })
        #expect(h.server.sent("POST", Self.cardPath).count == 2)
    }

    @Test("연결이 바뀐 뒤 온 응답은 버린다")
    func dropsLateResponse() async throws {
        let state = SettingServer([change("a")])
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath, .ok(
            #"{"changes":\#(json([change("a", state: .denied)])),"topic":\#(SettingServer.topic(waiting: false))}"#))
        let gate = h.server.gate("POST", Self.cardPath)
        let (card, message) = try answer(h.model)
        let press = Task { await h.model.answerSettingCard(card, in: message, action: .deny) }
        #expect(await waitUntil { h.server.sent("POST", Self.cardPath).count == 1 })
        let old = h.model.pluginClient?.connectionID
        h.model.reconnect()
        #expect(await waitUntil { h.model.pluginClient != nil && h.model.pluginClient?.connectionID != old && !shown(h.model).isEmpty })
        #expect(h.model.settingsInFlight.isEmpty, "새 연결에서는 다시 누를 수 있다")
        gate.open()
        await press.value
        #expect(shown(h.model).map(\.state) == [.waiting] && h.model.notice == nil)
        #expect(await h.model.messagesLoader?.state.items.last?.settingChanges?.map(\.state) == [.waiting])
    }

    // MARK: 되돌리기

    @Test("되돌리면 그 줄만 바뀌고, 거절되면 까닭을 보이고 줄을 다시 읽는다")
    func undoesLine() async throws {
        let state = SettingServer(["a", "b"].map { change($0, card: nil, state: .applied, canUndo: true) })
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", "/head/setting-changes/a", .ok(
            #"{"changes":\#(json([change("a", card: nil, state: .undone)])),"topic":\#(SettingServer.topic(waiting: false))}"#))
        h.server.plugin("POST", "/head/setting-changes/b", .error(409, code: "setting_conflict", message: "되돌릴 수 없는 변경입니다."))
        let message = try #require(h.model.messages.items.last)
        let lines = shown(h.model)
        await h.model.undoSettingChange(lines[0], in: message)
        #expect(h.server.sent("POST", "/head/setting-changes/a").first?.json == ["action": .string("undo")])
        #expect(shown(h.model).map(\.state) == [.undone, .applied])

        state.changes = [change("a", card: nil, state: .undone), change("b", card: nil, state: .applied)]
        await h.model.undoSettingChange(lines[1], in: message)
        #expect(h.model.notice == "되돌리지 못했어요: 되돌릴 수 없는 변경입니다.")
        #expect(await waitUntil { shown(h.model).last?.canUndo == false })
    }

    @Test("맥 앱 설정을 되돌리면 맥이 보고한 뒤의 topic.updated에서 되돌림이 된다")
    func undoWaitsForMacReport() async throws {
        let state = SettingServer([change("a", card: nil, state: .applied, area: "app", canUndo: true)])
        let h = await harness(state)
        defer { h.cleanup() }
        h.server.plugin("POST", "/head/setting-changes/a") { _ in
            state.changes = [change("a", card: nil, state: .applied, area: "app")]
            return .ok(state.result())
        }
        let message = try #require(h.model.messages.items.last)
        await h.model.undoSettingChange(shown(h.model)[0], in: message)
        #expect(shown(h.model).map(\.state) == [.applied] && shown(h.model)[0].canUndo == false)
        #expect(h.model.undoingSettings == ["a"])
        #expect(SettingChangeText.state(shown(h.model)[0], isUndoing: true) == "되돌리기를 맥 앱에 보냈어요")
        state.changes = [change("a", card: nil, state: .undone, area: "app")]
        emitUpdate(h, id: "e1", waiting: false)
        #expect(await waitUntil { shown(h.model).map(\.state) == [.undone] })
        #expect(await waitUntil { h.model.undoingSettings.isEmpty })
        // 다 끝난 뒤의 이벤트는 다시 읽지 않는다.
        let reads = h.server.sent("GET", Self.listPath).count
        emitUpdate(h, id: "e2", waiting: true)
        #expect(await waitUntil { h.model.attentionCount == 1 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(h.server.sent("GET", Self.listPath).count == reads)
    }

    // MARK: topic.updated 뒤 다시 읽기

    @Test("기다리거나 보낸 줄이 있을 때만, 이벤트마다 한 번 다시 읽고 목록은 그대로 둔다")
    func rereadsOncePerEvent() async throws {
        let state = SettingServer([change("a"), change("t", card: nil, state: .sent)])
        let h = await harness(state)
        defer { h.cleanup() }
        let generation = h.model.messages.generation
        let reads = h.server.sent("GET", Self.listPath).count
        // 상태가 그대로면 한 번 읽고 그친다.
        emitUpdate(h, id: "e1", waiting: true)
        #expect(await waitUntil { h.server.sent("GET", Self.listPath).count == reads + 1 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(h.server.sent("GET", Self.listPath).count == reads + 1)
        #expect(h.model.attentionCount == 1)

        state.changes = [change("a", state: .expired), change("t", card: nil, state: .applied)]
        emitUpdate(h, id: "e2", waiting: false)
        #expect(await waitUntil { shown(h.model).map(\.state) == [.expired, .applied] })
        #expect(h.model.attentionCount == 0)
        #expect(h.model.messages.generation == generation, "목록을 통째로 바꾸면 읽던 자리를 잃는다")
        #expect(h.server.sent("GET", Self.listPath).count == reads + 2)
    }

    @Test("답하기 전에 시작한 읽기가 늦게 와도 처리된 줄을 되돌리지 않는다")
    func lateReadDoesNotReviveCard() async throws {
        let state = SettingServer([change("a")])
        let h = await harness(state)
        defer { h.cleanup() }
        let stale = state.page()
        let reads = h.server.sent("GET", Self.listPath).count
        h.server.plugin("GET", Self.listPath, .ok(stale))
        let gate = h.server.gate("GET", Self.listPath)
        emitUpdate(h, id: "e1", waiting: true)
        #expect(await waitUntil { h.server.sent("GET", Self.listPath).count == reads + 1 })
        h.server.plugin("POST", Self.cardPath, .ok(
            #"{"changes":\#(json([change("a", state: .denied)])),"topic":\#(SettingServer.topic(waiting: false))}"#))
        let (card, message) = try answer(h.model)
        await h.model.answerSettingCard(card, in: message, action: .deny)
        gate.open()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(shown(h.model).map(\.state) == [.denied])
    }

    // MARK: 화면

    /// `HEJO_TEST_RENDER_DIR`을 주면 눈으로 볼 그림을 저장한다.
    @Test("라이트·다크와 좁은 폭에서 폭을 넘지 않고 접힌다")
    func rendersInBothThemes() async throws {
        let folder = ProcessInfo.processInfo.environment["HEJO_TEST_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        let address = "https://hermes.a-very-long-server-name.example.com:8443/team/hejo/workspace"
        let changes = [
            change("1", card: nil, state: .applied, label: "추론", before: "보통", after: "높음", canUndo: true),
            change("2", card: nil, state: .sent, label: "테마", target: "", before: "알 수 없음", after: "다크"),
            change("3", state: .failed, label: "모델", before: "model-example-1", after: "model-example-2", note: "서버가 이 모델을 찾지 못했어요."),
            change("4", state: .stale, label: "담당"), change("5", state: .unknown, label: "새 상태"),
            change("6"), change("7", label: "도구 켜기·끄기: web", before: "끔", after: "켬"),
            change("8", label: "서버 전환", target: "", before: "http://127.0.0.1:9119", after: address, macOnly: true,
                   note: "되돌릴 수 없어요. 연결이 끊긴 뒤 새 서버로 다시 연결해요."),
        ]
        let h = await harness(SettingServer(changes))
        defer { h.cleanup() }
        h.model.toggleSetting("7")
        let message = try #require(h.model.messages.items.last)
        var heights: [CGFloat] = []
        for dark in [true, false] {
            let palette = TerminalPalette.make(isDark: dark)
            for width: CGFloat in [260, 640] {
                let row = MessageRow(message: message, members: h.model.crew, gate: "TWR", model: h.model)
                #expect(ViewProbe.reportedSize(of: row, proposedWidth: width, height: 1200, dark: dark).width <= width)
                let host = ViewProbe.host(row.padding(12).background(palette.cardBackground), width: width + 24, dark: dark)
                heights.append(host.frame.height)
                guard let folder else { continue }
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let file = folder.appendingPathComponent("setting-card-\(dark ? "dark" : "light")-\(Int(width)).png")
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
            }
        }
        #expect(heights[0] > heights[1] && heights[2] > heights[3], "좁으면 잘리지 않고 접혀 더 길다")
    }
}

extension SettingChangeCardTests {
    @Test("늦은 설정 응답은 먼저 받은 고정을 지우지 않는다")
    func lateCardAnswerPreservesPin() async throws {
        let state = SettingServer([change("a")])
        let h = await harness(state)
        defer { h.cleanup() }
        let (card, message) = try answer(h.model)
        h.server.plugin("POST", Self.cardPath) { _ in
            state.changes = [change("a", state: .denied)]
            return .ok(state.result())
        }
        try await h.checkLateCardAnswer(path: Self.cardPath) {
            await h.model.answerSettingCard(card, in: message, action: .deny)
        }
        #expect(shown(h.model).first?.state == .denied)
    }
}

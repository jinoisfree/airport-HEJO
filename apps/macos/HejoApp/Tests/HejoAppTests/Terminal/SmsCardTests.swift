// head-sms M1(AC-4·5·6·17): 헤드의 답 아래 문자 확인 카드. 기대값은 계약 5절 `SmsCard`와 6절 **헤드 문자**에서 정한다.
// 모의 서버에 나간 요청과 모델 값, 시험 창의 접근성 트리만 본다. 실제 문자·키체인·`UserDefaults.standard`를 쓰지 않는다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private func card(
    _ id: String = "smc_1", name: String = "김하나", handle: String = "+821000000001", isGroup: Bool = false,
    text: String = "내일 오후 3시에 뵐게요.", state: SmsCard.State = .waiting, note: String? = nil
) -> SmsCard {
    SmsCard(id: id, name: name, handle: handle, isGroup: isGroup, text: text, state: state, note: note, createdAt: Fixture.ts)
}

private func json(_ value: some Encodable) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }

/// 서버가 가진 카드. 카드 답과 메시지 조회가 함께 읽는다.
private final class SmsServer: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SmsCard]
    private let text: String
    init(_ cards: [SmsCard], text: String = "카드에서 보내기를 눌러 주세요.") { (stored, self.text) = (cards, text) }
    var cards: [SmsCard] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    static func topic(waiting: Bool) -> String {
        let topic = Fixture.topic("topic_a", title: "문자 보내기", no: 1)
        return waiting ? topic.dropLast() + #","setting_waiting":true}"# : topic
    }

    func page() -> String {
        let answer = Fixture.message("msg_s", seq: 2, text: text).dropLast() + #","sms_cards":\#(json(cards))}"#
        return Fixture.page([Fixture.message("msg_u1", seq: 1, user: true, text: "문자 보내 줘"), String(answer)])
    }

    /// 첫 카드를 이 상태로 끝낸 응답.
    func finish(_ state: SmsCard.State) -> MockReply {
        cards[0].state = state
        return .ok(#"{"card":\#(json(cards[0])),"topic":\#(Self.topic(waiting: cards.contains { $0.state == .waiting }))}"#)
    }
}

@MainActor
@Suite("헤드가 보낼 문자의 확인 카드(head-sms)")
struct SmsCardTests {
    private static let cardPath = "/head/sms-cards/smc_1"
    private static let listPath = "/topics/topic_a/messages"

    private func harness(_ state: SmsServer) async -> TerminalHarness {
        await TerminalHarness.make { server in
            server.plugin("GET", Self.listPath) { _ in .ok(state.page()) }
            server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
        }
    }

    private func answer(_ model: TerminalModel) throws -> Message {
        try #require(model.messages.items.first { $0.id == "msg_s" })
    }

    private func shown(_ model: TerminalModel) -> [SmsCard.State] {
        model.messages.items.first { $0.id == "msg_s" }?.smsCards?.map(\.state) ?? []
    }

    private func reads(_ h: TerminalHarness) -> Int { h.server.sent("GET", Self.listPath).count }

    private func emitUpdate(_ h: TerminalHarness, id: String, waiting: Bool) {
        h.server.emit("topic.updated", id: id, data:
            #"{"topic":\#(SmsServer.topic(waiting: waiting)),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
    }

    // MARK: 글

    @Test("상태마다 정한 글이고, 기다리는 카드와 모르는 상태에는 글이 없다")
    func stateTexts() {
        let texts: [(SmsCard.State, String?)] = [
            (.waiting, nil), (.sending, "보내는 중"), (.sent, "보냄"), (.denied, "취소함"), (.expired, "시간이 지나 취소됨"),
            (.stale, "새 카드로 바뀜"), (.failed, "보내지 못함"),
            (.unconfirmed, "보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요"), (.unknown("later"), nil),
        ]
        for (state, text) in texts { #expect(SmsCardText.state(card(state: state)) == text) }
        #expect(SmsCardText.state(card(), answering: .send) == "보내는 중")
        #expect(SmsCardText.state(card(), answering: .deny) == nil, "취소를 눌렀는데 보내는 것으로 읽히면 안 된다")
    }

    @Test("이름이 곧 번호면 한 번만, 단체면 사람 수를 보인다")
    func handles() {
        #expect(SmsCardText.handle(card()) == "+821000000001")
        #expect(SmsCardText.handle(card(name: "+821000000001")) == nil)
        #expect(SmsCardText.handle(card(name: "가족", handle: "4명", isGroup: true)) == "4명")
    }

    // MARK: 화면

    /// 시험 창에 행을 그리고, 조건에 맞는 접근성 요소가 나타날 때까지 읽는다.
    private func nodes(
        _ message: Message, model: TerminalModel, until condition: ([StudioViewLabels.Node]) -> Bool
    ) async -> [StudioViewLabels.Node] {
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 600, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: AnyView(
            MessageRow(message: message, members: model.crew, gate: "TWR", model: model).frame(width: 600)
                .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true)))
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        var latest: [StudioViewLabels.Node] = []
        _ = await waitUntil(timeout: .seconds(10)) {
            window.contentView?.layoutSubtreeIfNeeded()
            latest = StudioViewLabels.nodes(window)
            return condition(latest)
        }
        return latest
    }

    @Test("기다리는 카드에만 단추가 있고, 보낼 글은 서식과 줄바꿈을 그대로 보인다")
    func buttonsOnlyWhileWaiting() async throws {
        let text = "**내일** 3시\n\n- [지도](https://example.com)\n010-0000-0000"
        let states: [SmsCard.State] = [.sending, .sent, .denied, .expired, .stale, .failed, .unconfirmed, .unknown("later")]
        let h = await harness(SmsServer(
            [card(text: text, note: "처음 보내는 번호예요.")] + states.enumerated().map { card("smc_x\($0.offset)", state: $0.element) }))
        defer { h.cleanup() }
        let found = await nodes(try answer(h.model), model: h.model) { nodes in
            nodes.count { $0.identifier == "chat.sms.state" } == 7 && nodes.contains { $0.identifier == "chat.sms.send" }
        }
        let labels = { (id: String) in found.filter { $0.identifier == id }.map(\.label) }
        #expect(labels("chat.sms.send") == ["보내기"] && labels("chat.sms.deny") == ["취소"])
        #expect(labels("chat.sms.text").count == 9 && labels("chat.sms.text").first == text)
        #expect(labels("chat.sms.state") == states.compactMap { SmsCardText.state(card(state: $0)) })
        for text in ["김하나", "+821000000001"] { #expect(found.contains { $0.label == text }) }
        #expect(found.contains { $0.label.contains("처음 보내는 번호예요.") })
    }

    @Test("글이 [SILENT]뿐이면 그 글자와 복사 단추 없이 카드만 보인다")
    func silentAnswerShowsOnlyCard() async throws {
        let h = await harness(SmsServer([card()]))
        defer { h.cleanup() }
        var message = try answer(h.model)
        message.text = "[SILENT]"
        let found = await nodes(message, model: h.model) { $0.contains { $0.identifier == "chat.sms.send" } }
        #expect(found.contains { $0.identifier == "chat.sms.send" })
        #expect(!found.contains { $0.label.contains("SILENT") || $0.identifier == "message.copy" })
    }

    @Test("펫은 카드만 붙은 조용한 답을 [SILENT] 글자 없이 알린다")
    func petAnnouncesSilentAnswerWithCard() async {
        let h = await harness(SmsServer([card()], text: "[SILENT]"))
        defer { h.cleanup() }
        #expect(h.model.petSnapshot.lastMessage?.text == "보낼 문자를 확인해 주세요")
        let quiet = await harness(SmsServer([], text: "[SILENT]"))
        defer { quiet.cleanup() }
        #expect(quiet.model.petSnapshot.lastMessage?.text == "[SILENT]", "카드가 없으면 전처럼 조용하다")
    }

    /// `HEJO_TEST_RENDER_DIR`을 주면 눈으로 볼 그림을 저장한다.
    @Test("라이트·다크와 좁은 폭에서 폭을 넘지 않고, 긴 글은 끝까지 접혀 보인다")
    func rendersInBothThemes() async throws {
        let folder = ProcessInfo.processInfo.environment["HEJO_TEST_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        let long = String(repeating: "내일 오후 3시에 역 앞에서 만나요. ", count: 60)
        let h = await harness(SmsServer([
            card(text: long, note: "처음 보내는 번호예요."), card("smc_2", name: "가족 모임", handle: "4명", isGroup: true, state: .unconfirmed),
            card("smc_3", name: "+821000000002", handle: "+821000000002", text: "첫 줄\n둘째 줄", state: .sent),
        ]))
        defer { h.cleanup() }
        let message = try answer(h.model)
        for dark in [true, false] {
            var heights: [CGFloat] = []
            for width: CGFloat in [260, 640] {
                let row = MessageRow(message: message, members: h.model.crew, gate: "TWR", model: h.model)
                #expect(ViewProbe.reportedSize(of: row, proposedWidth: width, height: 3000, dark: dark).width <= width)
                let host = ViewProbe.host(
                    row.padding(12).background(TerminalPalette.make(isDark: dark).cardBackground), width: width + 24, dark: dark)
                heights.append(host.frame.height)
                guard let folder else { continue }
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let file = folder.appendingPathComponent("sms-card-\(dark ? "dark" : "light")-\(Int(width)).png")
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
            }
            #expect(heights[0] > heights[1], "좁으면 잘리지 않고 접혀 더 길다")
        }
    }

    // MARK: 카드 답하기

    @Test("보내기와 취소는 누른 것만 적어 보내고, 응답으로 그 카드와 '내 답 필요'를 바꾼다")
    func answersCard() async throws {
        for (action, state) in [(SmsCardAction.send, SmsCard.State.sent), (.deny, .denied)] {
            let server = SmsServer([card(), card("smc_2", state: .stale)])
            let h = await harness(server)
            defer { h.cleanup() }
            h.server.plugin("POST", Self.cardPath) { _ in server.finish(state) }
            emitUpdate(h, id: "e1", waiting: true)
            #expect(await waitUntil { h.model.attentionCount == 1 }, "기다리는 카드는 '내 답 필요'에 센다")

            await h.model.answerSmsCard(card(), in: try answer(h.model), action: action)
            #expect(h.server.sent("POST", Self.cardPath).map(\.json) == [["action": .string(action.rawValue)]])
            #expect(shown(h.model) == [state, .stale])
            #expect(await h.model.messagesLoader?.state.items.last?.smsCards?.map(\.state) == [state, .stale])
            #expect(h.model.attentionCount == 0 && h.model.answeringSmsCards.isEmpty && h.model.notice == nil)
        }
    }

    @Test("응답을 기다리는 동안 다시 눌러도 한 번만 보낸다")
    func ignoresRepeatedPress() async throws {
        let server = SmsServer([card()])
        let h = await harness(server)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath) { _ in server.finish(.sent) }
        let gate = h.server.gate("POST", Self.cardPath)
        let message = try answer(h.model)
        let presses = [SmsCardAction.send, .send, .deny].map { action in
            Task { await h.model.answerSmsCard(card(), in: message, action: action) }
        }
        #expect(await waitUntil { h.server.sent("POST", Self.cardPath).count >= 1 })
        #expect(h.model.answeringSmsCards == ["smc_1": .send])
        let locked = await nodes(message, model: h.model) { $0.contains { $0.identifier == "chat.sms.deny" && !$0.enabled } }
        #expect(locked.filter { ["chat.sms.send", "chat.sms.deny"].contains($0.identifier) }.map(\.enabled) == [false, false])
        // 막지 못했다면 나머지도 이 사이에 나간다.
        try? await Task.sleep(for: .milliseconds(200))
        gate.open()
        for press in presses { await press.value }
        #expect(h.server.sent("POST", Self.cardPath).count == 1)
        #expect(shown(h.model) == [.sent] && h.model.answeringSmsCards.isEmpty)
    }

    @Test("시간 초과·연결 끊김·없는 카드면 다시 보내지 않고, 실제 상태를 읽을 때까지 단추를 잠근다", arguments: [
        (MockReply.failure(.timedOut), SmsCard.State.sending), (.failure(.networkConnectionLost), .unconfirmed),
        (.error(503, code: "db_unavailable"), .waiting), (.error(404, code: "sms_card_not_found"), .expired),
    ])
    func readsStateAfterFailure(reply: MockReply, actual: SmsCard.State) async throws {
        let server = SmsServer([card()])
        let h = await harness(server)
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath) { _ in
            server.cards = [card(state: actual)]
            return reply
        }
        let before = reads(h)
        let gate = h.server.gate("GET", Self.listPath)
        let message = try answer(h.model)
        let press = Task { await h.model.answerSmsCard(card(), in: message, action: .send) }
        #expect(await waitUntil { reads(h) == before + 1 })
        #expect(h.model.answeringSmsCards == ["smc_1": .send])
        await h.model.answerSmsCard(card(), in: message, action: .send)
        #expect(h.model.notice?.hasPrefix("문자 보내기 결과를 확인하지 못했어요: ") == true)
        gate.open()
        await press.value
        #expect(await waitUntil { shown(h.model) == [actual] })
        #expect(h.server.sent("POST", Self.cardPath).count == 1 && reads(h) == before + 1)
        #expect(h.model.answeringSmsCards.isEmpty)
    }

    @Test("주제가 지워졌으면(topic이 null) 목록과 화면에서 뺀다")
    func removesDeletedTopic() async throws {
        let h = await harness(SmsServer([card()]))
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath, .ok(#"{"card":\#(json(card(state: .expired))),"topic":null}"#))
        await h.model.answerSmsCard(card(), in: try answer(h.model), action: .send)
        #expect(h.model.selectedTopicID != "topic_a" && !h.model.displayedTopics.contains { $0.id == "topic_a" })
    }

    @Test("연결이 바뀐 뒤 온 응답은 버린다")
    func dropsLateResponse() async throws {
        let h = await harness(SmsServer([card()]))
        defer { h.cleanup() }
        h.server.plugin("POST", Self.cardPath, .ok(#"{"card":\#(json(card(state: .denied))),"topic":\#(SmsServer.topic(waiting: false))}"#))
        let gate = h.server.gate("POST", Self.cardPath)
        let message = try answer(h.model)
        let press = Task { await h.model.answerSmsCard(card(), in: message, action: .deny) }
        #expect(await waitUntil { h.server.sent("POST", Self.cardPath).count == 1 })
        let old = h.model.pluginClient?.connectionID
        h.model.reconnect()
        #expect(await waitUntil { h.model.pluginClient != nil && h.model.pluginClient?.connectionID != old && !shown(h.model).isEmpty })
        #expect(h.model.answeringSmsCards.isEmpty, "새 연결에서는 다시 누를 수 있다")
        gate.open()
        await press.value
        #expect(shown(h.model) == [.waiting] && h.model.notice == nil)
    }

    // MARK: topic.updated 뒤 다시 읽기

    @Test("기다리거나 보내는 중인 카드가 있을 때만 topic.updated에서 다시 읽는다")
    func rereadsOnTopicUpdate() async throws {
        let server = SmsServer([card()])
        let h = await harness(server)
        defer { h.cleanup() }
        let generation = h.model.messages.generation, before = reads(h)
        for (index, state) in [SmsCard.State.sending, .sent].enumerated() {
            server.cards = [card(state: state)]
            emitUpdate(h, id: "e\(index)", waiting: false)
            #expect(await waitUntil { shown(h.model) == [state] })
        }
        #expect(reads(h) == before + 2 && h.model.messages.generation == generation)
        // 다 끝난 카드만 있으면 읽지 않는다.
        emitUpdate(h, id: "e9", waiting: true)
        #expect(await waitUntil { h.model.attentionCount == 1 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(reads(h) == before + 2)
    }
}

extension SmsCardTests {
    @Test("늦은 문자 응답은 먼저 받은 고정을 지우지 않는다")
    func lateCardAnswerPreservesPin() async throws {
        let state = SmsServer([card()])
        let h = await harness(state)
        defer { h.cleanup() }
        let message = try answer(h.model)
        let offered = try #require(message.smsCards?.first)
        h.server.plugin("POST", Self.cardPath) { _ in state.finish(.denied) }
        try await h.checkLateCardAnswer(path: Self.cardPath) {
            await h.model.answerSmsCard(offered, in: message, action: .deny)
        }
        #expect(shown(h.model) == [.denied])
    }
}

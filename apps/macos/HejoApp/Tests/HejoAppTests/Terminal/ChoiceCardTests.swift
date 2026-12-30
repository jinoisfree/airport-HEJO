import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite("대화에서 직원에게 한 번만 답하는 고르기 카드")
@MainActor
struct ChoiceCardTests {
    private let list = "/topics/topic_a/messages"
    private let respond = "/topics/topic_a/choice-cards/chc_1/respond"
    private let topic = Fixture.topic("topic_a", title: "자료 정리", no: 1)

    private func card(_ id: String = "chc_1", state: String = "waiting") -> String {
        let result = state == "answered" ? #""close""# : "null"
        let resolved = state == "waiting" ? "null" : #""2099-01-01T04:00:00Z""#
        return """
        {"id":"\(id)","question":"어떻게 정리할까요?","summary":"17 · **별칭**",
         "options":[{"id":"new_memo","label":"메모에 새로 만들기"},{"id":"close","label":"이번 메일 종결"}],
         "state":"\(state)","selected_id":\(result),"created_at":"2099-01-01T03:00:00Z",
         "expires_at":"2099-01-02T03:00:00Z","resolved_at":\(resolved)}
        """
    }

    private func page(_ cards: [String]) -> String {
        let first = Fixture.message("msg_a", seq: 1, text: "[SILENT]").dropLast()
        let message = first + #","choice_cards":[\#(cards.joined(separator: ","))]}"#
        return Fixture.page([String(message), Fixture.message("msg_b", seq: 2, profile: "nova", text: "다른 답")])
    }

    private func make(_ cards: [String]) async -> TerminalHarness {
        await TerminalHarness.make { server in
            server.plugin("GET", list, .ok(page(cards)))
            server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "가상 프로젝트")))
        }
    }

    private func update(_ h: TerminalHarness, id: String, waiting: Bool) {
        let value = waiting ? String(topic.dropLast()) + #","setting_waiting":true}"# : topic
        h.server.emit("topic.updated", id: id, data:
            #"{"topic":\#(value),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
    }

    @Test("고르기 카드는 뒤에 다른 글이 오거나 답이 침묵 표시뿐이어도 보인다")
    func visible() async throws {
        let h = await make([card()])
        defer { h.cleanup() }
        #expect(SilentReply.visibleMessages(h.model.messages.items).map(\.id) == ["msg_a", "msg_b"])
    }

    @Test("고르기 전달은 결과가 불확실해도 새 전달로 다시 시도하지 않는다")
    func noRetry() async throws {
        let rows = ["failed", "cancelled"].enumerated().map { index, state in
            String(Fixture.message("msg_\(index)", seq: index + 1, text: "", state: state).dropLast()) + #","choice_reply":true}"#
        }
        let h = await TerminalHarness.make { server in server.plugin("GET", list, .ok(Fixture.page(rows))) }
        defer { h.cleanup() }
        #expect(h.model.messages.items.count == 2)
        for message in h.model.messages.items {
            #expect(MessageButtonRules.available(for: message).isEmpty)
            #expect(AgentRowRules.stateLine(for: message) == "결과 확인 필요")
        }
        #expect(await h.model.retryDelivery(deliveryID: "dlv_msg_0") == false)
        #expect(await h.model.requestUndo(messageID: "msg_1") == false)
        #expect(h.server.sent("POST", list).isEmpty && h.server.sent("POST", "/deliveries/dlv_msg_0/retry").isEmpty)
    }

    @Test("서버가 만든 선택 요약을 입력창의 지난 글로 다시 쓰지 않는다")
    func history() throws {
        let typed = Fixture.message("typed", seq: 1, user: true, text: "내가 쓴 글")
        let summary = String(Fixture.message("summary", seq: 2, user: true, text: "고르기 17 · 2번 선택").dropLast())
            + #","choice_reply":true}"#
        let messages = try [typed, summary].map { try JSONDecoder().decode(Message.self, from: Data($0.utf8)) }
        #expect(TopicDraft.history(from: messages) == ["내가 쓴 글"])
    }

    @Test("재연결 후에 도착한 이전 로그인의 선택 결과를 새 대화에 덮어쓰지 않는다")
    func lateAnswer() async throws {
        let h = await make([card()])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let offered = try #require(message.choiceCards?.first)
        let answered = card(state: "answered")
        h.server.plugin("POST", respond, .ok(#"{"card":\#(answered),"topic":\#(topic)}"#))
        let gate = h.server.gate("POST", respond)
        let press = Task { await h.model.answerChoiceCard(offered, in: message, optionID: "close") }
        #expect(await waitUntil { h.server.sent("POST", respond).count == 1 })
        let old = h.model.pluginClient?.connectionID
        h.model.reconnect()
        #expect(await waitUntil {
            h.model.pluginClient?.connectionID != old && h.model.messages.items.first?.choiceCards?.first == offered
        })
        gate.open()
        await press.value
        #expect(h.model.messages.items.first?.choiceCards?.first == offered)
        #expect(h.model.answeringChoiceCards.isEmpty && h.model.unconfirmedChoices.isEmpty)
    }

    @Test("다른 선택지를 연달아 눌러도 한 번만 보내고 이전 글을 다시 눌러도 닫힌 상태를 유지한다")
    func once() async throws {
        let h = await make([card()])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let offered = try #require(message.choiceCards?.first)
        update(h, id: "e1", waiting: true)
        #expect(await waitUntil { h.model.attentionCount == 1 })
        let answered = card(state: "answered")
        h.server.plugin("POST", respond, .ok(#"{"card":\#(answered),"topic":\#(topic)}"#))
        let gate = h.server.gate("POST", respond)
        let first = Task { await h.model.answerChoiceCard(offered, in: message, optionID: "close") }
        #expect(await waitUntil { h.server.sent("POST", respond).count == 1 })
        #expect(h.model.answeringChoiceCards == [offered.id])
        let second = Task { await h.model.answerChoiceCard(offered, in: message, optionID: "new_memo") }
        await Task.yield()
        gate.open()
        await first.value
        await second.value
        await h.model.answerChoiceCard(offered, in: message, optionID: "close")
        #expect(h.server.sent("POST", respond).map(\.json) == [["option_id": .string("close")]])
        #expect(h.model.messages.items.first?.choiceCards?.first?.selectedID == "close")
        #expect(await h.model.messagesLoader?.state.items.first?.choiceCards?.first?.state == .answered)
        #expect(h.model.attentionCount == 0 && h.model.answeringChoiceCards.isEmpty)
    }

    @Test("기다리는 카드의 응답과 만료는 고정과 순서를 지키고, 새 카드만 새 글로 센다")
    func pinReadAndOrder() async throws {
        func row(_ id: String, _ no: Int, _ second: String, _ extra: String = "") -> String {
            let json = Fixture.topic(id, title: id, no: no).replacingOccurrences(
                of: #""last_message_at":"\#(Fixture.ts)""#, with: #""last_message_at":"2026-01-01T00:00:\#(second)Z""#)
            return String(json.dropLast()) + extra + "}"
        }
        let pin = #","pin_order":2"#, waits = #","setting_waiting":true"#
        let h = await TerminalHarness.make { server in
            server.plugin("GET", list, .ok(page([card()])))
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                row("topic_a", 3, "10", pin + waits), row("topic_b", 2, "20"), row("topic_c", 1, "50"),
            ])))
        }
        defer { h.cleanup() }
        let m = h.model
        let order = { m.displayedTopics.map(\.id) }
        #expect(order() == ["topic_a", "topic_c", "topic_b"])

        let message = try #require(m.messages.items.first)
        let offered = try #require(message.choiceCards?.first)
        h.server.plugin("POST", respond, .ok(#"{"card":\#(card(state: "answered")),"topic":\#(row("topic_a", 3, "10", pin))}"#))
        await m.answerChoiceCard(offered, in: message, optionID: "close")
        #expect(h.server.sent("POST", respond).count == 1)
        #expect(await waitUntil { m.displayedTopics.first?.settingWaiting != true })
        #expect(m.displayedTopics.first?.pinOrder == 2 && order() == ["topic_a", "topic_c", "topic_b"])

        // 예약의 카드는 전달 없이 온다. 본문이 침묵 표시여도 카드가 있으면 새 글이다.
        let plain = Fixture.message("msg_card", topic: "topic_b", seq: 5, text: "[SILENT]")
        let offer = String(plain.dropLast()) + #","choice_cards":[\#(card("chc_2").replacingOccurrences(of: "\n", with: ""))]}"#  // 이벤트 한 줄에 싣는다
        h.server.emit("message.created", id: "offer", data: #"{"topic_id":"topic_b","message":\#(offer),"deliveries":[]}"#)
        try #require(await waitUntil { m.hasUnreadReply("topic_b") })
        // 새 글은 고정보다 먼저다. 카드 대기와 만료는 새 글과 고정의 순서를 바꾸지 않는다.
        #expect(order() == ["topic_b", "topic_a", "topic_c"])
        for (id, extra) in [("wait", waits), ("expire", "")] {
            h.server.emit("topic.updated", id: id, data:
                #"{"topic":\#(row("topic_b", 2, "20", extra)),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
            let waiting = !extra.isEmpty
            try #require(await waitUntil { (m.topics.items.first { $0.id == "topic_b" }?.settingWaiting == true) == waiting })
            #expect(m.hasUnreadReply("topic_b") && order() == ["topic_b", "topic_a", "topic_c"])
        }
        #expect(m.selectedTopicID == "topic_a")
    }

    @Test("다른 기기가 먼저 답했거나 통신이 끊기면 다시 보내지 않고 실제 선택을 읽는다")
    func reread() async throws {
        for failure in [MockReply.error(409, code: "conflict"), .failure(.networkConnectionLost)] {
            let h = await make([card(), card("chc_2")])
            defer { h.cleanup() }
            let message = try #require(h.model.messages.items.first)
            let offered = try #require(message.choiceCards?.first)
            h.server.plugin("POST", respond, failure)
            h.server.plugin("GET", list, .ok(page([card(state: "answered"), card("chc_2")])))
            await h.model.answerChoiceCard(offered, in: message, optionID: "new_memo")
            #expect(await waitUntil { h.model.messages.items.first?.choiceCards?.first?.selectedID == "close" })
            #expect(h.server.sent("POST", respond).count == 1)
            // 뒤늦은 페이지가 첫 카드를 다시 열면 안 된다. 둘째 카드의 교체는 그대로 반영한다.
            h.server.plugin("GET", list, .ok(page([card(), card("chc_2", state: "stale")])))
            update(h, id: "e2", waiting: false)
            #expect(await waitUntil { h.model.messages.items.first?.choiceCards?.map(\.state) == [.answered, .stale] })
        }
    }

    @Test("응답과 재조회가 모두 끊기면 재조회에 성공할 때까지 잠근다")
    func verifyBeforeRetry() async throws {
        let h = await make([card()])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let offered = try #require(message.choiceCards?.first)
        h.server.plugin("POST", respond, .failure(.timedOut))
        h.server.plugin("GET", list, .failure(.notConnectedToInternet))
        await h.model.answerChoiceCard(offered, in: message, optionID: "close")
        #expect(h.model.unconfirmedChoices == [offered.id])
        #expect(h.model.notice?.hasPrefix("선택 결과를 확인하지 못했어요: ") == true)
        await h.model.answerChoiceCard(offered, in: message, optionID: "new_memo")
        h.server.plugin("GET", list, .ok(page([card()])))
        await h.model.checkChoiceCard(offered, in: message)
        #expect(h.model.unconfirmedChoices.isEmpty && h.model.answeringChoiceCards.isEmpty)
        #expect(h.server.sent("POST", respond).count == 1)
    }

    @Test("선택이 실패하면 단추가 되살아난 까닭을 짧게 알리고, 확정된 카드에는 덧붙이지 않는다")
    func failureNotice() async throws {
        let h = await make([card()])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let offered = try #require(message.choiceCards?.first)
        for reply in [MockReply.error(400, code: "invalid_request"), .error(503, code: "storage_error")] {
            h.server.plugin("POST", respond, reply)
            await h.model.answerChoiceCard(offered, in: message, optionID: "close")
            #expect(h.model.notice?.hasPrefix("선택이 아직 접수되지 않았어요: ") == true)
            #expect(h.model.unconfirmedChoices.isEmpty && h.model.answeringChoiceCards.isEmpty)
        }
        h.server.plugin("POST", respond, .error(409, code: "conflict"))
        h.server.plugin("GET", list, .ok(page([card(state: "answered")])))
        await h.model.answerChoiceCard(offered, in: message, optionID: "new_memo")
        #expect(h.model.messages.items.first?.choiceCards?.first?.state == .answered && h.model.notice == nil)
        #expect(h.server.sent("POST", respond).count == 3)
    }

    @Test("지난 시각, 없는 선택, 다른 카드와 대화에서는 응답을 보내지 않는다")
    func reject() async throws {
        let h = await make([card().replacingOccurrences(of: "2099-", with: "2001-"), card("chc_2")])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let expired = try #require(message.choiceCards?.first)
        let other = try #require(message.choiceCards?.last)
        await h.model.answerChoiceCard(expired, in: message, optionID: "close")
        await h.model.answerChoiceCard(other, in: message, optionID: "unsupported")
        let later = try #require(h.model.messages.items.last)
        await h.model.answerChoiceCard(other, in: later, optionID: "close")
        h.model.selectTopic("topic_b")
        await h.model.answerChoiceCard(other, in: message, optionID: "close")
        #expect(!h.server.requests.contains { $0.pluginPath.contains("/choice-cards/") })
    }

    @Test("좁은 폭과 양쪽 테마에 들어가고, 평문 별칭과 제공된 단추, 확정 결과만 읽힌다")
    func accessibility() async throws {
        let h = await make([card(), card("chc_2", state: "answered"), card("chc_3", state: "expired"),
                            card("chc_4", state: "stale"), card("chc_5", state: "future")])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let row = MessageRow(message: message, members: h.model.crew, gate: "TWR", model: h.model)
        NSApplication.shared.finishLaunching()
        for dark in [false, true] {
            #expect(ViewProbe.reportedSize(of: row, proposedWidth: 260, height: 3000, dark: dark).width <= 260)
        }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 580, height: 840), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: row.frame(width: 580)
            .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        var nodes: [StudioViewLabels.Node] = []
        #expect(await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            nodes = StudioViewLabels.nodes(window)
            return nodes.contains { $0.identifier == "chat.choice.option" }
        })
        let options = nodes.filter { $0.identifier == "chat.choice.option" }.map(\.label)
        #expect(options.count == 2 && options.allSatisfy { $0.contains("17 · **별칭**") })
        #expect(options.first?.contains("메모에 새로 만들기") == true)
        #expect(options.last?.contains("이번 메일 종결") == true)
        #expect(nodes.contains { $0.label.contains("이번 메일 종결 선택 · 직원에게 접수됨") })
        #expect(nodes.contains { $0.label.contains("기한 지남") })
        #expect(!nodes.contains { $0.label.contains("[SILENT]") })
    }
}

extension ChoiceCardTests {
    @Test("늦은 고르기 응답은 먼저 받은 고정을 지우지 않는다")
    func lateCardAnswerPreservesPin() async throws {
        let h = await make([card()])
        defer { h.cleanup() }
        let message = try #require(h.model.messages.items.first)
        let offered = try #require(message.choiceCards?.first)
        h.server.plugin("POST", respond, .ok(#"{"card":\#(card(state: "answered")),"topic":\#(topic)}"#))
        try await h.checkLateCardAnswer(path: respond) {
            await h.model.answerChoiceCard(offered, in: message, optionID: "close")
        }
        #expect(h.model.messages.items.first?.choiceCards?.first?.state == .answered)
    }
}

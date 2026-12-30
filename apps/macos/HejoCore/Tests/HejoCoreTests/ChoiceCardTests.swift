import Foundation
import Testing
@testable import HejoCore

@Suite("직원 고르기 카드")
struct ChoiceCardTests {
    private let waiting = """
    {"id":"chc_example_1","question":"어떻게 정리할까요?","summary":"17 · 별칭",
     "options":[{"id":"new_memo","label":"메모에 새로 만들기"},{"id":"close","label":"이번 메일 종결"}],
     "state":"waiting","selected_id":null,"created_at":"2026-12-29T01:20:00Z",
     "expires_at":"2026-12-30T01:20:00Z","resolved_at":null}
    """

    private func message(_ extra: String) throws -> Message {
        let text = """
        {"id":"m","topic_id":"t","seq":1,"author_kind":"agent","text":"안내","state":"completed",
         "cleared":false,"created_at":"2026-12-29T01:20:00Z"\(extra)}
        """
        return try JSONDecoder().decode(Message.self, from: Data(text.utf8))
    }

    @Test("카드를 읽고 다시 써도 선택·응답 여부를 보존한다")
    func roundTrip() throws {
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(waiting.utf8))
        let cards = try message(",\"choice_cards\":[\(waiting)]")
        #expect(try encodedJSON(cards)["choice_cards"] == .array([expected]))
        let reply = try message(#","choice_reply":true"#)
        #expect(try encodedJSON(reply)["choice_reply"] == .bool(true))
    }

    @Test("예약 연결의 고르기 전용 설정과 서버 지원 여부를 읽고 다시 쓴다")
    func linksRoundTrip() throws {
        let text = """
        {"schedules":[{"profile":"atlas","job_id":"a1b2c3d4e5f6","name":"정리","destination":"topic",
        "topic_id":"t","pause_note":null,"paused_at":null,"seen_execution_id":null,"choice_only":true}],
        "moving":0,"choice_supported":true}
        """
        let value = try JSONDecoder().decode(ScheduleLinks.self, from: Data(text.utf8))
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(try encodedJSON(value) == expected)
    }

    @Test("늦게 도착한 글과 목록을 읽어도 이미 닫힌 카드를 다시 열지 않는다")
    func lateReply() async throws {
        let initial = try message(",\"choice_cards\":[\(waiting)]")
        let stale = waiting.replacingOccurrences(of: "\"waiting\"", with: "\"stale\"")
            .replacingOccurrences(of: "\"resolved_at\":null", with: "\"resolved_at\":\"2026-12-29T01:30:00Z\"")
        let closed = try message(",\"choice_cards\":[\(stale)]")
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(stale.utf8))
        let loader = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: [initial], page: PageInfo(limit: 10, before: "earlier"))
        }
        await loader.loadInitial()
        await loader.replace(closed)
        let delivery = Delivery(id: "d", messageID: "u", recipientProfile: "atlas", topicSessionID: "s",
                                state: .done, replyMessageID: "m")
        await loader.apply(.messageCompleted(.init(topicID: "t", message: initial, delivery: delivery)), topicID: "t")
        func expectClosed() async throws {
            let current = try #require(await loader.state.items.first)
            #expect(try encodedJSON(current)["choice_cards"] == .array([expected]))
        }
        try await expectClosed()
        await loader.loadAbove()
        try await expectClosed()
        await loader.reload()
        try await expectClosed()
    }

    @Test("늦게 도착한 글과 목록에 표시가 없어도 선택 답이라는 표시를 지우지 않는다")
    func lateReplyMark() async throws {
        let plain = try message("")
        let marked = try message(#","choice_reply":true"#)
        let loader = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: [plain], page: PageInfo(limit: 10, before: "earlier"))
        }
        await loader.loadInitial()
        await loader.replace(marked)
        let delivery = Delivery(id: "d", messageID: "u", recipientProfile: "atlas", topicSessionID: "s",
                                state: .done, replyMessageID: "m")
        await loader.apply(.messageCompleted(.init(topicID: "t", message: plain, delivery: delivery)), topicID: "t")
        #expect(await loader.state.items.map(\.choiceReply) == [true])
        await loader.loadAbove()
        #expect(await loader.state.items.map(\.choiceReply) == [true])
        await loader.reload()
        #expect(await loader.state.items.map(\.choiceReply) == [true])
    }

    @Test("구판 메시지와 손상된 카드를 만나도 같은 글의 다른 카드까지 잃지 않는다")
    func compatible() throws {
        let old = try message("")
        #expect(old.choiceCards == nil && !old.choiceReply)
        let encoded = try encodedJSON(old)
        #expect(encoded["choice_cards"] == nil && encoded["choice_reply"] == nil)
        let cards = try message(",\"choice_cards\":[{},\(waiting),null]")
        #expect(cards.choiceCards?.map(\.id) == ["chc_example_1"])
        #expect(cards.choiceCards?.first?.isActionable == true)
        let duplicate = try message(",\"choice_cards\":[\(waiting),\(waiting)]")
        #expect(duplicate.choiceCards == nil)
        let malformed = try message(#","choice_cards":"bad","choice_reply":"unknown""#)
        #expect(malformed.choiceCards == nil && malformed.choiceReply && malformed.text == "안내")
    }

    @Test("모르는 상태, 중복 단추와 모순된 응답은 선택할 수 없다")
    func cannotAnswer() throws {
        var card = try JSONDecoder().decode(ChoiceCard.self, from: Data(waiting.utf8))
        card.state = .unknown("later")
        let unknown = try JSONDecoder().decode(ChoiceCard.self, from: JSONEncoder().encode(card))
        #expect(unknown.state == .unknown("later") && !unknown.isActionable)
        card.state = .waiting
        card.selectedID = "close"
        #expect(!card.isActionable)
        card.selectedID = nil
        card.options[0].id = "close"
        #expect(!card.isActionable)
        card.options.removeFirst()
        #expect(card.isActionable)
        card.options[0].id = "update_memo"
        #expect(!card.isActionable)
        card.options.append(.init(id: "!!", label: "잘못된 번호"))
        #expect(!card.isActionable)
        card.options[1] = .init(id: "new_memo", label: "숨은\n줄")
        #expect(!card.isActionable)
        card.options[1].label = "메일\u{202E}종결"
        #expect(!card.isActionable)
        card.options[1].label = "정리"
        card.expiresAt = "wrong"
        #expect(!card.isActionable)
    }

    private func plugin(_ transport: ScheduleFakeTransport) -> PluginClient {
        PluginClient(baseURL: URL(string: "https://example.com")!,
                     credential: .sessionCookie("hermes_session_at=sample"), transport: transport)
    }

    @Test("선택 요청은 응답을 잃어도 한 번만 내고 본문에는 선택지 번호 하나만 쓴다")
    func timedOut() async throws {
        let transport = ScheduleFakeTransport { _ in throw URLError(.timedOut) }
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            try await plugin(transport).answerChoiceCard(topicID: "t", id: "chc_example_1", optionID: "close")
        }
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/plugins/hejo_app/topics/t/choice-cards/chc_example_1/respond")
        #expect(request.httpBody == Data(#"{"option_id":"close"}"#.utf8))
    }

    @Test("다른 대화나 카드·선택지의 성공 응답을 내 선택으로 확정하지 않는다")
    func mismatchedResponse() async throws {
        let example = try ExampleFiles.load("plugin", "choice-respond-ok.json")
        for (topic, card, option) in [
            ("other", "chc_example_1", "new_memo"), ("topic_example_41", "other", "new_memo"),
            ("topic_example_41", "chc_example_1", "close"),
        ] {
            let transport = try ScheduleFakeTransport(example)
            await #expect(throws: HejoError.unexpected("요청한 카드와 선택 결과가 일치하지 않습니다.")) {
                try await plugin(transport).answerChoiceCard(topicID: topic, id: card, optionID: option)
            }
            #expect(transport.requests.count == 1)
        }
    }

    @Test("구판 예약 목록은 지원 표시가 없고 고르기를 끌 때는 false를 명시한다")
    func oldLinks() async throws {
        let link = #"{"profile":"atlas","job_id":"a1b2c3d4e5f6","name":"정리","destination":"none"}"#
        let old = ScheduleFakeTransport(json: #"{"schedules":[\#(link)],"moving":0}"#)
        let value = try await ScheduleLinkClient(plugin: plugin(old)).links()
        #expect(!value.choiceSupported && value.schedules.first?.choiceOnly == false)
        let transport = ScheduleFakeTransport(json: link)
        _ = try await ScheduleLinkClient(plugin: plugin(transport)).setLink(
            profile: "atlas", jobID: "a1b2c3d4e5f6", changes: ScheduleLinkChanges(choiceOnly: false))
        #expect(transport.requests.first?.httpBody == Data(#"{"choice_only":false}"#.utf8))
    }
}

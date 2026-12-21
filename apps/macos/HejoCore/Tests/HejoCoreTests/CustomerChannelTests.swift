import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 5절(CustomerChannel·TopicOrigin·CustomerCard·Project/Topic/Message 확장), 6절(고객 채널 PUT·DELETE,
// 사장의 답과 next 버튼), 11절(topic.updated·message.created 재사용), 12절(customer_channel_in_use 409).

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func agentMessage(_ id: String, seq: Int, card: CustomerCard? = nil, imported: Bool = true) -> Message {
    Message(
        id: id, topicID: "topic_c", seq: seq, authorKind: .agent, authorProfile: "mira",
        deliveryID: imported ? nil : "dlv_1", text: card?.markdown ?? "글", state: .completed,
        createdAt: "2026-01-01T00:01:00Z", completedAt: "2026-01-01T00:01:00Z", card: card)
}

private func userMessage(_ id: String, seq: Int, text: String = "승인") -> Message {
    Message(
        id: id, topicID: "topic_c", seq: seq, authorKind: .user, text: text, state: .completed,
        recipients: ["mira"], createdAt: "2026-01-01T00:05:00Z", completedAt: "2026-01-01T00:05:00Z")
}

private let sampleCard = CustomerCard(
    cards: [.composed(sections: [CustomerCardSection(items: [.text(role: .body, text: "본문", tone: nil)])])],
    next: ["승인", "거절"], markdown: "본문")

@Suite("고객 채널 모델(10단계)")
struct CustomerModelTests {
    @Test("CustomerChannel·TopicOrigin: 모르는 출처·종류도 디코드되고 snake_case로 다시 나간다")
    func channelAndOrigin() throws {
        let channel = try decode(CustomerChannel.self, #"{"profile":"mira","sources":["instagram","kakao"],"extra":1}"#)
        #expect(channel == CustomerChannel(profile: "mira", sources: ["instagram", "kakao"]))
        let origin = try decode(TopicOrigin.self, #"{"kind":"future","source":"line","hermes_session_id":"s_1"}"#)
        #expect(origin == TopicOrigin(kind: "future", source: "line", hermesSessionID: "s_1"))
        #expect(origin.sourceDisplayName == "line")
        #expect(try encodedJSON(origin) == .object([
            "kind": .string("future"), "source": .string("line"), "hermes_session_id": .string("s_1"),
        ]))
    }

    @Test("CustomerChannel.connected_at: 디코드·왕복(snake_case 키), 옛 응답(키 없음)은 nil이고 인코드가 키를 만들지 않는다")
    func channelConnectedAt() throws {
        let channel = try decode(
            CustomerChannel.self, #"{"profile":"mira","sources":["instagram"],"connected_at":"2026-01-01T00:10:00Z"}"#)
        #expect(channel.connectedAt == "2026-01-01T00:10:00Z")
        #expect(channel == CustomerChannel(profile: "mira", sources: ["instagram"], connectedAt: "2026-01-01T00:10:00Z"))
        #expect(try encodedJSON(channel) == .object([
            "profile": .string("mira"), "sources": .array([.string("instagram")]),
            "connected_at": .string("2026-01-01T00:10:00Z"),
        ]))
        // 왕복: 인코드한 것을 다시 읽으면 같은 값.
        let again = try JSONDecoder().decode(CustomerChannel.self, from: JSONEncoder().encode(channel))
        #expect(again == channel)
        // 옛 서버 응답: connected_at 키가 없다.
        let old = try decode(CustomerChannel.self, #"{"profile":"mira","sources":["naver_talk"]}"#)
        #expect(old.connectedAt == nil)
        #expect(old == CustomerChannel(profile: "mira", sources: ["naver_talk"]))
        #expect(try encodedJSON(old) == .object(["profile": .string("mira"), "sources": .array([.string("naver_talk")])]))
        // 옛 응답 모양의 Project도 깨지지 않는다.
        let project = try decode(
            Project.self,
            #"{"id":"p","name":"n","description":"","workspace_path":"/w","lead_profile":null,"customer_channel":{"profile":"mira","sources":["instagram"]},"status":"DEPARTED","topic_count":0,"members":[],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}"#)
        #expect(project.customerChannel?.connectedAt == nil && project.customerChannel?.profile == "mira")
    }

    @Test("TopicOrigin.sourceDisplayName: instagram → 인스타, naver_talk → 톡톡, 그 밖은 원문")
    func sourceDisplayName() {
        #expect(TopicOrigin(kind: "customer", source: "instagram", hermesSessionID: "s").sourceDisplayName == "인스타")
        #expect(TopicOrigin(kind: "customer", source: "naver_talk", hermesSessionID: "s").sourceDisplayName == "톡톡")
        #expect(TopicOrigin(kind: "customer", source: "kakao", hermesSessionID: "s").sourceDisplayName == "kakao")
        #expect(CustomerSource.all == ["instagram", "naver_talk"])
    }

    @Test("Project·Topic·Message: 이니셜라이저 기본값은 nil, 키가 없으면 nil로 읽고 null을 다시 내보낸다")
    func defaultsAndAbsentKeys() throws {
        let project = Project(id: "p", name: "n", status: .open, topicCount: 0, createdAt: "t", updatedAt: "t")
        #expect(project.customerChannel == nil)
        let topic = Topic(id: "t", projectID: "p", title: "x", flightNo: 1, flightCode: "HJ001", status: .departed, createdAt: "t", updatedAt: "t")
        #expect(topic.origin == nil && !topic.isCustomer)
        let message = userMessage("m", seq: 1)
        #expect(message.card == nil && !message.isCustomerCard)
        for value in [try encodedJSON(project), try encodedJSON(topic), try encodedJSON(message)] {
            guard case .object(let o) = value else { Issue.record("객체가 아니다"); return }
            #expect(o["customer_channel"] == .null || o["origin"] == .null || o["card"] == .null)
        }
        // 이전 서버의 응답(키 없음)도 읽는다.
        let old = try decode(Topic.self, """
        {"id":"t","project_id":"p","title":"x","flight_no":1,"flight_code":"HJ001","status":"DEPARTED","archived":false,
         "agents":[],"default_recipient":null,"pending_count":0,"created_at":"t","updated_at":"t","last_message_at":null}
        """)
        #expect(old.origin == nil)
    }

    @Test("Topic.isCustomer: origin.kind가 customer일 때만 참(모르는 kind는 일반 주제)")
    func topicIsCustomer() {
        var topic = Topic(id: "t", projectID: "p", title: "x", flightNo: 1, flightCode: "HJ001", status: .departed, createdAt: "t", updatedAt: "t")
        #expect(!topic.isCustomer)
        topic.origin = TopicOrigin(kind: "customer", source: "instagram", hermesSessionID: "s")
        #expect(topic.isCustomer)
        topic.origin = TopicOrigin(kind: "future", source: "instagram", hermesSessionID: "s")
        #expect(!topic.isCustomer)
    }

    @Test("카드 디코드: 알려진 모양은 열거형으로, 모르는 키·type·kind·role·tone은 무시한다")
    func cardDecodingIgnoresUnknowns() throws {
        let card = try decode(CustomerCard.self, """
        {"cards":[
          {"type":"composed","future":1,"sections":[
            {"layout":"row","extra":true,"items":[
              {"kind":"badge","text":"승인 대기","tone":"warning","icon":"x"},
              {"kind":"text","role":"caption","text":"캡션"},
              {"kind":"image","url":"u"},
              {"kind":"text","role":"giant","tone":"neon","text":"모르는 역할"},
              {"kind":"text","role":"body"}
            ]},
            {"items":[{"kind":"divider"},{"kind":"text","role":"heading","tone":"accent","text":"제목"}]}
          ]},
          {"type":"chart","sections":[]}
        ],"next":["승인",7,"거절"],"markdown":"원문","unknown_top":[1]}
        """)
        #expect(card.next == ["승인", "거절"])
        #expect(card.markdown == "원문")
        #expect(card.cards.count == 2)
        guard case .composed(let sections) = card.cards[0] else { Issue.record("composed가 아니다"); return }
        #expect(sections.count == 2 && sections[0].isRow && !sections[1].isRow)
        #expect(sections[0].items == [
            .badge(text: "승인 대기", tone: .warning),
            .text(role: .caption, text: "캡션", tone: nil),
            .unknown,
            .text(role: nil, text: "모르는 역할", tone: nil),
            .unknown,
        ])
        #expect(sections[0].knownItems.count == 3)
        #expect(sections[1].items == [.divider, .text(role: .heading, text: "제목", tone: .accent)])
        #expect(card.cards[1] == .unknown && card.cards[1].sections.isEmpty)
        #expect(card.isDrawable)
    }

    @Test("그릴 수 없는 카드(composed 없음·알려진 항목 없음)는 isDrawable이 거짓이라 markdown 폴백을 쓴다")
    func undrawableCardFallsBackToMarkdown() throws {
        let onlyUnknownType = try decode(CustomerCard.self, #"{"cards":[{"type":"chart"}],"next":[],"markdown":"대체 글"}"#)
        #expect(!onlyUnknownType.isDrawable && onlyUnknownType.markdown == "대체 글")
        let onlyUnknownItems = try decode(CustomerCard.self, #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"image"}]}]}],"next":["의견"],"markdown":"m"}"#)
        #expect(!onlyUnknownItems.isDrawable && onlyUnknownItems.next == ["의견"])
        // 키가 없거나 깨져도 디코드는 깨지지 않는다.
        let empty = try decode(CustomerCard.self, "{}")
        #expect(empty == CustomerCard(cards: [], next: [], markdown: ""))
        #expect(!empty.isDrawable)
        let broken = try decode(CustomerCard.self, #"{"cards":"x","next":5,"markdown":9}"#)
        #expect(broken == CustomerCard(cards: [], next: [], markdown: ""))
    }

    @Test("Message.card: 객체가 아니면 nil로 읽어도 메시지는 text로 보인다")
    func brokenCardDoesNotBreakMessage() throws {
        let json = { (card: String) in """
        {"id":"m","topic_id":"t","seq":1,"author_kind":"agent","author_profile":"mira","delivery_id":null,"text":"대체 글",
         "state":"completed","recipients":null,"cleared":false,"error":null,"created_at":"t","completed_at":"t",
         "activities":[],"activities_truncated":false,"card":\(card)}
        """ }
        let broken = try decode(Message.self, json(#""문자열""#))
        #expect(broken.card == nil && broken.text == "대체 글")
        let nullCard = try decode(Message.self, json("null"))
        #expect(nullCard.card == nil)
        let ok = try decode(Message.self, json(#"{"cards":[{"type":"composed","sections":[]}],"next":["종결"],"markdown":"대체 글"}"#))
        #expect(ok.isCustomerCard && ok.card?.next == ["종결"])
    }

    @Test("읽지 못한 카드 예시: card는 null이고 text가 대체 문구다")
    func unreadableCardExample() throws {
        let example = try ExampleFiles.load("plugin", "messages-list-card-unreadable.json")
        let page = try JSONDecoder().decode(Page<Message>.self, from: JSONEncoder().encode(example.response))
        let message = try #require(page.items.first)
        #expect(message.card == nil && !message.isCustomerCard)
        #expect(message.text == "카드를 읽지 못했어요")
        #expect(message.authorKind == .agent && message.deliveryID == nil && message.state == .completed)
    }

    @Test("카드 예시: 4항목 구획을 열거형으로 읽고 text는 card.markdown과 같다")
    func cardExample() throws {
        let example = try ExampleFiles.load("plugin", "messages-list-card.json")
        let page = try JSONDecoder().decode(Page<Message>.self, from: JSONEncoder().encode(example.response))
        #expect(page.items.map(\.isCustomerCard) == [false, true, false, false, true])
        let card = try #require(page.items[1].card)
        #expect(card.next == ["승인", "거절", "의견", "종결"])
        #expect(page.items[1].text == card.markdown)
        #expect(card.isDrawable)
        let sections = card.cards[0].sections
        #expect(sections.count == 4 && sections[0].isRow)
        #expect(sections[0].items.first == .badge(text: "승인 대기", tone: .warning))
        #expect(sections[2].items.first == .divider)
        #expect(page.items[4].card?.next == [])
    }

    @Test("프로젝트·주제 예시: customer_channel·origin을 읽는다")
    func projectAndTopicExamples() throws {
        let project = try JSONDecoder().decode(
            Project.self, from: JSONEncoder().encode(try ExampleFiles.load("plugin", "projects-get-customer-channel.json").response))
        #expect(
            project.customerChannel
                == CustomerChannel(profile: "mira", sources: ["instagram", "naver_talk"], connectedAt: "2026-01-01T00:10:00Z"))
        let list = try JSONDecoder().decode(
            Page<Topic>.self, from: JSONEncoder().encode(try ExampleFiles.load("plugin", "topics-list-customer.json").response))
        #expect(list.items.count == 2 && list.items.allSatisfy(\.isCustomer))
        #expect(list.items.map { $0.origin?.sourceDisplayName } == ["톡톡", "인스타"])
        let normal = try JSONDecoder().decode(
            Project.self, from: JSONEncoder().encode(try ExampleFiles.load("plugin", "projects-get-ok.json").response))
        #expect(normal.customerChannel == nil)
    }

    @Test("health 예시: schema_version 4")
    func healthSchemaVersion() async throws {
        let example = try ExampleFiles.load("plugin", "health-ok.json")
        let server = MockServer()
        server.stub(example.mockOutcome())
        let client = PluginClient(credential: example.credential, transport: server.transport)
        #expect(try await client.health().schemaVersion == 4)
    }
}

@Suite("고객 채널 편의 API(D가 쓴다)")
struct CustomerConvenienceTests {
    @Test("lastCardNextButtons: 마지막 메시지가 카드이면 그 next, 아니면 빈 배열")
    func lastCardButtons() {
        let card1 = agentMessage("m1", seq: 1, card: sampleCard)
        #expect(Message.lastCardNextButtons(in: []) == [])
        #expect(Message.lastCardNextButtons(in: [card1]) == ["승인", "거절"])
        #expect(card1.isCustomerCard)
        // 카드 뒤에 사용자 글·직원 답이 생기면 꺼진다.
        let user = userMessage("m2", seq: 2)
        #expect(Message.lastCardNextButtons(in: [card1, user]) == [])
        #expect(Message.lastCardNextButtons(in: [card1, user, agentMessage("m3", seq: 3, imported: false)]) == [])
        // 새 카드가 마지막이면 새 카드의 버튼이다.
        let card2 = agentMessage("m4", seq: 4, card: CustomerCard(cards: sampleCard.cards, next: ["의견", "종결"], markdown: "x"))
        #expect(Message.lastCardNextButtons(in: [card1, user, card2]) == ["의견", "종결"])
        // next가 빈 카드가 마지막이면 버튼 없음.
        let silent = agentMessage("m5", seq: 5, card: CustomerCard(cards: sampleCard.cards, next: [], markdown: "x"))
        #expect(Message.lastCardNextButtons(in: [card2, silent]) == [])
        // 배열 순서와 무관하게 가장 큰 seq의 메시지로 본다.
        #expect(Message.lastCardNextButtons(in: [card2, card1]) == ["의견", "종결"])
        // 카드가 없는 글만 있으면 빈 배열.
        #expect(Message.lastCardNextButtons(in: [user]) == [])
    }

    @Test("예시 기준: 승인 대기 카드는 사용자 승인 뒤 버튼이 꺼지고, 마지막 카드(next 빈 배열)는 버튼이 없다")
    func lastCardButtonsOnExample() throws {
        let example = try ExampleFiles.load("plugin", "messages-list-card.json")
        let page = try JSONDecoder().decode(Page<Message>.self, from: JSONEncoder().encode(example.response))
        #expect(Message.lastCardNextButtons(in: page.items) == [])
        #expect(Message.lastCardNextButtons(in: Array(page.items.prefix(2))) == ["승인", "거절", "의견", "종결"])
        #expect(Message.lastCardNextButtons(in: Array(page.items.prefix(3))) == [])
    }
}

@Suite("고객 채널 이벤트·가져온 메시지 반영(10단계)")
struct CustomerEventTests {
    private func loader<T: Identifiable & Sendable>(_ items: [T]) async -> PageLoader<T> where T.ID: Sendable {
        let loader = PageLoader<T>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: items, page: PageInfo(limit: 10, before: nil, after: nil), counts: TopicCounts(all: 0, active: 0, done: 0))
        }
        await loader.loadInitial()
        return loader
    }

    private func event(_ file: String, name: String) throws -> HejoEvent {
        let example = try ExampleFiles.load("plugin", file)
        return try HejoEvent.decode(name: name, data: try JSONEncoder().encode(try #require(example.object["data"])))
    }

    @Test("카드 달린 message.created: 카드째로 끝에 들어가고 같은 id를 다시 받아도 중복되지 않는다")
    func cardMessageCreated() async throws {
        let existing = [userMessage("msg_example_41", seq: 1, text: "먼저")]
        let messages = await loader(existing)
        let created = try event("event-message-created-card.json", name: "message.created")
        await messages.apply(created, topicID: "topic_example_11")
        await messages.apply(created, topicID: "topic_example_11")
        let items = await messages.state.items
        #expect(items.map(\.id) == ["msg_example_41", "msg_example_42"])
        let imported = try #require(items.last)
        #expect(imported.isCustomerCard && imported.authorKind == .agent && imported.deliveryID == nil)
        #expect(imported.state == .completed && imported.completedAt == imported.createdAt)
        #expect(imported.text == imported.card?.markdown)
        #expect(Message.lastCardNextButtons(in: items) == ["승인", "거절", "의견", "종결"])
    }

    @Test("가져온 직원 메시지(delivery_id 없음, completed)는 delta·activity·completed 이벤트가 없어도 그대로 유지된다")
    func importedMessageIsStable() async throws {
        let card = agentMessage("m_card", seq: 1, card: sampleCard)
        let messages = await loader([card])
        // 같은 id의 다른 이벤트가 없는 메시지에 대한 무관한 이벤트는 건드리지 않는다.
        await messages.apply(
            .messageDelta(MessageDeltaData(topicID: "topic_c", messageID: "m_other", deliveryID: "dlv_1", authorProfile: "mira", index: 0, text: "x")),
            topicID: "topic_c")
        #expect(await messages.state.items == [card])
        // 새 가져온 글이 이어 붙으면 순서대로 쌓인다(seq 순서, 카드 아닌 글은 카드 버튼을 끈다).
        let plain = agentMessage("m_plain", seq: 2)
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_c", message: plain, deliveries: [])), topicID: "topic_c")
        let items = await messages.state.items
        #expect(items.map(\.id) == ["m_card", "m_plain"])
        #expect(Message.lastCardNextButtons(in: items) == [])
    }

    @Test("origin이 있는 topic.updated(created): 맨 위에 들어가고 origin이 보존되며 counts가 맞는다")
    func customerTopicUpdated() async throws {
        let topics = await loader([Topic]())
        let created = try event("event-topic-updated-customer.json", name: "topic.updated")
        await topics.apply(created, projectID: "proj_example_5")
        let state = await topics.state
        let topic = try #require(state.items.first)
        #expect(topic.isCustomer && topic.origin?.sourceDisplayName == "인스타")
        #expect(topic.origin?.hermesSessionID == "instagram_0000000000000000000000000000a001")
        #expect(state.counts == TopicCounts(all: 1, active: 0, done: 1))
        // 같은 주제의 이후 갱신(origin 유지)은 그 자리에서 바뀐다.
        var renamed = topic
        renamed.title = "고객 A님"
        await topics.apply(
            .topicUpdated(TopicUpdatedData(topic: renamed, previousStatus: .departed, reason: .renamed, takeoff: false)),
            projectID: "proj_example_5")
        let after = await topics.state.items
        #expect(after.count == 1 && after[0].title == "고객 A님" && after[0].isCustomer)
    }
}

@Suite("고객 채널 연결·해제 요청과 오류(10단계)", .serialized)
struct CustomerChannelClientTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private let base = "/api/plugins/hejo_app"

    @Test("connectCustomerChannel: PUT /projects/{id}/customer-channel, 본문 {profile, sources}(순서 유지), 응답의 Project")
    func connectRequestShape() async throws {
        let example = try ExampleFiles.load("plugin", "customer-channel-put-ok.json")
        let (plugin, server) = client(example.mockOutcome())
        let project = try await plugin.connectCustomerChannel(
            projectID: "proj_example_5", profile: "mira", sources: ["naver_talk", "instagram"])
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "PUT")
        #expect(request.path == "\(base)/projects/proj_example_5/customer-channel")
        #expect(request.bodyJSON == .object([
            "profile": .string("mira"), "sources": .array([.string("naver_talk"), .string("instagram")]),
        ]))
        #expect(project.customerChannel?.profile == "mira")
        #expect(project.customerChannel?.connectedAt == "2026-01-01T00:10:00Z")
    }

    @Test("connectCustomerChannel 재PUT(replay 예시): 중복 출처는 서버가 합치고 connected_at은 put-ok와 같다")
    func connectReplayKeepsConnectedAt() async throws {
        let ok = try ExampleFiles.load("plugin", "customer-channel-put-ok.json")
        let replay = try ExampleFiles.load("plugin", "customer-channel-put-replay.json")
        let (plugin, server) = client(replay.mockOutcome())
        let project = try await plugin.connectCustomerChannel(
            projectID: "proj_example_5", profile: "mira", sources: ["instagram", "naver_talk", "instagram"])
        let request = try #require(server.requests.first)
        #expect(request.bodyJSON == .object([
            "profile": .string("mira"),
            "sources": .array([.string("instagram"), .string("naver_talk"), .string("instagram")]),
        ]))
        let first = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(ok.response))
        #expect(project.customerChannel?.sources == ["instagram", "naver_talk"])
        #expect(project.customerChannel?.connectedAt == "2026-01-01T00:10:00Z")
        #expect(project.customerChannel == first.customerChannel)
    }

    @Test("disconnectCustomerChannel: DELETE, 본문 없음, customer_channel null인 Project")
    func disconnectRequestShape() async throws {
        let example = try ExampleFiles.load("plugin", "customer-channel-delete-ok.json")
        let (plugin, server) = client(example.mockOutcome())
        let project = try await plugin.disconnectCustomerChannel(projectID: "proj_example_5")
        let request = try #require(server.requests.first)
        #expect(request.method == "DELETE")
        #expect(request.path == "\(base)/projects/proj_example_5/customer-channel")
        #expect(request.bodyJSON == nil)
        #expect(project.customerChannel == nil)
    }

    @Test("프로젝트 id의 특수 문자는 경로 조각으로 인코딩된다")
    func pathIsEncoded() async throws {
        let example = try ExampleFiles.load("plugin", "customer-channel-delete-ok.json")
        let (plugin, server) = client(example.mockOutcome())
        _ = try await plugin.disconnectCustomerChannel(projectID: "a/b c")
        #expect(try #require(server.requests.first).url.absoluteString.contains("/projects/a%2Fb%20c/customer-channel"))
    }

    @Test("409 customer_channel_in_use → .conflict(.customerChannelInUse), details의 profile·project_id 보존, 재시도 없음")
    func inUseMapping() async throws {
        let example = try ExampleFiles.load("plugin", "customer-channel-put-in-use.json")
        let (plugin, server) = client(example.mockOutcome())
        do {
            _ = try await plugin.connectCustomerChannel(projectID: "proj_example_1", profile: "mira", sources: ["instagram"])
            Issue.record("성공하면 안 된다")
        } catch HejoError.conflict(.customerChannelInUse, let message) {
            #expect(message.code == "customer_channel_in_use")
            #expect(message.details["profile"] == .string("mira"))
            #expect(message.details["project_id"] == .string("proj_example_5"))
        }
        #expect(server.requests.count == 1)
    }

    @Test("오류 분류: 409 customer_channel_in_use는 other가 아니다, 다른 409는 그대로 other")
    func classification() {
        let inUse = HejoError.classify(
            status: 409, body: Data(#"{"error":{"code":"customer_channel_in_use","message":"m","details":{"profile":"p","project_id":"x"}}}"#.utf8))
        guard case .conflict(.customerChannelInUse, let m) = inUse else { Issue.record("customerChannelInUse가 아니다"); return }
        #expect(m.details["project_id"] == .string("x"))
        #expect(inUse.serverMessage == m)
        guard case .conflict(.other, _) = HejoError.classify(status: 409, body: Data(#"{"error":{"code":"future_conflict","message":"m"}}"#.utf8)) else {
            Issue.record("other가 아니다"); return
        }
    }

    @Test("기존 오류 매핑 재사용: 422 not_a_member · 400 invalid_value · 404 project_not_found")
    func reusedMappings() async throws {
        let (a, _) = client(try ExampleFiles.load("plugin", "customer-channel-put-not-a-member.json").mockOutcome())
        do {
            _ = try await a.connectCustomerChannel(projectID: "proj_example_5", profile: "nova", sources: ["instagram"])
            Issue.record("성공하면 안 된다")
        } catch HejoError.notAMember(let profiles, _) {
            #expect(profiles == ["nova"])
        }
        let (b, _) = client(try ExampleFiles.load("plugin", "customer-channel-put-invalid-source.json").mockOutcome())
        do {
            _ = try await b.connectCustomerChannel(projectID: "proj_example_5", profile: "mira", sources: ["kakao"])
            Issue.record("성공하면 안 된다")
        } catch HejoError.invalidValue(let message) {
            #expect(message.details["field"] == .string("sources"))
        }
        let (c, _) = client(try ExampleFiles.load("plugin", "customer-channel-put-project-not-found.json").mockOutcome())
        do {
            _ = try await c.connectCustomerChannel(projectID: "proj_missing", profile: "mira", sources: ["instagram"])
            Issue.record("성공하면 안 된다")
        } catch HejoError.notFound(.project, _) {
        }
    }

    @Test("카드 next 버튼 글자는 그대로 사용자 메시지로 보낸다(본문 {text}만)")
    func buttonSendsLabelVerbatim() async throws {
        let example = try ExampleFiles.load("plugin", "messages-send-customer-button.json")
        let (plugin, server) = client(example.mockOutcome())
        let result = try await plugin.sendMessage(topicID: "topic_example_11", text: "승인")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "\(base)/topics/topic_example_11/messages")
        #expect(request.bodyJSON == .object(["text": .string("승인")]))
        #expect(result.recipientRule == .lastResponder)
        #expect(result.message.text == "승인")
    }
}

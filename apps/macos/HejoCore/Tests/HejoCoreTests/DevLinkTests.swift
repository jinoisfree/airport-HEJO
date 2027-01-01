// 헤드 주제와 짝인 개발 작업(`Topic.dev_link`): 디코드, 예전 앱·서버 호환, '내 답 필요 N'(인계서 8절 AC-10·17·18·24).
import Foundation
import Testing
@testable import HejoCore

@Suite("개발 작업 연결(dev_link)")
struct DevLinkTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }

    /// 필수 필드만 있는 `dev_link` 객체에 `extra`를 더한 JSON.
    private func linkJSON(_ extra: String = "") -> String {
        #"{"job_id":"job_1","topic_id":"topic_dev","flight":"HJ012","title":"개발","lead":"devlead"\#(extra)}"#
    }

    /// `devLink`는 `dev_link` 값의 JSON 글자. `nil`이면 키가 없다(예전 서버).
    private func topicJSON(devLink: String?) -> String {
        """
        {"id":"topic_1","project_id":"proj_1","title":"주제","flight_no":7,"flight_code":"HJ007","status":"DEPARTED",
         "archived":false,"agents":["default"],"default_recipient":null,"pending_count":0,
         "created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","last_message_at":null,
         "origin":null\(devLink.map { ",\"dev_link\":" + $0 } ?? "")}
        """
    }

    private func link(_ attention: DevAttention?) -> DevLink {
        DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead", attention: attention)
    }

    private func topic(
        _ id: String = "topic_a", status: TopicStatus = .departed, archived: Bool = false, pendingCount: Int = 0,
        createdAt: String = "2026-01-01T00:00:00Z", devLink: DevLink? = nil
    ) -> Topic {
        Topic(id: id, projectID: "proj_1", title: id, flightNo: 1, flightCode: "HJ001", status: status, archived: archived,
              pendingCount: pendingCount, createdAt: createdAt, updatedAt: "2026-01-03T00:00:00Z", devLink: devLink)
    }

    private func updated(_ topic: Topic) -> HejoEvent {
        .topicUpdated(TopicUpdatedData(topic: topic, previousStatus: topic.status, reason: .status, takeoff: false))
    }

    // MARK: - 디코드

    @Test("AC-10 아는 stage·status·attention 값을 그대로 읽는다")
    func knownValues() throws {
        for (raw, stage) in [("intake", DevStage.intake), ("plan", .plan), ("build", .build), ("review", .review),
                             ("push", .push), ("landed", .landed)] {
            #expect(try decode(DevLink.self, linkJSON(#","stage":"\#(raw)""#)).stage == stage)
        }
        for (raw, status) in [("boarding", DevStatus.boarding), ("paging", .paging), ("departed", .departed), ("delayed", .delayed)] {
            #expect(try decode(DevLink.self, linkJSON(#","status":"\#(raw)""#)).status == status)
        }
        for (raw, attention) in [("start", DevAttention.start), ("question", .question), ("review", .review), ("push", .push)] {
            #expect(try decode(DevLink.self, linkJSON(#","attention":"\#(raw)""#)).attention == attention)
        }
        #expect(DevStage.allCases == [.intake, .plan, .build, .review, .push, .landed])
    }

    @Test("AC-10 모르는 값은 intake·boarding·other, 없거나 null인 값은 intake·boarding·nil로 읽는다")
    func unknownAndMissingValues() throws {
        #expect(try decode(DevLink.self, linkJSON()).reportedStage == nil)
        #expect(try decode(DevLink.self, linkJSON(#","stage":"future""#)).reportedStage == nil)
        #expect(try decode(DevLink.self, linkJSON(#","stage":"intake""#)).reportedStage == .intake)
        let unknown = try decode(DevLink.self, linkJSON(#","attention":"future","stage":"future","status":"future","hold":null"#))
        #expect(unknown.attention == .other && unknown.stage == .intake && unknown.status == .boarding)
        // 모르는 결정 대기도 다시 내보내고 읽으면 결정 대기로 남는다.
        #expect(try decode(DevLink.self, encodedJSON(unknown)) == unknown)

        let defaults = DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead")
        #expect(defaults.attention == nil && defaults.hold == nil && defaults.stage == .intake && defaults.status == .boarding)
        #expect(try decode(DevLink.self, linkJSON()) == defaults)
        #expect(try decode(DevLink.self, linkJSON(#","attention":null,"stage":null,"status":null,"hold":null"#)) == defaults)
    }

    @Test("AC-24 hold는 코드 글자 그대로 읽고(모르는 코드 포함), 없거나 null이면 nil이다")
    func holdCodes() throws {
        for code in ["base_dirty", "base_diverged", "base_busy", "base_branch", "base_unreachable", "base_failed", "not_ready", "order_failed", "future"] {
            let held = try decode(Topic.self, topicJSON(devLink: linkJSON(#","status":"delayed","hold":"\#(code)""#)))
            #expect(held.devLink?.hold == code && held.devLink?.status == .delayed)
            #expect(held.devLink?.attention == nil)
        }
        #expect(try decode(DevLink.self, linkJSON(#","hold":null"#)).hold == nil)
        #expect(try decode(DevLink.self, linkJSON()).hold == nil)
    }

    @Test("dev_link 객체를 읽지 못해도 주제 읽기는 성공하고 devLink는 nil이다")
    func brokenLinkDoesNotFailTopic() throws {
        let broken = [
            "null", "{}", "[]", "3", #""job_1""#,
            #"{"job_id":"job_1","topic_id":"topic_dev","flight":"HJ012","title":"개발"}"#,  // lead 없음
            #"{"job_id":1,"topic_id":"topic_dev","flight":"HJ012","title":"개발","lead":"devlead"}"#,
            linkJSON(#","attention":1"#), linkJSON(#","hold":{}"#), linkJSON(#","stage":1"#),
        ]
        for json in broken {
            let topic = try decode(Topic.self, topicJSON(devLink: json))
            #expect(topic.id == "topic_1" && topic.devLink == nil, "\(json)")
        }
        #expect(try decode(Topic.self, topicJSON(devLink: linkJSON())).devLink != nil)
    }

    // MARK: - 계약 예시

    @Test("계약 예시 topics-get-dev·event-topic-updated-dev의 dev_link를 읽는다")
    func contractExamples() throws {
        let fromGet = try decode(Topic.self, ExampleFiles.load("plugin", "topics-get-dev.json").response)
        let data = try #require(try ExampleFiles.load("plugin", "event-topic-updated-dev.json").object["data"])
        let fromEvent = try decode(TopicUpdatedData.self, data).topic
        for topic in [fromGet, fromEvent] {
            let link = try #require(topic.devLink)
            #expect(link.attention == .start && link.stage == .plan && link.status == .paging && link.hold == nil)
            #expect(!link.jobID.isEmpty && !link.title.isEmpty && !link.lead.isEmpty && link.flight.hasPrefix("HJ"))
            #expect(link.topicID != topic.id, "팀장 대화 주제는 헤드 주제와 다르다")
            #expect(topic.boardStatus == .paging)
        }
        #expect(try decode(Topic.self, ExampleFiles.load("plugin", "topics-get-ok.json").response).devLink == nil)
    }

    @Test("T-2.1c done을 읽고 다시 내보내며, 진행 순서 여섯 칸에는 끼지 않고, 모르는 값은 intake다")
    func doneStage() throws {
        let done = try decode(DevLink.self, linkJSON(#","stage":"done","status":"departed""#))
        #expect(done.stage == .done && done.status == .departed)
        #expect(try encodedJSON(done)["stage"] == .string("done"))
        #expect(!DevStage.allCases.contains(.done) && DevStage.allCases.count == 6)
        #expect(try decode(DevLink.self, linkJSON(#","stage":"finished""#)).stage == .intake)
    }

    @Test("T-2.1c 계약 예시 event-topic-updated-dev-done: done·departed로 읽고 끝난 주제로 보이며, 예전 앱 모양으로도 읽힌다")
    func doneContractExample() throws {
        let data = try #require(try ExampleFiles.load("plugin", "event-topic-updated-dev-done.json").object["data"])
        let topic = try decode(TopicUpdatedData.self, data).topic
        let link = try #require(topic.devLink)
        #expect(link.stage == .done && link.status == .departed && link.attention == nil && link.hold == nil)
        #expect(topic.boardStatus == .departed)
        #expect(TopicFilter.done.includes(topic) && !TopicFilter.active.includes(topic))
        #expect(try decode(LegacyTopicUpdated.self, data).topic.id == topic.id)
    }

    // MARK: - 호환

    @Test("AC-17 예전 앱(aa6b9d9)의 Topic 모양으로 dev_link가 든 새 응답을 읽어도 실패하지 않는다")
    func legacyTopicReadsNewResponses() throws {
        let response = try ExampleFiles.load("plugin", "topics-get-dev.json").response
        guard case .object? = response["dev_link"] else { Issue.record("예시에 dev_link 객체가 없다"); return }
        let topic = try decode(LegacyTopic.self, response)
        #expect(topic.id == response["id"]?.stringValue && topic.status == .departed)

        let data = try #require(try ExampleFiles.load("plugin", "event-topic-updated-dev.json").object["data"])
        #expect(try decode(LegacyTopicUpdated.self, data).topic.id == topic.id)

        for name in ["topics-list-ok.json", "topics-list-customer.json"] {
            let page = try decode(LegacyPage<LegacyTopic>.self, ExampleFiles.load("plugin", name).response)
            #expect(!page.items.isEmpty, "\(name)")
        }
    }

    @Test("AC-17 예전 앱(aa6b9d9)의 Message 모양으로 지금의 메시지 예시를 읽어도 실패하지 않는다")
    func legacyMessageReadsNewResponses() throws {
        var checked = 0
        for name in try ExampleFiles.fileNames(in: "plugin") where name.hasPrefix("messages-list-") {
            let example = try ExampleFiles.load("plugin", name)
            guard example.isSuccess else { continue }
            #expect(!(try decode(LegacyPage<LegacyMessage>.self, example.response)).items.isEmpty, "\(name)")
            checked += 1
        }
        #expect(checked >= 6)
    }

    @Test("AC-17 dev_link 키가 없는 예전 서버 응답은 devLink == nil이고 다시 내보내면 null이다")
    func topicFromOldServer() throws {
        let topic = try decode(Topic.self, topicJSON(devLink: nil))
        #expect(topic.devLink == nil && topic.boardStatus == .departed)
        #expect(try encodedJSON(topic)["dev_link"] == .null)
    }

    // MARK: - 내 답 필요

    @Test("AC-18 개발 결정 대기 주제를 순서 자리에 하나만 넣고, attention이 사라지면 뺀다")
    func boardAddsAndRemovesDevWaits() {
        var board = PendingBoard()
        board.apply(updated(topic("topic_b", createdAt: "2026-01-02T00:00:00Z", devLink: link(.push))))
        let waiting = updated(topic("topic_a", devLink: link(.start)))
        board.apply(waiting)
        board.apply(waiting)
        #expect(board.topicIDsNeedingAnswer == ["topic_a", "topic_b"])

        // 결정의 종류가 바뀌어도(모르는 값 포함) 그대로 하나다.
        for attention in [DevAttention.question, .review, .push, .other] {
            board.apply(updated(topic("topic_a", devLink: link(attention))))
            #expect(board.topicIDsNeedingAnswer == ["topic_a", "topic_b"], "\(attention)")
        }

        // 결정이 끝나거나(짝은 남음) 짝이 풀리면 빠진다.
        board.apply(updated(topic("topic_a", devLink: link(nil))))
        #expect(board.topicIDsNeedingAnswer == ["topic_b"])
        board.apply(updated(topic("topic_b", createdAt: "2026-01-02T00:00:00Z")))
        #expect(board.needsAnswerCount == 0)
    }

    @Test("AC-18 같은 주제에 허락 대기·고객 카드 대기가 겹쳐도 한 번만 센다")
    func overlappingWaitsCountOnce() {
        var board = PendingBoard(items: [.approval(ApprovalPending(
            id: "pnd_1", projectID: "proj_1", topicID: "topic_a", flightCode: "HJ001", profile: "atlas", deliveryID: "dlv_1",
            command: "ls", description: "x", createdAt: "2026-01-01T00:05:00Z"))])
        board.apply(updated(topic(status: .holding, pendingCount: 1, devLink: link(.review))))
        #expect(board.cardTopics.count == 1)
        #expect(board.topicIDsNeedingAnswer == ["topic_a"] && board.needsAnswerCount == 1)

        // 허락이 끝나도 개발 결정이 남아 있으면 계속 센다.
        board.remove(pendingID: "pnd_1")
        #expect(board.topicIDsNeedingAnswer == ["topic_a"])

        // 개발 결정이 끝나도 고객 카드 대기(HOLDING, 대기 0)면 남고, 그것도 끝나면 빠진다.
        board.apply(updated(topic(status: .holding, devLink: link(nil))))
        #expect(board.topicIDsNeedingAnswer == ["topic_a"])
        board.apply(updated(topic(status: .departed, devLink: link(nil))))
        #expect(board.needsAnswerCount == 0)
    }

    @Test("AC-18 보관된 주제는 개발 결정 대기여도 넣지 않고, 있었으면 뺀다")
    func archivedTopicIsNotCounted() {
        var board = PendingBoard()
        let archived = updated(topic(archived: true, devLink: link(.start)))
        board.apply(archived)
        #expect(board.cardTopics.isEmpty)
        board.apply(updated(topic(devLink: link(.start))))
        #expect(board.cardTopics.count == 1)
        board.apply(archived)
        #expect(board.cardTopics.isEmpty)
    }

    @Test("AC-18 boardStatus: 개발 결정 대기는 PAGING, 결정 대기 없이 진행 중이면 내 답 필요 말고는 BOARDING, 짝이 없거나 보관됐으면 status 그대로")
    func boardStatus() {
        for status in TopicStatus.allCases {
            #expect(topic(status: status, devLink: link(.start)).boardStatus == .paging)
            #expect(topic(status: status, devLink: link(.other)).boardStatus == .paging)
            let running: TopicStatus = [.holding, .paging].contains(status) ? status : .boarding
            #expect(topic(status: status, devLink: link(nil)).boardStatus == running)
            #expect(topic(status: status).boardStatus == status)
            #expect(topic(status: status, archived: true, devLink: link(.start)).boardStatus == status)
        }
    }

    // MARK: - 목록 필터

    @Test("AC-28 필터 판정: 반영 전인 짝이 있으면 ACTIVE, 반영됐거나 짝이 없으면 주제 자신의 status를 따른다")
    func filterIncludesTopic() {
        // (주제 status, 짝의 status(nil이면 짝 없음), 드는 필터)
        let table: [(TopicStatus, DevStatus?, [TopicFilter])] = [
            (.boarding, nil, [.all, .active]),
            (.boarding, .boarding, [.all, .active]),
            (.boarding, .paging, [.all, .active]),
            (.boarding, .delayed, [.all, .active]),
            (.boarding, .departed, [.all, .active]),
            (.departed, nil, [.all, .done]),
            (.departed, .boarding, [.all, .active]),
            (.departed, .paging, [.all, .active]),
            (.departed, .delayed, [.all, .active]),
            (.departed, .departed, [.all, .done]),
        ]
        for (status, dev, expected) in table {
            let paired = topic(status: status, devLink: dev.map {
                DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead", status: $0)
            })
            #expect(TopicFilter.allCases.filter { $0.includes(paired) } == expected, "\(status), 짝 \(String(describing: dev))")
        }
    }

    @Test("AC-28 짝이 없는 주제의 판정은 status만 보는 판정과 같다")
    func filterWithoutLinkFollowsStatus() {
        for status in TopicStatus.allCases {
            for filter in TopicFilter.allCases {
                #expect(filter.includes(topic(status: status)) == filter.includes(status), "\(filter), \(status)")
            }
        }
    }
}

// MARK: - 예전 앱의 모델(aa6b9d9의 `Topic`·`Message`와 같은 필드, 같은 필수·선택 구분)

private struct LegacyPage<Item: Decodable>: Decodable {
    let items: [Item]
    let page: PageInfo
    let counts: TopicCounts?
}

private struct LegacyTopicUpdated: Decodable {
    let topic: LegacyTopic
    let previousStatus: TopicStatus?
    let reason: TopicUpdateReason
    let takeoff: Bool

    enum CodingKeys: String, CodingKey {
        case topic, reason, takeoff
        case previousStatus = "previous_status"
    }
}

private struct LegacyTopic: Decodable {
    let id: String
    let projectID: String
    let title: String
    let flightNo: Int
    let flightCode: String
    let status: TopicStatus
    let archived: Bool
    let agents: [String]
    let defaultRecipient: DefaultRecipient?
    let pendingCount: Int
    let createdAt: String
    let updatedAt: String
    let lastMessageAt: String?
    let origin: TopicOrigin?

    enum CodingKeys: String, CodingKey {
        case id, title, status, archived, agents, origin
        case projectID = "project_id"
        case flightNo = "flight_no"
        case flightCode = "flight_code"
        case defaultRecipient = "default_recipient"
        case pendingCount = "pending_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastMessageAt = "last_message_at"
    }
}

private struct LegacyMessage: Decodable {
    let id: String
    let topicID: String
    let seq: Int
    let authorKind: AuthorKind
    let authorProfile: String?
    let deliveryID: String?
    let text: String
    let state: MessageState
    let recipients: [String]?
    let cleared: Bool
    let error: ItemError?
    let createdAt: String
    let completedAt: String?
    let activities: [Activity]?
    let activitiesTruncated: Bool?
    let card: LenientCard?
    let attachments: [HejoCore.Attachment]?
    let route: MessageRoute?
    let delegations: [DelegationLink]?
    let rating: AnswerRating?

    /// 예전 앱도 카드는 관대하게 읽었다(읽지 못하면 `nil`).
    struct LenientCard: Decodable {
        let value: CustomerCard?
        init(from decoder: Decoder) throws { value = try? CustomerCard(from: decoder) }
    }

    enum CodingKeys: String, CodingKey {
        case id, seq, text, state, recipients, cleared, error, activities, card, attachments, route, delegations, rating
        case topicID = "topic_id"
        case authorKind = "author_kind"
        case authorProfile = "author_profile"
        case deliveryID = "delivery_id"
        case createdAt = "created_at"
        case completedAt = "completed_at"
        case activitiesTruncated = "activities_truncated"
    }
}

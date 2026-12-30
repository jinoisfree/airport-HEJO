import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 5절(모델 모양, null 보존, 모르는 키 무시), 8절(상태 우선순위), 11절(이벤트 반영), 6절('내 답 필요 N').

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func topic(_ id: String, _ no: Int, _ status: TopicStatus, project: String = "proj_1", archived: Bool = false) -> Topic {
    Topic(
        id: id, projectID: project, title: "t\(no)", flightNo: no, flightCode: FlightNumber(number: no)?.fullCode ?? "",
        status: status, archived: archived, createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
}

private func message(_ id: String, seq: Int, text: String = "", state: MessageState = .streaming) -> Message {
    Message(
        id: id, topicID: "topic_1", seq: seq, authorKind: .agent, authorProfile: "atlas", deliveryID: "dlv_1",
        text: text, state: state, createdAt: "2026-01-01T00:00:00Z")
}

@Suite("모델과 상태 규칙")
struct ModelTests {
    @Test("프로젝트 요약 상태: HOLDING > PAGING > DELAYED > BOARDING > DEPARTED, 주제가 없으면 OPEN(계약 8절)")
    func projectStatusPriority() {
        #expect(ProjectStatus.summarize([]) == .open)
        #expect(ProjectStatus.summarize([.departed]) == .departed)
        #expect(ProjectStatus.summarize([.departed, .boarding]) == .boarding)
        #expect(ProjectStatus.summarize([.boarding, .delayed, .departed]) == .delayed)
        #expect(ProjectStatus.summarize([.delayed, .paging, .boarding]) == .paging)
        #expect(ProjectStatus.summarize([.paging, .holding, .delayed, .departed]) == .holding)
    }

    @Test("주제 필터·'내 답 필요' 상태 판정")
    func topicFilterAndAnswerNeeded() {
        #expect(TopicStatus.allCases.filter { TopicFilter.active.includes($0) } == [.holding, .paging, .boarding, .delayed])
        #expect(TopicStatus.allCases.filter { TopicFilter.done.includes($0) } == [.departed])
        #expect(TopicStatus.allCases.allSatisfy { TopicFilter.all.includes($0) })
        #expect(TopicStatus.allCases.filter(\.needsUserAnswer) == [.holding, .paging])
    }

    @Test("상태 단어는 시안 v23과 같은 대문자 문자열이다")
    func statusWords() {
        #expect(TopicStatus.allCases.map(\.rawValue) == ["HOLDING", "PAGING", "BOARDING", "DEPARTED", "DELAYED"])
        #expect(MemberStatus.allCases.map(\.rawValue) == ["HOLDING", "PAGING", "BOARDING", "DELAYED", "STANDBY"])
        #expect(ProjectStatus.allCases.map(\.rawValue).contains("OPEN"))
        #expect(ReasoningLevel.allCases.map(\.rawValue) == ["Low", "Medium", "High", "Max"])
        #expect(PermissionMode.allCases.map(\.rawValue) == ["Ask", "Accept edits", "Plan", "Bypass"])
    }

    @Test("모르는 키는 무시하고, null은 키를 지우지 않고 다시 내보낸다")
    func unknownKeysIgnoredAndNullsPreserved() throws {
        let json = """
        {"id":"msg_1","topic_id":"topic_1","seq":1,"author_kind":"user","author_profile":null,"delivery_id":null,
         "text":"안녕","state":"completed","recipients":["mira"],"cleared":false,"error":null,
         "created_at":"2026-01-01T00:00:00Z","completed_at":null,"future_field":{"x":1}}
        """
        let message = try decode(Message.self, json)
        #expect(message.recipients == ["mira"] && message.authorProfile == nil)
        let encoded = try encodedJSON(message)
        guard case .object(let object) = encoded else { Issue.record("객체가 아니다"); return }
        #expect(object["future_field"] == nil)
        #expect(object["author_profile"] == .null && object["delivery_id"] == .null && object["completed_at"] == .null && object["error"] == .null)
        // 6단계: 원래 13개 키 + activities·activities_truncated, 10단계: card(입력에 없어도 항상 나간다, 없으면 null).
        #expect(object.count == 16)
        #expect(object["card"] == .null)
        #expect(object["activities"] == .array([]) && object["activities_truncated"] == .bool(false))
    }

    @Test("직원의 reply_count: 키가 없거나 null이면 0이고, 다시 내보낼 때는 늘 싣는다", arguments: [
        ("", 0), (#","reply_count":null"#, 0), (#","reply_count":0"#, 0), (#","reply_count":12"#, 12),
    ])
    func memberReplyCount(_ field: String, _ expected: Int) throws {
        let json = #"{"profile":"mira","display_name":"미라","role":null,"status":"STANDBY","joined_at":"2026-01-01T00:00:00Z""# + field + "}"
        let member = try decode(Member.self, json)
        #expect(member == Member(profile: "mira", displayName: "미라", status: .standby, joinedAt: "2026-01-01T00:00:00Z", replyCount: expected))
        #expect(try encodedJSON(member)["reply_count"] == .number(Double(expected)))
    }

    @Test("허락·질문 대기는 kind로 갈라 읽고 서로의 키를 섞지 않는다")
    func pendingKinds() throws {
        let approval = try decode(Pending.self, """
        {"id":"pnd_1","kind":"approval","state":"pending","project_id":"p","topic_id":"t","flight_code":"HJ001","profile":"atlas",
         "delivery_id":"d","tool_name":null,"command":"ls","description":"x","pattern_key":null,
         "choices":["allow_once","allow_always_topic","deny"],"created_at":"2026-01-01T00:00:00Z"}
        """)
        guard case .approval(let a) = approval else { Issue.record("approval이어야 한다"); return }
        #expect(a.choices == [.allowOnce, .allowAlwaysTopic, .deny] && a.toolName == nil)
        #expect(approval.kind == .approval && approval.topicID == "t")
        #expect(throws: DecodingError.self) { try decode(Pending.self, "{\"kind\":\"other\"}") }
    }

    @Test("대기 응답은 종류에 맞는 키만 낸다(허락은 choice, 질문은 answers)")
    func pendingResolutionKeys() throws {
        let approval = PendingResolution(id: "p", kind: .approval, choice: .deny, resolvedBy: .user, resolvedAt: "2026-01-01T00:00:00Z")
        let question = PendingResolution(id: "q", kind: .question, answers: ["q1": nil, "q2": "예"], resolvedBy: .timeout, resolvedAt: "2026-01-01T00:00:00Z")
        guard case .object(let a) = try encodedJSON(approval), case .object(let q) = try encodedJSON(question) else { return }
        #expect(a["answers"] == nil && a["choice"] == .string("deny"))
        #expect(q["choice"] == nil && q["answers"] == .object(["q1": .null, "q2": .string("예")]))
    }

    @Test("허락 응답 값: allow_once·allow_always_topic은 CLEARED 대상, deny는 아님")
    func approvalChoiceSemantics() {
        #expect(ApprovalChoice.allowOnce.isAllowance && ApprovalChoice.allowAlwaysTopic.isAllowance)
        #expect(!ApprovalChoice.deny.isAllowance)
    }

    @Test("설정 갱신 본문은 값을 준 항목만 싣는다(부분 저장)")
    func settingsUpdateIsPartial() throws {
        #expect(try encodedJSON(SettingsUpdate(permission: .acceptEdits)) == .object(["permission": .string("Accept edits")]))
        #expect(try encodedJSON(SettingsUpdate()) == .object([:]))
        #expect(try encodedJSON(SettingsUpdate(model: ModelRef(provider: "p", id: "m"), reasoning: .low))
            == .object(["model": .object(["provider": .string("p"), "id": .string("m")]), "reasoning": .string("Low")]))
    }

    @Test("명시적 null은 되돌림이다: clear 항목은 null로 보내고, 보내지 않는 항목과 구별된다(계약 6절, S6)")
    func settingsUpdateExplicitNullResets() throws {
        #expect(try encodedJSON(SettingsUpdate(clearModel: true)) == .object(["model": .null]))
        #expect(try encodedJSON(SettingsUpdate(clearModel: true, clearReasoning: true))
            == .object(["model": .null, "reasoning": .null]))
        // clear가 값보다 우선하고, 다른 항목은 그대로 실린다.
        #expect(try encodedJSON(SettingsUpdate(reasoning: .high, permission: .ask, clearReasoning: true))
            == .object(["reasoning": .null, "permission": .string("Ask")]))
    }

    @Test("컨텍스트는 모르면 null이고 오류가 아니다(used/limit null 허용)")
    func contextAllowsNulls() throws {
        let context = try decode(AgentContext.self, """
        {"topic_id":"t","profile":"mira","used":null,"limit":null,"percent":null,"estimated":null,"source":null,"updated_at":null}
        """)
        #expect(context.used == nil && context.limit == nil && context.source == nil)
        let known = try decode(AgentContext.self, "{\"topic_id\":\"t\",\"profile\":\"a\",\"used\":10,\"limit\":100,\"percent\":10,\"estimated\":false,\"source\":\"model_info\",\"updated_at\":\"2026-01-01T00:00:00Z\"}")
        #expect(known.source == .modelInfo && known.used == 10)
    }

    @Test("타임스탬프는 UTC ISO-8601을 Date로 바꾼다")
    func timestampParsing() {
        #expect(Timestamp.date(from: "2026-01-01T00:00:00Z") == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(Timestamp.date(from: "not a date") == nil)
    }

    @Test("한 번 만든 해석기를 여러 스레드가 함께 써도 새로 만든 해석기와 결과가 같다")
    func timestampParsersAreSharedSafely() async {
        func fresh(_ text: String) -> Date? {
            for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = options
                if let date = formatter.date(from: text) { return date }
            }
            return nil
        }
        // 소수 초, 시간대, 윤일, 넘치는 값, 빠진 부분, 앞뒤 군더더기를 섞는다.
        let texts = [
            "2026-01-01T00:00:00Z", "2026-01-01T00:00:00.5Z", "2026-01-01T00:00:00.123Z", "2026-01-01T00:00:00.123456Z",
            "2026-01-01T09:00:00+09:00", "2026-01-01T09:00:00.250+09:00", "2025-12-31T19:00:00-05:00", "2024-02-29T23:59:59Z",
            "2026-02-29T00:00:00Z", "2026-13-01T00:00:00Z", "2026-01-01T24:00:00Z", "2026-01-01T00:00:60Z", "2026-01-01T00:00:00",
            "2026-01-01 00:00:00Z", "2026-01-01", "1969-12-31T23:59:59Z", " 2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z ", "", "not a date",
        ]
        let expected = texts.map(fresh)
        #expect(expected[0] == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(expected[4] == expected[0])
        let mismatches = await withTaskGroup(of: [String].self) { group in
            for worker in 0..<8 {
                group.addTask {
                    (0..<200).compactMap { round in
                        let index = (round + worker * 7) % texts.count
                        return Timestamp.date(from: texts[index]) == expected[index] ? nil : texts[index]
                    }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
        #expect(mismatches.isEmpty)
    }
}

@Suite("대기 집계(내 답 필요 N)")
struct PendingBoardTests {
    private func approval(_ id: String, topic: String) -> Pending {
        .approval(ApprovalPending(id: id, projectID: "p", topicID: topic, flightCode: "HJ001", profile: "atlas", deliveryID: "d", command: "ls", description: "x", createdAt: "2026-01-01T00:00:00Z"))
    }
    private func question(_ id: String, topic: String) -> Pending {
        .question(QuestionPending(id: id, projectID: "p", topicID: topic, flightCode: "HJ002", profile: "nova", deliveryID: "d", questions: [PendingQuestion(qid: "q1", question: "?")], createdAt: "2026-01-01T00:00:00Z"))
    }

    @Test("N은 서로 다른 주제 수이고 이동 순서는 대기 목록(오래된 것부터)의 순서다")
    func countsDistinctTopicsInListOrder() {
        let board = PendingBoard(items: [
            approval("a1", topic: "t3"), question("q1", topic: "t1"), approval("a2", topic: "t3"), approval("a3", topic: "t2"),
        ])
        #expect(board.count == 4)
        #expect(board.needsAnswerCount == 3)
        #expect(board.topicIDsNeedingAnswer == ["t3", "t1", "t2"])
        #expect(board.approvalCount == 3 && board.questionCount == 1)
        #expect(board.items(forTopic: "t3").map(\.id) == ["a1", "a2"])
    }

    @Test("요청 이벤트로 늘고 해결 이벤트로 줄며, 같은 id는 두 번 세지 않는다")
    func eventsAddAndRemove() throws {
        var board = PendingBoard()
        let requested = try HejoEvent.decode(name: "approval.requested", data: try ExampleFiles.data("plugin", "event-approval-requested.json").eventData())
        board.apply(requested)
        board.apply(requested)
        #expect(board.count == 1 && board.needsAnswerCount == 1)
        let question = try HejoEvent.decode(name: "question.requested", data: try ExampleFiles.data("plugin", "event-question-requested.json").eventData())
        board.apply(question)
        #expect(board.topicIDsNeedingAnswer == ["topic_example_1", "topic_example_3"])
        board.apply(try HejoEvent.decode(name: "approval.resolved", data: try ExampleFiles.data("plugin", "event-approval-resolved.json").eventData()))
        #expect(board.topicIDsNeedingAnswer == ["topic_example_3"])
        board.apply(try HejoEvent.decode(name: "question.resolved", data: try ExampleFiles.data("plugin", "event-question-resolved.json").eventData()))
        #expect(board.count == 0 && board.needsAnswerCount == 0)
    }

    @Test("GET /pending 응답에서 만든다(예시 pending-list-ok)")
    func fromPendingList() throws {
        let example = try ExampleFiles.load("plugin", "pending-list-ok.json")
        let list = try JSONDecoder().decode(PendingList.self, from: JSONEncoder().encode(example.response))
        let board = PendingBoard(list: list)
        // hejo-v1-4: 예시에 고객 카드 대기 주제(card_topics) 1개가 더해져 대기 항목의 주제 둘 다음에 온다.
        #expect(board.needsAnswerCount == 3 && !board.truncated)
        #expect(board.topicIDsNeedingAnswer == ["topic_example_1", "topic_example_3", "topic_example_11"])
    }

    private func delegated(_ item: Pending, from topicID: String) -> Pending {
        let origin = PendingOrigin(topicID: topicID, projectID: "p_head", messageID: "m")
        switch item {
        case .approval(var pending): pending.origin = origin; return .approval(pending)
        case .question(var pending): pending.origin = origin; return .question(pending)
        }
    }

    @Test("헤드가 넘긴 일의 대기는 직원 주제가 아니라 원래 주제 하나로 세고, 순서는 처음 나온 자리다")
    func delegatedPendingCountsOnceAtOrigin() {
        let board = PendingBoard(
            items: [
                approval("a1", topic: "t1"), delegated(approval("a2", topic: "t2"), from: "head"),
                delegated(question("q1", topic: "t3"), from: "head"), question("q2", topic: "head"),
            ],
            cardTopics: [
                CardTopic(projectID: "p", topicID: "head", createdAt: "2026-01-01T00:00:00Z"),
                CardTopic(projectID: "p", topicID: "t9", createdAt: "2026-01-02T00:00:00Z"),
            ])
        #expect(board.topicIDsNeedingAnswer == ["t1", "head", "t9"])
        #expect(board.needsAnswerCount == 3 && board.count == 4)
        // 카드는 직원 주제와 원래 주제 두 곳에서 모두 보인다.
        #expect(board.items(forTopic: "t2").map(\.id) == ["a2"])
        #expect(board.items(forTopic: "head").map(\.id) == ["a2", "q1", "q2"])
    }

    @Test("직원 주제에 직접 생긴 대기가 함께 있으면 두 주제를 따로 센다")
    func directAndDelegatedPendingCountSeparately() {
        let board = PendingBoard(items: [delegated(approval("a1", topic: "t1"), from: "head"), approval("a2", topic: "t1")])
        #expect(board.topicIDsNeedingAnswer == ["head", "t1"])
    }

    @Test("projectID(forTopic:)는 직원 주제와 원래 주제를 모두 찾고, 없는 주제는 nil이다")
    func projectOfAgentAndOriginTopics() {
        let board = PendingBoard(
            items: [delegated(approval("a1", topic: "t1"), from: "head")],
            cardTopics: [CardTopic(projectID: "p_card", topicID: "t9", createdAt: "2026-01-01T00:00:00Z")])
        #expect(board.projectID(forTopic: "t1") == "p")
        #expect(board.projectID(forTopic: "head") == "p_head")
        #expect(board.projectID(forTopic: "t9") == "p_card")
        #expect(board.projectID(forTopic: "none") == nil)
    }

    @Test("같은 id의 요청이 다시 오면 자리는 그대로 두고 새 내용으로 바꾼다")
    func repeatedRequestReplacesInPlace() {
        var board = PendingBoard(items: [approval("a1", topic: "t1"), approval("a2", topic: "t2")])
        let renewed = delegated(approval("a1", topic: "t1"), from: "head")
        guard case .approval(let pending) = renewed else { return }
        board.apply(.approvalRequested(ApprovalRequestedData(pending: pending)))
        #expect(board.items == [renewed, approval("a2", topic: "t2")])
        #expect(board.topicIDsNeedingAnswer == ["head", "t2"])
    }
}

extension Data {
    /// 이벤트 단건 예시 파일에서 `data`만 꺼낸 JSON.
    fileprivate func eventData() throws -> Data {
        let value = try JSONDecoder().decode(JSONValue.self, from: self)
        return try JSONEncoder().encode(try #require(value["data"]))
    }
}

/// 주제를 ACTIVE에 남기는 맡긴 일의 종류.
enum OpenWork: CaseIterable {
    case working, reporting, failed, development

    func applied(to topic: Topic) -> Topic {
        var topic = topic
        func waiting(_ state: WaitingState) -> [WaitingOn] {
            [WaitingOn(delegationID: "dlg_1", profile: "mira", topicID: "topic_2", state: state)]
        }
        switch self {
        case .working: topic.waitingOn = waiting(.working)
        case .reporting: topic.waitingOn = waiting(.reporting)
        case .failed: topic.waitingOn = waiting(.failed)
        case .development:
            topic.devLink = DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead", status: .boarding)
        }
        return topic
    }
}

@Suite("이벤트 → 목록 반영")
struct EventReducerTests {
    private func loader<T: Identifiable & Sendable>(_ items: [T], before: String? = nil, after: String? = nil, counts: TopicCounts? = nil) async -> PageLoader<T>
    where T.ID: Sendable {
        let loader = PageLoader<T>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: items, page: PageInfo(limit: 10, before: before, after: after), counts: counts)
        }
        await loader.loadInitial()
        return loader
    }

    @Test("메시지: created는 끝에 추가, delta는 본문에 이어 붙임, completed는 전체 본문으로 교체")
    func messageEvents() async {
        let messages = await loader([message("m1", seq: 1, text: "이전", state: .completed)])
        let created = message("m2", seq: 2)
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: created, deliveries: [])), topicID: "topic_1")
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "m2", deliveryID: "dlv_1", authorProfile: "atlas", index: 0, text: "프리뷰 ")), topicID: "topic_1")
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "m2", deliveryID: "dlv_1", authorProfile: "atlas", index: 1, text: "완료")), topicID: "topic_1")
        #expect(await messages.state.items.map(\.text) == ["이전", "프리뷰 완료"])

        var done = created
        done.text = "프리뷰 완료했어요"
        done.state = .completed
        let delivery = Delivery(id: "dlv_1", messageID: "m1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .done, replyMessageID: "m2")
        await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: done, delivery: delivery)), topicID: "topic_1")
        let state = await messages.state
        #expect(state.items.map(\.text) == ["이전", "프리뷰 완료했어요"])
        #expect(state.items.last?.state == .completed)

        // 다른 주제의 이벤트는 무시한다.
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_other", message: message("m9", seq: 9), deliveries: [])), topicID: "topic_1")
        #expect(await messages.state.items.count == 2)
    }

    @Test(arguments: [AnswerRating.bad, nil])
    func repeatedCompletionKeepsRating(_ rating: AnswerRating?) async {
        let done = message("m2", seq: 2, state: .completed)
        var rated = done
        rated.rating = rating
        let messages = await loader([rated])
        let delivery = Delivery(id: "dlv_1", messageID: "m1", recipientProfile: "atlas",
                                topicSessionID: "tsess_1", state: .done, replyMessageID: "m2")
        let event = MessageCompletedData(topicID: "topic_1", message: done, delivery: delivery)
        await messages.apply(.messageCompleted(event), topicID: "topic_1")
        #expect(await messages.state.items == [rated])
    }

    @Test("후속 답 표시 follow_up: true만 참, 없음·false·null은 거짓, 거짓이면 키를 내지 않는다", arguments: [
        ("", false), (#","follow_up":true"#, true), (#","follow_up":false"#, false), (#","follow_up":null"#, false),
    ])
    func followUpDecodeAndEncode(_ field: String, _ expected: Bool) throws {
        let json = #"{"id":"m1","topic_id":"topic_1","seq":1,"author_kind":"agent","author_profile":"atlas","delivery_id":"dlv_1","text":"","state":"failed","cleared":false,"created_at":"2026-01-01T00:00:00Z""# + field + "}"
        let decoded = try decode(Message.self, json)
        #expect(decoded.followUp == expected)
        let data = try JSONEncoder().encode(decoded)
        let object = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(object["follow_up"] == (expected ? .bool(true) : nil))
        #expect(try JSONDecoder().decode(Message.self, from: data) == decoded)
    }

    @Test("메시지의 선택 칸(후속 답·음성·아티팩트·평가)은 함께 있어도 왕복에서 빠지지 않고, 없으면 키를 내지 않는다")
    func optionalMarksSurviveTogether() throws {
        let keys = ["follow_up", "voice", "artifacts", "rating"]
        let marked = Message(
            id: "m1", topicID: "topic_1", seq: 1, authorKind: .agent, authorProfile: "atlas", deliveryID: "dlv_1",
            text: "답", state: .completed, createdAt: "2026-01-01T00:00:00Z", followUp: true, rating: .good,
            voice: MessageVoice(route: .deep),
            artifacts: [MessageArtifact(artifactID: "art_1", version: 2, slug: "plan", kind: .document, title: "계획")])
        let data = try JSONEncoder().encode(marked)
        let object = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(keys.filter { object[$0] == nil }.isEmpty)
        #expect(try JSONDecoder().decode(Message.self, from: data) == marked)

        let plain = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(message("m2", seq: 2)))
        #expect(keys.filter { plain[$0] != nil }.isEmpty)
    }

    @Test("후속 답 표시는 created·delta·completed를 거쳐도 남는다")
    func followUpSurvivesEvents() async {
        let messages = await loader([message("m1", seq: 1, state: .completed)])
        var created = message("m2", seq: 2)
        created.followUp = true
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: created, deliveries: [])), topicID: "topic_1")
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "m2", deliveryID: "dlv_1", authorProfile: "atlas", index: 0, text: "일부")), topicID: "topic_1")
        #expect(await messages.state.items.last?.followUp == true)

        var failed = created
        failed.state = .failed
        let delivery = Delivery(id: "dlv_1", messageID: "m1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .failed, replyMessageID: "m2")
        await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: failed, delivery: delivery)), topicID: "topic_1")
        #expect(await messages.state.items.last == failed)
        #expect(await messages.state.items.map(\.followUp) == [false, true])
    }

    @Test func internalProfileFallback() throws {
        let reason = "internal_profile_unavailable"
        let memory = HeadMemoryStatus(items: 0, queued: 0, failed: 0, gen: 1, paused: false, fallbackReason: reason)
        let data = try JSONEncoder().encode(memory)
        let object = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(object["fallback_reason"] == .string(reason))
        #expect(try JSONDecoder().decode(HeadMemoryStatus.self, from: data) == memory)
    }

    @Test("메시지: 아래쪽에 안 불러온 메시지가 남아 있으면 새 메시지를 끼워 넣지 않는다")
    func messageNotInsertedWhenTailUnloaded() async {
        let messages = await loader([message("m1", seq: 1, state: .completed)], after: "a1")
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: message("m2", seq: 2), deliveries: [])), topicID: "topic_1")
        #expect(await messages.state.items.map(\.id) == ["m1"])
    }

    private func steered(_ id: String, seq: Int, moved: [MessageMove]?) -> HejoEvent {
        let own = Message(id: id, topicID: "topic_1", seq: seq, authorKind: .user, text: id, state: .completed,
                          recipients: ["atlas"], createdAt: "2026-01-01T00:00:00Z")
        return .messageCreated(MessageCreatedData(topicID: "topic_1", message: own, deliveries: [], moved: moved))
    }

    @Test("끼워 넣은 글: 응답이 먼저든 이벤트가 먼저든, 이벤트가 두 번 와도 첫 글·둘째 글·답 순서다", arguments: [false, true])
    func steeredMessageOrder(responseFirst: Bool) async {
        let messages = await loader([message("u1", seq: 1, state: .completed), message("a1", seq: 2, text: "앞")])
        let event = steered("u2", seq: 3, moved: [MessageMove(messageID: "a1", seq: 4)])
        guard case .messageCreated(let data) = event else { return }
        if responseFirst { await messages.place(data.message, moved: data.moved ?? []) }
        await messages.apply(event, topicID: "topic_1")
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "a1", deliveryID: "dlv_1", authorProfile: "atlas", index: 1, text: "뒤")), topicID: "topic_1")
        if !responseFirst { await messages.place(data.message, moved: data.moved ?? []) }
        await messages.apply(event, topicID: "topic_1")
        // 답의 시작 이벤트가 옛 번호로 다시 와도 본문과 자리를 지킨다.
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: message("a1", seq: 2), deliveries: [])), topicID: "topic_1")
        let state = await messages.state
        #expect(state.items.map(\.id) == ["u1", "u2", "a1"])
        #expect(state.items.map(\.seq) == [1, 3, 4])
        #expect(state.items.last?.text == "앞뒤")
    }

    @Test("완료 이벤트: 옛 번호면 내용만 바꾸고, 더 큰 번호면 자리도 옮긴다(moved를 놓친 경우)")
    func completionNeverMovesBack() async {
        let delivery = Delivery(id: "dlv_1", messageID: "u1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .done, replyMessageID: "a1")
        func completed(_ seq: Int) -> HejoEvent {
            .messageCompleted(MessageCompletedData(topicID: "topic_1", message: message("a1", seq: seq, text: "끝", state: .completed), delivery: delivery))
        }
        let messages = await loader([message("u1", seq: 1, state: .completed), message("a1", seq: 2)])
        await messages.apply(steered("u2", seq: 3, moved: nil), topicID: "topic_1")
        #expect(await messages.state.items.map(\.id) == ["u1", "a1", "u2"], "moved가 없으면 옛 서버처럼 끝에 붙는다")
        await messages.apply(completed(4), topicID: "topic_1")
        #expect(await messages.state.items.map(\.id) == ["u1", "u2", "a1"])
        await messages.apply(completed(2), topicID: "topic_1")
        #expect(await messages.state.items.map(\.id) == ["u1", "u2", "a1"])
        #expect(await messages.state.items.last?.seq == 4)
        #expect(await messages.state.items.last?.state == .completed)
    }

    @Test("옛 서버(moved 없음): 답 도중의 글과 다음 답은 온 순서대로 끝에 붙고, 완료는 그 자리에서 바뀐다")
    func oldServerKeepsArrivalOrder() async {
        let messages = await loader([message("u1", seq: 1, state: .completed)])
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: message("a1", seq: 2), deliveries: [])), topicID: "topic_1")
        await messages.apply(steered("u2", seq: 3, moved: nil), topicID: "topic_1")
        await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: message("a2", seq: 4), deliveries: [])), topicID: "topic_1")
        let done = message("a1", seq: 2, text: "끝", state: .completed)
        let delivery = Delivery(id: "dlv_1", messageID: "u1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .done, replyMessageID: "a1")
        await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: done, delivery: delivery)), topicID: "topic_1")
        #expect(await messages.state.items.map(\.id) == ["u1", "a1", "u2", "a2"])
        #expect(await messages.state.items[1] == done)
    }

    @Test("주제: 새 주제는 맨 위, 상태 변경은 그 자리 교체, 보관·필터 밖은 제거, counts도 맞춘다")
    func topicEvents() async {
        let topics = await loader(
            [topic("t2", 2, .boarding), topic("t1", 1, .departed)], counts: TopicCounts(all: 2, active: 1, done: 1))
        // 새 주제(이륙 아님)
        await topics.apply(.topicUpdated(TopicUpdatedData(topic: topic("t3", 3, .departed), previousStatus: nil, reason: .created, takeoff: false)), projectID: "proj_1")
        var state = await topics.state
        #expect(state.items.map(\.id) == ["t3", "t2", "t1"])
        #expect(state.counts == TopicCounts(all: 3, active: 1, done: 2))
        // t2가 끝남(이륙)
        await topics.apply(.topicUpdated(TopicUpdatedData(topic: topic("t2", 2, .departed), previousStatus: .boarding, reason: .status, takeoff: true)), projectID: "proj_1")
        state = await topics.state
        #expect(state.items.map(\.status) == [.departed, .departed, .departed])
        #expect(state.counts == TopicCounts(all: 3, active: 0, done: 3))
        // 보관
        await topics.apply(.topicUpdated(TopicUpdatedData(topic: topic("t1", 1, .departed, archived: true), previousStatus: .departed, reason: .archived, takeoff: false)), projectID: "proj_1")
        state = await topics.state
        #expect(state.items.map(\.id) == ["t3", "t2"])
        #expect(state.counts == TopicCounts(all: 2, active: 0, done: 2))
        // 다른 프로젝트는 무시
        await topics.apply(.topicUpdated(TopicUpdatedData(topic: topic("x", 1, .boarding, project: "proj_2"), previousStatus: nil, reason: .created, takeoff: false)), projectID: "proj_1")
        #expect(await topics.state.items.count == 2)
    }

    @Test("주제: ACTIVE 필터 목록은 DEPARTED가 된 주제를 목록에서 뺀다")
    func topicLeavesActiveFilter() async {
        let topics = await loader([topic("t2", 2, .boarding)], counts: TopicCounts(all: 1, active: 1, done: 0))
        await topics.apply(.topicUpdated(TopicUpdatedData(topic: topic("t2", 2, .departed), previousStatus: .boarding, reason: .status, takeoff: true)), projectID: "proj_1", filter: .active)
        let state = await topics.state
        #expect(state.items.isEmpty)
        #expect(state.counts == TopicCounts(all: 1, active: 0, done: 1))
    }

    @Test("주제: 반영 전인 짝이 있으면 DEPARTED가 돼도 ACTIVE 목록과 개수에 남고, 짝이 반영되면 DONE으로 옮긴다(AC-28)")
    func pairedTopicStaysActive() async {
        func link(_ status: DevStatus) -> DevLink {
            DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead", status: status)
        }
        func event(_ status: TopicStatus, previous: TopicStatus, _ dev: DevLink?) -> HejoEvent {
            var changed = topic("t2", 2, status)
            changed.devLink = dev
            return .topicUpdated(TopicUpdatedData(topic: changed, previousStatus: previous, reason: .status, takeoff: false))
        }
        let topics = await loader([topic("t2", 2, .boarding)], counts: TopicCounts(all: 1, active: 1, done: 0))
        // 헤드의 턴 중에 짝이 생기고, 턴이 끝나 주제가 DEPARTED가 된다.
        await topics.apply(event(.boarding, previous: .boarding, link(.boarding)), projectID: "proj_1", filter: .active)
        await topics.apply(event(.departed, previous: .boarding, link(.paging)), projectID: "proj_1", filter: .active)
        var state = await topics.state
        #expect(state.items.map(\.id) == ["t2"])
        #expect(state.counts == TopicCounts(all: 1, active: 1, done: 0))
        // 짝이 반영되면 ACTIVE에서 빠지고 DONE으로 센다. 같은 이벤트가 다시 와도 한 번만 옮긴다.
        for _ in 0..<2 {
            await topics.apply(event(.departed, previous: .departed, link(.departed)), projectID: "proj_1", filter: .active)
        }
        state = await topics.state
        #expect(state.items.isEmpty)
        #expect(state.counts == TopicCounts(all: 1, active: 0, done: 1))
    }

    @Test("주제: DONE 목록을 보는 중에 짝이 반영되면 목록에 들어오고 개수도 옮긴다(AC-28)")
    func pairedTopicArrivesInDone() async {
        var landed = topic("t2", 2, .departed)
        landed.devLink = DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ012", title: "개발", lead: "devlead", status: .departed)
        let topics = await loader([topic("t1", 1, .departed)], counts: TopicCounts(all: 2, active: 1, done: 1))
        await topics.apply(
            .topicUpdated(TopicUpdatedData(topic: landed, previousStatus: .departed, reason: .status, takeoff: false)),
            projectID: "proj_1", filter: .done)
        let state = await topics.state
        #expect(state.items.map(\.id) == ["t2", "t1"])
        #expect(state.counts == TopicCounts(all: 2, active: 0, done: 2))
    }

    /// DEPARTED인 t1에 맡긴 일이 남아 있고 t2는 BOARDING, t3은 DEPARTED인 프로젝트. 목록에는 `filter`에 드는 것만 있다.
    private func openWorkLoader(_ work: OpenWork, filter: TopicFilter) async -> PageLoader<Topic> {
        let open = work.applied(to: topic("t1", 1, .departed)), running = topic("t2", 2, .boarding), done = topic("t3", 3, .departed)
        let items = switch filter {
        case .all: [open, running, done]
        case .active: [open, running]
        case .done: [done]
        }
        return await loader(items, counts: TopicCounts(all: 3, active: 2, done: 1))
    }

    private func updated(_ topic: Topic, previous: TopicStatus = .departed, _ reason: TopicUpdateReason) -> HejoEvent {
        .topicUpdated(TopicUpdatedData(topic: topic, previousStatus: previous, reason: reason, takeoff: false))
    }

    @Test("주제: 맡긴 일이 있는 DEPARTED 주제는 보관하면 ACTIVE에서 빠지고 보관을 풀면 ACTIVE로 돌아온다",
          arguments: OpenWork.allCases, TopicFilter.allCases)
    func openWorkArchiveAndUnarchive(_ work: OpenWork, _ filter: TopicFilter) async {
        let topics = await openWorkLoader(work, filter: filter)
        await topics.apply(updated(work.applied(to: topic("t1", 1, .departed, archived: true)), .archived), projectID: "proj_1", filter: filter)
        var state = await topics.state
        let rest: [TopicFilter: [String]] = [.all: ["t2", "t3"], .active: ["t2"], .done: ["t3"]]
        #expect(state.items.map(\.id) == rest[filter])
        #expect(state.counts == TopicCounts(all: 2, active: 1, done: 1))

        await topics.apply(updated(work.applied(to: topic("t1", 1, .departed)), .unarchived), projectID: "proj_1", filter: filter)
        state = await topics.state
        let back: [TopicFilter: [String]] = [.all: ["t1", "t2", "t3"], .active: ["t1", "t2"], .done: ["t3"]]
        #expect(state.items.map(\.id) == back[filter])
        #expect(state.counts == TopicCounts(all: 3, active: 2, done: 1))
    }

    @Test("주제: 보관된 주제의 상태·담당·이름 이벤트와 맡긴 일의 끝은 개수와 목록을 바꾸지 않고, 보관을 풀면 그때의 칸에 센다",
          arguments: OpenWork.allCases, TopicFilter.allCases)
    func archivedTopicEventsKeepCounts(_ work: OpenWork, _ filter: TopicFilter) async {
        let topics = await openWorkLoader(work, filter: filter)
        await topics.apply(updated(work.applied(to: topic("t1", 1, .departed, archived: true)), .archived), projectID: "proj_1", filter: filter)
        let archived = await topics.state

        // 보고가 돌고, 담당과 이름이 바뀌고, 보고가 끝나며 맡긴 일이 없어진다. 끝을 알리는 이벤트는 상태가 그대로일 수도 있다.
        let events = [
            updated(work.applied(to: topic("t1", 1, .boarding, archived: true)), .status),
            updated(work.applied(to: topic("t1", 1, .boarding, archived: true)), previous: .boarding, .responder),
            updated(work.applied(to: topic("t1", 1, .boarding, archived: true)), previous: .boarding, .renamed),
            updated(topic("t1", 1, .departed, archived: true), previous: .boarding, .status),
            updated(topic("t1", 1, .departed, archived: true), .status),
        ]
        for event in events {
            await topics.apply(event, projectID: "proj_1", filter: filter)
            let state = await topics.state
            #expect(state.items == archived.items)
            #expect(state.counts == TopicCounts(all: 2, active: 1, done: 1))
        }

        await topics.apply(updated(topic("t1", 1, .departed), .unarchived), projectID: "proj_1", filter: filter)
        let state = await topics.state
        let back: [TopicFilter: [String]] = [.all: ["t1", "t2", "t3"], .active: ["t2"], .done: ["t1", "t3"]]
        #expect(state.items.map(\.id) == back[filter])
        #expect(state.counts == TopicCounts(all: 3, active: 1, done: 2))
    }

    @Test("주제: 상태가 DEPARTED 그대로여도 맡긴 일이 끝나면 DONE으로, 생기면 ACTIVE로 옮긴다",
          arguments: OpenWork.allCases, TopicFilter.allCases)
    func openWorkEndsAndStarts(_ work: OpenWork, _ filter: TopicFilter) async {
        let topics = await openWorkLoader(work, filter: filter)
        // 같은 이벤트가 다시 와도 한 번만 옮긴다.
        for _ in 0..<2 {
            await topics.apply(updated(topic("t1", 1, .departed), .status), projectID: "proj_1", filter: filter)
        }
        var state = await topics.state
        let ended: [TopicFilter: [String]] = [.all: ["t1", "t2", "t3"], .active: ["t2"], .done: ["t1", "t3"]]
        #expect(state.items.map(\.id) == ended[filter])
        #expect(state.counts == TopicCounts(all: 3, active: 1, done: 2))

        for _ in 0..<2 {
            await topics.apply(updated(work.applied(to: topic("t1", 1, .departed)), .status), projectID: "proj_1", filter: filter)
        }
        state = await topics.state
        let started: [TopicFilter: [String]] = [.all: ["t1", "t2", "t3"], .active: ["t1", "t2"], .done: ["t3"]]
        #expect(state.items.map(\.id) == started[filter])
        #expect(state.counts == TopicCounts(all: 3, active: 2, done: 1))
    }

    @Test("주제: 보고가 끝나 BOARDING에서 DEPARTED가 되며 기다림이 없어지면 DONE으로 한 번 옮긴다", arguments: TopicFilter.allCases)
    func reportCompletes(_ filter: TopicFilter) async {
        let topics = await openWorkLoader(.reporting, filter: filter)
        await topics.apply(updated(OpenWork.reporting.applied(to: topic("t1", 1, .boarding)), .status), projectID: "proj_1", filter: filter)
        #expect(await topics.state.counts == TopicCounts(all: 3, active: 2, done: 1))
        await topics.apply(updated(topic("t1", 1, .departed), previous: .boarding, .status), projectID: "proj_1", filter: filter)
        #expect(await topics.state.counts == TopicCounts(all: 3, active: 1, done: 2))
    }

    @Test("주제: 보관과 함께 맡긴 일이 끝나도 세어져 있던 ACTIVE에서 뺀다", arguments: [TopicFilter.all, .active])
    func archivedTogetherWithWaitingEnd(_ filter: TopicFilter) async {
        let topics = await openWorkLoader(.working, filter: filter)
        await topics.apply(updated(topic("t1", 1, .departed, archived: true), .archived), projectID: "proj_1", filter: filter)
        #expect(await topics.state.counts == TopicCounts(all: 2, active: 1, done: 1))
    }

    @Test("주제: 보관된 주제까지 보는 목록에서는 그 자리에서 바뀌고 개수는 그대로다")
    func archivedTopicStaysInArchivedList() async {
        let topics = await loader(
            [topic("t2", 2, .boarding), OpenWork.working.applied(to: topic("t1", 1, .departed, archived: true))],
            counts: TopicCounts(all: 1, active: 1, done: 0))
        await topics.apply(updated(topic("t1", 1, .departed, archived: true), .status), projectID: "proj_1", includeArchived: true)
        let state = await topics.state
        #expect(state.items == [topic("t2", 2, .boarding), topic("t1", 1, .departed, archived: true)])
        #expect(state.counts == TopicCounts(all: 1, active: 1, done: 0))
    }

    // MARK: 개수가 서버와 어긋나지 않는다(ALL = ACTIVE + DONE)

    private func finished(_ id: String, _ no: Int) -> HejoEvent {
        .topicUpdated(TopicUpdatedData(topic: topic(id, no, .departed), previousStatus: .boarding, reason: .status, takeoff: true))
    }

    @Test("주제: 응답에 이미 반영된 완료 이벤트가 늦게 오거나 두 번 와도 DONE이 ALL을 넘지 않는다")
    func lateFinishIsNotCountedTwice() async {
        let topics = await loader([topic("t69", 69, .departed)], after: "older", counts: TopicCounts(all: 69, active: 0, done: 69))
        for id in ["t69", "t69", "t3", "t3"] {  // t3은 아직 읽지 않은 쪽의 주제다
            await topics.apply(finished(id, 3), projectID: "proj_1")
            #expect(await topics.state.counts == TopicCounts(all: 69, active: 0, done: 69))
        }
    }

    @Test("주제: 같은 만들기·보관·보관 해제가 두 번 와도 한 번만 센다")
    func repeatedLifecycleCountsOnce() async {
        let topics = await loader([topic("t1", 1, .departed)], counts: TopicCounts(all: 1, active: 0, done: 1))
        for _ in 0..<2 {
            await topics.apply(.topicUpdated(TopicUpdatedData(topic: topic("t2", 2, .boarding), previousStatus: nil, reason: .created, takeoff: false)), projectID: "proj_1")
            #expect(await topics.state.counts == TopicCounts(all: 2, active: 1, done: 1))
        }
        for _ in 0..<2 {
            await topics.apply(updated(topic("t1", 1, .departed, archived: true), .archived), projectID: "proj_1")
            #expect(await topics.state.counts == TopicCounts(all: 1, active: 1, done: 0))
        }
        for _ in 0..<2 {
            await topics.apply(updated(topic("t1", 1, .departed), .unarchived), projectID: "proj_1")
            #expect(await topics.state.counts == TopicCounts(all: 2, active: 1, done: 1))
        }
    }

    @Test("주제: 둘째 쪽의 개수에 이미 반영된 완료 이벤트가 뒤에 와도 목록을 다 읽었으면 줄에서 센다")
    func laterPageCountsAreNotShiftedAgain() async {
        let first = topic("t2", 2, .boarding), second = topic("t1", 1, .departed)
        let topics = PageLoader<Topic>(configuration: PageLoaderConfiguration(pageSize: 1)) { request in
            request.after == nil
                ? Page(items: [first], page: PageInfo(limit: 1, before: nil, after: "next"), counts: TopicCounts(all: 2, active: 1, done: 1))
                : Page(items: [second], page: PageInfo(limit: 1, before: nil, after: nil), counts: TopicCounts(all: 2, active: 0, done: 2))
        }
        await topics.loadInitial()
        await topics.loadBelow()
        await topics.apply(finished("t2", 2), projectID: "proj_1")
        #expect(await topics.state.counts == TopicCounts(all: 2, active: 0, done: 2))
    }

    @Test("주제: 다시 읽는 동안 온 완료 이벤트는 그 전에 만든 응답이 되돌리지 않는다")
    func finishDuringReloadSurvivesStaleResponse() async throws {
        let gate = TestGate(), running = topic("t1", 1, .boarding)
        let topics = PageLoader<Topic> { _ in
            await gate.pass()
            return Page(items: [running], page: PageInfo(limit: 10, before: nil, after: nil), counts: TopicCounts(all: 1, active: 1, done: 0))
        }
        await gate.open()
        await topics.loadInitial()
        await gate.close()
        let reload = Task { await topics.reload() }
        await gate.waitUntilReached(2)
        await topics.apply(finished("t1", 1), projectID: "proj_1")
        await gate.open()
        await reload.value
        let state = await topics.state
        #expect(state.items.map(\.status) == [.departed])
        #expect(state.counts == TopicCounts(all: 1, active: 0, done: 1))
    }

    @Test("주제: 다시 읽는 동안 옮긴 묶음은 그 전에 만든 응답이 되돌리지 않는다")
    func moveDuringReloadSurvivesStaleResponse() async throws {
        var old = topic("t1", 1, .departed)
        old.membership = .group("before")
        let gate = TestGate(), page = Page(items: [old], page: PageInfo(limit: 10, before: nil, after: nil))
        let topics = PageLoader<Topic> { _ in
            await gate.pass()
            return page
        }
        let first = Task { await topics.loadInitial() }
        await gate.waitUntilReached(1)
        await topics.modifyLastingly(id: "t1") { $0.membership = .group("after") }
        await gate.open()
        await first.value
        #expect(await topics.state.items.map(\.membership) == [.group("after")])
        await topics.reload()
        #expect(await topics.state.items.map(\.membership) == [.group("before")], "뒤에 새로 읽은 값은 서버의 것이다")
    }

    @Test("주제: 다 읽지 않은 목록에서 개수가 움직이면 서버가 준 개수로 맞춘다")
    func partialListTakesServerCounts() async throws {
        let calls = TestCounter(), first = topic("t69", 69, .departed)
        let topics = PageLoader<Topic>(configuration: PageLoaderConfiguration(pageSize: 30, countSyncDelay: .zero)) { request in
            let isCount = request.limit == 1
            if isCount { await calls.add() }
            return Page(items: [first], page: PageInfo(limit: request.limit ?? 30, before: nil, after: "older"),
                        counts: isCount ? TopicCounts(all: 69, active: 2, done: 67) : TopicCounts(all: 69, active: 1, done: 68))
        }
        await topics.loadInitial()
        await topics.apply(finished("t3", 3), projectID: "proj_1")
        for _ in 0..<200 where await topics.state.counts?.active != 2 { try await Task.sleep(for: .milliseconds(5)) }
        let state = await topics.state
        #expect(state.counts == TopicCounts(all: 69, active: 2, done: 67))
        #expect(state.items.contains(first) && state.hasMoreBelow, "개수만 바꾸고 읽은 쪽은 그대로 둔다")
        #expect(await calls.value == 1)
    }

    @Test("프로젝트: agent.status가 그 직원의 상태를 바꾼다")
    func agentStatusUpdatesMember() async {
        let project = Project(
            id: "proj_1", name: "n", status: .boarding, topicCount: 1,
            members: [Member(profile: "atlas", displayName: "Atlas", status: .boarding, joinedAt: "2026-01-01T00:00:00Z")],
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
        let projects = await loader([project])
        await projects.apply(.agentStatus(AgentStatusData(projectID: "proj_1", profile: "atlas", status: .standby, previous: .boarding, topicID: "topic_1")))
        #expect(await projects.state.items.first?.members.first?.status == .standby)
    }
}

/// 응답을 붙잡아 두는 문. 열려 있으면 바로 지나간다.
private actor TestGate {
    private var isOpen = false
    private var reached = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        reached += 1
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
    func close() { isOpen = false }
    func waitUntilReached(_ count: Int) async { while reached < count { await Task.yield() } }
}

private actor TestCounter {
    private(set) var value = 0
    func add() { value += 1 }
}

/// 보호하는 계약: UI 코드 금지, 인증 정보는 키체인에만(로그·UserDefaults·파일 금지), 페이지 캐시는 메모리 전용(ARCHITECTURE 4절).
@Suite("소스 위생(정적 검사)")
struct SourceHygieneTests {
    private static let sourcesRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }          // HejoCoreTests → Tests → HejoCore
        return url.appendingPathComponent("Sources/HejoCore", isDirectory: true)
    }()

    private func sources() throws -> [(name: String, text: String)] {
        let enumerator = try #require(FileManager.default.enumerator(at: Self.sourcesRoot, includingPropertiesForKeys: nil))
        var result: [(String, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            result.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
        }
        return result
    }

    @Test("UI 프레임워크를 import하지 않고, Security는 키체인 구현 파일에서만 import한다")
    func noUIImports() throws {
        let files = try sources()
        #expect(files.count > 20, "소스를 찾지 못했다")
        for (name, text) in files {
            for forbidden in ["import SwiftUI", "import AppKit", "import UIKit", "import Cocoa", "import Combine"] {
                #expect(!text.contains(forbidden), "\(name): \(forbidden)")
            }
            if text.contains("import Security") { #expect(name == "CredentialStore.swift", "\(name): Security import는 키체인 구현 한정") }
        }
    }

    @Test("UserDefaults·파일 쓰기·로그 출력이 없다(인증 정보·페이지 캐시가 디스크나 로그로 새지 않는다). 파일 쓰기는 앱 압축 파일 내려받기 한 파일만")
    func noDiskOrLogSinks() throws {
        for (name, text) in try sources() {
            for forbidden in ["UserDefaults", ".write(to", "FileHandle", "NSLog(", "os_log", "Logger(", "print(", "debugPrint(", "dump("] {
                // 앱 압축 파일 내려받기(계약 6절 앱 자체 갱신)는 호출자가 준 파일에 응답 본문만 쓴다.
                if forbidden == "FileHandle", name == "FileDownload.swift" { continue }
                #expect(!text.contains(forbidden), "\(name): \(forbidden)")
            }
        }
    }
}

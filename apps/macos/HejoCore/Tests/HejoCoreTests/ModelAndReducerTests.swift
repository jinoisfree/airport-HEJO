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
    @Test(arguments: [0, 1, 2, 3])
    func fourthRecovery(kind: Int) async throws {
        let clock = ReplyTime()
        let (captured, signal) = AsyncStream.makeStream(of: Void.self)
        let (release, gate) = AsyncStream.makeStream(of: Void.self)
        let reads = LockedBox<[Duration]>([])
        let start = clock.now
        let server = LockedBox([message("r", seq: 2, text: "답0")])
        let loader = PageLoader<Message>(replyClock: clock.clock) { _ in
            let rows = server.withLock { $0 }
            let count = reads.withLock { $0.append(clock.now - start); return $0.count }
            if kind == 2 && count == 2 {
                signal.finish()
                for await _ in release {}
            }
            return Page(items: rows, page: PageInfo(limit: 40))
        }
        await loader.loadInitial()

        func snapshot(_ index: Int, _ text: String, final: Bool = false) async {
            let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                    state: final ? .done : .running, replyMessageID: "r")
            let row = message("r", seq: 2 * index + 2, text: text, state: final ? .completed : .streaming)
            await loader.apply(.messageCompleted(.init(topicID: "topic_1", message: row, delivery: delivery)), topicID: "topic_1")
        }
        func add(_ item: Message) async {
            await loader.apply(.messageCreated(.init(topicID: "topic_1", message: item, deliveries: [])), topicID: "topic_1")
        }

        var rows: [Message] = []
        let n = [8, 2, 1, 8][kind]
        for i in 1...n {
            var part = message("p\(i)", seq: 2 * i, text: "답\(i - 1)", state: .completed)
            part.replyPart = true
            let question = Message(id: "q\(i)", topicID: "topic_1", seq: 2 * i + 1, authorKind: .user,
                                   text: "질문\(i)", state: .completed, createdAt: "")
            rows += [part, question]
            server.withLock { $0 = rows + [message("r", seq: 2 * i + 2, text: "답\(i)")] }
            await add(question)
            if kind < 2 { await snapshot(i, "") }
            if !(kind == 1 && i == 1) { await add(part) }
            await loader.apply(piece(0, "답\(i)"), topicID: "topic_1")
            if kind == 0 || kind == 3 {
                await clock.advance(loader, by: .milliseconds(i == 1 ? 700 : 450))
            }
        }
        if kind == 2 {
            // 첫 복구가 본문을 읽었으나 아직 반환하지 않은 동안 조각을 하나 더 보낸다.
            try #require(await loader.replyRefresh?.deadline == start)
            async let reading: Void = clock.advance(loader, by: .zero)
            for await _ in captured {}
            await loader.apply(piece(1, "끝"), topicID: "topic_1")
            server.withLock { $0 = rows + [message("r", seq: 4, text: "답1끝")] }
            gate.finish()
            await reading
            #expect(await loader.replyRefresh?.deadline == start + .seconds(3))
        }
        let final = "답\(n)" + (kind == 2 ? "끝" : "")
        await snapshot(n, final, final: true)
        server.withLock { $0 = rows + [message("r", seq: 2 * n + 2, text: final, state: .completed)] }
        if kind == 1 {
            // 앞 글을 놓쳐 완료가 가렸다면 200ms 예약을 건너뛰고 바로 확인해야 한다.
            #expect(await loader.replyRefresh?.deadline == start)
        }
        await clock.advance(loader, by: .zero)
        let expected = rows.map(\.text) + [final]
        #expect(await loader.state.items.map(\.text) == expected)
        await clock.advance(loader, by: .seconds(12))
        #expect(await loader.state.items.map(\.text) == expected)
        if kind == 0 { #expect(reads.withLock { $0 } == [.zero]) }
        if kind == 1 { #expect(reads.withLock { $0 } == [.zero, .zero]) }
    }

    @Test(arguments: [nil, false, true] as [Bool?])
    func splitHealthRoundTrip(flag: Bool?) throws {
        var object: [String: Any] = ["plugin": "hejo_app", "version": "1.0.0", "contract_version": "1",
                                     "schema_version": 4, "db_epoch": "a1b2"]
        object["supports_reply_split"] = flag
        let health = try JSONDecoder().decode(PluginHealth.self, from: JSONSerialization.data(withJSONObject: object))
        let written = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(health)) as? [String: Any])
        #expect(written["supports_reply_split"] as? Bool == flag)
        #expect(written.keys.contains("supports_reply_split") == (flag != nil))
    }

    // L 목록, P 앞부분, S 새 순번의 중간 완료, F 최종 완료. 각 열을 하나씩 빼는 경우까지 48행.
    private static func orders(_ letters: String) -> [String] {
        if letters.isEmpty { return [""] }
        return letters.flatMap { letter in
            orders(letters.filter { $0 != letter }).map { String(letter) + $0 }
        }
    }

    @Test(arguments: ["LPSF", "PSF", "LSF", "LPF", "LPS"].flatMap { orders($0) })
    func splitOrderTable(order: String) async throws {
        let first = "시작가나", last = "가끝"
        let old = message("r", seq: 2, text: "시작")
        let question = Message(id: "b", topicID: "topic_1", seq: 3, authorKind: .user, text: "질문", state: .completed, createdAt: "")
        var part = message("p", seq: 2, text: first, state: .completed)
        part.replyPart = true
        let saved = part
        let fresh = message("r", seq: 4, text: "가")
        actor Gate {
            var reads = 0
            var open = false
            func release() { open = true }
            func firstPage() async throws -> Bool {
                reads += 1
                if reads == 1 { return true }
                while !open { try await Task.sleep(for: .milliseconds(5)) }
                return false
            }
        }
        let gate = Gate()
        let messages = PageLoader<Message> { _ in
            if try await gate.firstPage() { return Page(items: [old], page: PageInfo(limit: 10)) }
            if !order.contains("L") { throw URLError(.timedOut) }
            return Page(items: [saved, question, fresh], page: PageInfo(limit: 10))
        }
        await messages.loadInitial()
        await messages.apply(piece(1, "가"), topicID: "topic_1")
        for _ in 0..<300 {
            if await gate.reads > 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await messages.apply(piece(2, "나"), topicID: "topic_1")
        await messages.apply(.messageCreated(.init(topicID: "topic_1", message: question, deliveries: [])), topicID: "topic_1")
        var previous = [2: "시작", 3: "질문"]
        var finished = false
        for step in order {
            switch step {
            case "L":
                await gate.release()
                try await Task.sleep(for: .milliseconds(60))
            case "P":
                await messages.apply(.messageCreated(.init(topicID: "topic_1", message: saved, deliveries: [])), topicID: "topic_1")
            default:
                let final = step == "F"
                finished = finished || final
                let update = message("r", seq: 4, text: final ? last : "", state: final ? .completed : .streaming)
                let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                        state: final ? .done : .running, replyMessageID: "r")
                await messages.apply(.messageCompleted(.init(topicID: "topic_1", message: update, delivery: delivery)), topicID: "topic_1")
            }
            let rows = await messages.state.items
            #expect(Set(rows.map(\.seq)).count == rows.count)
            for (seq, text) in previous {
                #expect(rows.contains { $0.seq == seq && $0.text.hasPrefix(text) }, "\(order) / \(step) / \(seq)")
            }
            for row in rows {
                let original = [2: first, 3: "질문", 4: last][row.seq]
                #expect(original?.hasPrefix(row.text) == true)
                previous[row.seq] = row.text
            }
        }
        await gate.release()
        await messages.apply(piece(0, "가"), topicID: "topic_1")
        let expected = [first, "질문", finished ? last : "가"]
        #expect(await messages.state.items.map(\.text) == expected)
    }

    @Test(arguments: [true,false]) func independentSplit(earlyFinal: Bool) async throws {
        let original = message("r", seq: 2, text: "시작")
        var part = message("p", seq: 2, text: "시작가나", state: .completed)
        part.replyPart = true
        let saved = part
        let question = Message(id:"b", topicID:"topic_1", seq:3, authorKind:.user, text:"질문", state:.completed, createdAt:"")
        actor Server {
            var reads = 0
            func read() -> Int { reads += 1; return reads }
        }
        let server = Server()
        let messages = PageLoader<Message> { _ in
            let first = await server.read() == 1
            if !first { try await Task.sleep(for:.milliseconds(300)) }
            let rows = first ? [original] : [saved, question, message("r", seq:4, text:"가")]
            return Page(items:rows, page:PageInfo(limit:10))
        }
        await messages.loadInitial()
        func snapshot(_ text: String, _ final: Bool) async {
            let delivery = Delivery(id:"dlv_1", messageID:"A", recipientProfile:"atlas", topicSessionID:"tsess_1", state:final ? .done : .running, replyMessageID:"r")
            await messages.apply(.messageCompleted(MessageCompletedData(topicID:"topic_1", message:message("r",seq:4,text:text,state:final ? .completed : .streaming),delivery:delivery)),topicID:"topic_1")
        }
        if !earlyFinal {
            await messages.apply(piece(1,"가"),topicID:"topic_1")
            for _ in 0..<100 {
                if await server.reads == 2 { break }
                try await Task.sleep(for:.milliseconds(10))
            }
            await messages.apply(piece(2,"나"),topicID:"topic_1")
        }
        await messages.apply(.messageCreated(MessageCreatedData(topicID:"topic_1",message:question,deliveries:[])),topicID:"topic_1")
        if !earlyFinal {
            try await Task.sleep(for:.milliseconds(500))
            print("DURING",await messages.state.items.map(\.text))
            await snapshot("",false)
        }
        await messages.apply(.messageCreated(MessageCreatedData(topicID:"topic_1",message:saved,deliveries:[])),topicID:"topic_1")
        await messages.apply(piece(0,"가"),topicID:"topic_1")
        if !earlyFinal {
            print("SPLIT", await messages.state.items.map(\.text))
            #expect(await messages.state.items.last?.text == "가")
        }
        await messages.apply(piece(1,"끝"),topicID:"topic_1")
        if !earlyFinal { print("BEFORE_FINAL",await messages.state.items.map(\.text)) }
        await snapshot("가끝",true)
        try await Task.sleep(for:.milliseconds(600))
        print("FINAL",earlyFinal,await messages.state.items.map(\.text),await server.reads)
        #expect(await messages.state.items.map(\.text) == ["시작가나","질문","가끝"])
    }
    @Test func firstListAlreadyHasSplitBeforeOldBufferedEvents() async {
        var part = message("p", seq: 2, text: "옛글", state: .completed)
        part.replyPart = true
        let fresh = message("r", seq: 4, text: "새")
        let messages = await loader([part, fresh])
        await messages.apply(piece(0, "옛"), topicID: "topic_1")
        await messages.apply(piece(1, "글"), topicID: "topic_1")
        #expect(await messages.state.items.map(\.text) == ["옛글", "새"])
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .running, replyMessageID: "r")
        await messages.apply(.messageCompleted(.init(topicID: "topic_1", message: message("r", seq: 4),
                                                      delivery: delivery)), topicID: "topic_1")
        await messages.apply(piece(0, "새"), topicID: "topic_1")
        await messages.apply(piece(1, "답"), topicID: "topic_1")
        #expect(await messages.state.items.map(\.text) == ["옛글", "새답"])
    }

    @Test("앞 글부터 도착해도 진행 중 활동은 남고 늦은 목록과 중복 신호가 본문을 되돌리지 않는다")
    func partFirstAtomicSplit() async throws {
        let done = Activity(id: "a", kind: .tool, name: "a", label: "a", state: .done, startedAt: "")
        let running = Activity(id: "b", kind: .tool, name: "b", label: "b", state: .running, startedAt: "")
        var old = message("r", seq: 2, text: "앞")
        old.activities = [done, running]
        old.preludes = [.init(index: 0, text: "앞", inText: true)]
        let question = Message(id: "q", topicID: "topic_1", seq: 3, authorKind: .user, text: "질문",
                               state: .completed, createdAt: "")
        let messages = await loader([old, question])
        var part = old
        part.id = "p"
        part.state = .completed
        part.replyPart = true
        part.activities = [done]
        func add(_ item: Message) async {
            await messages.apply(.messageCreated(.init(topicID: "topic_1", message: item, deliveries: [])), topicID: "topic_1")
        }
        func reset(_ seq: Int) async {
            let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                    state: .running, replyMessageID: "r")
            await messages.apply(.messageCompleted(.init(topicID: "topic_1", message: message("r", seq: seq),
                                                          delivery: delivery)), topicID: "topic_1")
        }
        await messages.apply(piece(0, "앞"), topicID: "topic_1")
        await add(part)
        for step in 0...2 {
            if step == 1 { await add(part) }
            if step == 2 { await messages.reload() } // 분할 전에 읽은 응답
            let rows = await messages.state.items
            #expect(rows.filter { $0.text == "앞" } == [part])
            let live = rows.first { $0.id == "r" }
            #expect(live?.activities == [running])
            #expect(live?.text == "")
            #expect(live?.preludes == nil)
        }
        await reset(4)
        await messages.apply(piece(0, "다음"), topicID: "topic_1")
        await add(part)
        await reset(4)
        await messages.apply(piece(1, " 답"), topicID: "topic_1")
        var second = message("p2", seq: 4, text: "다음 답", state: .completed)
        second.replyPart = true
        #expect(await messages.state.items.last?.text == second.text)
        await add(second)
        await reset(6)
        await messages.apply(piece(0, "끝"), topicID: "topic_1")
        await add(part)
        await add(second)
        await reset(4)
        #expect(await messages.state.items.map(\.text) == ["앞", "질문", "다음 답", "끝"])
        await messages.stopReplyRecovery()
    }

    @Test("앞 글보다 늦은 첫 목록에도 같은 본문을 두 번 올리지 않는다")
    func partBeforeFirstPage() async throws {
        let old = message("r", seq: 2, text: "옛 답")
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let (release, gate) = AsyncStream.makeStream(of: Void.self)
        let messages = PageLoader<Message> { _ in
            signal.finish()
            for await _ in release {}
            return Page(items: [old], page: PageInfo(limit: 10))
        }
        let loading = Task { await messages.loadInitial() }
        for await _ in started {}
        var part = message("p", seq: 2, text: "옛 답", state: .completed)
        part.replyPart = true
        await messages.apply(.messageCreated(.init(topicID: "topic_1", message: part, deliveries: [])), topicID: "topic_1")
        gate.finish()
        await loading.value
        #expect(await messages.state.items == [part])
        #expect(await messages.held(id: "r")?.text == "")
    }

    @Test("다른 전달이나 음성의 앞 글은 진행 중인 일반 답을 비우지 않는다", arguments: [true, false])
    func unrelatedPart(voice: Bool) async {
        let old = message("r", seq: 2, text: "진행 중")
        let messages = await loader([old])
        var part = message("p", seq: 2, text: "별개", state: .completed)
        part.replyPart = true
        if voice { part.voice = .init(route: .fast) } else { part.deliveryID = "dlv_other" }
        await messages.apply(.messageCreated(.init(topicID: "topic_1", message: part, deliveries: [])), topicID: "topic_1")
        #expect(await messages.state.items.contains(old))
    }

    @Test func contiguousSplitNeedsNoRepair() async throws {
        actor Source {
            var reads = 0
            func read() -> Message { reads += 1; return message("r", seq: 2) }
        }
        let source = Source()
        let messages = PageLoader<Message> { _ in
            Page(items: [await source.read()], page: PageInfo(limit: 10))
        }
        await messages.loadInitial()
        await messages.apply(piece(0, "앞"), topicID: "topic_1")
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .running, replyMessageID: "r")
        let reset = message("r", seq: 4)
        await messages.apply(.messageCompleted(.init(topicID: "topic_1", message: reset, delivery: delivery)), topicID: "topic_1")
        var part = message("part", seq: 2, text: "앞", state: .completed)
        part.replyPart = true
        await messages.apply(.messageCreated(.init(topicID: "topic_1", message: part, deliveries: [])), topicID: "topic_1")
        await messages.apply(piece(0, "뒤"), topicID: "topic_1")
        try await Task.sleep(for: .milliseconds(600))
        #expect(await messages.state.items.map(\.text) == ["앞", "뒤"])
        #expect(await source.reads == 1)
    }

    @Test func independentCap() async throws {
        actor Source {
            var reads = 0
            var done = false
            func finish() { done = true }
            func read() -> Message {
                reads += 1
                return message("r",seq:2,text:done ? "가가가가끝" : "가가가",state:done ? .completed : .streaming)
            }
        }
        let source = Source()
        let messages = PageLoader<Message> { _ in
            Page(items:[await source.read()],page:PageInfo(limit:10))
        }
        await messages.loadInitial()
        await messages.apply(piece(1,"가"),topicID:"topic_1")
        try await Task.sleep(for:.milliseconds(700))
        await messages.apply(piece(2,"가"),topicID:"topic_1")
        try await Task.sleep(for:.milliseconds(900))
        await messages.apply(piece(3,"가"),topicID:"topic_1")
        await source.finish()
        try await Task.sleep(for:.seconds(2))
        print("MISSING_COMPLETION",await messages.state.items.last?.text ?? "", await source.reads)
        await messages.reload()
        #expect(await messages.state.items.last?.text == "가가가가끝")
    }
    @Test("동시 누락 8건은 즉시 예약한 조회 한 번으로 긴 본문 전체를 복구한다")
    func independentBatch() async throws {
        let clock = ReplyTime()
        let start = clock.now
        let reads = LockedBox<[Duration]>([])
        let full = "앞나" + String(repeating: "👩‍💻", count: 3000)
        let messages = PageLoader<Message>(replyClock: clock.clock) { _ in
            let first = reads.withLock { $0.append(clock.now - start); return $0.count == 1 }
            return Page(items: (1...8).map { message(String($0), seq: $0, text: first ? "앞" : full) },
                        page: PageInfo(limit: 20))
        }
        await messages.loadInitial()
        for i in 1...8 {
            let delta = MessageDeltaData(topicID: "topic_1", messageID: String(i), deliveryID: "dlv_1",
                                         authorProfile: "atlas", index: 1, text: "나")
            await messages.apply(.messageDelta(delta), topicID: "topic_1")
        }
        #expect(await messages.replyRefresh?.deadline == start)
        #expect(reads.withLock { $0 } == [.zero])
        await clock.advance(messages, by: .zero)
        #expect(await messages.state.items.map(\.text) == Array(repeating: full, count: 8))
        await clock.advance(messages, by: .seconds(12))
        #expect(reads.withLock { $0 } == [.zero, .zero])
        #expect(await messages.replyRefresh == nil)
    }

    private func piece(_ i: Int, _ text: String) -> HejoEvent {
        .messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1",
                                        authorProfile: "atlas", index: i, text: text))
    }

    /// 로더 하나의 가상 시계. 0초 예약도 advance가 실행하며, 예약 작업이 끝나야 다음 시각으로 간다.
    private final class ReplyTime: Sendable {
        private struct State {
            var now = ContinuousClock.now
            var advancing = false
            var wake: AsyncStream<Void>.Continuation?
        }

        private let time = LockedBox(State())
        var now: ContinuousClock.Instant { time.withLock { $0.now } }

        var clock: ReplyReadClock {
            ReplyReadClock(now: { self.now }, sleepUntil: { deadline in
                let (ticks, wake) = AsyncStream.makeStream(of: Void.self)
                // 작업이 먼저 잠들 수도, advance가 먼저 도착할 수도 있다.
                self.time.withLock { state in
                    if Task.isCancelled || (state.advancing && deadline <= state.now) {
                        wake.finish()
                    } else {
                        state.wake = wake
                    }
                }
                for await _ in ticks {}
                try Task.checkCancellation()
            })
        }

        func advance(_ loader: PageLoader<Message>, by step: Duration) async {
            let end = now + step
            while let timer = await loader.replyRefresh, timer.deadline <= end {
                time.withLock { state in
                    state.now = max(state.now, timer.deadline)
                    state.advancing = true
                    state.wake?.finish()
                    state.wake = nil
                }
                await timer.task.value
                time.withLock { $0.advancing = false }
            }
            time.withLock { $0.now = end }
        }
    }

    @Test("재연결 후 실제 타이머로 두 번 복구할 때 각각 4초 안에 본문이 일치한다", .timeLimit(.minutes(1)))
    func liveReconnectRecovery() async throws {
        let server = LockedBox((text: "", reads: 0))
        let loader = PageLoader<Message> { _ in
            let text = server.withLock { $0.reads += 1; return $0.text }
            return Page(items: [message("r", seq: 2, text: text)], page: PageInfo(limit: 20))
        }
        await loader.loadInitial()
        server.withLock { $0.text = "시작" }
        await loader.apply(piece(0, "시작"), topicID: "topic_1")
        await loader.reload()
        #expect(await loader.state.items.last?.text == "시작")

        // 첫 조회는 즉시, 두 번째는 실제 3초 타이머를 거친다. 예약 시각 대신 반영된 본문을 확인한다.
        var lastChange = ContinuousClock.now
        for (index, delta, expected) in [(1, "가", "시작가"), (2, "👩‍💻", "시작가👩‍💻")] {
            server.withLock { $0.text = expected }
            await loader.apply(piece(index, delta), topicID: "topic_1")
            await loader.replyRefresh?.task.value
            let visible = await loader.state.items.last?.text
            let now = ContinuousClock.now
            let gap = now - lastChange
            #expect(gap <= .seconds(4))
            #expect(visible == expected)
            #expect(server.withLock { $0.reads } == index + 2)
            print("LIVE RECONNECT", index, gap)
            lastChange = now
        }
    }

    @Test(arguments: [false, true])
    func fiveMinuteReply(reconnect: Bool) async throws {
        let clock = ReplyTime()
        let start = clock.now
        let reads = LockedBox<[Duration]>([])
        let text = LockedBox("")
        let loader = PageLoader<Message>(replyClock: clock.clock) { _ in
            reads.withLock { $0.append(clock.now - start) }
            return Page(items: [message("r", seq: 2, text: text.withLock { $0 })], page: PageInfo(limit: 20))
        }
        await loader.loadInitial()
        var visible = ""
        var lastChange = start
        var longest = Duration.zero
        for index in 0..<300 {
            if reconnect && index == 4 { await loader.reload() }
            let delta = String(UnicodeScalar(0xAC00 + index)!)
            text.withLock { $0 += delta }
            await loader.apply(piece(index, delta), topicID: "topic_1")
            let current = await loader.state.items.last?.text ?? ""
            #expect(current.hasPrefix(visible) && text.withLock { $0.hasPrefix(current) })
            longest = max(longest, clock.now - lastChange)
            #expect(longest <= .seconds(4))
            if current != visible { lastChange = clock.now }
            visible = current
            await clock.advance(loader, by: .seconds(1))
        }
        await clock.advance(loader, by: .seconds(5))
        let count = reads.withLock { $0.count }
        await clock.advance(loader, by: .seconds(600))
        #expect(reads.withLock { $0.count } == count)
        #expect(await loader.state.items.last?.text == text.withLock { $0 })
        print("FIVE MIN", reconnect, "max pause", longest, "reads", count - (reconnect ? 2 : 1))
        if reconnect {
            #expect(count - 2 == 100)
        } else {
            #expect(count == 1)
        }
    }

    @Test func fourBusyTopicsKeepSeparateIntervals() async {
        let clocks = (0..<4).map { _ in ReplyTime() }
        let starts = clocks.map(\.now)
        let reads = clocks.map { _ in LockedBox<[Duration]>([]) }
        let loaders = clocks.enumerated().map { i, clock in
            PageLoader<Message>(replyClock: clock.clock) { _ in
                reads[i].withLock { $0.append(clock.now - starts[i]) }
                return Page(items: [message("r", seq: 2)], page: PageInfo(limit: 20))
            }
        }
        for loader in loaders { await loader.loadInitial() }
        for index in 1...200 {
            for (i, loader) in loaders.enumerated() {
                await loader.apply(piece(index, "가"), topicID: "topic_1")
                await clocks[i].advance(loader, by: .milliseconds(100))
            }
        }
        for log in reads {
            let times = log.withLock { $0 }
            #expect(times.dropFirst().elementsEqual([0, 3, 6, 9, 12, 15, 18].map { Duration.seconds($0) }))
        }
    }

    @Test("503 응답 중 0·3·9초에 조회하고 조각이 끊기면 21초에 마지막 한 번만 재시도한다")
    func sixthHTTP503() async throws {
        let time = ReplyTime()
        let example = try ExampleFiles.load("plugin", "messages-list-ok.json")
        let server = MockServer()
        server.stub(example.mockOutcome())
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let topic = "topic_example_5"
        let loader = PageLoader.messages(client: client, topicID: topic, replyClock: time.clock)
        await loader.loadInitial()
        await loader.reload()
        let row = Message(id: "r", topicID: topic, seq: 7, authorKind: .agent, authorProfile: "atlas",
                          deliveryID: "d", text: "가", state: .streaming, createdAt: "")
        try #require(await loader.place(row, moved: []))
        let initial = server.requests.count
        #expect(initial == 2)
        server.stub(.json(503, #"{"detail":"busy"}"#))
        let start = time.now
        for i in 1...75 {
            let delta = MessageDeltaData(topicID: topic, messageID: "r", deliveryID: "d", authorProfile: "atlas",
                                         index: i, text: "가")
            await loader.apply(.messageDelta(delta), topicID: topic)
            if i == 1 { #expect(await loader.replyRefresh?.deadline == start) }
            await time.advance(loader, by: .milliseconds(80))
            #expect(server.requests.count - initial == (i * 80 < 3000 ? 1 : 2))
        }
        for (second, count) in [(6, 2), (7, 2), (9, 3), (21, 4), (52, 4)] {
            let target = start + .seconds(second)
            if second == 9 || second == 21 { #expect(await loader.replyRefresh?.deadline == target) }
            await time.advance(loader, by: target - time.now)
            #expect(server.requests.count - initial == count)
        }
        #expect(await loader.replyRefresh == nil)
        #expect(await loader.state.items.last == row)
    }

    @Test("복구 실패와 HTTP 503은 시작 기준 3·6·12초, 성공 뒤 3초", arguments: [false, true])
    func recoveryBackoff(http: Bool) async throws {
        let clock = ReplyTime()
        let start = clock.now
        let reads = LockedBox<[Duration]>([])
        let server = MockServer()
        server.stub(.json(503, #"{"detail":"busy"}"#))
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let loader = PageLoader<Message>(replyClock: clock.clock) { request in
            let elapsed = clock.now - start
            let initial = reads.withLock { $0.append(elapsed); return $0.count == 1 }
            if initial { return Page(items: [message("r", seq: 2, text: "앞")], page: PageInfo(limit: 20)) }
            if elapsed < .seconds(22) {
                if http { return try await client.messages(topicID: "topic_1", limit: request.limit, before: nil, after: nil) }
                throw URLError(.timedOut)
            }
            return Page(items: [message("r", seq: 2, text: "앞뒤")], page: PageInfo(limit: 20))
        }
        await loader.loadInitial()
        var previous = "앞"
        for i in 1...370 {
            await loader.apply(piece(i, "뒤"), topicID: "topic_1")
            await clock.advance(loader, by: .milliseconds(100))
            let seen = await loader.state.items.last?.text ?? ""
            #expect(seen.hasPrefix(previous))
            previous = seen
            if i == 340 { #expect(seen == "앞뒤") }
        }
        let actual = reads.withLock { Array($0.dropFirst()) }
        print("BACKOFF", http, actual.count, actual.prefix(8))
        #expect(actual == [0, 3, 9, 21, 33, 36].map { Duration.seconds($0) })
        if http { #expect(server.requests.count == 4) }
        await loader.stopReplyRecovery()
    }

    @Test("주제 재진입·재연결·다른 답 시작은 조회 간격을 초기화하지 않고 완료 본문은 즉시 보인다")
    func keepRepairDeadline() async {
        let time = ReplyTime()
        let clock = time.clock
        let start = time.now
        let reads = LockedBox<[Duration]>([])
        func open() async -> PageLoader<Message> {
            let loader = PageLoader<Message>(replyClock: clock) { _ in
                reads.withLock { $0.append(time.now - start) }
                return Page(items: [message("r", seq: 2, text: "가")], page: PageInfo(limit: 20))
            }
            await loader.loadInitial()
            return loader
        }
        let first = await open()
        await first.apply(piece(1, "나"), topicID: "topic_1")
        await time.advance(first, by: .milliseconds(100))
        await first.stopReplyRecovery()
        let next = await open()
        await next.apply(piece(1, "나"), topicID: "topic_1")
        await time.advance(next, by: .milliseconds(100))
        await next.reload()
        await next.apply(piece(1, "나"), topicID: "topic_1")
        let done = message("r", seq: 2, text: "가나다", state: .completed)
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .done, replyMessageID: "r")
        for _ in 0..<3 {
            await next.apply(.messageCompleted(.init(topicID: "topic_1", message: done, delivery: delivery)), topicID: "topic_1")
            #expect(await next.state.items.last == done)
        }
        await next.apply(.messageCreated(.init(topicID: "topic_1", message: message("new", seq: 3),
                                              deliveries: [])), topicID: "topic_1")
        await time.advance(next, by: .seconds(3))
        // 처음 열기 두 번과 명시적인 재연결 목록 한 번을 제외한 복구는 0·3초뿐이다.
        #expect(reads.withLock { $0 } == [.zero, .zero, .milliseconds(100), .milliseconds(200), .seconds(3)])
        #expect(await next.state.items.first == done)
    }

    @Test("앞 글을 놓친 채 최종 답이 오면 실패 대기 중에도 마지막 목록은 곧바로 확인한다", arguments: [false, true])
    func finalSplitDuringBackoff(inFlight: Bool) async {
        let time = ReplyTime()
        let reads = LockedBox(0)
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let (release, gate) = AsyncStream.makeStream(of: Void.self)
        let final = message("r", seq: 4, text: "마지막", state: .completed)
        let loader = PageLoader<Message>(replyClock: time.clock) { _ in
            switch reads.withLock({ $0 += 1; return $0 }) {
            case 1: return Page(items: [message("r", seq: 2, text: "앞")], page: PageInfo(limit: 20))
            case 2: throw URLError(.timedOut)
            case 3:
                signal.finish()
                for await _ in release {}
                throw URLError(.timedOut)
            default:
                var part = message("p", seq: 2, text: "앞부분", state: .completed)
                part.replyPart = true
                return Page(items: [part, final], page: PageInfo(limit: 20))
            }
        }
        await loader.loadInitial()
        await loader.apply(piece(2, "분"), topicID: "topic_1")
        let advancing = Task { await time.advance(loader, by: .seconds(4)) }
        for await _ in entered {}
        if !inFlight {
            gate.finish()
            await advancing.value
        }
        #expect(reads.withLock { $0 } == 3)
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .done, replyMessageID: "r")
        for _ in 0..<3 {
            await loader.apply(.messageCompleted(.init(topicID: "topic_1", message: final, delivery: delivery)), topicID: "topic_1")
        }
        gate.finish()
        await advancing.value
        await time.advance(loader, by: .zero)
        #expect(await loader.state.items.map(\.text) == ["앞부분", "마지막"])
        #expect(reads.withLock { $0 } == 4)
        await loader.stopReplyRecovery()
    }

    @Test func failedRepairStopsUntilAnotherEventAndChecksCompletion() async {
        let clock = ReplyTime()
        let reads = LockedBox(0)
        let loader = PageLoader<Message>(replyClock: clock.clock) { _ in
            let n = reads.withLock { $0 += 1; return $0 }
            if n > 1 { throw URLError(.timedOut) }
            return Page(items: [message("r", seq: 2)], page: PageInfo(limit: 20))
        }
        await loader.loadInitial()
        await loader.apply(piece(1, "나"), topicID: "topic_1")
        await clock.advance(loader, by: .seconds(60))
        #expect(reads.withLock { $0 } == 3)
        await loader.apply(piece(2, "다"), topicID: "topic_1")
        await clock.advance(loader, by: .seconds(60))
        #expect(reads.withLock { $0 } == 5)
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .done, replyMessageID: "r")
        let final = message("r", seq: 2, text: "가나다", state: .completed)
        await loader.apply(.messageCompleted(.init(topicID: "topic_1", message: final, delivery: delivery)), topicID: "topic_1")
        await clock.advance(loader, by: .seconds(60))
        #expect(reads.withLock { $0 } == 6)
        #expect(await loader.state.items.last?.text == final.text)
    }

    @Test(arguments: [false, true]) func slowHundred(repeating: Bool) async throws {
        actor Server {
            var text = "처음"
            var reads = 0
            func add(_ part: String) { text += part }
            func read() -> String { reads += 1; return text }
        }
        let clock = ReplyTime()
        let server = Server()
        if repeating { await server.add("가가가") }
        let messages = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 10), replyClock: clock.clock) { request in
            if let cursor = request.before {
                return Page(items: [message(cursor, seq: cursor == "old" ? 2 : 1, state: .completed)],
                            page: PageInfo(limit: 10, before: cursor == "old" ? "older" : "more"))
            }
            return Page(items: [message("r", seq: 4, text: await server.read())], page: PageInfo(limit: 10, before: "old"))
        }
        await messages.loadInitial()
        await messages.reload()
        await messages.loadAbove()
        await messages.loadAbove()
        let before = await server.reads
        var previous = await server.text
        for i in 1...100 {
            let part = repeating ? "가" : "〈\(i)〉"
            await server.add(part)
            await messages.apply(piece(i, part), topicID: "topic_1")
            await clock.advance(messages, by: .milliseconds(450))
            let expected = await server.text
            let visible = await messages.state.items.last?.text ?? ""
            #expect(expected.utf8.starts(with: visible.utf8))
            #expect(visible.utf8.starts(with: previous.utf8))
            previous = visible
        }
        let reads = await server.reads - before
        print("slowHundred repeating =", repeating, "recovery GETs =", reads)
        #expect((16...19).contains(reads))
        #expect(await messages.state.items.map(\.id) == ["older", "old", "r"])
        #expect(await messages.state.hasMoreAbove)
        let full = await server.text
        let done = message("r", seq: 4, text: full, state: .completed)
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .done, replyMessageID: "r")
        await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: done, delivery: delivery)), topicID: "topic_1")
        #expect(await messages.state.items.last?.text == full)
    }

    // 원문을 유니코드 스칼라 사이에서 자른다. 페이지가 아직 오지 않은 조각까지 담는 경우도 만든다.
    @Test(arguments: Array(0..<48) + Array(7103..<7199))
    func delayedFragments(seed: Int) async throws {
        let sample = seed < 7103 ? "안녕가👩‍💻가나가나👩‍💻👩‍💻끝" : "가👩‍💻가가가👨‍👨‍👧‍👦🇰🇷가👩‍💻끝"
        let original = seed % 3 == 0 ? "가가가가가가가가가가가가끝" : sample
        var parts = [String]()
        var random = UInt64(seed + 1)
        for scalar in original.unicodeScalars {
            random = seed < 7103 ? random &* 6364136223846793005 &+ 1 : random &* 2862933555777941757 &+ 3037000493
            if parts.isEmpty || random >> 63 == 0 { parts.append("") }
            parts[parts.count - 1].unicodeScalars.append(scalar)
        }
        let start = seed % min(4, parts.count)
        let first = min(parts.count, start + seed / 4 % 3)
        let sent = min(parts.count, start + 1 + seed / 12 % 2)
        let stored = min(parts.count, max(first, sent) + seed / 8 % 3)
        let initial = parts.prefix(first).joined()
        let latest = parts.prefix(stored).joined()
        actor Source {
            var recovering = false
            var started = false
            var held = true
            func enable() { recovering = true }
            func release() { held = false }
            func read(_ initial: String, _ latest: String) async throws -> String {
                guard recovering else { return initial }
                started = true
                while held { try await Task.sleep(for: .milliseconds(5)) }
                return latest
            }
        }
        let server = Source()
        let messages = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            let text = try await server.read(initial, latest)
            return Page(items: [message("r", seq: 4, text: text)], page: PageInfo(limit: 10))
        }
        await messages.loadInitial()
        if seed % 2 == 1 || seed % 5 == 0 { await messages.reload() }
        await server.enable()
        var previous = initial
        func check() async {
            let visible = await messages.state.items.last?.text ?? ""
            #expect(original.utf8.starts(with: visible.utf8))
            #expect(visible.utf8.starts(with: previous.utf8))
            previous = visible
        }
        for i in start..<sent {
            await messages.apply(piece(i, parts[i]), topicID: "topic_1")
            await check()
        }
        if start > 0 {
            for _ in 0..<200 {
                if await server.started { break }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let during = min(parts.count, sent + seed % 4)
        for i in sent..<during {
            await messages.apply(piece(i, parts[i]), topicID: "topic_1")
            await check()
        }
        await server.release()
        if start > 0 {
            for _ in 0..<100 {
                await check()
                if previous.utf8.count >= latest.utf8.count { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(previous.utf8.count >= latest.utf8.count)
        }
        for i in during..<parts.count {
            await messages.apply(piece(i, parts[i]), topicID: "topic_1")
            await check()
        }
        let done = message("r", seq: 4, text: original, state: .completed)
        let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                state: .done, replyMessageID: "r")
        await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: done, delivery: delivery)), topicID: "topic_1")
        await check()
        #expect(previous.utf8.elementsEqual(original.utf8))
    }

    @Test func splitAcrossPagesReplacesTheOldPositionOnlyOnce() async throws {
        actor Source {
            var reads = 0
            func page(_ request: PageRequest) -> Page<Message> {
                reads += 1
                if reads == 1 {
                    return Page(items: [message("r", seq: 2, text: "앞")], page: PageInfo(limit: 1, before: "past"))
                }
                if request.before == "bridge" {
                    var part = message("p", seq: 2, text: "앞", state: .completed)
                    part.replyPart = true
                    return Page(items: [part], page: PageInfo(limit: 1, before: "past", after: "next"))
                }
                return Page(items: [message("r", seq: 4, text: "뒤")], page: PageInfo(limit: 1, before: "bridge"))
            }
        }
        let source = Source()
        let clock = ReplyTime()
        let loader = PageLoader<Message>(replyClock: clock.clock) { await source.page($0) }
        await loader.loadInitial()
        await loader.apply(piece(2, "뒤"), topicID: "topic_1")
        await clock.advance(loader, by: .seconds(3))
        #expect(await loader.state.items.map(\.id) == ["p"])
        #expect(await loader.state.hasMoreBelow)
        await loader.loadBelow()
        #expect(await loader.state.items.map(\.text) == ["앞", "뒤"])
    }

    @Test func detachedLatestDoesNotMakeAHole() async throws {
        actor Source {
            var reads = 0
            func page(_ before: String?) -> Page<Message> {
                reads += 1
                if reads == 1 {
                    return Page(items: [message("r", seq: 4, text: "가")], page: PageInfo(limit: 1, before: "past"))
                }
                if before == "bridge" {
                    return Page(items: [message("r", seq: 4, text: "가나")], page: PageInfo(limit: 1, before: "past", after: "next"))
                }
                return Page(items: [message("later", seq: 12, state: .completed)], page: PageInfo(limit: 1, before: "bridge"))
            }
        }
        let clock = ReplyTime()
        let server = Source()
        let messages = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 1), replyClock: clock.clock) {
            await server.page($0.before)
        }
        await messages.loadInitial()
        await messages.apply(piece(1, "나"), topicID: "topic_1")
        await clock.advance(messages, by: .zero)
        #expect(await messages.state.items.map(\.id) == ["r"])
        await clock.advance(messages, by: .seconds(3))
        #expect(await server.reads == 3)
        #expect(await messages.state.items.last?.text == "가나")
        #expect(await messages.state.hasMoreAbove)
        #expect(await messages.state.hasMoreBelow)
    }

    @Test func reviewFirstPage() async {
        let messages = await loader([message("r", seq: 4, text: "가나")])
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1", authorProfile: "atlas", index: 1, text: "나")), topicID: "topic_1")
        print("FIRST", await messages.state.items.map(\.text))
        #expect(await messages.state.items.last?.text == "가나")
    }

    @Test func reviewHistoryAndBurst() async throws {
        actor Source {
            var value = "가"
            func advance() { value += "가" }
        }
        let source = Source()
        let messages = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 10)) { request in
            if request.before != nil {
                return Page(items: [message("history", seq: 1)], page: PageInfo(limit: 10))
            }
            return Page(items: [message("r", seq: 4, text: await source.value)], page: PageInfo(limit: 10, before: "older"))
        }
        await messages.loadInitial()
        await messages.reload()
        await messages.loadAbove()
        #expect(await messages.state.items.first?.id == "history")
        for i in 1...4 {
            await source.advance()
            await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1", authorProfile: "atlas", index: i, text: "가")), topicID: "topic_1")
            try await Task.sleep(for: .milliseconds(450))
            print("STEP", i, await messages.state.generation, await messages.state.items.map(\.id), await messages.state.items.last?.text ?? "")
        }
        #expect(await messages.state.items.first?.id == "history")
        #expect(await messages.state.generation <= 3)
    }
    @Test func reviewUnicode() async {
        let parts = ["ᄀ","ᅡ","👩","‍","💻","👩","‍","💻"]
        let messages = await loader([message("r", seq: 4, text: parts.prefix(4).joined())])
        await messages.reload()
        for (i,t) in parts.enumerated() {
            await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1", authorProfile: "atlas", index: i, text: t)), topicID: "topic_1")
        }
        #expect(await messages.state.items.last?.text == parts.joined())
    }

    private func loader<T: Identifiable & Sendable>(_ items: [T], before: String? = nil, after: String? = nil, counts: TopicCounts? = nil) async -> PageLoader<T>
    where T.ID: Sendable {
        let loader = PageLoader<T>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: items, page: PageInfo(limit: 10, before: before, after: after), counts: counts)
        }
        await loader.loadInitial()
        return loader
    }

    @Test("재조회한 본문과 0번부터 겹친 조각은 한 번만, 이후 같은 글은 그대로")
    func indexedOverlap() async {
        let messages = await loader([message("r", seq: 4, text: "셋넷")])
        await messages.reload()
        let running = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                               state: .running, replyMessageID: "r")
        await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: message("r", seq: 4),
                                                                    delivery: running)), topicID: "topic_1")
        for (index, text, expected) in [(0, "셋", "셋넷"), (1, "넷", "셋넷"), (1, "넷", "셋넷"), (2, "넷", "셋넷넷")] {
            await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1",
                                                                authorProfile: "atlas", index: index, text: text)), topicID: "topic_1")
            #expect(await messages.state.items.last?.text == expected)
        }
    }

    @Test("재조회 뒤 중간 번호로 시작하면 목록에 이미 든 조각을 임의로 덧붙이지 않는다")
    func unknownDeltaBoundary() async {
        let messages = await loader([message("r", seq: 4, text: "셋넷")])
        await messages.reload()
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1",
                                                            authorProfile: "atlas", index: 1, text: "넷")), topicID: "topic_1")
        #expect(await messages.state.items.last?.text == "셋넷")
    }

    @Test("최종 답 뒤에 늦은 조각이 붙지 않는다")
    func finishedIgnoresLateDelta() async {
        let messages = await loader([message("r", seq: 4, text: "끝", state: .completed)])
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1",
                                                            authorProfile: "atlas", index: 0, text: "끝")), topicID: "topic_1")
        #expect(await messages.state.items.last?.text == "끝")
    }

    @Test("끼워 넣기 뒤 앞부분은 제자리에 남고 중간 갱신 재생은 새 답을 지우지 않는다", arguments: [false, true])
    func splitReply(_ between: Bool) async throws {
        func user(_ id: String, _ seq: Int) -> Message {
            Message(id: id, topicID: "topic_1", seq: seq, authorKind: .user, text: id, state: .completed, createdAt: "")
        }
        let messages = await loader([user("A", 1), message("r", seq: 2, text: "하나둘")])
        func add(_ item: Message) async {
            await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: item, deliveries: [])), topicID: "topic_1")
        }
        func update(_ item: Message) async {
            let delivery = Delivery(id: "dlv_1", messageID: "A", recipientProfile: "atlas", topicSessionID: "tsess_1",
                                    state: item.state == .streaming ? .running : .done, replyMessageID: "r")
            await messages.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: item, delivery: delivery)), topicID: "topic_1")
        }
        await add(user("B", 3))
        if !between { await add(user("C", 4)) }
        let reset = message("r", seq: 5)
        await update(reset)
        await add(message("p", seq: 2, text: "하나둘", state: .completed))
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "r", deliveryID: "dlv_1",
                                                            authorProfile: "atlas", index: 0, text: "셋")), topicID: "topic_1")
        await update(reset)
        #expect(await messages.state.items.last?.text == "셋")
        if between {
            await add(user("C", 6))
            await update(message("r", seq: 7))
            await add(message("q", seq: 5, text: "셋", state: .completed))
        }
        await update(message("r", seq: between ? 7 : 5, text: between ? "끝" : "셋끝", state: .completed))
        await update(reset)
        let expected = between ? ["A", "하나둘", "B", "셋", "C", "끝"] : ["A", "하나둘", "B", "C", "셋끝"]
        #expect(await messages.state.items.map(\.text) == expected)
    }

    @Test("통화의 첫 공개 시각과 순번을 반영하고 늦은 시작 이벤트로 되돌리지 않는다")
    func firstPublicTime() async {
        let original = message("r", seq: 1)
        let messages = await loader([original])
        var shown = original
        shown.seq = 3
        shown.createdAt = "2026-01-01T00:00:10Z"
        for item in [shown, original] {
            await messages.apply(.messageCreated(MessageCreatedData(topicID: "topic_1", message: item, deliveries: [])), topicID: "topic_1")
        }
        #expect(await messages.state.items == [shown])
    }

    @Test("앞부분 표시는 재조회와 인코딩 뒤에도 유지한다")
    func replyPartRoundTrip() throws {
        let part = try decode(Message.self, #"{"id":"p","topic_id":"topic_1","seq":2,"author_kind":"agent","author_profile":"atlas","delivery_id":"dlv_1","text":"먼저","state":"completed","cleared":false,"created_at":"","reply_part":true}"#)
        #expect(part.replyPart)
        #expect(try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(part)) == part)
        #expect(!message("r", seq: 4).replyPart)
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
        // 이 시험은 이미 0번을 받은 답의 이동을 확인한다. 중간부터 받은 경우는 reviewFirstPage에서 다룬다.
        await messages.apply(.messageDelta(MessageDeltaData(topicID: "topic_1", messageID: "a1", deliveryID: "dlv_1", authorProfile: "atlas", index: 0, text: "앞")), topicID: "topic_1")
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

import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 6단계 — 전송 확장(client_message_id·attachments·mode), 첨부 업로드, 중단,
// 활동(Activity)과 이벤트 message.activity, 새 오류 코드 3개, 새 상수. 모의 전송이 잡은 실제 요청으로 확인한다.

private func activity(
    _ id: String, kind: ActivityKind = .tool, state: ActivityState = .running, start: String = "2026-01-01T00:00:00Z"
) -> Activity {
    Activity(
        id: id, kind: kind, name: "web_search", label: "web_search", context: nil, state: state,
        startedAt: start, endedAt: state == .running ? nil : "2026-01-01T00:00:05Z")
}

private func agentMessage(_ id: String = "msg_1", activities: [Activity] = []) -> Message {
    Message(
        id: id, topicID: "topic_1", seq: 2, authorKind: .agent, authorProfile: "atlas", deliveryID: "dlv_1",
        text: "", state: .streaming, createdAt: "2026-01-01T00:00:00Z", activities: activities)
}

private let sendResultJSON = """
{"message": {"id": "msg_1", "topic_id": "topic_1", "seq": 1, "author_kind": "user", "author_profile": null,
 "delivery_id": null, "text": "안녕", "state": "completed", "recipients": ["atlas"], "cleared": false, "error": null,
 "created_at": "2026-01-01T00:00:00Z", "completed_at": "2026-01-01T00:00:00Z",
 "activities": [], "activities_truncated": false},
 "deliveries": [], "recipient_rule": "mention"}
"""

@Suite("전송·첨부·중단 요청(6단계)", .serialized)
struct SendAttachmentInterruptTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    @Test("sendMessage: 새 인자를 안 주면 본문은 {text}(+to)뿐이다(키 생략)")
    func sendOmitsNilKeys() async throws {
        let (plugin, server) = client(.json(201, sendResultJSON))
        _ = try await plugin.sendMessage(topicID: "topic_1", text: "안녕")
        _ = try await plugin.sendMessage(topicID: "topic_1", text: "안녕", to: ["atlas"])
        let bodies = server.requests.map(\.bodyJSON)
        #expect(bodies[0] == .object(["text": .string("안녕")]))
        #expect(bodies[1] == .object(["text": .string("안녕"), "to": .array([.string("atlas")])]))
        #expect(server.requests.allSatisfy { $0.method == "POST" && $0.path == "/api/plugins/hejo_app/topics/topic_1/messages" })
    }

    @Test("sendMessage: client_message_id·attachments·mode가 본문에 나가고 응답이 디코드된다")
    func sendWithAllFields() async throws {
        let (plugin, server) = client(.json(201, sendResultJSON))
        let result = try await plugin.sendMessage(
            topicID: "topic_1", text: "안녕", to: ["atlas"], clientMessageID: "cmid_1",
            attachments: ["att_1", "att_2"], mode: .steer)
        #expect(server.requests.count == 1)
        #expect(server.requests[0].bodyJSON == .object([
            "text": .string("안녕"), "to": .array([.string("atlas")]), "client_message_id": .string("cmid_1"),
            "attachments": .array([.string("att_1"), .string("att_2")]), "mode": .string("steer"),
        ]))
        #expect(result.message.id == "msg_1")
        // 이전 서버는 첨부 ID를 받아도 응답에 메타데이터를 넣지 않는다.
        #expect(result.message.attachments == nil)
        #expect(try encodedJSON(result.message)["attachments"] == nil)
        #expect(result.recipientRule == .mention)
    }

    @Test("sendMessage: mode는 queue·steer 문자열로 나간다")
    func sendModeRawValues() async throws {
        let (plugin, server) = client(.json(201, sendResultJSON))
        _ = try await plugin.sendMessage(topicID: "topic_1", text: "a", mode: .queue)
        _ = try await plugin.sendMessage(topicID: "topic_1", text: "a", mode: .steer)
        #expect(server.requests.map { $0.bodyJSON?["mode"] } == [.string("queue"), .string("steer")])
    }

    @Test("uploadAttachment: POST /topics/{id}/attachments에 base64 본문, 응답은 Attachment")
    func uploadSendsBase64() async throws {
        let (plugin, server) = client(.json(
            201, "{\"id\":\"att_1\",\"name\":\"a.png\",\"mime\":\"image/png\",\"size\":3,\"kind\":\"image\"}"))
        let attachment = try await plugin.uploadAttachment(
            topicID: "topic_1", name: "a.png", mime: "image/png", data: Data([1, 2, 3]))
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/topics/topic_1/attachments")
        #expect(request.bodyJSON == .object([
            "name": .string("a.png"), "mime": .string("image/png"), "data_base64": .string("AQID"),
        ]))
        #expect(attachment == Attachment(id: "att_1", name: "a.png", mime: "image/png", size: 3, kind: .image))
        #expect(attachment.id == "att_1")
    }

    @Test("uploadAttachment: 파일 종류와 id 경로 인코딩")
    func uploadFileKind() async throws {
        let (plugin, server) = client(.json(
            201, "{\"id\":\"att_2\",\"name\":\"r.pdf\",\"mime\":\"application/pdf\",\"size\":0,\"kind\":\"file\"}"))
        let attachment = try await plugin.uploadAttachment(
            topicID: "topic/with slash", name: "r.pdf", mime: "application/pdf", data: Data())
        #expect(attachment.kind == .file)
        #expect(server.requests[0].url.absoluteString.hasSuffix("/topics/topic%2Fwith%20slash/attachments"))
    }

    @Test("uploadAttachment: 16 MiB 초과는 413 attachment_too_large → .attachmentTooLarge, 요청 한 번(재시도 없음)")
    func uploadTooLarge() async throws {
        let (plugin, server) = client(.json(
            413, "{\"error\":{\"code\":\"attachment_too_large\",\"message\":\"크다\",\"details\":{\"max_bytes\":16777216}}}"))
        let big = Data(count: ContractConstants.attachmentMaxBytes + 1)
        do {
            _ = try await plugin.uploadAttachment(topicID: "topic_1", name: "big.bin", mime: "application/octet-stream", data: big)
            Issue.record("오류가 나야 한다")
        } catch let error as HejoError {
            guard case .attachmentTooLarge(let message) = error else { Issue.record("\(error)"); return }
            #expect(message.code == "attachment_too_large")
            #expect(message.details["max_bytes"] == .number(16_777_216))
        }
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        let sent = try #require(request.bodyJSON?["data_base64"]?.stringValue)
        #expect(Data(base64Encoded: sent)?.count == big.count)
    }

    @Test("interrupt: profiles가 없으면 본문 {}, 있으면 {profiles:[…]}")
    func interruptBodies() async throws {
        let (plugin, server) = client(.json(200, "{\"interrupted\":[\"dlv_1\",\"dlv_2\"]}"))
        let all = try await plugin.interrupt(topicID: "topic_1")
        let some = try await plugin.interrupt(topicID: "topic_1", profiles: ["atlas"])
        #expect(all == InterruptResult(interrupted: ["dlv_1", "dlv_2"]))
        #expect(some.interrupted == ["dlv_1", "dlv_2"])
        #expect(server.requests.allSatisfy { $0.method == "POST" && $0.path == "/api/plugins/hejo_app/topics/topic_1/interrupt" })
        #expect(server.requests[0].bodyJSON == .object([:]))
        #expect(String(decoding: server.requests[0].body, as: UTF8.self) == "{}")
        #expect(server.requests[1].bodyJSON == .object(["profiles": .array([.string("atlas")])]))
    }

    @Test("interrupt: 대상이 없으면 오류가 아니라 빈 배열, 없는 주제는 .notFound(.topic)")
    func interruptNoneAndMissing() async throws {
        let (none, _) = client(.json(200, "{\"interrupted\":[]}"))
        #expect(try await none.interrupt(topicID: "topic_1").interrupted.isEmpty)
        let (missing, _) = client(.json(404, "{\"error\":{\"code\":\"topic_not_found\",\"message\":\"x\",\"details\":{}}}"))
        do {
            _ = try await missing.interrupt(topicID: "topic_missing")
            Issue.record("오류가 나야 한다")
        } catch let error as HejoError {
            guard case .notFound(.topic, _) = error else { Issue.record("\(error)"); return }
        }
    }
}

@Suite("활동·첨부 모델(6단계)")
struct ActivityModelTests {
    @Test("검색 답 완료를 두 번 받아도 목록을 다시 열었을 때와 같은 사진 한 장만 남는다")
    func searchAttachmentOnCompletion() async throws {
        let example = try ExampleFiles.load("plugin", "event-message-completed-search.json")
        let data = try JSONEncoder().encode(try #require(example.object["data"]))
        let event = try HejoEvent.decode(name: "message.completed", data: data)
        let list = try ExampleFiles.load("plugin", "messages-list-search.json")
        let body = try JSONEncoder().encode(try #require(list.object["response"]))
        let page = try JSONDecoder().decode(Page<Message>.self, from: body)
        let reply = try #require(page.items.last)
        #expect(reply.attachments == [
            Attachment(id: "att_example_78", name: "검색 결과.jpg", mime: "image/jpeg", size: 32768, kind: .image)
        ])
        let loader = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 2)) { _ in
            var streaming = reply
            streaming.state = .streaming
            streaming.attachments = nil
            return Page(items: [streaming], page: page.page, counts: nil)
        }
        await loader.loadInitial()
        await loader.apply(event, topicID: reply.topicID)
        await loader.apply(event, topicID: reply.topicID)
        #expect(await loader.state.items == [reply])
    }

    @Test("Message는 첨부를 전송 순서대로 유지하고 빈 목록은 생략한다")
    func messageAttachments() throws {
        let files = [
            Attachment(id: "att_2", name: "z.pdf", mime: "application/pdf", size: 16, kind: .file),
            Attachment(id: "att_1", name: "a.png", mime: "image/png", size: 8, kind: .image),
        ]
        var message = Message(
            id: "m", topicID: "t", seq: 1, authorKind: .user, text: "비교해줘", state: .completed,
            createdAt: "2026-01-01T00:00:00Z", attachments: files)
        let data = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(Message.self, from: data)
        #expect(decoded.attachments == files)
        message.attachments = []
        #expect(try encodedJSON(message)["attachments"] == nil)
    }

    @Test("Message: activities·activities_truncated 키가 없으면 []/false로 읽는다")
    func messageDecodesWithoutActivityKeys() throws {
        let json = """
        {"id":"m","topic_id":"t","seq":1,"author_kind":"agent","author_profile":"atlas","delivery_id":"d","text":"x",
         "state":"completed","recipients":null,"cleared":false,"error":null,
         "created_at":"2026-01-01T00:00:00Z","completed_at":null}
        """
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        #expect(message.activities.isEmpty)
        #expect(message.activitiesTruncated == false)
    }

    @Test("Message: 직렬화에는 두 키가 항상 나온다")
    func messageAlwaysEncodesActivityKeys() throws {
        let plain = try encodedJSON(agentMessage())
        #expect(plain["activities"] == .array([]))
        #expect(plain["activities_truncated"] == .bool(false))
        var truncated = agentMessage(activities: [activity("act_1", state: .done)])
        truncated.activitiesTruncated = true
        let value = try encodedJSON(truncated)
        #expect(value["activities_truncated"] == .bool(true))
        guard case .array(let list)? = value["activities"] else { Issue.record("activities"); return }
        #expect(list.count == 1)
        let back = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(truncated))
        #expect(back == truncated)
    }

    @Test("Activity: 모든 키가 항상 나오고(null 포함) started_at·ended_at 이름을 쓴다")
    func activityCodingKeys() throws {
        let running = try encodedJSON(activity("act_1"))
        #expect(running == .object([
            "id": .string("act_1"), "kind": .string("tool"), "name": .string("web_search"),
            "label": .string("web_search"), "context": .null, "state": .string("running"),
            "started_at": .string("2026-01-01T00:00:00Z"), "ended_at": .null,
        ]))
        let json = """
        {"id":"act_2","kind":"thinking","name":"thinking","label":"생각 중","context":null,"state":"done",
         "started_at":"2026-01-01T00:00:00Z","ended_at":"2026-01-01T00:00:03Z"}
        """
        let decoded = try JSONDecoder().decode(Activity.self, from: Data(json.utf8))
        #expect(decoded.kind == .thinking && decoded.state == .done)
        #expect(decoded.endedAt == "2026-01-01T00:00:03Z")
        #expect(decoded.id == "act_2")
    }

    @Test("Activity: 모르는 kind·state는 디코드 오류다(조용히 바꾸지 않는다)")
    func activityRejectsUnknownEnums() {
        let json = """
        {"id":"a","kind":"magic","name":"n","label":"l","context":null,"state":"running","started_at":"t","ended_at":null}
        """
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Activity.self, from: Data(json.utf8)) }
    }

    @Test("새 상수 값")
    func constants() {
        #expect(ContractConstants.attachmentMaxBytes == 16 * 1024 * 1024)
        #expect(ContractConstants.attachmentMaxImages == 10)
        #expect(ContractConstants.attachmentMaxTotal == 20)
        #expect(ContractConstants.activityContextMax == 120)
        #expect(ContractConstants.activitiesMax == 50)
    }
}

@Suite("활동 병합 규칙")
struct ActivityMergeTests {
    @Test("없는 id는 끝에 더하고, 같은 id는 그 자리에서 바꾼다(순서 유지)")
    func upsertById() {
        var message = agentMessage()
        ActivityMerge.merging(activity("a1"), into: &message)
        ActivityMerge.merging(activity("a2", kind: .skill), into: &message)
        ActivityMerge.merging(activity("a1", state: .done), into: &message)
        #expect(message.activities.map(\.id) == ["a1", "a2"])
        #expect(message.activities[0].state == .done)
        #expect(message.activities[0].endedAt != nil)
        #expect(message.activities[1].kind == .skill)
        #expect(message.activitiesTruncated == false)
    }

    @Test("50개까지는 그대로, 51번째부터 오래된 것을 버리고 activitiesTruncated가 켜진다")
    func truncatesOldest() {
        var message = agentMessage()
        for i in 1...50 { ActivityMerge.merging(activity("a\(i)"), into: &message) }
        #expect(message.activities.count == 50)
        #expect(message.activitiesTruncated == false)
        ActivityMerge.merging(activity("a51"), into: &message)
        #expect(message.activities.count == ContractConstants.activitiesMax)
        #expect(message.activities.first?.id == "a2")
        #expect(message.activities.last?.id == "a51")
        #expect(message.activitiesTruncated == true)
        // 이미 있는 활동의 갱신은 개수를 바꾸지 않고, 한 번 켜진 표시는 유지된다.
        ActivityMerge.merging(activity("a30", state: .done), into: &message)
        #expect(message.activities.count == 50)
        #expect(message.activitiesTruncated == true)
        // 버려진 id가 다시 오면 새 활동으로 끝에 붙는다.
        ActivityMerge.merging(activity("a1", state: .done), into: &message)
        #expect(message.activities.last?.id == "a1")
        #expect(message.activities.first?.id == "a3")
    }

    @Test("이미 50개로 잘려 온 메시지에 새 활동을 합쳐도 50개를 넘지 않는다")
    func neverExceedsMax() {
        var message = agentMessage(activities: (1...50).map { activity("x\($0)") })
        for i in 0..<10 { ActivityMerge.merging(activity("n\(i)"), into: &message) }
        #expect(message.activities.count == 50)
        #expect(message.activities.last?.id == "n9")
        #expect(message.activitiesTruncated)
    }
}

@Suite("message.activity 이벤트(6단계)")
struct MessageActivityEventTests {
    private let data = """
    {"topic_id":"topic_1","message_id":"msg_1","delivery_id":"dlv_1","author_profile":"atlas",
     "activity":{"id":"act_1","kind":"skill","name":"skill_view","label":"skill_view","context":"요약",
                 "state":"running","started_at":"2026-01-01T00:00:00Z","ended_at":null}}
    """

    @Test("이름 message.activity가 타입 있는 이벤트로 디코드된다")
    func decodes() throws {
        let event = try HejoEvent.decode(name: "message.activity", data: Data(data.utf8))
        guard case .messageActivity(let payload) = event else { Issue.record("\(event)"); return }
        #expect(event.name == "message.activity")
        #expect(payload.topicID == "topic_1" && payload.messageID == "msg_1")
        #expect(payload.deliveryID == "dlv_1" && payload.authorProfile == "atlas")
        #expect(payload.activity.kind == .skill && payload.activity.context == "요약")
        #expect(payload.activity.endedAt == nil)
    }

    @Test("data가 계약 모양이 아니면 .decoding이고, 모르는 이벤트 이름은 여전히 .unknown")
    func malformedAndUnknown() throws {
        #expect(throws: HejoError.self) { try HejoEvent.decode(name: "message.activity", data: Data("{}".utf8)) }
        #expect(try HejoEvent.decode(name: "future.event", data: Data("{}".utf8)) == .unknown(name: "future.event"))
    }

    @Test("SSE 파서를 거쳐 PluginClient.events로 받는다")
    func throughStream() async throws {
        let compact = String(decoding: try JSONEncoder().encode(try JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))), as: UTF8.self)
        let body = "id: a1-1\nevent: message.activity\ndata: \(compact)\n\nid: a1-2\nevent: not.known.yet\ndata: {}\n\n"
        let server = MockServer()
        server.stub(.response(
            status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(body.utf8), chunkSize: 11))
        let plugin = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        var received: [StreamedEvent] = []
        for try await event in try await plugin.events() { received.append(event) }
        #expect(received.map(\.id) == ["a1-1", "a1-2"])
        #expect(received.map(\.event.name) == ["message.activity", "not.known.yet"])
    }

    @Test("목록 반영: 활동은 id로 합쳐지고, 다른 주제·없는 메시지는 무시하며, completed가 전체 메시지로 교체한다")
    func reducerMergesActivities() async {
        let loader = PageLoader<Message>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: [agentMessage("m1")], page: PageInfo(limit: 10, before: nil, after: nil), counts: nil)
        }
        await loader.loadInitial()
        func event(topic: String = "topic_1", message: String = "m1", _ a: Activity) -> HejoEvent {
            .messageActivity(MessageActivityData(
                topicID: topic, messageID: message, deliveryID: "dlv_1", authorProfile: "atlas", activity: a))
        }
        await loader.apply(event(activity("a1")), topicID: "topic_1")
        await loader.apply(event(activity("a1", state: .done)), topicID: "topic_1")
        await loader.apply(event(activity("a2", kind: .thinking)), topicID: "topic_1")
        await loader.apply(event(topic: "topic_other", activity("zz")), topicID: "topic_1")
        await loader.apply(event(message: "nope", activity("zz")), topicID: "topic_1")
        var items = await loader.state.items
        #expect(items.count == 1)
        #expect(items[0].activities.map(\.id) == ["a1", "a2"])
        #expect(items[0].activities[0].state == .done)

        var done = agentMessage("m1", activities: [activity("a1", state: .done), activity("a2", kind: .thinking, state: .done)])
        done.state = .completed
        let delivery = Delivery(id: "dlv_1", messageID: "m0", recipientProfile: "atlas", topicSessionID: "ts", state: .done, replyMessageID: "m1")
        await loader.apply(.messageCompleted(MessageCompletedData(topicID: "topic_1", message: done, delivery: delivery)), topicID: "topic_1")
        items = await loader.state.items
        #expect(items[0].state == .completed)
        #expect(items[0].activities.map(\.state) == [.done, .done])
    }
}

@Suite("새 오류 코드 분류(6단계)")
struct AttachmentErrorMappingTests {
    private func classify(_ status: Int, _ code: String) -> HejoError {
        let body = "{\"error\":{\"code\":\"\(code)\",\"message\":\"m\",\"details\":{\"k\":1}}}"
        return HejoError.classify(status: status, body: Data(body.utf8))
    }

    @Test("attachment_not_found 404 / attachment_too_large 413 / too_many_attachments 400")
    func codes() {
        guard case .notFound(.attachment, let a) = classify(404, "attachment_not_found") else { Issue.record("not_found"); return }
        guard case .attachmentTooLarge(let b) = classify(413, "attachment_too_large") else { Issue.record("too_large"); return }
        guard case .tooManyAttachments(let c) = classify(400, "too_many_attachments") else { Issue.record("too_many"); return }
        #expect(a.code == "attachment_not_found" && b.code == "attachment_too_large" && c.code == "too_many_attachments")
        #expect(c.details["k"] == .number(1))
        #expect(HejoError.attachmentTooLarge(b).serverMessage == b)
        #expect(HejoError.tooManyAttachments(c).serverMessage == c)
        #expect(HejoError.notFound(.attachment, a).serverMessage == a)
    }

    @Test("코드가 우선한다: 400의 invalid_request는 그대로 .invalidRequest, 코드 없는 413은 .http")
    func existingBehaviourUnchanged() {
        guard case .invalidRequest = classify(400, "invalid_request") else { Issue.record("invalid_request"); return }
        guard case .http(413, _) = HejoError.classify(status: 413, body: Data()) else { Issue.record("413"); return }
    }

    @Test("description에 코드가 아니라 서버 메시지를 쓴다")
    func descriptions() {
        #expect(HejoError.attachmentTooLarge(ServerMessage(code: "attachment_too_large", message: "첨부는 16 MiB까지")).description == "첨부는 16 MiB까지")
        #expect(HejoError.tooManyAttachments(ServerMessage(code: "too_many_attachments")).description == "too_many_attachments")
    }
}

// MARK: - 6단계 추가: 제목 바꾸기·직원 정보·다시 시도·대화 압축

@Suite("제목 바꾸기·직원 정보·다시 시도·압축 요청(6단계)", .serialized)
struct RenameAgentInfoRetryCompressTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private let topicJSON = """
    {"id":"topic_1","project_id":"proj_1","title":"새 제목","flight_no":1,"flight_code":"HJ001","status":"DEPARTED",
     "archived":false,"agents":[],"default_recipient":null,"pending_count":0,
     "created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","last_message_at":null}
    """

    @Test("renameTopic: PATCH /topics/{id} 본문 {title}")
    func rename() async throws {
        let (plugin, server) = client(.json(200, topicJSON))
        let topic = try await plugin.renameTopic(id: "topic_1", title: "새 제목")
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "PATCH")
        #expect(request.path == "/api/plugins/hejo_app/topics/topic_1")
        #expect(request.bodyJSON == .object(["title": .string("새 제목")]))
        #expect(topic.title == "새 제목")
    }

    @Test("agentInfo: GET /agents/{profile}, 본문 없음, 응답 디코드(role null 허용)")
    func agentInfo() async throws {
        let json = """
        {"profile":"atlas","display_name":"Atlas","role":null,
         "toolsets":[{"name":"web","configured":true,"enabled":true},{"name":"github","configured":false,"enabled":false}],
         "skills":[{"name":"code-review","enabled":false}]}
        """
        let (plugin, server) = client(.json(200, json))
        let info = try await plugin.agentInfo(profile: "atlas")
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/agents/atlas")
        #expect(request.body.isEmpty)
        #expect(info.displayName == "Atlas" && info.role == nil)
        #expect(info.toolsets == [
            AgentToolset(name: "web", configured: true, enabled: true),
            AgentToolset(name: "github", configured: false, enabled: false),
        ])
        #expect(info.skills == [AgentSkill(name: "code-review", enabled: false)])
        #expect(try encodedJSON(info)["role"] == .null)
        #expect(try encodedJSON(info)["display_name"] == .string("Atlas"))
    }

    @Test("retryDelivery: POST /deliveries/{id}/retry 본문 {}, recipient_rule retry로 디코드")
    func retry() async throws {
        let (plugin, server) = client(.json(201, sendResultJSON.replacingOccurrences(of: "\"mention\"", with: "\"retry\"")))
        let result = try await plugin.retryDelivery(id: "dlv_1")
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/deliveries/dlv_1/retry")
        #expect(String(decoding: request.body, as: UTF8.self) == "{}")
        #expect(result.recipientRule == .retry)
        #expect(try encodedJSON(result)["recipient_rule"] == .string("retry"))
    }

    @Test("compress: POST /topics/{id}/agents/{profile}/compress 본문 {}, 평평한 JSON에서 compressed와 컨텍스트를 읽는다")
    func compress() async throws {
        let json = """
        {"topic_id":"topic_1","profile":"atlas","compressed":true,"used":4200,"limit":200000,"percent":2,
         "estimated":false,"source":"hermes_usage","updated_at":"2026-01-01T00:30:00Z"}
        """
        let (plugin, server) = client(.json(200, json))
        let result = try await plugin.compress(topicID: "topic_1", profile: "atlas")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/topics/topic_1/agents/atlas/compress")
        #expect(String(decoding: request.body, as: UTF8.self) == "{}")
        #expect(result.compressed)
        #expect(result.context.used == 4200 && result.context.limit == 200_000 && result.context.percent == 2)
        #expect(result.context.source == .hermesUsage && result.context.topicID == "topic_1")
        // 다시 직렬화하면 같은 평평한 모양이다.
        let flat = try encodedJSON(result)
        #expect(flat["compressed"] == .bool(true) && flat["used"] == .number(4200) && flat["profile"] == .string("atlas"))
    }

    @Test("제한 시간: 압축은 720초, 고용은 60초, 나머지 변경은 15초")
    func requestTimeouts() async throws {
        let transport = ScheduleFakeTransport { _ in throw URLError(.notConnectedToInternet) }
        let plugin = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: transport)
        _ = try? await plugin.compress(topicID: "topic_1", profile: "atlas")
        _ = try? await plugin.hire(template: "researcher", name: "iris")
        _ = try? await plugin.renameTopic(id: "topic_1", title: "새 제목")
        _ = try? await plugin.retryDelivery(id: "dlv_1")
        #expect(transport.requests.compactMap(\.url?.lastPathComponent) == ["compress", "hire", "topic_1", "retry"])
        #expect(transport.requests.map(\.timeoutInterval) == [720, 60, 15, 15])
    }

    @Test("compress: 세션이 없으면 compressed false와 null 값들")
    func compressNoSession() async throws {
        let json = """
        {"topic_id":"topic_1","profile":"atlas","compressed":false,"used":null,"limit":null,"percent":null,
         "estimated":null,"source":null,"updated_at":null}
        """
        let (plugin, _) = client(.json(200, json))
        let result = try await plugin.compress(topicID: "topic_1", profile: "atlas")
        #expect(result.compressed == false)
        #expect(result.context == AgentContext(topicID: "topic_1", profile: "atlas"))
    }

    @Test("새 오류 코드: delivery_not_found 404, delivery_not_retryable·agent_busy 409")
    func errorCodes() {
        func classify(_ status: Int, _ code: String) -> HejoError {
            HejoError.classify(status: status, body: Data("{\"error\":{\"code\":\"\(code)\",\"message\":\"m\",\"details\":{}}}".utf8))
        }
        guard case .notFound(.delivery, _) = classify(404, "delivery_not_found") else { Issue.record("not_found"); return }
        guard case .conflict(.deliveryNotRetryable, _) = classify(409, "delivery_not_retryable") else { Issue.record("not_retryable"); return }
        guard case .conflict(.agentBusy, _) = classify(409, "agent_busy") else { Issue.record("agent_busy"); return }
    }

    @Test("topic.updated reason renamed: 디코드되고, 목록에서는 그 자리 교체이며 counts는 그대로다")
    func renamedEvent() async throws {
        let topicValue = try JSONDecoder().decode(Topic.self, from: Data(topicJSON.utf8))
        let data = """
        {"topic":\(topicJSON),"previous_status":"DEPARTED","reason":"renamed","takeoff":false}
        """
        let event = try HejoEvent.decode(name: "topic.updated", data: Data(data.utf8))
        guard case .topicUpdated(let payload) = event else { Issue.record("\(event)"); return }
        #expect(payload.reason == .renamed && payload.takeoff == false && payload.previousStatus == .departed)

        let old: Topic = {
            var t = topicValue
            t.title = "옛 제목"
            return t
        }()
        let loader = PageLoader<Topic>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: [old], page: PageInfo(limit: 10, before: nil, after: nil), counts: TopicCounts(all: 1, active: 0, done: 1))
        }
        await loader.loadInitial()
        await loader.apply(event, projectID: "proj_1")
        let state = await loader.state
        #expect(state.items.map(\.title) == ["새 제목"])
        #expect(state.counts == TopicCounts(all: 1, active: 0, done: 1))
    }
}

// MARK: - 6단계 추가 2: 프로젝트 작업 폴더·폴더 자동완성

@Suite("작업 폴더·폴더 자동완성(6단계)", .serialized)
struct WorkspaceTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private func projectJSON(workspace: String?) -> String {
        let key = workspace.map { ",\"workspace_path\":\"\($0)\"" } ?? ""
        return """
        {"id":"proj_1","name":"블로그","description":"","lead_profile":null,"status":"OPEN","topic_count":0,
         "members":[],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"\(key)}
        """
    }

    @Test("Project: workspace_path가 없으면 \"\", 있으면 읽고, 직렬화는 항상 낸다")
    func projectDecode() throws {
        let without = try JSONDecoder().decode(Project.self, from: Data(projectJSON(workspace: nil).utf8))
        #expect(without.workspacePath == "")
        let with = try JSONDecoder().decode(Project.self, from: Data(projectJSON(workspace: "/srv/example-home/HEJO/블로그").utf8))
        #expect(with.workspacePath == "/srv/example-home/HEJO/블로그")
        #expect(try encodedJSON(without)["workspace_path"] == .string(""))
        #expect(try encodedJSON(with)["workspace_path"] == .string("/srv/example-home/HEJO/블로그"))
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(with)) == with)
    }

    @Test("createProject: workspacePath는 workspace_path로 나가고, nil이면 키를 뺀다")
    func createBodies() async throws {
        let (plugin, server) = client(.json(201, projectJSON(workspace: "/srv/example-home/HEJO/블로그")))
        let project = try await plugin.createProject(name: "블로그", workspacePath: "~/HEJO/블로그")
        _ = try await plugin.createProject(name: "블로그")
        #expect(project.workspacePath == "/srv/example-home/HEJO/블로그")
        #expect(server.requests[0].method == "POST")
        #expect(server.requests[0].path == "/api/plugins/hejo_app/projects")
        #expect(server.requests[0].bodyJSON == .object(["name": .string("블로그"), "workspace_path": .string("~/HEJO/블로그")]))
        #expect(server.requests[1].bodyJSON == .object(["name": .string("블로그")]))
    }

    @Test("updateProject: workspacePath만 보낼 수 있고, 안 주면 키가 없다")
    func updateBodies() async throws {
        let (plugin, server) = client(.json(200, projectJSON(workspace: "/srv/example-home/HEJO/새폴더")))
        _ = try await plugin.updateProject(id: "proj_1", workspacePath: "/srv/example-home/HEJO/새폴더")
        _ = try await plugin.updateProject(id: "proj_1", name: "이름")
        #expect(server.requests[0].method == "PATCH")
        #expect(server.requests[0].path == "/api/plugins/hejo_app/projects/proj_1")
        #expect(server.requests[0].bodyJSON == .object(["workspace_path": .string("/srv/example-home/HEJO/새폴더")]))
        #expect(server.requests[1].bodyJSON == .object(["name": .string("이름")]))
    }

    @Test("fsComplete: GET /fs/complete?path=…, 응답 디코드(빈 목록·truncated 포함)")
    func fsComplete() async throws {
        let json = """
        {"path":"~/HEJO/b","items":[{"name":"blog","path":"/srv/example-home/HEJO/blog"},
         {"name":"book","path":"/srv/example-home/HEJO/book"}],"truncated":false}
        """
        let (plugin, server) = client(.json(200, json))
        let result = try await plugin.fsComplete(path: "~/HEJO/b")
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/fs/complete")
        #expect(request.queryItems == ["path": "~/HEJO/b"])
        #expect(request.body.isEmpty)
        #expect(result == FSCompletion(path: "~/HEJO/b", items: [
            FSEntry(name: "blog", path: "/srv/example-home/HEJO/blog"), FSEntry(name: "book", path: "/srv/example-home/HEJO/book"),
        ], truncated: false))

        let (empty, _) = client(.json(200, "{\"path\":\"~/none/x\",\"items\":[],\"truncated\":false}"))
        #expect(try await empty.fsComplete(path: "~/none/x").items.isEmpty)
    }

    @Test("오류 분류: invalid_workspace 400(이유 보존) · workspace_in_use 409")
    func errors() {
        func classify(_ status: Int, _ code: String, _ details: String) -> HejoError {
            HejoError.classify(
                status: status, body: Data("{\"error\":{\"code\":\"\(code)\",\"message\":\"m\",\"details\":\(details)}}".utf8))
        }
        guard case .invalidWorkspace(let a) = classify(400, "invalid_workspace", "{\"reason\":\"outside_home\"}") else {
            Issue.record("invalid_workspace"); return
        }
        #expect(a.details["reason"] == .string("outside_home"))
        #expect(HejoError.invalidWorkspace(a).serverMessage == a)
        guard case .conflict(.workspaceInUse, let b) = classify(409, "workspace_in_use", "{\"project_id\":\"proj_2\"}") else {
            Issue.record("workspace_in_use"); return
        }
        #expect(b.details["project_id"] == .string("proj_2"))
        guard case .invalidRequest = classify(400, "invalid_request", "{}") else { Issue.record("invalid_request"); return }
    }
}

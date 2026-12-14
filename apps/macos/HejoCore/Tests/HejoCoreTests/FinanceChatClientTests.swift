import Testing
@testable import HejoCore

@Suite("금융 담당 대화")
struct FinanceChatClientTests {
    @Test("대화 상태는 금융 경로에서 담당자와 메시지를 순서대로 받는다")
    func state() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, """
        {"rows":[{"type":"chat_state","revision":"1","profile":"a","consent":"false","engine":"local"},
        {"type":"chat_agent","profile":"a","name":"담당자"},
        {"type":"chat_message","id":"1","role":"user","month":"2026-01","text":"합계?"}]}
        """))
        let response = try await client.financeChat(.state)
        #expect(response.rows.map { $0["type"] } == ["chat_state", "chat_agent", "chat_message"])
        #expect(response.rows.first?["consent"] == "false")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/finance")
        #expect(request.bodyJSON == .object(["action": .string("chat_state")]))
    }

    @Test("변경 명령은 허용된 문자열 필드만 보내며 빈 담당자와 전송 거부를 보존한다")
    func changes() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let cases: [(FinanceChatCommand, [String: String])] = [
            (.assign(revision: "0", profile: "a"), ["action": "chat_assign", "revision": "0", "profile": "a"]),
            (.topics(revision: "1"), ["action": "chat_topics", "revision": "1"]),
            (.select(revision: "1", topicID: "a"), ["action": "chat_select", "revision": "1", "topic_id": "a"]),
            (.complete(revision: "1", topicID: "a"), ["action": "chat_complete", "revision": "1", "topic_id": "a"]),
            (.reopen(revision: "1", topicID: "a"), ["action": "chat_reopen", "revision": "1", "topic_id": "a"]),
            (.entryCancel(revision: "1", topicID: "a", requestID: "q", digest: "d"),
             ["action": "chat_entry_cancel", "revision": "1", "topic_id": "a", "request_id": "q", "digest": "d"]),
            (.entryConfirm(revision: "1", topicID: "a", requestID: "q", digest: "d"),
             ["action": "chat_entry_confirm", "revision": "1", "topic_id": "a", "request_id": "q",
              "digest": "d", "confirm": "true"]),
            (.new(revision: "1"), ["action": "chat_new", "revision": "1"]),
            (.ask(revision: "2", requestID: "q-1", month: "2026-01", text: "합계?"),
             ["action": "chat_ask", "revision": "2", "request_id": "q-1", "month": "2026-01", "text": "합계?"]),
            (.stop(revision: "2", requestID: "q-1"), ["action": "chat_stop", "revision": "2", "request_id": "q-1"]),
            (.revoke(revision: "2"), ["action": "chat_consent", "revision": "2", "consent": "false"]),
            (.assign(revision: "3", profile: ""), ["action": "chat_assign", "revision": "3", "profile": ""]),
        ]
        for (command, expected) in cases {
            server.stub(.json(200, #"{"rows":[]}"#))
            let result = try await client.financeChat(command)
            #expect(result.rows.isEmpty)
            #expect(server.requests.last?.bodyJSON == .object(expected.mapValues { .string($0) }))
        }
    }

    @Test("준비 확인과 미리보기에는 동의가 없고 분석에만 같은 요청과 지문에 일회 동의를 보낸다")
    func analysis() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let digest = String(repeating: "ab01", count: 16)
        server.stub(.json(200, """
        {"rows":[{"type":"chat_capabilities","profile":"a","provider":"demo","model":"sample",
        "ready":"true","reason":"ready"}]}
        """))
        let status = try await client.financeChat(.capabilities(revision: "2"))
        let target = try #require(status.chatCapabilities)
        #expect(target.ready)
        #expect(server.requests.last?.bodyJSON == .object([
            "action": .string("chat_capabilities"), "revision": .string("2")
        ]))

        server.stub(.json(200, #"""
        {"rows":[{"type":"chat_preview","profile":"a","provider":"demo","model":"sample",
        "payload":"{\"total\":1200}","digest":"\#(digest)"}]}
        """#))
        let response = try await client.financeChat(.preview(
            revision: "2", requestID: "q-1", month: "2026-01", text: "합계?"))
        let preview = try #require(response.chatPreview)
        #expect(preview.profile == target.profile)
        #expect(preview.provider == "demo")
        #expect(preview.model == "sample")
        #expect(preview.payload == #"{"total":1200}"#)
        #expect(server.requests.count == 2)
        #expect(server.requests.last?.bodyJSON == .object([
            "action": .string("chat_preview"), "revision": .string("2"), "request_id": .string("q-1"),
            "month": .string("2026-01"), "text": .string("합계?")
        ]))

        server.stub(.json(400, #"{"error":{"code":"invalid_request","message":"다시 확인해 주세요."}}"#))
        await #expect {
            _ = try await client.financeChat(.analyze(
                revision: "2", requestID: "q-1", month: "2026-01", text: "합계?", digest: preview.digest))
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
        #expect(server.requests.count == 3)
        #expect(server.requests.last?.bodyJSON == .object([
            "action": .string("chat_analyze"), "revision": .string("2"), "request_id": .string("q-1"),
            "month": .string("2026-01"), "text": .string("합계?"), "digest": .string(digest), "consent": .string("true")
        ]))
    }

    @Test("구버전, 준비 불가, 잘못된 지문과 자료로는 동의할 미리보기를 만들지 않는다")
    func invalidPreview() {
        let unavailable = ["type": "chat_capabilities", "profile": "a", "provider": "demo",
                           "model": "sample", "ready": "false", "reason": "missing_key"]
        let response = FinanceResponse(rows: [unavailable])
        #expect(response.chatCapabilities?.ready == false)
        #expect(response.chatCapabilities?.reason == "missing_key")
        #expect(response.chatPreview == nil)
        #expect(FinanceResponse(rows: []).chatCapabilities == nil)
        var invalid = unavailable
        invalid["ready"] = "true"
        #expect(FinanceResponse(rows: [invalid]).chatCapabilities == nil)
        let row = ["type": "chat_preview", "profile": "a", "provider": "demo", "model": "sample",
                   "payload": #"{"total":1200}"#, "digest": String(repeating: "a", count: 64)]
        #expect(FinanceResponse(rows: [row, row]).chatPreview == nil)
        for (field, value) in [("digest", "a"), ("digest", String(repeating: "A", count: 64)),
                               ("model", ""), ("provider", " "), ("profile", ""), ("payload", "{")] {
            var bad = row
            bad[field] = value
            #expect(FinanceResponse(rows: [bad]).chatPreview == nil)
        }
    }

    @Test("이미 취소한 요청은 분석을 시작하지 않는다")
    func cancelledAnalysis() async {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.financeChat(.analyze(
                revision: "2", requestID: "q-1", month: "2026-01", text: "합계?",
                digest: String(repeating: "a", count: 64)))
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(server.requests.isEmpty)
    }

    @Test("오래된 대화 변경 오류를 재시도 없이 전달한다")
    func staleRevision() async {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(400, #"{"error":{"code":"invalid_request","message":"revision 오류"}}"#))
        await #expect {
            _ = try await client.financeChat(.new(revision: "0"))
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
        #expect(server.requests.count == 1)
    }
}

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

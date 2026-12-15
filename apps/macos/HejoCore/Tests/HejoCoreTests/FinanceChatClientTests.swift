import Foundation
import Testing
@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 5절 Project.kind, 6절 finance_context, 17절 "금융 총괄 대화 (V7.4)"와
// "변경 기록과 되돌리기 (V7.4)". 예시 재생은 `ContractExampleTests`가 맡는다.

@Suite("금융 총괄 대화")
struct FinanceChatClientTests {
    private func client(_ server: MockServer) -> PluginClient { PluginClient(transport: server.transport) }

    @Test("chat_state는 금융 경로로 보내고 총괄·판 번호·금융 공간·도구 상태와 후보 이름을 서버 값 그대로 읽는다")
    func state() async throws {
        let server = MockServer()
        server.stub(.json(200, """
        {"rows":[{"type":"chat_state","revision":"3","profile":"nova","project_id":"proj_fin","tool":"unsupported"},
        {"type":"chat_agent","profile":"nova","name":"노바"},
        {"type":"chat_agent","profile":"mira","name":" "},
        {"type":"chat_agent","profile":"","name":"이름만"},
        {"type":"future"}]}
        """))
        let response = try await client(server).financeChat(.state)
        let state = try #require(response.chatState)
        #expect(state.profile == "nova")
        #expect(state.revision == "3")
        #expect(state.projectID == "proj_fin")
        #expect(state.tool == .unsupported)
        #expect(state.agents.map(\.profile) == ["nova", "mira"])
        #expect(state.agents.map(\.name) == ["노바", "mira"])
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/finance")
        #expect(request.bodyJSON == .object(["action": .string("chat_state")]))
    }

    @Test("미지정은 빈 profile, 금융 공간이 없으면 빈 project_id, tool은 unsupported만 미지원이다")
    func stateEdges() {
        let empty = FinanceResponse(rows: [["type": "chat_state", "revision": "0", "profile": "", "project_id": "", "tool": "ready"]])
        #expect(empty.chatState == FinanceChatState(profile: "", revision: "0", projectID: "", tool: .ready, agents: []))
        let old = FinanceResponse(rows: [["type": "chat_state", "revision": "1", "profile": "nova"]])
        #expect(old.chatState?.projectID == "")
        #expect(old.chatState?.tool == .ready)
        #expect(FinanceResponse(rows: []).chatState == nil)
        #expect(FinanceResponse(rows: [["type": "chat_agent", "profile": "nova", "name": "Nova"]]).chatState == nil)
        #expect(FinanceResponse(rows: [["type": "chat_state", "profile": "nova"]]).chatState == nil)
    }

    @Test("지정과 해제는 revision과 profile만 보낸다")
    func assign() async throws {
        let server = MockServer()
        let cases: [(FinanceChatCommand, [String: String])] = [
            (.assign(revision: "0", profile: "nova"), ["action": "chat_assign", "revision": "0", "profile": "nova"]),
            (.assign(revision: "3", profile: ""), ["action": "chat_assign", "revision": "3", "profile": ""]),
        ]
        for (command, expected) in cases {
            server.stub(.json(200, #"{"rows":[]}"#))
            let result = try await client(server).financeChat(command)
            #expect(result.rows.isEmpty)
            #expect(server.requests.last?.bodyJSON == .object(expected.mapValues { .string($0) }))
        }
    }

    @Test("오래된 revision의 지정 거절을 재시도 없이 전달한다")
    func staleRevision() async {
        let server = MockServer()
        server.stub(.json(400, #"{"error":{"code":"invalid_request","message":"revision 오류"}}"#))
        await #expect {
            _ = try await client(server).financeChat(.assign(revision: "0", profile: "nova"))
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
        #expect(server.requests.count == 1)
    }

    @Test("변경 기록은 change 행만 서버 순서로 읽고 모르는 상태는 되돌릴 수 없는 것으로 본다")
    func changes() async throws {
        let server = MockServer()
        server.stub(.json(200, """
        {"rows":[{"type":"change","id":"c3","at":"2026-01-02T09:10:00+09:00","profile":"nova","action":"save","summary":"거래 추가","status":"undoable"},
        {"type":"change","id":"c2","at":"2026-01-02T09:05:00+09:00","profile":"nova","action":"account","summary":"계좌 수정","status":"undone"},
        {"type":"change","id":"c1","at":"2026-01-02T09:00:00+09:00","profile":"nova","action":"save","summary":"오래된 변경","status":"locked"},
        {"type":"change","id":"c0","summary":"모르는 상태","status":"future"},
        {"type":"change","id":"","summary":"id 없음","status":"undoable"},
        {"type":"other","id":"x"}]}
        """))
        let changes = try await client(server).finance(.changes).changes
        #expect(changes.map(\.id) == ["c3", "c2", "c1", "c0"])
        #expect(changes.map(\.status) == [.undoable, .undone, .locked, .locked])
        #expect(changes[0].summary == "거래 추가")
        #expect(changes[0].at == "2026-01-02T09:10:00+09:00")
        #expect(changes[0].profile == "nova" && changes[0].action == "save")
        #expect(server.requests.last?.bodyJSON == .object(["action": .string("changes")]))
        #expect(FinanceCommand.changeUndo(id: "c3").fields == ["action": "change_undo", "id": "c3"])
    }

    @Test("되돌리기 거절(400)은 invalid_request 오류로 던져진다")
    func undoRejected() async {
        let server = MockServer()
        server.stub(.json(400, #"{"error":{"code":"invalid_request","message":"가계부 입력값과 거래 상태를 확인해 주세요."}}"#))
        await #expect {
            _ = try await client(server).finance(.changeUndo(id: "c1"))
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
        #expect(server.requests.last?.bodyJSON == .object(["action": .string("change_undo"), "id": .string("c1")]))
    }
}

@Suite("Project.kind와 finance_context")
struct FinanceProjectContractTests {
    private func project(_ extra: String) throws -> Project {
        let json = """
        {"id":"p1","name":"금융","description":"","lead_profile":null,"status":"OPEN","topic_count":0,
        "members":[],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"\(extra)}
        """
        return try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    }

    @Test("kind가 없으면 general, finance는 finance, 모르는 값은 general로 읽는다")
    func kindDecoding() throws {
        #expect(try project("").kind == .general)
        #expect(try project(#","kind":"general""#).kind == .general)
        #expect(try project(#","kind":"finance""#).kind == .finance)
        #expect(try project(#","kind":"future""#).kind == .general)
    }

    @Test("Project를 다시 인코드하면 kind가 실린다")
    func kindEncoding() throws {
        let data = try JSONEncoder().encode(try project(#","kind":"finance""#))
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        guard case .object(let object) = value else { Issue.record("객체가 아니다"); return }
        #expect(object["kind"] == .string("finance"))
    }

    private func sendBody(_ context: FinanceContext?) async throws -> [String: JSONValue] {
        let server = MockServer()
        let example = try ExampleFiles.load("plugin", "messages-send-finance-context.json")
        server.stub(.json(201, String(decoding: try JSONEncoder().encode(example.response), as: UTF8.self)))
        let client = PluginClient(transport: server.transport)
        _ = try await client.sendMessage(topicID: "topic_example_fin", text: "이 거래 분류가 맞아?", financeContext: context)
        guard case .object(let body)? = server.requests.last?.bodyJSON else { return [:] }
        return body
    }

    @Test("메시지 전송: finance_context가 없으면 본문에 키 자체가 없고, 있으면 달·탭·항목이 그대로 실린다")
    func sendMessageContext() async throws {
        let plain = try await sendBody(nil)
        #expect(plain == ["text": .string("이 거래 분류가 맞아?")])

        let paged = try await sendBody(FinanceContext(month: "2026-01", page: .home))
        #expect(paged["finance_context"] == .object(["month": .string("2026-01"), "page": .string("home")]))

        let focused = try await sendBody(
            FinanceContext(month: "2026-01", page: .ledger, focus: .init(kind: .transaction, id: "demo-1")))
        #expect(focused["finance_context"] == .object([
            "month": .string("2026-01"), "page": .string("ledger"),
            "focus": .object(["kind": .string("transaction"), "id": .string("demo-1")]),
        ]))
    }

    @Test("주제 시작: finance_context가 없으면 키가 없고, 있으면 그대로 실린다")
    func startTopicContext() async throws {
        let example = try ExampleFiles.load("plugin", "topics-start-ok.json")
        let ok = String(decoding: try JSONEncoder().encode(example.response), as: UTF8.self)
        let server = MockServer()
        let client = PluginClient(transport: server.transport)

        server.stub(.json(201, ok))
        _ = try await client.startTopic(projectID: "proj_example_3", text: "이번 달 어때?")
        #expect(server.requests.last?.bodyJSON == .object(["text": .string("이번 달 어때?")]))

        server.stub(.json(201, ok))
        _ = try await client.startTopic(
            projectID: "proj_example_fin", text: "이번 달 어때?",
            financeContext: FinanceContext(month: "2026-02", page: .inbox, focus: .init(kind: .inbox, id: "in-1")))
        #expect(server.requests.last?.bodyJSON == .object([
            "text": .string("이번 달 어때?"),
            "finance_context": .object([
                "month": .string("2026-02"), "page": .string("inbox"),
                "focus": .object(["kind": .string("inbox"), "id": .string("in-1")]),
            ]),
        ]))
    }

    @Test("탭 식별자와 항목 종류는 계약의 글자 그대로다")
    func contextVocabulary() {
        #expect(FinanceContext.Page.allCases.map(\.rawValue) ==
                ["home", "ledger", "assets", "goals", "inbox", "accounts", "connections", "changes"])
        #expect(FinanceContext.FocusKind.allCases.map(\.rawValue) == ["transaction", "movement", "inbox"])
    }
}

import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 5절 `Pending.agent_grant`·답할 주제, 6절 **직원 단위 허용**(응답의 `scope`, 목록·취소).
// 요청과 응답의 기대값은 계약 예시(`docs/api-examples/plugin/`)에서 읽는다.

private func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
}

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

@Suite("직원 단위 허용과 답할 주제")
struct AgentGrantTests {
    private func client(_ name: String) throws -> (PluginClient, MockServer, Example) {
        let example = try ExampleFiles.load("plugin", name)
        let server = MockServer()
        server.stub(example.mockOutcome())
        return (PluginClient(credential: example.credential, transport: server.transport), server, example)
    }

    private func expectRequest(_ server: MockServer, matches example: Example) throws {
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == example.method && request.path == example.path)
        #expect(request.bodyJSON == example.body)
    }

    // MARK: 대기 항목

    @Test("agent_grant가 있는 허락은 서버·도구 이름을 읽고 다시 인코드해도 같다")
    func offerIsRead() throws {
        let example = try ExampleFiles.load("plugin", "pending-list-agent-grant.json")
        let list = try decode(PendingList.self, example.response)
        guard case .approval(let item)? = list.items.first else { Issue.record("허락 항목이 없다"); return }
        #expect(item.agentGrant == AgentGrantOffer(server: "example-notes", tool: "delete_page"))
        #expect(item.choices == [.allowOnce, .allowAlwaysTopic, .deny])
        #expect(try encodedJSON(list) == example.response)
    }

    @Test("agent_grant가 없는 옛 응답은 nil로 읽고 인코드에 키를 내지 않는다")
    func offerIsOptional() throws {
        let example = try ExampleFiles.load("plugin", "pending-list-origin.json")
        let list = try decode(PendingList.self, example.response)
        guard case .approval(let item)? = list.items.first else { Issue.record("허락 항목이 없다"); return }
        #expect(item.agentGrant == nil)
        #expect(try encodedJSON(item)["agent_grant"] == nil)
    }

    @Test("답할 주제: origin이 있으면 원래 주제와 그 프로젝트, 없으면 대기 자신의 주제와 프로젝트(허락·질문 모두)")
    func answerTopic() throws {
        let origin = PendingOrigin(topicID: "topic_head", projectID: "proj_head", messageID: "msg_1")
        var approval = ApprovalPending(
            id: "a", projectID: "proj_work", topicID: "topic_work", flightCode: "HJ001", profile: "atlas",
            deliveryID: "d", command: "ls", description: "x", createdAt: "2026-01-01T00:00:00Z")
        var question = QuestionPending(
            id: "q", projectID: "proj_work", topicID: "topic_work", flightCode: "HJ001", profile: "atlas",
            deliveryID: "d", questions: [], createdAt: "2026-01-01T00:00:00Z")
        for item in [Pending.approval(approval), .question(question)] {
            #expect(item.answerTopicID == "topic_work" && item.answerProjectID == "proj_work")
        }
        approval.origin = origin
        question.origin = origin
        for item in [Pending.approval(approval), .question(question)] {
            #expect(item.answerTopicID == "topic_head" && item.answerProjectID == "proj_head")
            #expect(item.topicID == "topic_work" && item.projectID == "proj_work")
        }
    }

    // MARK: 응답

    @Test("respond(scope: .agent): 본문과 응답이 계약 예시와 같다")
    func respondWithAgentScope() async throws {
        let (plugin, server, example) = try client("pending-respond-agent-ok.json")
        let resolution = try await plugin.respond(pendingID: "pnd_example_1", choice: .allowAlwaysTopic, scope: .agent)
        try expectRequest(server, matches: example)
        #expect(resolution.choice == .allowAlwaysTopic && resolution.scope == .agent)
        #expect(try encodedJSON(resolution) == example.response)
    }

    @Test("respond: scope를 주지 않으면 본문에 키가 없고, scope 없는 응답은 nil로 읽는다")
    func respondWithoutScope() async throws {
        let (plugin, server, example) = try client("pending-respond-approval-ok.json")
        let resolution = try await plugin.respond(pendingID: "pnd_example_1", choice: .allowOnce)
        try expectRequest(server, matches: example)
        #expect(server.requests.first?.bodyJSON == .object(["choice": .string("allow_once")]))
        #expect(resolution.scope == nil)
        #expect(try encodedJSON(resolution) == example.response)
    }

    @Test("줄 수 없는 허락에 scope를 보내면 invalidRequest(field = scope)")
    func respondNotOffered() async throws {
        let (plugin, server, example) = try client("pending-respond-agent-not-offered.json")
        do {
            _ = try await plugin.respond(pendingID: "pnd_example_1", choice: .allowAlwaysTopic, scope: .agent)
            Issue.record("오류가 던져지지 않았다")
        } catch let error as HejoError {
            guard case .invalidRequest(let message) = error else { Issue.record("\(error)"); return }
            #expect(message.details["field"] == .string("scope"))
        }
        try expectRequest(server, matches: example)
    }

    // MARK: 목록과 취소

    @Test("agentGrants: GET /agents/{profile}/grants, 서버가 준 순서(최근 것부터) 그대로")
    func list() async throws {
        let (plugin, server, example) = try client("agent-grants-list-ok.json")
        let grants = try await plugin.agentGrants(profile: "atlas")
        try expectRequest(server, matches: example)
        #expect(grants == AgentGrantList(items: [
            AgentGrant(id: "agr_example_2", server: "example-notes", tool: "delete_page", createdAt: "2026-01-01T00:20:00Z"),
            AgentGrant(id: "agr_example_1", server: "example-notes", tool: "update_page", createdAt: "2026-01-01T00:10:00Z"),
        ]))
        #expect(try encodedJSON(grants) == example.response)
    }

    @Test("deleteAgentGrant: DELETE /agents/{profile}/grants/{id}, 본문 없이 보내고 남은 목록을 받는다")
    func delete() async throws {
        let (plugin, server, example) = try client("agent-grants-delete-ok.json")
        let left = try await plugin.deleteAgentGrant(profile: "atlas", id: "agr_example_2")
        try expectRequest(server, matches: example)
        #expect(left.items.map(\.id) == ["agr_example_1"])
    }

    @Test("목록·취소: 없는 직원은 notFound(.profile)")
    func unknownProfile() async throws {
        let (reader, _, _) = try client("agent-grants-list-not-found.json")
        await #expect {
            _ = try await reader.agentGrants(profile: "ghost")
        } throws: { error in
            if case HejoError.notFound(.profile, _) = error { return true } else { return false }
        }
        let (remover, _, _) = try client("agent-grants-delete-not-found.json")
        await #expect {
            _ = try await remover.deleteAgentGrant(profile: "ghost", id: "agr_example_1")
        } throws: { error in
            if case HejoError.notFound(.profile, _) = error { return true } else { return false }
        }
    }

    @Test("프로필 이름과 허용 id는 경로 조각으로 퍼센트 인코드된다")
    func pathSegmentsAreEncoded() async throws {
        let (plugin, server, _) = try client("agent-grants-delete-ok.json")
        _ = try await plugin.deleteAgentGrant(profile: "a b", id: "x/y")
        #expect(try #require(server.requests.first).url.absoluteString.hasSuffix("/agents/a%20b/grants/x%2Fy"))
    }
}

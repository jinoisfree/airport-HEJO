import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 7단계(설정 창) — GET /agents, GET·PUT /agents/{profile}/config, PUT .../toolsets/{name}·skills/{name},
// GET·PUT /settings, POST /topics/{id}/unarchive, 409 confirmation_required, topic.updated reason unarchived.
// 모의 전송이 잡은 실제 요청(메서드·경로·본문 키)과 응답 디코드로 확인한다. 가짜 경로는 /srv/example-home/ 아래만 쓴다.

private let configJSON = """
{"profile": "atlas", "model": {"provider": "example", "id": "model-a"}, "reasoning": "high",
 "approvals": {"mode": "smart", "timeout": 60},
 "toolsets": [{"name": "web", "enabled": true, "configured": true}, {"name": "image_gen", "enabled": false, "configured": false}],
 "skills": [{"name": "plan", "enabled": true}, {"name": "review", "enabled": false}]}
"""

private let defaultConfigJSON = """
{"profile": "mira", "model": null, "reasoning": null, "approvals": {"mode": "manual", "timeout": 300},
 "toolsets": [], "skills": [], "format_guide": true, "format_guide_set": false}
"""

private let confirmationBody = """
{"error": {"code": "confirmation_required", "message": "비싼 모델이에요. 확인하면 적용해요.", "details": {}}}
"""

@Suite("직원 설정·설정 창 요청(7단계)", .serialized)
struct AgentConfigTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private let base = "/api/plugins/hejo_app"

    // MARK: 직원 목록

    @Test("agents: GET /agents, items를 [AgentSummary]로 디코드(role null 허용)")
    func agentsList() async throws {
        let (plugin, server) = client(.json(200, """
        {"items": [{"profile": "atlas", "display_name": "아틀라스", "role": "리서치"},
                   {"profile": "mira", "display_name": "미라", "role": null}]}
        """))
        let agents = try await plugin.agents()
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "GET" && request.path == base + "/agents" && request.body.isEmpty)
        #expect(agents == [
            AgentSummary(profile: "atlas", displayName: "아틀라스", role: "리서치"),
            AgentSummary(profile: "mira", displayName: "미라", role: nil),
        ])
        #expect(agents.map(\.id) == ["atlas", "mira"])
    }

    // MARK: 설정 읽기

    @Test("agentConfig: GET /agents/{profile}/config, 모델·추론·승인·도구·스킬 디코드")
    func readConfig() async throws {
        let (plugin, server) = client(.json(200, configJSON))
        let config = try await plugin.agentConfig(profile: "atlas")
        let request = try #require(server.requests.first)
        #expect(request.method == "GET" && request.path == base + "/agents/atlas/config" && request.body.isEmpty)
        #expect(config.profile == "atlas")
        #expect(config.model == ModelRef(provider: "example", id: "model-a"))
        #expect(config.reasoning == "high")
        #expect(config.approvals == ApprovalConfig(mode: .smart, timeout: 60))
        #expect(config.toolsets == [
            AgentToolset(name: "web", configured: true, enabled: true),
            AgentToolset(name: "image_gen", configured: false, enabled: false),
        ])
        #expect(config.skills == [AgentSkill(name: "plan", enabled: true), AgentSkill(name: "review", enabled: false)])
    }

    @Test("agentConfig: model·reasoning이 null이면 nil(프로필 기본), 다시 인코드하면 null이 그대로 나온다")
    func readConfigDefaults() async throws {
        let (plugin, _) = client(.json(200, defaultConfigJSON))
        let config = try await plugin.agentConfig(profile: "mira")
        #expect(config.model == nil && config.reasoning == nil)
        #expect(config.approvals == ApprovalConfig(mode: .manual, timeout: 300))
        let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(config))
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data(defaultConfigJSON.utf8))
        #expect(encoded == expected)
    }

    @Test("agentConfig: 프로필 이름은 경로 조각으로 퍼센트 인코드된다")
    func profileIsPercentEncoded() async throws {
        let (plugin, server) = client(.json(200, defaultConfigJSON))
        _ = try await plugin.agentConfig(profile: "a b/c")
        #expect(try #require(server.requests.first).url.absoluteString.contains("/agents/a%20b%2Fc/config"))
    }

    @Test("agentConfig: 모르는 승인 모드는 빈 값이 아니라 decoding 오류")
    func unknownApprovalModeFails() async {
        let (plugin, _) = client(.json(200, configJSON.replacingOccurrences(of: "\"smart\"", with: "\"yolo\"")))
        await #expect {
            _ = try await plugin.agentConfig(profile: "atlas")
        } throws: { error in
            if case HejoError.decoding = error { return true } else { return false }
        }
    }

    @Test("agentConfig: 없는 프로필은 notFound(.profile)")
    func configProfileNotFound() async {
        let (plugin, _) = client(.json(404, "{\"error\":{\"code\":\"profile_not_found\",\"message\":\"m\",\"details\":{}}}"))
        await #expect {
            _ = try await plugin.agentConfig(profile: "ghost")
        } throws: { error in
            if case HejoError.notFound(.profile, _) = error { return true } else { return false }
        }
    }

    // MARK: 설정 저장

    @Test("updateAgentConfig: 빈 갱신은 본문 {}, PUT /agents/{profile}/config (confirm 키 없음)")
    func updateEmptyBody() async throws {
        let (plugin, server) = client(.json(200, configJSON))
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate())
        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.path == base + "/agents/atlas/config")
        #expect(request.bodyJSON == .object([:]))
        #expect(AgentConfigUpdate().isEmpty)
    }

    @Test("updateAgentConfig: 값만 주면 그 키만 나가고 nil 키는 빠진다(모델 값, 추론 값, 승인 일부)")
    func updateValuesOmitNil() async throws {
        let (plugin, server) = client(.json(200, configJSON))
        _ = try await plugin.updateAgentConfig(
            profile: "atlas", update: AgentConfigUpdate(model: ModelRef(provider: "example", id: "model-a")))
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(reasoning: "high"))
        _ = try await plugin.updateAgentConfig(
            profile: "atlas", update: AgentConfigUpdate(approvals: ApprovalUpdate(mode: .off)))
        _ = try await plugin.updateAgentConfig(
            profile: "atlas", update: AgentConfigUpdate(approvals: ApprovalUpdate(timeout: 120)))
        _ = try await plugin.updateAgentConfig(
            profile: "atlas",
            update: AgentConfigUpdate(approvals: ApprovalUpdate(mode: .manual, timeout: 3600)))
        let bodies = server.requests.map(\.bodyJSON)
        #expect(bodies[0] == .object(["model": .object(["provider": .string("example"), "id": .string("model-a")])]))
        #expect(bodies[1] == .object(["reasoning": .string("high")]))
        #expect(bodies[2] == .object(["approvals": .object(["mode": .string("off")])]))
        #expect(bodies[3] == .object(["approvals": .object(["timeout": .number(120)])]))
        #expect(bodies[4] == .object(["approvals": .object(["mode": .string("manual"), "timeout": .number(3600)])]))
        #expect(server.requests.allSatisfy { $0.method == "PUT" && $0.path == base + "/agents/atlas/config" })
    }

    @Test("updateAgentConfig: nil은 키 생략, 추론 .some(nil)은 명시적 null, 값은 값. 모델은 null을 보낼 수 없다(8단계 B1)")
    func explicitNullIsDistinguishedFromOmission() async throws {
        let (plugin, server) = client(.json(200, defaultConfigJSON))
        // 바깥쪽 nil: 보내지 않는다.
        _ = try await plugin.updateAgentConfig(profile: "mira", update: AgentConfigUpdate(model: nil, reasoning: nil))
        // 추론 .some(nil): 명시적 null.
        _ = try await plugin.updateAgentConfig(profile: "mira", update: AgentConfigUpdate(reasoning: .some(nil)))
        _ = try await plugin.updateAgentConfig(profile: "mira", update: .clearReasoning)
        // 모델은 값으로만 보낸다.
        _ = try await plugin.updateAgentConfig(
            profile: "mira",
            update: AgentConfigUpdate(model: ModelRef(provider: "p", id: "m"), reasoning: .some(nil), approvals: ApprovalUpdate(mode: .smart)))
        let bodies = server.requests.map(\.bodyJSON)
        #expect(bodies[0] == .object([:]))
        #expect(bodies[1] == .object(["reasoning": .null]))
        #expect(bodies[2] == .object(["reasoning": .null]))
        #expect(bodies[3] == .object([
            "model": .object(["provider": .string("p"), "id": .string("m")]), "reasoning": .null,
            "approvals": .object(["mode": .string("smart")]),
        ]))
        // 어떤 본문에도 `model: null`은 없다(직원 모델 설정을 비우는 경로가 타입으로 없다).
        #expect(!bodies.contains { body in
            if case .object(let object) = body, object["model"] == .null { return true }
            return false
        })
        #expect(!AgentConfigUpdate.clearReasoning.isEmpty)
        #expect(AgentConfigUpdate(approvals: ApprovalUpdate()).isEmpty)
    }

    @Test("updateAgentConfig: confirm이 true일 때만 본문에 confirm: true가 붙는다(다른 키와 함께)")
    func confirmFlag() async throws {
        let (plugin, server) = client(.json(200, configJSON))
        let update = AgentConfigUpdate(model: ModelRef(provider: "example", id: "model-pro"))
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: update)
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: update, confirm: false)
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: update, confirm: true)
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(), confirm: true)
        let bodies = server.requests.map(\.bodyJSON)
        let model: JSONValue = .object(["provider": .string("example"), "id": .string("model-pro")])
        #expect(bodies[0] == .object(["model": model]))
        #expect(bodies[1] == .object(["model": model]))
        #expect(bodies[2] == .object(["model": model, "confirm": .bool(true)]))
        #expect(bodies[3] == .object(["confirm": .bool(true)]))
    }

    @Test("updateAgentConfig: 응답은 바뀐 설정으로 디코드된다")
    func updateReturnsConfig() async throws {
        let (plugin, _) = client(.json(200, configJSON))
        let config = try await plugin.updateAgentConfig(
            profile: "atlas", update: AgentConfigUpdate(approvals: ApprovalUpdate(mode: .smart, timeout: 60)))
        #expect(config.approvals == ApprovalConfig(mode: .smart, timeout: 60))
    }

    @Test("질문 대기 시간: 있으면 읽고(0은 제한 없음 그대로), 키가 없는 옛 서버는 nil이며 다시 인코드해도 키가 없다")
    func questionTimeoutDecoding() throws {
        func approvals(_ json: String) throws -> ApprovalConfig {
            try JSONDecoder().decode(ApprovalConfig.self, from: Data(json.utf8))
        }
        #expect(try approvals(#"{"mode": "smart", "timeout": 300, "question_timeout": 90}"#)
            == ApprovalConfig(mode: .smart, timeout: 300, questionTimeout: 90))
        #expect(try approvals(#"{"mode": "smart", "timeout": 300, "question_timeout": 0}"#).questionTimeout == 0)
        let old = try approvals(#"{"mode": "smart", "timeout": 300}"#)
        #expect(old.questionTimeout == nil)
        #expect(try encodedJSON(old) == .object(["mode": .string("smart"), "timeout": .number(300)]))
    }

    @Test("updateAgentConfig: 질문 대기 시간만 바꾸면 본문과 응답이 계약 예시와 같다")
    func updateQuestionTimeout() async throws {
        let example = try ExampleFiles.load("plugin", "agent-config-put-question-timeout.json")
        let (plugin, server) = client(example.mockOutcome())
        let update = AgentConfigUpdate(approvals: ApprovalUpdate(questionTimeout: 600))
        #expect(!update.isEmpty)
        let config = try await plugin.updateAgentConfig(profile: "atlas", update: update)
        let request = try #require(server.requests.first)
        #expect(request.method == example.method && request.path == example.path)
        #expect(request.bodyJSON == example.body)
        #expect(config.approvals == ApprovalConfig(mode: .smart, timeout: 300, questionTimeout: 600))
        #expect(try encodedJSON(config) == example.response)
    }

    @Test("updateAgentConfig: 409 confirmation_required는 conflict(.confirmationRequired)이고 안내문이 담긴다")
    func confirmationRequired() async {
        let (plugin, server) = client(.json(409, confirmationBody))
        do {
            _ = try await plugin.updateAgentConfig(
                profile: "atlas", update: AgentConfigUpdate(model: ModelRef(provider: "example", id: "model-pro")))
            Issue.record("오류가 던져지지 않았다")
        } catch let error as HejoError {
            guard case .conflict(.confirmationRequired, let message) = error else { Issue.record("\(error)"); return }
            #expect(message.code == "confirmation_required")
            #expect(message.message == "비싼 모델이에요. 확인하면 적용해요.")
            #expect(error.serverMessage?.message == message.message)
        } catch {
            Issue.record("\(error)")
        }
        #expect(server.requests.count == 1, "조용한 재시도 없음")
    }

    @Test("updateAgentConfig: 400 invalid_value·404 profile_not_found 분류")
    func updateErrors() async {
        let (a, _) = client(.json(400, "{\"error\":{\"code\":\"invalid_value\",\"message\":\"m\",\"details\":{\"field\":\"approvals.timeout\"}}}"))
        do {
            _ = try await a.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(approvals: ApprovalUpdate(timeout: 0)))
            Issue.record("오류가 던져지지 않았다")
        } catch let error as HejoError {
            guard case .invalidValue(let m) = error else { Issue.record("\(error)"); return }
            #expect(m.details["field"] == .string("approvals.timeout"))
        } catch { Issue.record("\(error)") }
        let (b, _) = client(.json(404, "{\"error\":{\"code\":\"profile_not_found\",\"message\":\"m\",\"details\":{}}}"))
        await #expect {
            _ = try await b.updateAgentConfig(profile: "ghost", update: AgentConfigUpdate())
        } throws: { error in
            if case HejoError.notFound(.profile, _) = error { return true } else { return false }
        }
    }

    // MARK: 도구·스킬

    @Test("setToolset: PUT /agents/{profile}/toolsets/{name} 본문 {enabled}, 응답 {name, enabled, configured}")
    func toolset() async throws {
        let (plugin, server) = client(.json(200, "{\"name\": \"image_gen\", \"enabled\": true, \"configured\": false}"))
        let toolset = try await plugin.setToolset(profile: "atlas", name: "image_gen", enabled: true)
        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.path == base + "/agents/atlas/toolsets/image_gen")
        #expect(request.bodyJSON == .object(["enabled": .bool(true)]))
        #expect(toolset == AgentToolset(name: "image_gen", configured: false, enabled: true))
        #expect(toolset.description == "")
    }

    @Test("setToolset: 응답의 description(한국어 설명)을 읽는다")
    func toolsetDescription() async throws {
        let body = "{\"name\": \"web\", \"enabled\": true, \"configured\": true, \"description\": \"웹 검색과 페이지 읽기\"}"
        let (plugin, _) = client(.json(200, body))
        let toolset = try await plugin.setToolset(profile: "atlas", name: "web", enabled: true)
        #expect(toolset == AgentToolset(name: "web", configured: true, enabled: true, description: "웹 검색과 페이지 읽기"))
    }

    @Test("툴셋 행 description: 있으면 그대로, 옛 서버처럼 빠지면 \"\", 다시 인코드하면 키가 나온다")
    func toolsetDescriptionDecoding() throws {
        let withDescription = """
        {"profile": "atlas", "model": null, "reasoning": null, "approvals": {"mode": "smart", "timeout": 60},
         "toolsets": [{"name": "web", "enabled": true, "configured": true, "description": "웹 검색과 페이지 읽기"},
                      {"name": "spotify", "enabled": false, "configured": false, "description": ""}],
         "skills": []}
        """
        let config = try JSONDecoder().decode(AgentConfig.self, from: Data(withDescription.utf8))
        #expect(config.toolsets.map(\.description) == ["웹 검색과 페이지 읽기", ""])

        let old = try JSONDecoder().decode(AgentConfig.self, from: Data(configJSON.utf8))
        #expect(old.toolsets.map(\.description) == ["", ""])

        let info = try JSONDecoder().decode(AgentInfo.self, from: Data("""
        {"profile":"atlas","display_name":"Atlas","role":null,
         "toolsets":[{"name":"web","configured":true,"enabled":true,"description":"웹 검색"},
                     {"name":"github","configured":false,"enabled":false}],
         "skills":[]}
        """.utf8))
        #expect(info.toolsets.map(\.description) == ["웹 검색", ""])

        let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(config.toolsets[0]))
        #expect(encoded == .object([
            "name": .string("web"), "enabled": .bool(true), "configured": .bool(true), "description": .string("웹 검색과 페이지 읽기"),
        ]))
    }

    @Test("setSkill: PUT /agents/{profile}/skills/{name} 본문 {enabled}, 응답 {name, enabled}")
    func skill() async throws {
        let (plugin, server) = client(.json(200, "{\"name\": \"review\", \"enabled\": false}"))
        let skill = try await plugin.setSkill(profile: "atlas", name: "review", enabled: false)
        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.path == base + "/agents/atlas/skills/review")
        #expect(request.bodyJSON == .object(["enabled": .bool(false)]))
        #expect(skill == AgentSkill(name: "review", enabled: false))
    }

    @Test("setToolset·setSkill: 이름은 경로 조각으로 인코드되고, 없는 이름 400 invalid_value(field=name)가 분류된다")
    func nameEncodingAndInvalidName() async {
        let (plugin, server) = client(.json(
            400, "{\"error\":{\"code\":\"invalid_value\",\"message\":\"m\",\"details\":{\"field\":\"name\"}}}"))
        do {
            _ = try await plugin.setToolset(profile: "atlas", name: "no such/tool", enabled: true)
            Issue.record("오류가 던져지지 않았다")
        } catch let error as HejoError {
            guard case .invalidValue(let m) = error else { Issue.record("\(error)"); return }
            #expect(m.details["field"] == .string("name"))
        } catch { Issue.record("\(error)") }
        #expect(server.requests.first?.url.absoluteString.contains("/toolsets/no%20such%2Ftool") == true)
        await #expect {
            _ = try await plugin.setSkill(profile: "atlas", name: "nope", enabled: true)
        } throws: { error in
            if case HejoError.invalidValue = error { return true } else { return false }
        }
    }

    // MARK: 작업 폴더 루트

    @Test("workspaceSettings: GET /settings → {workspace_root}")
    func readWorkspaceSettings() async throws {
        let (plugin, server) = client(.json(200, "{\"workspace_root\": \"/srv/example-home/HEJO\"}"))
        let settings = try await plugin.workspaceSettings()
        let request = try #require(server.requests.first)
        #expect(request.method == "GET" && request.path == base + "/settings" && request.body.isEmpty)
        #expect(settings == WorkspaceSettings(workspaceRoot: "/srv/example-home/HEJO"))
    }

    @Test("updateWorkspaceSettings: PUT /settings 본문 {workspace_root}, 저장된 값으로 디코드")
    func writeWorkspaceSettings() async throws {
        let (plugin, server) = client(.json(200, "{\"workspace_root\": \"/srv/example-home/Work\"}"))
        let settings = try await plugin.updateWorkspaceSettings(root: "~/Work")
        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.path == base + "/settings")
        #expect(request.bodyJSON == .object(["workspace_root": .string("~/Work")]))
        #expect(settings.workspaceRoot == "/srv/example-home/Work")
    }

    @Test("WorkspaceSettings 디코드: format_guide 있음(true·false)")
    func decodeWorkspaceSettingsWithFormatGuide() throws {
        let on = try JSONDecoder().decode(
            WorkspaceSettings.self, from: Data("{\"workspace_root\":\"/srv/example-home/HEJO\",\"format_guide\":true}".utf8))
        #expect(on == WorkspaceSettings(workspaceRoot: "/srv/example-home/HEJO", formatGuide: true))
        let off = try JSONDecoder().decode(
            WorkspaceSettings.self, from: Data("{\"workspace_root\":\"/srv/example-home/HEJO\",\"format_guide\":false}".utf8))
        #expect(off.formatGuide == false)
    }

    @Test("WorkspaceSettings 디코드: format_guide 없음(옛 서버) → nil")
    func decodeWorkspaceSettingsWithoutFormatGuide() throws {
        let old = try JSONDecoder().decode(
            WorkspaceSettings.self, from: Data("{\"workspace_root\":\"/srv/example-home/HEJO\"}".utf8))
        #expect(old.formatGuide == nil)
        #expect(old == WorkspaceSettings(workspaceRoot: "/srv/example-home/HEJO"))
    }

    @Test("workspaceSettings: GET 응답의 format_guide를 읽는다")
    func readWorkspaceSettingsFormatGuide() async throws {
        let (plugin, _) = client(.json(200, "{\"workspace_root\": \"/srv/example-home/HEJO\", \"format_guide\": true}"))
        #expect(try await plugin.workspaceSettings().formatGuide == true)
    }

    @Test("updateFormatGuide: PUT /settings 본문에 format_guide 키만, 저장된 값으로 디코드")
    func writeFormatGuide() async throws {
        let (plugin, server) = client(.json(200, "{\"workspace_root\": \"/srv/example-home/HEJO\", \"format_guide\": false}"))
        let settings = try await plugin.updateFormatGuide(false)
        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.path == base + "/settings")
        #expect(request.bodyJSON == .object(["format_guide": .bool(false)]))
        #expect(settings == WorkspaceSettings(workspaceRoot: "/srv/example-home/HEJO", formatGuide: false))
    }

    @Test("updateWorkspaceSettings: 본문에 workspace_root만(format_guide 키 없음)")
    func writeWorkspaceRootOnlyBody() async throws {
        let (plugin, server) = client(.json(200, "{\"workspace_root\": \"/srv/example-home/Work\", \"format_guide\": true}"))
        _ = try await plugin.updateWorkspaceSettings(root: "~/Work")
        let request = try #require(server.requests.first)
        #expect(request.bodyJSON == .object(["workspace_root": .string("~/Work")]))
    }

    @Test("updateFormatGuide: 400 invalid_value는 .invalidValue")
    func writeFormatGuideInvalid() async {
        let (plugin, _) = client(.json(
            400, "{\"error\":{\"code\":\"invalid_value\",\"message\":\"m\",\"details\":{\"field\":\"format_guide\"}}}"))
        do {
            _ = try await plugin.updateFormatGuide(true)
            Issue.record("오류가 던져지지 않았다")
        } catch let error as HejoError {
            guard case .invalidValue = error else { Issue.record("\(error)"); return }
        } catch { Issue.record("\(error)") }
    }

    @Test("updateWorkspaceSettings: 400 invalid_workspace는 reason을 담은 invalidWorkspace")
    func writeWorkspaceInvalid() async {
        let (plugin, _) = client(.json(
            400, "{\"error\":{\"code\":\"invalid_workspace\",\"message\":\"m\",\"details\":{\"reason\":\"outside_home\"}}}"))
        do {
            _ = try await plugin.updateWorkspaceSettings(root: "/var/example-data")
            Issue.record("오류가 던져지지 않았다")
        } catch let error as HejoError {
            guard case .invalidWorkspace(let m) = error else { Issue.record("\(error)"); return }
            #expect(m.details["reason"] == .string("outside_home"))
        } catch { Issue.record("\(error)") }
    }

    // MARK: 보관 해제

    private let topicJSON = """
    {"id":"topic_1","project_id":"proj_1","title":"되살린 주제","flight_no":1,"flight_code":"HJ001","status":"DEPARTED",
     "archived":false,"agents":[],"default_recipient":null,"pending_count":0,
     "created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","last_message_at":null}
    """

    @Test("unarchiveTopic: POST /topics/{id}/unarchive, 본문 없음, Topic으로 디코드")
    func unarchive() async throws {
        let (plugin, server) = client(.json(200, topicJSON))
        let topic = try await plugin.unarchiveTopic(id: "topic_1")
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "POST" && request.path == base + "/topics/topic_1/unarchive" && request.body.isEmpty)
        #expect(topic.id == "topic_1" && topic.archived == false)
    }

    @Test("unarchiveTopic: 없는 주제는 notFound(.topic)")
    func unarchiveNotFound() async {
        let (plugin, _) = client(.json(404, "{\"error\":{\"code\":\"topic_not_found\",\"message\":\"m\",\"details\":{}}}"))
        await #expect {
            _ = try await plugin.unarchiveTopic(id: "topic_missing")
        } throws: { error in
            if case HejoError.notFound(.topic, _) = error { return true } else { return false }
        }
    }

    @Test("topic.updated reason unarchived: 디코드되고, 목록에서 다시 세어지며(ALL·DONE +1) 주제가 나타난다")
    func unarchivedEvent() async throws {
        let data = "{\"topic\":\(topicJSON),\"previous_status\":\"DEPARTED\",\"reason\":\"unarchived\",\"takeoff\":false}"
        let event = try HejoEvent.decode(name: "topic.updated", data: Data(data.utf8))
        guard case .topicUpdated(let payload) = event else { Issue.record("\(event)"); return }
        #expect(payload.reason == .unarchived && payload.takeoff == false && payload.topic.archived == false)

        let loader = PageLoader<Topic>(configuration: PageLoaderConfiguration(pageSize: 10)) { _ in
            Page(items: [], page: PageInfo(limit: 10, before: nil, after: nil), counts: TopicCounts(all: 0, active: 0, done: 0))
        }
        await loader.loadInitial()
        await loader.apply(event, projectID: "proj_1")
        let state = await loader.state
        #expect(state.items.map(\.id) == ["topic_1"])
        #expect(state.counts == TopicCounts(all: 1, active: 0, done: 1))
    }

    // MARK: 상수

    @Test("승인 대기 시간 상수는 계약의 1~3600")
    func timeoutConstants() {
        #expect(ContractConstants.approvalTimeoutMin == 1 && ContractConstants.approvalTimeoutMax == 3600)
    }

    @Test("추론 값 집합은 계약 1.5절의 7개")
    func reasoningValues() {
        #expect(ContractConstants.agentReasoningValues == ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"])
    }

    @Test("ApprovalMode 값은 manual·smart·off 세 가지다")
    func approvalModes() {
        #expect(ApprovalMode.allCases.map(\.rawValue) == ["manual", "smart", "off"])
    }
}

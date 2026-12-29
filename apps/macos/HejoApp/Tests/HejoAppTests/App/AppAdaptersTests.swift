// 7단계 App/ 어댑터 시험: 설정 창의 변경 표현이 HejoCore 요청 모양(명시적 null 구분)으로 정확히 옮겨지는지, 오류가 설정 창 오류로 옮겨지는지.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite("설정 창 서버 어댑터(App/)")
struct AppAdaptersTests {
    private func body(_ update: AgentConfigUpdate) throws -> [String: Any] {
        let data = try JSONEncoder().encode(update)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("항목 없음은 키 생략, 추론 clear는 명시적 null, 모델은 값으로만")
    func updateMappingKeepsThreeStates() throws {
        let none = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate()))
        #expect(none.isEmpty)

        let cleared = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate(reasoning: .clear)))
        #expect(cleared["model"] == nil)  // 모델은 null을 보낼 수 없다
        #expect(cleared["reasoning"] is NSNull)

        let set = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate(
            model: AgentModelRef(provider: "p", id: "m"), reasoning: .set("high"), approvalMode: .manual, approvalTimeout: 120)))
        #expect((set["model"] as? [String: String]) == ["provider": "p", "id": "m"])
        #expect(set["reasoning"] as? String == "high")
        let approvals = try #require(set["approvals"] as? [String: Any])
        #expect(approvals["mode"] as? String == "manual")
        #expect(approvals["timeout"] as? Int == 120)
        #expect(set["format_guide"] == nil)

        let follow = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate(formatGuide: .clear)))
        #expect(follow.count == 1 && follow["format_guide"] is NSNull)
        let off = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate(formatGuide: .set(false))))
        #expect(off.count == 1 && off["format_guide"] as? Bool == false)
    }

    @Test("질문 대기 시간: 그것만 바꿔도 보내고, 바꾸지 않으면 키가 없고, 옛 서버의 없는 값은 nil로 남는다")
    func questionTimeoutMapping() throws {
        let alone = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate(questionTimeout: 600)))
        #expect(alone.count == 1 && alone["approvals"] as? [String: Int] == ["question_timeout": 600])
        let others = try body(PluginSettingsAPI.map(SettingsAgentConfigUpdate(approvalMode: .manual, approvalTimeout: 120)))
        #expect((others["approvals"] as? [String: Any])?.keys.sorted() == ["mode", "timeout"])

        for value in [nil, 0, 90] as [Int?] {
            let core = AgentConfig(profile: "mira", approvals: ApprovalConfig(mode: .smart, timeout: 60, questionTimeout: value))
            #expect(PluginSettingsAPI.map(core).approvals.questionTimeout == value)
        }
    }

    @Test("서버 오류가 설정 창 오류로 옮겨진다(확인 요구·잘못된 값·없는 직원)")
    func errorMapping() {
        let confirm = HejoError.conflict(.confirmationRequired, ServerMessage(code: "confirmation_required", message: "비싼 모델이에요"))
        #expect(PluginSettingsAPI.map(confirm) == .confirmationRequired(message: "비싼 모델이에요"))
        let invalid = HejoError.invalidValue(ServerMessage(code: "invalid_value", message: "범위 밖"))
        #expect(PluginSettingsAPI.map(invalid) == .invalidValue(message: "범위 밖"))
        let missing = HejoError.notFound(.profile, ServerMessage(code: "profile_not_found"))
        #expect(PluginSettingsAPI.map(missing) == .profileNotFound)
    }

    @Test("설정 값 변환: 승인 모드·모델·도구 상태가 그대로 옮겨진다")
    func configMapping() {
        let core = AgentConfig(
            profile: "mira", model: ModelRef(provider: "p", id: "m"), reasoning: "low",
            approvals: ApprovalConfig(mode: .off, timeout: 60),
            toolsets: [AgentToolset(name: "web", configured: false, enabled: true)],
            skills: [AgentSkill(name: "s", enabled: false)], formatGuide: false, formatGuideSet: true)
        let mapped = PluginSettingsAPI.map(core)
        #expect(!mapped.formatGuide && mapped.formatGuideSet)
        #expect(mapped.model == AgentModelRef(provider: "p", id: "m"))
        #expect(mapped.approvals.mode == .off && mapped.approvals.timeout == 60)
        #expect(mapped.toolsets == [ToolsetState(name: "web", enabled: true, configured: false)])
        #expect(mapped.skills == [SkillState(name: "s", enabled: false)])
    }

    @Test("설정 값 변환: 툴셋 설명이 옮겨진다")
    func toolsetDescriptionMapping() {
        let core = AgentConfig(
            profile: "mira", model: nil, reasoning: nil, approvals: ApprovalConfig(mode: .smart, timeout: 60),
            toolsets: [AgentToolset(name: "web", configured: true, enabled: true, description: "웹 검색")])
        #expect(PluginSettingsAPI.map(core).toolsets == [ToolsetState(name: "web", enabled: true, configured: true, description: "웹 검색")])
    }

    @Test("툴셋 도움말: 설명·연결 여부 네 경우와 공백만 있는 설명")
    func toolsetHelp() {
        let connect = "연결(키·로그인·기기 짝짓기)이 필요합니다."
        #expect(ToolsetState.help(description: "웹 검색", configured: true) == "웹 검색")
        #expect(ToolsetState.help(description: "웹 검색", configured: false) == "웹 검색\n" + connect)
        #expect(ToolsetState.help(description: "", configured: false) == connect)
        #expect(ToolsetState.help(description: "", configured: true) == nil)
        #expect(ToolsetState.help(description: "  \n ", configured: true) == nil)
        #expect(ToolsetState.help(description: "  \n ", configured: false) == connect)
        #expect(ToolsetState.help(description: " 웹 검색 ", configured: true) == "웹 검색")
        #expect(ToolsetState(name: "x", enabled: false, configured: false, description: "설명").help == "설명\n" + connect)
    }

    // MARK: 보관한 주제

    /// 프로젝트 둘(둘째는 둘째 쪽)과 관제실이 있는 서버. 첫 프로젝트의 주제 51개 가운데 마지막 하나가 둘째 쪽에 보관돼 있다.
    private func archiveServer() -> MockHejoServer {
        let server = MockHejoServer()
        server.plugin("GET", "/projects") { request in
            request.query["after"] == "cur_p2"
                ? .ok(Fixture.page([Fixture.project("proj_b", "둘째")], before: "cur_p1"))
                : .ok(Fixture.page([Fixture.project("proj_a", "첫째")], after: "cur_p2"))
        }
        server.plugin("GET", "/projects/proj_a/topics") { request in
            request.query["after"] == "cur_t2"
                ? .ok(Fixture.page([Fixture.topic("topic_51", title: "51번째", no: 51, archived: true)], before: "cur_t1"))
                : .ok(Fixture.page((1...50).map { Fixture.topic("topic_\($0)", title: "주제", no: $0) }, after: "cur_t2"))
        }
        server.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page([
            Fixture.topic("topic_b", project: "proj_b", title: "둘째 쪽 프로젝트", no: 52, archived: true)])))
        ControlRoomScene.install(server)
        server.plugin("GET", "/projects/\(ControlRoomScene.projectID)/topics", .ok(Fixture.page([
            Fixture.topic("topic_h", project: ControlRoomScene.projectID, title: "관제실 주제", no: 53, archived: true)])))
        return server
    }

    private func settingsAPI(_ server: MockHejoServer) -> PluginSettingsAPI {
        PluginSettingsAPI(plugin: { PluginClient(transport: server) }, hermesStatus: { nil })
    }

    @Test("보관한 주제: 둘째 쪽의 주제와 프로젝트, 관제실까지 읽고, after가 없으면 더 읽지 않는다")
    func archivedTopicsReadsEveryPage() async throws {
        let server = archiveServer()
        #expect(try await settingsAPI(server).archivedTopics() == [
            ArchivedTopic(id: "topic_51", title: "51번째", projectName: "첫째", flightCode: "HJ051"),
            ArchivedTopic(id: "topic_b", title: "둘째 쪽 프로젝트", projectName: "둘째", flightCode: "HJ052"),
            ArchivedTopic(id: "topic_h", title: "관제실 주제", projectName: "관제실", flightCode: "HJ053"),
        ])
        #expect(server.sent("GET", "/projects").map(\.query) == [["limit": "50"], ["limit": "50", "after": "cur_p2"]])
        #expect(server.sent("GET", "/projects/proj_a/topics").map(\.query) == [
            ["limit": "50", "include_archived": "true"], ["limit": "50", "include_archived": "true", "after": "cur_t2"],
        ])
        #expect(server.sent("GET", "/projects/proj_b/topics").count == 1)
        #expect(server.sent("GET", "/projects/\(ControlRoomScene.projectID)/topics").count == 1)
    }

    @Test("보관한 주제: 가계부는 앱이 공간의 id를 알 때만 읽고, 모르면 가계부 요청을 보내지 않는다")
    func archivedTopicsReadsFinanceOnlyWhenKnown() async throws {
        let server = archiveServer()
        server.plugin("GET", "/projects/proj_fin", .ok(Fixture.project("proj_fin", "가계부")))
        server.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page([
            Fixture.topic("topic_f", project: "proj_fin", title: "가계부 주제", no: 54, archived: true)])))
        var api = settingsAPI(server)
        #expect(try await !api.archivedTopics().contains { $0.projectName == "가계부" })
        #expect(!server.requests.contains { $0.path.contains("finance") || $0.path.contains("proj_fin") })

        api.financeProjectID = { "proj_fin" }
        #expect(try await api.archivedTopics().last
            == ArchivedTopic(id: "topic_f", title: "가계부 주제", projectName: "가계부", flightCode: "HJ054"))
        #expect(!server.requests.contains { $0.path.contains("finance") })
    }
}

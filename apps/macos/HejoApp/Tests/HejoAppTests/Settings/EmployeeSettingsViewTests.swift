import Testing
@testable import HejoApp

@MainActor
@Suite struct EmployeeSettingsViewTests {
    @Test func reasoningPickerUsesFullNamesAndOriginalTags() {
        let options = AgentReasoningOption.options(current: "xhigh")
        #expect(options.map(\.tag) == ["none", "minimal", "low", "medium", "high", "xhigh"])
        #expect(options.map(\.title) == ["추론 끔", "Minimal", "Low", "Medium", "High", "Extra High"])
        let missing = AgentReasoningOption.options(current: nil).first
        #expect(missing?.title == "Hermes 기본" && missing?.tag == "")
        let extra = AgentReasoningOption.options(current: "ultra").first
        #expect(extra?.title == "Ultra" && extra?.tag == "ultra")
    }

    @Test func listFailureInvalidatesSelectionButLateFailureCannotClearANewerProfile() async throws {
        let api = FakeSettingsAPI(configs: ["mira": FakeSettingsAPI.sampleConfig(), "writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await model.loadAgents()
        let previous = model.selection
        api.agentListOverride = {
            await model.select("writer")
            throw SettingsAPIError.failed(message: "이전 요청")
        }
        await model.loadAgents()
        #expect(model.profile == "writer")
        #expect(model.config != nil && model.message == nil && model.selection != previous)
        let selected = model.selection
        api.agentListOverride = { throw SettingsAPIError.failed(message: "목록 조회 실패") }
        await model.loadAgents()
        #expect(model.agents.isEmpty && model.profile == nil && model.config == nil)
        #expect(model.selection != selected && model.message == "목록 조회 실패")
        #expect(api.requests(containing: "PUT").isEmpty)
    }

    @Test func selectionAndWritesAreExclusiveAcrossReentry() async throws {
        let first = FakeSettingsAPI.sampleConfig()
        var second = first
        second.approvals = SettingsApprovalValues(mode: .manual, timeout: 120)
        second.model = AgentModelRef(provider: "sample", id: "writer")
        second.reasoning = "high"
        second.toolsets[0].enabled = true
        second.skills[0].enabled = true
        let api = FakeSettingsAPI(configs: ["mira": first, "writer": second])
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        let hire = AgentHireModel(api: api, agents: model)
        let activity = EmployeeSettingsActivity()
        let page = AgentsTabView(model: model, hire: hire, activity: activity)
        await page.activity.run { await model.loadAgents() }?.value
        #expect(model.config == first)

        let selection = page.activity.run { await model.select("writer") }
        let reopened = AgentsTabView(model: model, hire: hire, activity: activity)
        #expect(reopened.activity.busy)
        let stale = reopened.activity.run { await model.setSkill("notes", enabled: false) }
        #expect(stale == nil)
        await selection?.value
        #expect(model.profile == "writer")
        #expect(model.config == second)
        #expect(api.requests(containing: "PUT").isEmpty)

        let save = reopened.activity.run { _ = await model.setApprovalTimeout("180") }
        let switchDuringSave = page.activity.run { await model.select("mira") }
        #expect(switchDuringSave == nil)
        await save?.value
        #expect(!activity.busy)
        #expect(api.requests(containing: "PUT") == ["PUT /agents/writer/config approvals.timeout=180 confirm=false"])
        await page.activity.run { await model.select("mira") }?.value
        #expect(model.config == first)
    }

    /// 스킬 장터에서 설치한 스킬이 설정을 다시 열면 보인다(REQ-SM-01 AC-04).
    @Test func reopeningRereadsTheShownEmployee() async throws {
        let first = FakeSettingsAPI.sampleConfig()
        let api = FakeSettingsAPI(configs: ["mira": first, "writer": first])
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await model.refreshOnOpen()
        await model.select("writer")
        #expect(model.config == first)

        var changed = first
        changed.skills[0].enabled.toggle()
        api.setConfig(changed, for: "writer")
        let before = api.requests(containing: "GET /agents/writer/config").count
        await model.refreshOnOpen()
        #expect(model.profile == "writer" && model.config == changed)
        #expect(api.requests(containing: "GET /agents/writer/config").count == before + 1)
    }

    /// 제한 없음(0)인 직원의 다른 승인 설정을 바꿔도 0을 보내지 않는다.
    @Test func otherApprovalSavesNeverSendTheUnlimitedQuestionTimeout() async throws {
        var config = FakeSettingsAPI.sampleConfig()
        config.approvals.questionTimeout = 0
        let api = FakeSettingsAPI(configs: ["mira": config])
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await model.loadAgents()
        await model.setApprovalMode(.manual)
        await model.setApprovalTimeout("120")
        #expect(api.requests(containing: "PUT") == [
            "PUT /agents/mira/config approvals.mode=manual confirm=false",
            "PUT /agents/mira/config approvals.timeout=120 confirm=false",
        ])
        #expect(model.config?.approvals == SettingsApprovalValues(mode: .manual, timeout: 120, questionTimeout: 0))
        #expect(model.message == nil)
    }

    @Test func cancellationAndFailedSaveLeaveOtherEmployeeUnchanged() async throws {
        let initial = FakeSettingsAPI.sampleConfig()
        let api = FakeSettingsAPI(configs: ["mira": initial, "writer": initial])
        let prompt = MockConfirmation()
        prompt.answers = [false]
        let model = AgentSettingsModel(api: api, confirmation: prompt)
        let activity = EmployeeSettingsActivity()
        await model.loadAgents()
        await activity.run { await model.select("writer") }?.value
        await activity.run { await model.setApprovalMode(.off) }?.value
        #expect(prompt.asked.count == 1)
        #expect(api.requests(containing: "PUT").isEmpty)
        #expect(model.config == initial)

        api.agentConfigWriteFailure = .failed(message: "저장 실패")
        await activity.run { await model.setReasoning("high") }?.value
        #expect(model.message == "저장 실패")
        #expect(model.config == initial)
        #expect(api.requests(containing: "PUT") == ["PUT /agents/writer/config reasoning=high confirm=false"])
        await activity.run { await model.select("mira") }?.value
        #expect(model.profile == "mira")
        #expect(model.message == nil)
        #expect(model.config == initial)
    }
}

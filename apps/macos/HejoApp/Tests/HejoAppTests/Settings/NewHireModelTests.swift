import Testing
@testable import HejoApp

@MainActor
struct NewHireModelTests {
    @Test func cancellationOrAnotherWindowsHireDoesNotOpenModelSettings() {
        #expect(!HireRules.shouldShowModel(hired: nil, selected: nil))
        #expect(!HireRules.shouldShowModel(hired: nil, selected: "writer"))
        #expect(!HireRules.shouldShowModel(hired: "newhire", selected: nil))
        #expect(!HireRules.shouldShowModel(hired: "newhire", selected: "writer"))
    }

    @Test func sheetClosesBeforeNewProfileIsSelected() async {
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let agents = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        let hire = AgentHireModel(api: api, agents: agents)
        await agents.loadAgents()
        await hire.begin()
        hire.name = "newhire"

        // 목록을 다시 읽는 동안 고용 결과는 도착했지만 아직 이전 직원이 선택돼 있다.
        api.agentListOverride = {
            await MainActor.run {
                hire.dismiss()
                #expect(hire.result?.profile == "newhire")
                #expect(agents.profile == "writer")
                #expect(!HireRules.shouldShowModel(hired: hire.result?.profile, selected: agents.profile))
            }
            return [.init(profile: "writer", displayName: "Writer"), .init(profile: "newhire", displayName: "New")]
        }
        defer { api.agentListOverride = nil }
        await hire.submit()
        #expect(!hire.isPresented)
        #expect(HireRules.shouldShowModel(hired: hire.result?.profile, selected: agents.profile))
        #expect(api.requests(containing: "PUT").isEmpty)
    }
}

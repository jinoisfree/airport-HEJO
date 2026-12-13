// 설정 창 직원 탭의 직원별 '서식 안내' 줄. 모의 서버에 나간 요청 기록과 다시 읽은 값으로 단정한다.
// 실제 서버·키체인은 쓰지 않는다.
import Foundation
import Testing
@testable import HejoApp

@MainActor
@Suite struct AgentFormatGuideSettingsTests {
    private static func config(formatGuide: Bool, set: Bool) -> SettingsAgentConfig {
        var config = FakeSettingsAPI.sampleConfig()
        config.formatGuide = formatGuide
        config.formatGuideSet = set
        return config
    }

    private func loaded(_ api: FakeSettingsAPI) async -> AgentSettingsModel {
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await model.loadAgents()
        return model
    }

    @Test func toggleSendsOnePutWithValueForSelectedEmployee() async throws {
        let api = FakeSettingsAPI(configs: ["mira": Self.config(formatGuide: true, set: false), "writer": Self.config(formatGuide: true, set: false)])
        let model = await loaded(api)
        await model.select("writer")
        #expect(model.config?.formatGuide == true && model.config?.formatGuideSet == false)

        await model.setFormatGuide(false)
        #expect(api.requests(containing: "PUT").count == 1)
        #expect(api.requests(containing: "PUT /agents/writer/config format_guide=false confirm=false").count == 1)
        #expect(model.config?.formatGuide == false && model.config?.formatGuideSet == true)
        #expect(model.message == nil)
        #expect(try await api.agentConfig(profile: "mira").formatGuideSet == false, "다른 직원은 그대로")

        await model.setFormatGuide(true)
        #expect(api.requests(containing: "PUT").count == 2)
        #expect(api.requests(containing: "PUT /agents/writer/config format_guide=true confirm=false").count == 1)
        #expect(model.config?.formatGuide == true && model.config?.formatGuideSet == true)
    }

    @Test func followCommonSendsNullAndShowsAppWideValue() async throws {
        let api = FakeSettingsAPI(configs: ["writer": Self.config(formatGuide: false, set: true)])
        _ = try await api.setFormatGuide(true)
        let model = await loaded(api)
        #expect(model.config?.formatGuide == false && model.config?.formatGuideSet == true)

        await model.followCommonFormatGuide()
        #expect(api.requests(containing: "PUT /agents/").count == 1)
        #expect(api.requests(containing: "PUT /agents/writer/config format_guide=null confirm=false").count == 1)
        #expect(model.config?.formatGuideSet == false)
        #expect(model.config?.formatGuide == true, "앱 공통 값을 따른다")
        #expect(model.message == nil)
    }

    @Test func captionAndButtonFollowStoredFlag() throws {
        #expect(AgentSettingsText.formatGuideTitle == "서식 안내")
        #expect(AgentSettingsText.formatGuideFollowing == "앱 공통 설정을 따르는 중")
        #expect(AgentSettingsText.formatGuideFollowCommon == "공통 설정 따르기")
        #expect(ChatSettingsModel.formatGuideNote.contains("따로 정하지 않은 직원"))
        // 직원 탭: 직원별 값이 있으면 '공통 설정 따르기' 버튼, 없으면 '따르는 중' 안내를 보인다.
        let tabs = try String(
            contentsOf: SettingsRepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Settings/Views/AgentTabViews.swift"),
            encoding: .utf8)
        let row = try #require(tabs.range(of: "SettingsCard(AgentSettingsText.formatGuideTitle)"))
        let body = String(tabs[row.lowerBound...].prefix(1200))
        let ifSet = try #require(body.range(of: "if config.formatGuideSet {"))
        let button = try #require(body.range(of: "Button(AgentSettingsText.formatGuideFollowCommon)"))
        let elseBranch = try #require(body.range(of: "} else {"))
        let following = try #require(body.range(of: "Text(AgentSettingsText.formatGuideFollowing)"))
        #expect(ifSet.upperBound <= button.lowerBound && button.upperBound <= elseBranch.lowerBound && elseBranch.upperBound <= following.lowerBound)
        #expect(body.contains("model.setFormatGuide(on)") && body.contains("model.followCommonFormatGuide()"))
        #expect(body.contains("Text(AgentSettingsText.formatGuideNote)"))
    }

    @Test func failedSaveKeepsShownValueAndShowsError() async throws {
        let api = FakeSettingsAPI(configs: ["writer": Self.config(formatGuide: true, set: false)])
        let model = await loaded(api)
        api.agentConfigWriteFailure = .failed(message: "서버에 닿지 않아요.")

        await model.setFormatGuide(false)
        #expect(api.requests(containing: "PUT /agents/writer/config format_guide=false").count == 1)
        #expect(model.config?.formatGuide == true && model.config?.formatGuideSet == false)
        #expect(model.message == "서버에 닿지 않아요.")
        #expect(!model.busy)

        api.agentConfigWriteFailure = nil
        await model.setFormatGuide(false)
        #expect(model.config?.formatGuide == false && model.message == nil)
    }

    @Test func switchingEmployeesShowsEachOwnValue() async throws {
        let api = FakeSettingsAPI(configs: [
            "mira": Self.config(formatGuide: false, set: true),
            "writer": Self.config(formatGuide: true, set: false),
        ])
        let model = await loaded(api)
        #expect(model.profile == "mira")
        #expect(model.config?.formatGuide == false && model.config?.formatGuideSet == true)

        await model.select("writer")
        #expect(model.config?.formatGuide == true && model.config?.formatGuideSet == false)

        await model.select("mira")
        #expect(model.config?.formatGuide == false && model.config?.formatGuideSet == true)
        #expect(api.requests(containing: "PUT").isEmpty)
    }
}

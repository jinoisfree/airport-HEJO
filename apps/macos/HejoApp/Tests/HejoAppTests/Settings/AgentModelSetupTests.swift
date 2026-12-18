import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct AgentModelSetupTests {
    private final class Layout {
        var rows: [SettingsAnchor: [CGRect]] = [:]
        var highlighted: SettingsAnchor?
    }

    @Test(arguments: [720, 1152])
    func modelRowWithPhotoEditorAfterHire(width: Int) async throws {
        let api = SetupAPI()
        let agents = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        let hire = AgentHireModel(api: api, agents: agents)
        let navigation = SettingsNavigation()
        navigation.select(.agents, target: .studioAccounts)
        let activity = EmployeeSettingsActivity()
        let layout = Layout()
        let host = NSHostingView(rootView: AgentsTabView(model: agents, hire: hire, activity: activity)
            .environmentObject(navigation)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .onPreferenceChange(SettingsRows.self) { layout.rows = $0 }
            .onPreferenceChange(HighlightedSetting.self) { layout.highlighted = $0 })
        let rect = CGRect(x: 0, y: 0, width: width, height: 600)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0..<60 {
            host.layoutSubtreeIfNeeded()
            if agents.profile == "writer", !activity.busy { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(agents.profile == "writer" && !activity.busy)
        await hire.begin()
        hire.name = "newhire"
        await hire.submit()
        hire.dismiss()
        try #require(HireRules.shouldShowModel(hired: hire.result?.profile, selected: agents.profile))
        navigation.select(.agents, target: .model)
        for _ in 0..<60 {
            host.layoutSubtreeIfNeeded()
            if layout.highlighted == .model, let row = layout.rows[.model]?.first,
               rect.contains(row), !row.isEmpty { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let row = try #require(layout.rows[.model]?.first)
        #expect(layout.highlighted == .model && rect.contains(row) && !row.isEmpty)
        #expect(agents.profile == "newhire" && agents.modelOptionsState == .loaded)
        #expect(api.server.requests(containing: "PUT").isEmpty)
    }

    @Test func hireChooseConfirmAndReopen() async throws {
        let api = SetupAPI()
        let confirmation = MockConfirmation()
        let agents = AgentSettingsModel(api: api, confirmation: confirmation)
        let hire = AgentHireModel(api: api, agents: agents)
        await agents.loadAgents()
        await hire.begin()
        hire.name = "newhire"
        await hire.submit()
        hire.dismiss()
        #expect(agents.profile == "newhire")
        #expect(agents.config?.model == nil)
        #expect(api.server.requests(containing: "PUT").isEmpty)
        let choice = AgentModelChoice(options: agents.modelOptions, current: agents.config?.model)
        let first = try #require(choice.groups.first?.entries.first?.agentRef)
        let ref = try #require(choice.reference(for: .model(first)))
        #expect(ref == SetupAPI.candidate)
        confirmation.answers = [false]
        await agents.setModel(ref)
        #expect(agents.config?.model == nil)
        #expect(api.server.requests(containing: "confirm=true").isEmpty)
        confirmation.answers = [true]
        await agents.setModel(ref)
        #expect(api.server.requests(containing: "PUT /agents/newhire/config model=openai-codex/gpt-expensive confirm=true").count == 1)
        let reopened = AgentSettingsModel(api: api, confirmation: confirmation)
        await reopened.select("newhire")
        #expect(reopened.config?.model == ref)
        #expect(api.server.requests(containing: "PUT /agents/writer").isEmpty)
    }

    @Test func failureAndMismatchedReadbackNeverShowRequestedModel() async {
        let api = SetupAPI()
        let agents = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await agents.select("writer")
        let original = agents.config?.model
        let ref = AgentModelRef(provider: "anthropic", id: "another")
        api.server.agentConfigWriteFailure = .failed(message: "저장 실패")
        await agents.setModel(ref)
        #expect(agents.message == "저장 실패")
        #expect(agents.config?.model == original)
        api.server.agentConfigWriteFailure = nil
        // 서버가 성공을 반환하지만 재조회에서는 같은 ID의 다른 제공자가 보인다.
        await agents.setModel(ref)
        #expect(agents.config?.model == AgentModelRef(provider: "other", id: ref.id))
        #expect(agents.message != nil)
    }
}

private final class SetupAPI: SettingsServerAPI {
    static let candidate = AgentModelRef(provider: "openai-codex", id: "gpt-expensive")
    let server = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])

    func agents() async throws -> [SettingsAgentSummary] { try await server.agents() }
    func agentConfig(profile: String) async throws -> SettingsAgentConfig {
        var config = try await server.agentConfig(profile: profile)
        if profile == "newhire", config.model?.id == "gpt-base" { config.model = nil }
        if config.model?.id == "another" { config.model = AgentModelRef(provider: "other", id: "another") }
        return config
    }
    func modelOptions(profile: String) async throws -> ModelOptions {
        ModelOptions(current: Self.candidate, models: [.init(ref: Self.candidate, label: "후보", subscriptionRoute: true)])
    }
    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig {
        try await server.updateAgentConfig(profile: profile, update: update, confirm: confirm)
    }
    func hireTemplates() async throws -> [SettingsHireTemplate] { try await server.hireTemplates() }
    func hire(template: String, name: String, displayName: String?) async throws -> SettingsHireResult {
        try await server.hire(template: template, name: name, displayName: displayName)
    }
    func setToolset(profile: String, name: String, enabled: Bool) async throws {
        try await server.setToolset(profile: profile, name: name, enabled: enabled)
    }
    func setSkill(profile: String, name: String, enabled: Bool) async throws {
        try await server.setSkill(profile: profile, name: name, enabled: enabled)
    }
    func workspaceRoot() async throws -> String { try await server.workspaceRoot() }
    func setWorkspaceRoot(_ path: String) async throws -> String { try await server.setWorkspaceRoot(path) }
    func archivedTopics() async throws -> [ArchivedTopic] { try await server.archivedTopics() }
    func unarchive(topicID: String) async throws { try await server.unarchive(topicID: topicID) }
    func serverStatus() async throws -> ServerStatusInfo { try await server.serverStatus() }
}

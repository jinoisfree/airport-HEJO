// 설정 창 직원 탭의 모델 선택 상자(AgentModelChoice). 모의 서버만 쓰고 실제 설정 저장소·키체인·서버는 쓰지 않는다.
// 모델 ID는 시험용 꾸밈 값이다(앱 코드에는 모델 이름이 없다).
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 모델 목록만 바꿔 주는 모의 서버. 나머지는 `FakeSettingsAPI`에 넘겨 요청 기록을 그대로 쓴다.
@MainActor
private final class ModelListAPI: SettingsServerAPI {
    let base: FakeSettingsAPI
    var options: ModelOptions
    init(base: FakeSettingsAPI, options: ModelOptions) { self.base = base; self.options = options }

    func agents() async throws -> [SettingsAgentSummary] { try await base.agents() }
    func agentConfig(profile: String) async throws -> SettingsAgentConfig { try await base.agentConfig(profile: profile) }
    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig {
        try await base.updateAgentConfig(profile: profile, update: update, confirm: confirm)
    }
    func setToolset(profile: String, name: String, enabled: Bool) async throws { try await base.setToolset(profile: profile, name: name, enabled: enabled) }
    func setSkill(profile: String, name: String, enabled: Bool) async throws { try await base.setSkill(profile: profile, name: name, enabled: enabled) }
    func modelOptions(profile: String) async throws -> ModelOptions { options }
    func hireTemplates() async throws -> [SettingsHireTemplate] { try await base.hireTemplates() }
    func hire(template: String, name: String, displayName: String?) async throws -> SettingsHireResult {
        try await base.hire(template: template, name: name, displayName: displayName)
    }
    func workspaceRoot() async throws -> String { try await base.workspaceRoot() }
    func setWorkspaceRoot(_ path: String) async throws -> String { try await base.setWorkspaceRoot(path) }
    func formatGuide() async throws -> Bool { try await base.formatGuide() }
    func setFormatGuide(_ on: Bool) async throws -> Bool { try await base.setFormatGuide(on) }
    func archivedTopics() async throws -> [ArchivedTopic] { try await base.archivedTopics() }
    func unarchive(topicID: String) async throws { try await base.unarchive(topicID: topicID) }
    func serverStatus() async throws -> ServerStatusInfo { try await base.serverStatus() }
}

@MainActor
struct ModelChoiceTests {
    private static func option(_ provider: String, _ id: String) -> ModelOptions.ModelOption {
        ModelOptions.ModelOption(ref: AgentModelRef(provider: provider, id: id), label: id, subscriptionRoute: true)
    }

    /// Hermes가 준 순서: 다른 제공자가 섞여 있고, Codex가 Claude보다 먼저 나온다.
    private static let mixed = ModelOptions(current: nil, models: [
        option("openai-codex", "gpt-7.2-codex"),
        option("openrouter", "other-model-9"),
        option("anthropic", "claude-opus-8-1"),
        option("anthropic", "claude-opus-7-9"),
        option("openai-codex", "gpt-7.1-codex"),
        option("anthropic", "claude-haiku-6-0"),
        option("gemini", "gemini-9-pro"),
    ])

    private static func ids(_ entries: [ModelCatalog.Entry]) -> [String] { entries.map(\.modelID) }

    @Test func onlyClaudeAndCodexInLatestAndPreviousSections() {
        let choice = AgentModelChoice(options: Self.mixed, current: AgentModelRef(provider: "anthropic", id: "claude-opus-8-1"))
        #expect(choice.mode == .picker)
        #expect(choice.groups.map(\.title) == ["최신", "이전 모델"])
        // 최신: Claude 구역(Hermes 순) → Codex 구역. 이전: 같은 순서.
        #expect(Self.ids(choice.groups[0].entries) == ["claude-opus-8-1", "claude-haiku-6-0", "gpt-7.2-codex"])
        #expect(Self.ids(choice.groups[1].entries) == ["claude-opus-7-9", "gpt-7.1-codex"])
        let shown = Set(choice.groups.flatMap(\.entries).map(\.agentRef.provider))
        #expect(shown == ["anthropic", "openai-codex"])
        #expect(choice.groups[0].entries.map(\.displayName) == ["Opus 8.1", "Haiku 6.0", "GPT-7.2 Codex"])
        #expect(choice.outsideLine == nil && choice.outsideTag == nil)
        #expect(choice.selection == .model(AgentModelRef(provider: "anthropic", id: "claude-opus-8-1")))
    }

    @Test func noPreviousSectionWhenEveryModelIsLatest() {
        let options = ModelOptions(current: nil, models: [Self.option("anthropic", "claude-opus-8-1"), Self.option("openai-codex", "gpt-7.2-codex")])
        let choice = AgentModelChoice(options: options, current: nil)
        #expect(choice.groups.map(\.title) == ["최신"])
        #expect(choice.selection == nil)
        let first = AgentModelRef(provider: "anthropic", id: "claude-opus-8-1")
        #expect(choice.reference(for: .model(first)) == first)
    }

    @Test func choosingGivesThatReferenceOnce() {
        let current = AgentModelRef(provider: "anthropic", id: "claude-opus-8-1")
        let choice = AgentModelChoice(options: Self.mixed, current: current)
        var applied: [AgentModelRef] = []
        let picked = AgentModelRef(provider: "openai-codex", id: "gpt-7.1-codex")
        if let ref = choice.reference(for: .model(picked)) { applied.append(ref) }
        #expect(applied == [picked])
        // 이미 선택된 줄, 고를 수 없는 줄, 보이지 않는 모델은 보내지 않는다.
        if let ref = choice.reference(for: .model(current)) { applied.append(ref) }
        if let ref = choice.reference(for: .outside(AgentModelRef(provider: "gemini", id: "gemini-9-pro"))) { applied.append(ref) }
        if let ref = choice.reference(for: .model(AgentModelRef(provider: "gemini", id: "gemini-9-pro"))) { applied.append(ref) }
        #expect(applied == [picked])
    }

    @Test func choosingInAgentTabSendsOnePutWithProviderAndID() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let fake = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: ModelListAPI(base: fake, options: Self.mixed), confirmation: rig.confirmation)
        await model.loadAgents()
        let config = try #require(model.config)
        let choice = AgentModelChoice(options: model.modelOptions, current: config.model)

        let ref = try #require(choice.reference(for: .model(AgentModelRef(provider: "anthropic", id: "claude-opus-7-9"))))
        await model.setModel(ref)
        #expect(fake.requests(containing: "PUT /agents/writer/config").count == 1)
        #expect(fake.requests(containing: "PUT /agents/writer/config model=anthropic/claude-opus-7-9 confirm=false").count == 1)
        #expect(model.config?.model == AgentModelRef(provider: "anthropic", id: "claude-opus-7-9"))

        // 다시 읽은 값으로 만든 선택 상자는 고른 줄(이전 모델)을 선택해 보인다.
        let after = AgentModelChoice(options: model.modelOptions, current: model.config?.model)
        #expect(after.selection == .model(AgentModelRef(provider: "anthropic", id: "claude-opus-7-9")))
        #expect(after.outsideLine == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func delayedSubscriptionAppearsAfterSwitchOrReopen(onReopen: Bool, fromCodex: Bool) async throws {
        let claude = AgentModelRef(provider: "anthropic", id: "claude-opus-8-1")
        let codex = AgentModelRef(provider: "openai-codex", id: "gpt-7.2-codex")
        let (start, other) = fromCodex ? (codex, claude) : (claude, codex)
        var config = FakeSettingsAPI.sampleConfig()
        config.model = start
        let fake = FakeSettingsAPI(configs: ["writer": config])
        let api = ModelListAPI(base: fake, options: ModelOptions(current: start, models: [
            Self.unconfirmed(start.provider, start.id), Self.option(other.provider, other.id),
        ]))
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await model.loadAgents()
        if !onReopen { api.options = Self.mixed }
        await model.setModel(other)
        #expect(model.config?.model == other)
        if onReopen {
            let hidden = AgentModelChoice(options: model.modelOptions, current: model.config?.model)
            #expect(hidden.reference(for: .model(start)) == nil)
            api.options = Self.mixed
            await model.refreshOnOpen()
        }
        let choice = AgentModelChoice(options: model.modelOptions, current: model.config?.model)
        let back = try #require(choice.reference(for: .model(start)))
        await model.setModel(back)
        #expect(model.config?.model == start)
        #expect(fake.requests(containing: "PUT /agents/writer/config").count == 2)
    }

    @Test func currentOutsideTwoProvidersShowsDisabledCurrentLine() {
        let current = AgentModelRef(provider: "openrouter", id: "other-model-9")
        let choice = AgentModelChoice(options: Self.mixed, current: current)
        #expect(choice.mode == .picker)
        #expect(choice.outsideLine == "현재: other-model-9")
        #expect(choice.outsideTag == .outside(current))
        #expect(choice.selection == .outside(current), "선택 표시가 비지 않는다")
        #expect(!choice.groups.flatMap(\.entries).contains { $0.agentRef == current }, "다른 제공자 모델은 줄로 보이지 않는다")
        #expect(choice.reference(for: .outside(current)) == nil)
    }

    @Test func candidateDefaultNeverSelectsAnUnsetProfileModel() {
        let first = AgentModelRef(provider: "anthropic", id: "claude-opus-8-1")
        for hint in [first, AgentModelRef(provider: "openrouter", id: "other-model-9")] {
            let options = ModelOptions(current: hint, models: Self.mixed.models)
            let choice = AgentModelChoice(options: options, current: nil)
            #expect(choice.selection == nil)
            #expect(choice.outsideLine == nil)
            #expect(choice.reference(for: .model(first)) == first)
            #expect(AgentModelChoiceText.currentLine(nil) == "지금: 미지정")
        }
    }

    @Test func noTwoProviderModelsShowsNoticeInsteadOfPicker() {
        let options = ModelOptions(current: nil, models: [Self.option("openrouter", "other-model-9"), Self.option("gemini", "gemini-9-pro")])
        let choice = AgentModelChoice(options: options, current: AgentModelRef(provider: "gemini", id: "gemini-9-pro"))
        #expect(choice.mode == .notice("구독 로그인을 확인할 수 있는 모델이 없습니다."))
        #expect(choice.groups.isEmpty)
    }

    @Test func noModelsFromHermesKeepsDirectEntry() {
        #expect(AgentModelChoice(options: nil, current: nil).mode == .directEntry)
        let empty = AgentModelChoice(options: ModelOptions(current: nil, models: []), current: AgentModelRef(provider: "openai", id: "gpt-base"))
        #expect(empty.mode == .directEntry)
    }

    // AC-4: 목록 밖 모델도 표시 이름을 쓰고 원래 참조를 유지한다.
    @Test func outsideModelUsesDisplayNameWhenRecognized() {
        for (id, name) in [("claude-sonnet-5-5", "Sonnet 5.5"), ("model-example-1", "model-example-1")] {
            let current = AgentModelRef(provider: "example-provider", id: id)
            let choice = AgentModelChoice(options: Self.mixed, current: current)
            #expect(choice.outsideLine == "현재: \(name)")
            #expect(choice.selection == .outside(current))
        }
    }

    @Test func currentLineIncludesModelAndProviderNames() {
        for (provider, label) in [("anthropic", "Claude"), ("openai-codex", "Codex"), ("example-provider", "example-provider")] {
            let model = AgentModelRef(provider: provider, id: "claude-sonnet-5-5")
            #expect(AgentModelChoiceText.currentLine(model) == "지금: Sonnet 5.5 · \(label)")
        }
    }

    @Test func hiddenContextSuffix() {
        let sub = "anthropic"
        let api = AgentModelRef(provider: "claude-example", id: "claude-sonnet-5-5")
        let options = ModelOptions(current: nil, models: [
            .init(ref: api, label: api.id),
            Self.option(sub, "claude-sonnet-5-5"), Self.option(sub, "claude-sonnet-5-5[1m]"), Self.option(sub, "claude-opus-5-5"),
            Self.option(sub, "sonnet"), Self.option(sub, "opus"), Self.option("openai-codex", "gpt-7.2-codex"),
        ])
        let current = AgentModelRef(provider: sub, id: "sonnet")
        let choice = AgentModelChoice(options: options, current: current)
        let shown = choice.groups.flatMap(\.entries).map(\.agentRef)
        #expect(Set(shown.map(\.provider)) == [sub, "openai-codex"])
        #expect(AgentModelChoiceText.currentLine(current) == "지금: Sonnet · Claude")
        #expect(choice.selection == .model(current) && choice.outsideLine == nil)
        let version = AgentModelRef(provider: sub, id: "claude-sonnet-5-5")
        let matching = choice.groups.flatMap(\.entries).filter { $0.displayName == "Sonnet 5.5" }
        #expect(matching.map(\.agentRef) == [version])
        #expect(choice.reference(for: .model(version)) == version)
        let pinned = AgentModelChoice(options: options, current: version)
        #expect(pinned.reference(for: .model(current)) == current)
        #expect(choice.reference(for: .model(api)) == nil)
        // 거짓인 직원별 제공자가 현재이면 현재 제공자 예외로 그 구역이 뽑히고 현재 모델이 선택된 줄이 된다.
        let employee = AgentModelChoice(options: options, current: api)
        #expect(employee.selection == .model(api) && employee.outsideLine == nil)
        #expect(Set(employee.groups.flatMap(\.entries).map(\.agentRef.provider)) == ["claude-example", "openai-codex"])
        #expect(employee.reference(for: .model(api)) == nil)   // 이미 선택된 줄
        #expect(employee.reference(for: .model(version)) == nil)   // 구역마다 제공자 하나: `anthropic` 줄은 없다
    }

    // MARK: 현재 제공자 예외
    // `subscriptionRoute: false`는 API 키 로그인과 근거 부족 둘 다 같은 입력이다.

    private static func unconfirmed(_ provider: String, _ id: String) -> ModelOptions.ModelOption {
        ModelOptions.ModelOption(ref: AgentModelRef(provider: provider, id: id), label: id, subscriptionRoute: false)
    }

    private static let allUnconfirmed = ModelOptions(current: nil, models: [
        unconfirmed("openai-codex", "gpt-7.2-codex"),
        unconfirmed("anthropic", "claude-opus-8-1"),
        unconfirmed("anthropic", "claude-opus-7-9"),
        unconfirmed("anthropic", "claude-haiku-6-0"),
    ])

    @Test func unconfirmedCurrentProviderStillShowsPicker() {
        let current = AgentModelRef(provider: "anthropic", id: "claude-opus-8-1")
        let choice = AgentModelChoice(options: Self.allUnconfirmed, current: current)
        #expect(choice.mode == .picker)
        #expect(choice.groups.map(\.title) == ["최신", "이전 모델"])
        #expect(Self.ids(choice.groups[0].entries) == ["claude-opus-8-1", "claude-haiku-6-0"])   // 다른 제공자(Codex)의 거짓 모델은 숨김
        #expect(Self.ids(choice.groups[1].entries) == ["claude-opus-7-9"])
        #expect(choice.selection == .model(current) && choice.outsideLine == nil && choice.outsideTag == nil)
        let other = AgentModelRef(provider: "anthropic", id: "claude-opus-7-9")
        #expect(choice.reference(for: .model(other)) == other)
        #expect(choice.reference(for: .model(current)) == nil)
        #expect(choice.reference(for: .model(AgentModelRef(provider: "openai-codex", id: "gpt-7.2-codex"))) == nil)
    }

    @Test func unconfirmedWithoutCurrentShowsNotice() {
        let choice = AgentModelChoice(options: Self.allUnconfirmed, current: nil)
        #expect(choice.mode == .notice(AgentModelChoiceText.noSubscription))
        #expect(AgentModelChoiceText.noSubscription == "구독 로그인을 확인할 수 있는 모델이 없습니다.")
        #expect(choice.groups.isEmpty && choice.selection == nil)
        // 후보 응답의 current(지정 여부 아님)는 예외의 근거가 되지 않는다.
        let hinted = ModelOptions(current: AgentModelRef(provider: "anthropic", id: "claude-opus-8-1"), models: Self.allUnconfirmed.models)
        #expect(AgentModelChoice(options: hinted, current: nil).mode == .notice(AgentModelChoiceText.noSubscription))
    }
}

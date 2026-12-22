import Foundation

/// 스킬 장터 요청(`SkillHubService`)의 실제 구현. Hermes 표준 경로는 `HermesClient`의 연결을, 직원 설정·준비물·쉬운 설명은 `PluginClient`를 쓴다.
/// 뼈대: C1 갈래가 채운다.
public struct SkillHubClient: SkillHubService {
    let core: HTTPCore
    let plugin: PluginClient

    public init(hermes: HermesClient, plugin: PluginClient) {
        core = hermes.core
        self.plugin = plugin
    }

    private func todo<T>() throws -> T { throw HejoError.unexpected("아직 연결하지 않았다") }

    public func officialSkills(profile: String) async throws -> [HubSkill] { try todo() }
    public func sources(profile: String) async throws -> HubSourcesState { try todo() }
    public func search(query: String, source: String, profile: String) async throws -> HubSearchResult { try todo() }
    public func preview(identifier: String, profile: String) async throws -> HubPreview { try todo() }
    public func scan(identifier: String, profile: String) async throws -> HubScan { try todo() }
    public func install(identifier: String, profile: String) async throws -> HubAction { try todo() }
    public func uninstall(name: String, profile: String) async throws -> HubAction { try todo() }
    public func updateAll(profile: String) async throws -> HubAction { try todo() }
    public func updates(profile: String) async throws -> [HubUpdate] { try todo() }
    public func actionStatus(name: String) async throws -> HubActionStatus { try todo() }
    public func installedSkills(profile: String) async throws -> [InstalledSkill] { try todo() }
    public func setLocked(name: String, locked: Bool, profile: String) async throws { let _: Int = try todo() }
    public func content(name: String, profile: String) async throws -> String? { try todo() }
    public func updateContent(name: String, content: String, profile: String) async throws { let _: Int = try todo() }
    public func createSkill(name: String, content: String, category: String?, profile: String) async throws { let _: Int = try todo() }
    public func keys(profile: String) async throws -> [String: HubKeyState] { try todo() }
    public func messagingKeyNames(profile: String) async throws -> Set<String> { try todo() }
    public func saveKey(name: String, value: String, profile: String) async throws { let _: Int = try todo() }
    public func requirements(agent: String, skillMD: String) async throws -> SkillRequirements { try todo() }
    public func explain(identifier: String, name: String, generate: Bool) async throws -> SkillExplainReply { try todo() }
    public func agents() async throws -> [AgentSummary] { try todo() }
    public func agentConfig(profile: String) async throws -> AgentConfig { try todo() }
    public func setSkill(profile: String, name: String, enabled: Bool) async throws -> AgentSkill { try todo() }
    public func setToolset(profile: String, name: String, enabled: Bool) async throws -> AgentToolset { try todo() }
}

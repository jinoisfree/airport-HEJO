// 설정 창(Settings/)을 HejoCore·터미널 모델에 잇는 어댑터(공유 파일, 구현 담당만 수정, 7단계).
// 설정 창은 HejoCore 새 타입을 모르므로, 여기서 `SettingsServerAPI`를 `PluginClient`로 옮기고 `ConnectionSwitching`을 터미널 모델로 옮긴다.
import Foundation
import HejoCore

/// `SettingsServerAPI`를 지금 연결된 `PluginClient`로 구현한다. 연결이 없으면 `SettingsAPIError.failed`.
struct PluginSettingsAPI: SettingsServerAPI {
    /// 호출 때마다 지금 연결의 클라이언트를 얻는다(주소를 바꾸면 새 클라이언트).
    let plugin: @Sendable () async -> PluginClient?
    /// 연결 탭 상태: 연결된 서버의 Hermes 상태. 연결이 없으면 `nil`.
    let hermesStatus: @Sendable () async -> HermesStatus?

    private func client() async throws -> PluginClient {
        guard let client = await plugin() else { throw SettingsAPIError.failed(message: "서버에 연결되어 있지 않아요.") }
        return client
    }

    func agents() async throws -> [SettingsAgentSummary] {
        try await call { try await $0.agents().map { SettingsAgentSummary(profile: $0.profile, displayName: $0.displayName) } }
    }

    func agentConfig(profile: String) async throws -> SettingsAgentConfig {
        try await call { Self.map(try await $0.agentConfig(profile: profile)) }
    }

    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig {
        let core = Self.map(update)
        return try await call { Self.map(try await $0.updateAgentConfig(profile: profile, update: core, confirm: confirm)) }
    }

    func setToolset(profile: String, name: String, enabled: Bool) async throws {
        try await call { _ = try await $0.setToolset(profile: profile, name: name, enabled: enabled) }
    }

    func setSkill(profile: String, name: String, enabled: Bool) async throws {
        try await call { _ = try await $0.setSkill(profile: profile, name: name, enabled: enabled) }
    }

    func modelOptions(profile: String) async throws -> ModelOptions {
        try await call { client in
            let list = try await client.models(agent: profile)
            return ModelOptions(
                current: list.current.map { AgentModelRef(provider: $0.provider, id: $0.id) },
                models: list.models.map {
                    ModelOptions.ModelOption(ref: AgentModelRef(provider: $0.provider, id: $0.id), label: $0.label)
                })
        }
    }

    func workspaceRoot() async throws -> String {
        try await call { try await $0.workspaceSettings().workspaceRoot }
    }

    func setWorkspaceRoot(_ path: String) async throws -> String {
        try await call { try await $0.updateWorkspaceSettings(root: path).workspaceRoot }
    }

    func archivedTopics() async throws -> [ArchivedTopic] {
        try await call { client in
            var result: [ArchivedTopic] = []
            var projectCursor: String?
            repeat {
                let projects = try await client.projects(limit: 50, before: projectCursor)
                for project in projects.items {
                    var topicCursor: String?
                    repeat {
                        let page = try await client.topics(
                            projectID: project.id, limit: 50, before: topicCursor, includeArchived: true)
                        result += page.items.filter(\.archived).map {
                            ArchivedTopic(id: $0.id, title: $0.title, projectName: project.name, flightCode: $0.flightCode)
                        }
                        topicCursor = page.page.before
                    } while topicCursor != nil
                }
                projectCursor = projects.page.before
            } while projectCursor != nil
            return result
        }
    }

    func unarchive(topicID: String) async throws {
        try await call { _ = try await $0.unarchiveTopic(id: topicID) }
    }

    func serverStatus() async throws -> ServerStatusInfo {
        guard let status = await hermesStatus() else { throw SettingsAPIError.failed(message: "서버에 연결되어 있지 않아요.") }
        let contract = (try? await client().health().contractVersion) ?? "알 수 없음"
        return ServerStatusInfo(
            hermesVersion: status.version, contractVersion: contract, loginMode: status.authRequired ? "gate" : "loopback")
    }

    // MARK: 변환

    private func call<T>(_ body: (PluginClient) async throws -> T) async throws -> T {
        let client = try await client()
        do {
            return try await body(client)
        } catch let error as HejoError {
            throw Self.map(error)
        }
    }

    static func map(_ error: HejoError) -> SettingsAPIError {
        let message = error.serverMessage?.message ?? ""
        switch error {
        case .conflict(.confirmationRequired, _): return .confirmationRequired(message: message)
        case .invalidValue(let server): return .invalidValue(message: server.message ?? "")
        case .notFound(.profile, _): return .profileNotFound
        default: return .failed(message: error.description)
        }
    }

    static func map(_ config: AgentConfig) -> SettingsAgentConfig {
        SettingsAgentConfig(
            model: config.model.map { AgentModelRef(provider: $0.provider, id: $0.id) },
            reasoning: config.reasoning,
            approvals: SettingsApprovalValues(
                mode: SettingsApprovalMode(rawValue: config.approvals.mode.rawValue) ?? .smart, timeout: config.approvals.timeout),
            toolsets: config.toolsets.map { ToolsetState(name: $0.name, enabled: $0.enabled, configured: $0.configured) },
            skills: config.skills.map { SkillState(name: $0.name, enabled: $0.enabled) })
    }

    /// 설정 창의 변경 표현을 HejoCore의 겹 옵셔널로 옮긴다: 항목 없음 → `nil`(키 생략), `.clear` → `.some(nil)`(명시적 null), `.set` → 값.
    static func map(_ update: SettingsAgentConfigUpdate) -> AgentConfigUpdate {
        var core = AgentConfigUpdate()
        switch update.model {
        case .none: break
        case .some(.clear): core.model = .some(nil)
        case .some(.set(let ref)): core.model = .some(ModelRef(provider: ref.provider, id: ref.id))
        }
        switch update.reasoning {
        case .none: break
        case .some(.clear): core.reasoning = .some(nil)
        case .some(.set(let value)): core.reasoning = .some(value)
        }
        if update.approvalMode != nil || update.approvalTimeout != nil {
            core.approvals = ApprovalUpdate(mode: update.approvalMode.flatMap { ApprovalMode(rawValue: $0.rawValue) }, timeout: update.approvalTimeout)
        }
        return core
    }
}

/// `ConnectionSwitching`을 터미널 모델에 잇는다. 주소 검증·저장·연결은 모델의 `changeAddress`가 한다.
@MainActor
final class TerminalConnectionSwitcher: ConnectionSwitching {
    private let model: TerminalModel
    private let openTerminal: () -> Void

    init(model: TerminalModel, openTerminal: @escaping () -> Void) {
        self.model = model
        self.openTerminal = openTerminal
    }

    var currentAddress: String { model.currentAddress }

    func switchServer(to address: String) async throws {
        if let failure = await model.changeAddress(address) { throw SettingsAPIError.failed(message: failure) }
    }

    func disconnect() async {
        model.shutdown()
        model.reconnect()
    }

    func presentLogin() {
        openTerminal()
        model.reconnect()
    }
}

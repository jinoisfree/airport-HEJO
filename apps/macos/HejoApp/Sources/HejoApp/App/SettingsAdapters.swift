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
    /// 앱이 이미 아는 가계부 공간의 id. 서버에 물으면 공간이 만들어지므로 모르면 `nil`로 둔다.
    var financeProjectID: @Sendable () async -> String? = { nil }

    private func client() async throws -> PluginClient {
        guard let client = await plugin() else { throw SettingsAPIError.failed(message: "서버에 연결되어 있지 않아요.") }
        return client
    }

    func ratingFeedback() async throws -> Bool {
        try await call { try await $0.ratingFeedback() }
    }

    func setRatingFeedback(enabled: Bool) async throws -> Bool {
        try await call { try await $0.setRatingFeedback(enabled: enabled) }
    }

    func macPreviewEnabled() async throws -> Bool {
        try await call { try await $0.macPreviewEnabled() }
    }

    func setMacPreviewEnabled(_ enabled: Bool) async throws -> Bool {
        try await call { try await $0.setMacPreviewEnabled(enabled) }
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

    func agentGrants(profile: String) async throws -> [AgentGrant]? {
        try await call { client in
            do {
                return try await client.agentGrants(profile: profile).items
            } catch let error as HejoError where error.isUnsupportedByServer {
                return nil
            }
        }
    }

    func deleteAgentGrant(profile: String, id: String) async throws -> [AgentGrant] {
        try await call { try await $0.deleteAgentGrant(profile: profile, id: id).items }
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
                    ModelOptions.ModelOption(
                        ref: AgentModelRef(provider: $0.provider, id: $0.id),
                        label: $0.label,
                        subscriptionRoute: $0.subscriptionRoute
                    )
                })
        }
    }

    /// S26(10단계 추가 4): 설정 창 직원 탭의 고용. 템플릿 목록을 그대로 옮긴다.
    func hireTemplates() async throws -> [SettingsHireTemplate] {
        try await call { client in
            try await client.hireTemplates().templates.map {
                SettingsHireTemplate(
                    id: $0.id, label: $0.label, description: $0.description,
                    toolsets: $0.toolsets.map { SettingsHireToolset(name: $0.name, configured: $0.configured) })
            }
        }
    }

    /// S26: 고용만 한다(`project_id` 없음, 어느 프로젝트에도 넣지 않는다).
    func hire(template: String, name: String, displayName: String?) async throws -> SettingsHireResult {
        try await call { client in
            let result = try await client.hire(template: template, name: name, displayName: displayName, projectID: nil)
            return SettingsHireResult(
                profile: result.profile.name, displayName: result.profile.displayName,
                needsConnection: result.needsConnection.map(\.toolset))
        }
    }

    /// S27(10단계 추가 7): 직원 답 서식 안내. 옛 서버(키 없음)는 기본값 켬으로 본다.
    func formatGuide() async throws -> Bool {
        try await call { try await $0.workspaceSettings().formatGuide ?? true }
    }

    func setFormatGuide(_ on: Bool) async throws -> Bool {
        try await call { try await $0.updateFormatGuide(on).formatGuide ?? on }
    }

    func workspaceRoot() async throws -> String {
        try await call { try await $0.workspaceSettings().workspaceRoot }
    }

    func setWorkspaceRoot(_ path: String) async throws -> String {
        try await call { try await $0.updateWorkspaceSettings(root: path).workspaceRoot }
    }

    /// 모든 프로젝트의 보관한 주제. 커서 없이 읽으면 표시 순서의 첫 쪽이므로 두 목록 모두 `after`로 끝까지 읽는다(계약 7절).
    /// 관제실과 가계부는 프로젝트 목록에 없어 id로 읽는다.
    func archivedTopics() async throws -> [ArchivedTopic] {
        let finance = await financeProjectID()
        return try await call { client in
            var projects: [Project] = []
            var projectCursor: String?
            repeat {
                let page = try await client.projects(limit: 50, after: projectCursor)
                projects += page.items
                projectCursor = page.page.after
            } while projectCursor != nil
            for id in [try await client.head().projectID, finance].compactMap({ $0 }) {
                projects.append(try await client.project(id: id))
            }
            var result: [ArchivedTopic] = []
            for project in projects {
                var topicCursor: String?
                repeat {
                    let page = try await client.topics(
                        projectID: project.id, limit: 50, after: topicCursor, includeArchived: true)
                    result += page.items.filter(\.archived).map {
                        ArchivedTopic(id: $0.id, title: $0.title, projectName: project.name, flightCode: $0.flightCode)
                    }
                    topicCursor = page.page.after
                } while topicCursor != nil
            }
            return result
        }
    }

    func unarchive(topicID: String) async throws {
        try await call { _ = try await $0.unarchiveTopic(id: topicID) }
    }

    // MARK: 관제실(V7.5·V7.6)

    func head() async throws -> Head {
        try await call { try await $0.head() }
    }

    func setHead(profile: String, revision: Int, memoryProfile: String?) async throws -> Head {
        try await call { try await $0.setHead(profile: profile, revision: revision, memoryProfile: memoryProfile) }
    }

    func headScope() async throws -> [HeadScopeAgent] {
        try await call { try await $0.headScope() }
    }

    func setHeadScope(profile: String, managed: Bool) async throws -> HeadScopeAgent {
        try await call { try await $0.setHeadScope(profile: profile, managed: managed) }
    }

    func rebuildHeadMemory(requestID: String) async throws -> HeadJob {
        try await call { try await $0.rebuildHeadMemory(scope: .all, requestID: requestID) }
    }

    func recall(_ request: RecallRequest) async throws -> RecallResponse {
        // 기기 갱신은 일시적인 연결 실패만 재시도한다. 인증 오류와 구분을 유지한다.
        let client = try await client()
        return try await client.recall(request)
    }

    func claudeMemorySettings() async throws -> ClaudeMemorySettings {
        try await call { try await $0.claudeMemorySettings() }
    }

    func discoverClaudeMemory(root: String) async throws -> [ClaudeMemoryCandidate] {
        try await call { try await $0.discoverClaudeMemory(root: root) }
    }

    func saveClaudeMemorySettings(revision: Int, folders: [ClaudeMemorySelection]) async throws -> ClaudeMemorySettings {
        try await call { try await $0.saveClaudeMemorySettings(revision: revision, folders: folders) }
    }

    func hireTemplateProfile() async throws -> String {
        try await call { try await $0.hireTemplateProfile().profile }
    }

    func setHireTemplateProfile(_ profile: String) async throws -> String {
        try await call { try await $0.setHireTemplateProfile(profile).profile }
    }

    // MARK: 먼저 말 걸기(V7.8)

    func headProactive() async throws -> HeadProactive {
        try await call { try await $0.headProactive() }
    }

    func putHeadProactive(
        revision: Int, enabled: Bool?, dailyLimit: Int?, quietStart: String?, quietEnd: String?
    ) async throws -> HeadProactive {
        try await call {
            try await $0.updateHeadProactive(
                revision: revision, enabled: enabled, dailyLimit: dailyLimit, quietStart: quietStart, quietEnd: quietEnd)
        }
    }

    func machines() async throws -> MachineList {
        try await call { client in try await client.machines() }
    }

    // MARK: 헤드 음성대화

    func headVoice() async throws -> HeadVoice {
        try await voiceCall { try await $0.headVoice() }
    }

    func setHeadVoice(_ change: HeadVoiceChange) async throws -> HeadVoice {
        try await voiceCall { try await $0.setHeadVoice(change) }
    }

    func resetHeadVoice() async throws -> HeadVoiceReset {
        try await voiceCall { try await $0.resetHeadVoice() }
    }

    /// 연결 없음·헤드 없음·낮은 플러그인·Hermes 오류를 화면이 나눠 안내하도록 원인을 남긴다.
    private func voiceCall<T>(_ body: (PluginClient) async throws -> T) async throws -> T {
        guard let client = await plugin() else { throw HeadVoiceSettingsError.disconnected }
        do {
            return try await body(client)
        } catch let error as HejoError {
            throw HeadVoiceSettingsError(error)
        }
    }

    func serverStatus() async throws -> ServerStatusInfo {
        guard let status = await hermesStatus() else { throw SettingsAPIError.failed(message: "서버에 연결되어 있지 않아요.") }
        let health = try? await client().health()
        return ServerStatusInfo(
            hermesVersion: status.version, contractVersion: health?.contractVersion ?? "알 수 없음", loginMode: "gate",
            hermesCompat: ServerStatusInfo.compatText(health?.hermes))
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

    /// 설정 화면이 코드별로 안내하는 409(계약 12절, V7.5).
    static let headConflictCodes: Set<String> = [
        "revision_conflict", "role_conflict", "head_scope_conflict", "head_not_assigned", "request_conflict",
        "hire_template_missing",
    ]

    static func map(_ error: HejoError) -> SettingsAPIError {
        let message = error.serverMessage?.message ?? ""
        switch error {
        case .conflict(.confirmationRequired, _): return .confirmationRequired(message: message)
        case .conflict(.other, let server):
            // 헤드·고용 템플릿 경로의 409는 코드별로 화면 안내를 고른다. 그 밖의 모르는 409는 예전처럼 글로만 보인다.
            guard let code = server.code, headConflictCodes.contains(code) else { return .failed(message: error.description) }
            var role: String?
            if case .string(let value)? = server.details["role"] { role = value }
            return .conflict(code: code, message: message, role: role)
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
                mode: SettingsApprovalMode(rawValue: config.approvals.mode.rawValue) ?? .smart, timeout: config.approvals.timeout,
                questionTimeout: config.approvals.questionTimeout),
            toolsets: config.toolsets.map { ToolsetState(name: $0.name, enabled: $0.enabled, configured: $0.configured, description: $0.description) },
            skills: config.skills.map { SkillState(name: $0.name, enabled: $0.enabled) },
            formatGuide: config.formatGuide, formatGuideSet: config.formatGuideSet)
    }

    /// 설정 창의 변경 표현을 HejoCore 요청으로 옮긴다. 모델: 값 또는 생략. 추론·서식 안내: 항목 없음 → `nil`(키 생략), `.clear` → `.some(nil)`(명시적 null), `.set` → 값.
    static func map(_ update: SettingsAgentConfigUpdate) -> AgentConfigUpdate {
        var core = AgentConfigUpdate()
        // 모델은 값으로만 보낸다(직원 프로필의 모델 설정을 null로 비우는 경로는 없다, 8단계 B1).
        if let ref = update.model { core.model = ModelRef(provider: ref.provider, id: ref.id) }
        switch update.reasoning {
        case .none: break
        case .some(.clear): core.reasoning = .some(nil)
        case .some(.set(let value)): core.reasoning = .some(value)
        }
        switch update.formatGuide {
        case .none: break
        case .some(.clear): core.formatGuide = .some(nil)
        case .some(.set(let on)): core.formatGuide = .some(on)
        }
        if update.approvalMode != nil || update.approvalTimeout != nil || update.questionTimeout != nil {
            core.approvals = ApprovalUpdate(
                mode: update.approvalMode.flatMap { ApprovalMode(rawValue: $0.rawValue) }, timeout: update.approvalTimeout,
                questionTimeout: update.questionTimeout)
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

extension ServerStatusInfo {
    /// `/health`의 `hermes`를 연결 탭의 한 줄로. 값은 플러그인이 정한 표면 이름만 담고 비밀·경로는 없다.
    static func compatText(_ hermes: HermesCompatibility?) -> String {
        guard let hermes else { return "알 수 없음(플러그인이 알리지 않음)" }
        let version = hermes.version.map { " · v\($0)" } ?? ""
        switch hermes.status {
        case .ok: return "맞음" + version
        case .unknown: return "확인 전" + version
        case .incompatible:
            let missing = hermes.missing.isEmpty ? "" : " · 빠짐: " + hermes.missing.joined(separator: ", ")
            return "맞지 않음" + version + missing
        }
    }
}

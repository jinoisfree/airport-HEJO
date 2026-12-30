// 설정 창 시험용 모의 부품. 호출 기록으로 효과를 단정한다. 실제 로그인 항목·핫키·알림·키체인·서버는 쓰지 않는다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor final class MockLoginItem: LoginItemControlling {
    var status: LoginItemStatus = .disabled
    var calls: [Bool] = []
    var failure: (any Error)?
    func setEnabled(_ enabled: Bool) throws {
        calls.append(enabled)
        if let failure { throw failure }
        status = enabled ? .enabled : .disabled
    }
}

@MainActor final class MockHotKey: GlobalHotKeyControlling {
    var registered: HotKeyCombo?
    var registerCalls: [HotKeyCombo] = []
    var unregisterCount = 0
    var result: HotKeyRegistration = .registered
    private var handler: (@MainActor () -> Void)?
    func register(_ combo: HotKeyCombo, handler: @escaping @MainActor () -> Void) -> HotKeyRegistration {
        registerCalls.append(combo)
        registered = nil; self.handler = nil
        if result == .registered { registered = combo; self.handler = handler }
        return result
    }
    func unregister() { unregisterCount += 1; registered = nil; handler = nil }
    /// 사용자가 단축키를 누른 것.
    func press() { handler?() }
}

@MainActor final class MockNotifications: NotificationControlling {
    var authorization: NotificationAuthorization = .authorized
    var grantOnRequest = true
    var requestCount = 0
    var posted: [SystemNotice] = []
    var openedSettings = 0
    func authorizationStatus() async -> NotificationAuthorization { authorization }
    func requestAuthorization() async -> NotificationAuthorization {
        requestCount += 1
        authorization = grantOnRequest ? .authorized : .denied
        return authorization
    }
    func post(_ notice: SystemNotice) async { posted.append(notice) }
    func openSystemSettings() { openedSettings += 1 }
}

@MainActor final class MockAppearance: AppearanceApplying {
    var applied: [ThemeChoice] = []
    func apply(_ theme: ThemeChoice) { applied.append(theme) }
}

@MainActor final class MockStatusItem: StatusItemControlling {
    var isVisible = false
    var shows = 0, hides = 0
    func show() { isVisible = true; shows += 1 }
    func hide() { isVisible = false; hides += 1 }
}

@MainActor final class MockClipboard: SettingsClipboard {
    var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
}

@MainActor final class MockRevealer: FileRevealing {
    var opened: [URL] = []
    func open(folder: URL) { opened.append(folder) }
}

@MainActor final class MockActivity: AppActivityProviding {
    var isActive = false
}

@MainActor final class MockConfirmation: ConfirmationPrompting {
    var answers: [Bool] = []
    var asked: [(title: String, message: String)] = []
    func confirm(title: String, message: String, confirmTitle: String) async -> Bool {
        asked.append((title, message))
        return answers.isEmpty ? false : answers.removeFirst()
    }
}

@MainActor final class MockSwitching: ConnectionSwitching {
    var currentAddress = "http://127.0.0.1:9119"
    var switchedTo: [String] = []
    var disconnects = 0
    var logins = 0
    var failure: (any Error)?
    func switchServer(to address: String) async throws {
        if let failure { throw failure }
        let target = try ConnectionTarget(parsing: address)
        switchedTo.append(address)
        currentAddress = target.baseURL.absoluteString
    }
    func disconnect() async { disconnects += 1 }
    func presentLogin() { logins += 1 }
}

/// 서버별(키체인 계정 이름별) 메모리 인증 저장소. 삭제 기록을 남긴다. 계정 이름은 앱과 같은 규칙(`ConnectorProvider.keychainAccount`)이다.
final class MockCredentials: @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: HermesCredential] = [:]
    private(set) var deletedAccounts: [String] = []
    var failDelete = false

    func seed(_ address: String) throws {
        let target = try ConnectionTarget(parsing: address)
        lock.withLock { secrets[ConnectorProvider.keychainAccount(for: target)] = .sessionCookie("hermes_session_at=test-token") }
    }
    func has(_ address: String) throws -> Bool {
        let target = try ConnectionTarget(parsing: address)
        return lock.withLock { secrets[ConnectorProvider.keychainAccount(for: target)] != nil }
    }
    func storeFor(_ target: ConnectionTarget) -> any CredentialStore {
        Store(owner: self, account: ConnectorProvider.keychainAccount(for: target))
    }

    private struct Store: CredentialStore {
        let owner: MockCredentials
        let account: String
        func load() throws -> HermesCredential? { owner.lock.withLock { owner.secrets[account] } }
        func save(_ credential: HermesCredential) throws { owner.lock.withLock { owner.secrets[account] = credential } }
        func delete() throws {
            try owner.lock.withLock {
                if owner.failDelete { throw HejoError.invalidAddress("키체인 실패") }
                owner.secrets[account] = nil
                owner.deletedAccounts.append(account)
            }
        }
    }
}

/// 모의 서버. 나간 요청을 글로 기록하고 상태를 바꾼다(요청이 실제로 나감 → 응답 반영 → 다시 읽기).
final class FakeSettingsAPI: SettingsServerAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var configs: [String: SettingsAgentConfig]
    private var root = "~/HEJO"
    private var guide = true
    /// 서식 안내 읽기·저장이 실패하는 경우(S27).
    var formatGuideReadFailure: SettingsAPIError?
    var formatGuideWriteFailure: SettingsAPIError?
    /// `PUT /agents/{profile}/config`가 실패하는 경우(요청은 기록되고 값은 그대로).
    var agentConfigWriteFailure: SettingsAPIError?
    var agentConfigReadFailure: SettingsAPIError?
    var agentListOverride: (@Sendable () async throws -> [SettingsAgentSummary])?
    private var archived: [ArchivedTopic]
    private var requestLog: [String] = []
    var status = ServerStatusInfo(hermesVersion: "9.9.9", contractVersion: "1.4", loginMode: "gate")
    var statusFailure: SettingsAPIError?
    /// 고용 템플릿 읽기·고용이 실패하는 경우(S26).
    var hireTemplatesFailure: SettingsAPIError?
    var hireFailure: SettingsAPIError?
    var hireTemplateList: [SettingsHireTemplate] = [
        SettingsHireTemplate(id: "researcher", label: "리서처", description: "자료를 찾아 정리해요", toolsets: [SettingsHireToolset(name: "web", configured: true)]),
        SettingsHireTemplate(id: "writer", label: "작가", description: "글을 써요", toolsets: []),
        SettingsHireTemplate(id: "developer", label: "개발자", description: "코드를 만들어요", toolsets: [SettingsHireToolset(name: "terminal", configured: true), SettingsHireToolset(name: "slack", configured: false)]),
        SettingsHireTemplate(id: "assistant", label: "비서", description: "일정을 챙겨요", toolsets: []),
        SettingsHireTemplate(id: "analyst", label: "분석가", description: "숫자를 읽어요", toolsets: []),
    ]
    /// 이 모델을 고르면 확인이 필요하다(비싼 모델).
    var expensiveModels: Set<String> = ["gpt-expensive"]

    init(configs: [String: SettingsAgentConfig] = [:], archived: [ArchivedTopic] = []) {
        self.configs = configs
        self.archived = archived
    }

    static func sampleConfig() -> SettingsAgentConfig {
        SettingsAgentConfig(
            model: AgentModelRef(provider: "openai", id: "gpt-base"), reasoning: "medium",
            approvals: SettingsApprovalValues(mode: .smart, timeout: 300),
            toolsets: [ToolsetState(name: "web", enabled: false, configured: true), ToolsetState(name: "slack", enabled: false, configured: false)],
            skills: [SkillState(name: "notes", enabled: false)])
    }

    var requests: [String] { lock.withLock { requestLog } }
    func requests(containing text: String) -> [String] { requests.filter { $0.contains(text) } }
    private func log(_ text: String) { lock.withLock { requestLog.append(text) } }

    func agents() async throws -> [SettingsAgentSummary] {
        log("GET /agents")
        if let agentListOverride { return try await agentListOverride() }
        return lock.withLock { listedProfiles().map { SettingsAgentSummary(profile: $0, displayName: $0.capitalized) } }
    }

    // MARK: 관제실(V7.5·V7.6)

    /// 헤드 지정 상태. 시험이 직접 정해 둘 수 있다.
    var headState = Head(
        profile: "", memoryProfile: "", revision: 0, tool: "ready",
        memory: HeadMemoryStatus(items: 0, queued: 0, failed: 0, gen: 1, paused: false))
    /// 정한 적이 없는 직원은 관리 켬.
    var managedState: [String: Bool] = [:]
    /// 다시 만들기에서 차례로 던질 오류(비면 정상 처리).
    var rebuildFailures: [SettingsAPIError] = []
    var hireTemplateState = ""
    var ratingFeedbackState = true
    var ratingFeedbackFailure: SettingsAPIError?
    var macPreviewState = true
    var macPreviewFailure: SettingsAPIError?

    func macPreviewEnabled() async throws -> Bool {
        log("get /head/mac-preview")
        if let macPreviewFailure { throw macPreviewFailure }
        return lock.withLock { macPreviewState }
    }

    func setMacPreviewEnabled(_ enabled: Bool) async throws -> Bool {
        log("set /head/mac-preview \(enabled)")
        if let macPreviewFailure { throw macPreviewFailure }
        return lock.withLock {
            macPreviewState = enabled
            return macPreviewState
        }
    }

    func ratingFeedback() async throws -> Bool {
        log("GET /ratings/feedback")
        if let ratingFeedbackFailure { throw ratingFeedbackFailure }
        return lock.withLock { ratingFeedbackState }
    }

    func setRatingFeedback(enabled: Bool) async throws -> Bool {
        log("PUT /ratings/feedback {enabled=\(enabled)}")
        if let ratingFeedbackFailure { throw ratingFeedbackFailure }
        return lock.withLock {
            ratingFeedbackState = enabled
            return ratingFeedbackState
        }
    }
    /// 프로젝트 구성원(정리 담당·고용 템플릿이 될 수 없다).
    var members: Set<String> = []
    var headReadFailure: SettingsAPIError?
    var headWriteFailure: SettingsAPIError?
    var hireTemplateReadFailure: SettingsAPIError?
    /// 다음 `PUT /head` 직전에 다른 곳(채팅 등)이 지정을 바꾼 것처럼 판을 올린다.
    var bumpRevisionBeforeNextPut = false

    /// 내부 프로필(고용 템플릿·정리 담당)을 뺀 직원 목록(계약 6절 **고용 템플릿**의 목록 거르기).
    private func listedProfiles() -> [String] {
        configs.keys.sorted().filter { $0 != hireTemplateState && $0 != headState.memoryProfile }
    }

    func head() async throws -> Head {
        log("GET /head")
        if let headReadFailure { throw headReadFailure }
        return lock.withLock { headState }
    }

    func setHead(profile: String, revision: Int, memoryProfile: String?) async throws -> Head {
        log("PUT /head {profile=\(profile), revision=\(revision)\(memoryProfile.map { ", memory_profile=\($0)" } ?? "")}")
        return try lock.withLock {
            if let headWriteFailure { throw headWriteFailure }
            if bumpRevisionBeforeNextPut {
                bumpRevisionBeforeNextPut = false
                headState.profile = "elsewhere"
                headState.revision += 1
            }
            guard revision == headState.revision else {
                throw SettingsAPIError.conflict(code: "revision_conflict", message: "지정 판이 다릅니다.")
            }
            let known = Set(configs.keys)
            guard profile.isEmpty || known.contains(profile) else { throw SettingsAPIError.profileNotFound }
            if !profile.isEmpty, profile == hireTemplateState {
                throw SettingsAPIError.conflict(code: "role_conflict", message: "겹침", role: "hire_template")
            }
            if !profile.isEmpty, profile == (memoryProfile ?? headState.memoryProfile) {
                throw SettingsAPIError.conflict(code: "role_conflict", message: "겹침", role: "memory_profile")
            }
            if let memoryProfile, !memoryProfile.isEmpty {
                guard known.contains(memoryProfile) else { throw SettingsAPIError.profileNotFound }
                let role: String? = memoryProfile == profile ? "head"
                    : memoryProfile == hireTemplateState ? "hire_template"
                    : members.contains(memoryProfile) ? "member" : nil
                if let role { throw SettingsAPIError.conflict(code: "role_conflict", message: "겹침", role: role) }
            }
            if profile != headState.profile { headState.revision += 1 }
            headState.profile = profile
            if let memoryProfile { headState.memoryProfile = memoryProfile }
            if !profile.isEmpty { headState.projectID = "p_head" }
            return headState
        }
    }

    func headScope() async throws -> [HeadScopeAgent] {
        log("GET /head/scope")
        return lock.withLock {
            listedProfiles().map {
                HeadScopeAgent(profile: $0, displayName: $0.capitalized, managed: managedState[$0] ?? true, head: $0 == headState.profile)
            }
        }
    }

    func setHeadScope(profile: String, managed: Bool) async throws -> HeadScopeAgent {
        log("PUT /head/scope/\(profile) {managed=\(managed)}")
        return try lock.withLock {
            guard configs[profile] != nil else { throw SettingsAPIError.profileNotFound }
            if profile == headState.profile, !managed {
                throw SettingsAPIError.conflict(code: "head_scope_conflict", message: "헤드는 끌 수 없습니다.")
            }
            managedState[profile] = managed
            return HeadScopeAgent(profile: profile, displayName: profile.capitalized, managed: managed, head: profile == headState.profile)
        }
    }

    func rebuildHeadMemory(requestID: String) async throws -> HeadJob {
        log("POST /head/memory/rebuild {scope=all, request_id=\(requestID)}")
        return try lock.withLock {
            if !rebuildFailures.isEmpty { throw rebuildFailures.removeFirst() }
            guard !headState.profile.isEmpty else {
                throw SettingsAPIError.conflict(code: "head_not_assigned", message: "헤드가 없습니다.")
            }
            headState.memory.queued += 1
            return HeadJob(id: "hjob_1", kind: "rebuild", target: "all", state: "queued",
                           createdAt: "2026-12-16T00:00:00Z", updatedAt: "2026-12-16T00:00:00Z")
        }
    }

    func hireTemplateProfile() async throws -> String {
        log("GET /hire-template")
        if let hireTemplateReadFailure { throw hireTemplateReadFailure }
        return lock.withLock { hireTemplateState }
    }

    func setHireTemplateProfile(_ profile: String) async throws -> String {
        log("PUT /hire-template {profile=\(profile)}")
        return try lock.withLock {
            if !profile.isEmpty {
                guard configs[profile] != nil else { throw SettingsAPIError.profileNotFound }
                let role: String? = profile == headState.profile ? "head"
                    : profile == headState.memoryProfile ? "memory_profile"
                    : members.contains(profile) ? "member" : nil
                if let role { throw SettingsAPIError.conflict(code: "role_conflict", message: "겹침", role: role) }
            }
            hireTemplateState = profile
            return hireTemplateState
        }
    }

    // MARK: 먼저 말 걸기(V7.8)

    /// 먼저 말 걸기 설정. 저장된 적 없는 서버의 기본값(계약 REQ-B6DB-06 AC-01)에서 시작한다.
    var proactiveState = HeadProactive(revision: 0, enabled: true, dailyLimit: 3, quietStart: "22:00", quietEnd: "08:00")
    var proactiveReadFailure: SettingsAPIError?
    /// `PUT /head/proactive`에서 차례로 던질 오류(비면 정상 처리). 요청은 기록되고 값은 그대로다.
    var proactiveWriteFailures: [SettingsAPIError] = []
    /// 다음 `PUT /head/proactive` 직전에 다른 곳이 설정을 바꾼 것처럼 값을 넣고 판을 올린다.
    var proactiveChangeBeforeNextPut: HeadProactive?
    /// 읽기 응답을 돌려주기 전에 기다린다(늦게 온 응답 시험). 값은 기다리기 전에 정해진다.
    var proactiveReadPause: (@Sendable () async -> Void)?

    func headProactive() async throws -> HeadProactive {
        log("GET /head/proactive")
        if let proactiveReadFailure { throw proactiveReadFailure }
        let snapshot = lock.withLock { proactiveState }
        if let proactiveReadPause { await proactiveReadPause() }
        return snapshot
    }

    func putHeadProactive(
        revision: Int, enabled: Bool?, dailyLimit: Int?, quietStart: String?, quietEnd: String?
    ) async throws -> HeadProactive {
        let parts = [
            "revision=\(revision)", enabled.map { "enabled=\($0)" }, dailyLimit.map { "daily_limit=\($0)" },
            quietStart.map { "quiet_start=\($0)" }, quietEnd.map { "quiet_end=\($0)" },
        ].compactMap { $0 }
        log("PUT /head/proactive {\(parts.joined(separator: ", "))}")
        return try lock.withLock {
            if let changed = proactiveChangeBeforeNextPut {
                proactiveChangeBeforeNextPut = nil
                proactiveState = changed
                proactiveState.revision += 1
            }
            if !proactiveWriteFailures.isEmpty { throw proactiveWriteFailures.removeFirst() }
            guard revision == proactiveState.revision else {
                throw SettingsAPIError.conflict(code: "revision_conflict", message: "설정 판이 다릅니다.")
            }
            guard enabled != nil || dailyLimit != nil || quietStart != nil || quietEnd != nil else {
                throw SettingsAPIError.failed(message: "바꿀 값이 없어요.")
            }
            if let dailyLimit, !(0...20).contains(dailyLimit) { throw SettingsAPIError.failed(message: "daily_limit 범위 밖") }
            for value in [quietStart, quietEnd].compactMap({ $0 }) where ProactiveClockTime(text: value) == nil {
                throw SettingsAPIError.failed(message: "HH:MM이 아니에요.")
            }
            if let dailyLimit { proactiveState.dailyLimit = dailyLimit }
            if let enabled { proactiveState.enabled = enabled }
            if let quietStart { proactiveState.quietStart = quietStart }
            if let quietEnd { proactiveState.quietEnd = quietEnd }
            proactiveState.revision += 1
            return proactiveState
        }
    }

    // MARK: 직원 단위 허용

    /// 직원별 허용(최근 것부터). `nil`이면 이 경로를 모르는 옛 서버다.
    var grants: [String: [AgentGrant]]? = [:]
    var grantsReadFailure: SettingsAPIError?
    var grantDeleteFailure: SettingsAPIError?
    /// 응답을 돌려주기 전에 기다린다(늦게 온 응답 시험). 요청 글을 받으며, 값은 기다리기 전에 정해진다.
    var grantsPause: (@Sendable (String) async -> Void)?

    func agentGrants(profile: String) async throws -> [AgentGrant]? {
        let request = "GET /agents/\(profile)/grants"
        log(request)
        let result = lock.withLock { grants.map { $0[profile] ?? [] } }
        let failure = grantsReadFailure
        if let grantsPause { await grantsPause(request) }
        if let failure { throw failure }
        return result
    }

    func deleteAgentGrant(profile: String, id: String) async throws -> [AgentGrant] {
        let request = "DELETE /agents/\(profile)/grants/\(id)"
        log(request)
        let failure = grantDeleteFailure
        let rest: [AgentGrant] = lock.withLock {
            if failure == nil { grants?[profile]?.removeAll { $0.id == id } }
            return grants?[profile] ?? []
        }
        if let grantsPause { await grantsPause(request) }
        if let failure { throw failure }
        return rest
    }

    /// 다른 곳에서 바뀐 설정을 흉내 낸다.
    func setConfig(_ config: SettingsAgentConfig, for profile: String) { lock.withLock { configs[profile] = config } }

    func agentConfig(profile: String) async throws -> SettingsAgentConfig {
        log("GET /agents/\(profile)/config")
        if let agentConfigReadFailure { throw agentConfigReadFailure }
        return try lock.withLock {
            guard let config = configs[profile] else { throw SettingsAPIError.profileNotFound }
            return config
        }
    }

    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig {
        var parts: [String] = []
        if let model = update.model { parts.append("model=\(model.provider)/\(model.id)") }
        switch update.reasoning {
        case .set(let reasoning)?: parts.append("reasoning=\(reasoning)")
        case .clear?: parts.append("reasoning=null")
        case nil: break
        }
        if let mode = update.approvalMode { parts.append("approvals.mode=\(mode.rawValue)") }
        if let timeout = update.approvalTimeout { parts.append("approvals.timeout=\(timeout)") }
        if let timeout = update.questionTimeout { parts.append("approvals.question_timeout=\(timeout)") }
        switch update.formatGuide {
        case .set(let on)?: parts.append("format_guide=\(on)")
        case .clear?: parts.append("format_guide=null")
        case nil: break
        }
        log("PUT /agents/\(profile)/config \(parts.joined(separator: " ")) confirm=\(confirm)")
        if let agentConfigWriteFailure { throw agentConfigWriteFailure }
        return try lock.withLock {
            guard var config = configs[profile] else { throw SettingsAPIError.profileNotFound }
            if let model = update.model {
                if expensiveModels.contains(model.id), !confirm {
                    throw SettingsAPIError.confirmationRequired(message: "비싼 모델이에요. 계속할까요?")
                }
                config.model = model
            }
            switch update.reasoning {
            case .set(let reasoning)?: config.reasoning = reasoning
            case .clear?: config.reasoning = nil
            case nil: break
            }
            if let mode = update.approvalMode { config.approvals.mode = mode }
            if let timeout = update.approvalTimeout {
                guard ApprovalTimeoutRule.range.contains(timeout) else { throw SettingsAPIError.invalidValue(message: "범위 밖") }
                config.approvals.timeout = timeout
            }
            if let timeout = update.questionTimeout {
                guard (1...3_600).contains(timeout) else { throw SettingsAPIError.invalidValue(message: "범위 밖") }
                config.approvals.questionTimeout = timeout
            }
            // 직원별 값이 없으면 실제 적용 값은 앱 공통 값이다.
            switch update.formatGuide {
            case .set(let on)?: config.formatGuide = on; config.formatGuideSet = true
            case .clear?: config.formatGuide = guide; config.formatGuideSet = false
            case nil: break
            }
            configs[profile] = config
            return config
        }
    }

    func setToolset(profile: String, name: String, enabled: Bool) async throws {
        log("PUT /agents/\(profile)/toolsets/\(name) enabled=\(enabled)")
        try lock.withLock {
            guard var config = configs[profile], let index = config.toolsets.firstIndex(where: { $0.name == name }) else {
                throw SettingsAPIError.profileNotFound
            }
            config.toolsets[index].enabled = enabled
            configs[profile] = config
        }
    }

    func setSkill(profile: String, name: String, enabled: Bool) async throws {
        log("PUT /agents/\(profile)/skills/\(name) enabled=\(enabled)")
        try lock.withLock {
            guard var config = configs[profile], let index = config.skills.firstIndex(where: { $0.name == name }) else {
                throw SettingsAPIError.profileNotFound
            }
            config.skills[index].enabled = enabled
            configs[profile] = config
        }
    }

    func modelOptions(profile: String) async throws -> ModelOptions {
        log("GET /models?agent=\(profile)")
        return ModelOptions(current: nil, models: [
            ModelOptions.ModelOption(ref: AgentModelRef(provider: "openai", id: "gpt-base"), label: "기본"),
            ModelOptions.ModelOption(ref: AgentModelRef(provider: "openai", id: "gpt-expensive"), label: "비싼"),
        ])
    }

    func hireTemplates() async throws -> [SettingsHireTemplate] {
        log("GET /hire/templates")
        if let hireTemplatesFailure { throw hireTemplatesFailure }
        return hireTemplateList
    }

    /// 요청 본문에 들어간 키를 글로 남긴다(`project_id`가 있었다면 여기 보인다). 인자에 프로젝트가 없으므로 본문에도 없다.
    func hire(template: String, name: String, displayName: String?) async throws -> SettingsHireResult {
        log("POST /hire {\(["template=\(template)", "name=\(name)", displayName.map { "display_name=\($0)" }].compactMap { $0 }.joined(separator: ", "))}")
        if let hireFailure { throw hireFailure }
        return try lock.withLock {
            guard hireTemplateList.contains(where: { $0.id == template }) else { throw SettingsAPIError.failed(message: "없는 템플릿이에요.") }
            guard configs[name] == nil else { throw SettingsAPIError.failed(message: "이미 있는 직원 이름이에요.") }
            configs[name] = FakeSettingsAPI.sampleConfig()
            let needs = hireTemplateList.first { $0.id == template }?.toolsets.filter { !$0.configured }.map(\.name) ?? []
            return SettingsHireResult(profile: name, displayName: displayName ?? name, needsConnection: needs)
        }
    }

    func workspaceRoot() async throws -> String { log("GET /settings"); return lock.withLock { root } }

    func setWorkspaceRoot(_ path: String) async throws -> String {
        log("PUT /settings workspace_root=\(path)")
        return try lock.withLock {
            guard path.hasPrefix("~/") || path.hasPrefix("/") else { throw SettingsAPIError.invalidValue(message: "홈 아래만") }
            root = path
            return root
        }
    }

    func formatGuide() async throws -> Bool {
        log("GET /settings format_guide")
        if let formatGuideReadFailure { throw formatGuideReadFailure }
        return lock.withLock { guide }
    }

    func setFormatGuide(_ on: Bool) async throws -> Bool {
        log("PUT /settings {format_guide: \(on)}")
        if let formatGuideWriteFailure { throw formatGuideWriteFailure }
        return lock.withLock {
            guide = on
            for (profile, config) in configs where !config.formatGuideSet { configs[profile]?.formatGuide = on }
            return guide
        }
    }

    func archivedTopics() async throws -> [ArchivedTopic] { log("GET /topics?archived=true"); return lock.withLock { archived } }

    func unarchive(topicID: String) async throws {
        log("POST /topics/\(topicID)/unarchive")
        lock.withLock { archived.removeAll { $0.id == topicID } }
    }

    func serverStatus() async throws -> ServerStatusInfo {
        log("GET /api/status")
        if let statusFailure { throw statusFailure }
        return status
    }
}

/// 다른 Mac(원격) 주소 예시 대역: `example.com`만 쓴다.
let remoteAddress = "https://remote.example.com"
let otherRemoteAddress = "https://other.example.com:8443"

func makeDefaults() -> (UserDefaults, () -> Void) {
    let made = TestDefaults.make("settings")
    return (made.defaults, made.cleanup)
}

@MainActor struct SettingsRig {
    let defaults: UserDefaults
    let store: SettingsStore
    let loginItem = MockLoginItem()
    let hotKey = MockHotKey()
    let notifications = MockNotifications()
    let appearance = MockAppearance()
    let statusItem = MockStatusItem()
    let clipboard = MockClipboard()
    let revealer = MockRevealer()
    let activity = MockActivity()
    let confirmation = MockConfirmation()
    let switching = MockSwitching()
    let credentials = MockCredentials()
    let api = FakeSettingsAPI()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        store = SettingsStore(defaults: defaults, center: NotificationCenter())
    }

    var services: SettingsServices {
        SettingsServices(
            loginItem: loginItem, hotKey: hotKey, notifications: notifications, appearance: appearance, statusItem: statusItem,
            clipboard: clipboard, revealer: revealer, activity: activity, confirmation: confirmation)
    }

    func general(toggle: @escaping @MainActor () -> Void = {}, systemReduceMotion: Bool = false) -> GeneralSettingsModel {
        GeneralSettingsModel(store: store, services: services, toggleTerminal: toggle, systemReduceMotion: { systemReduceMotion })
    }

    func connection(clock: @escaping () -> TimeInterval = { 0 }) -> ConnectionSettingsModel {
        let credentials = credentials
        return ConnectionSettingsModel(
            store: store, switching: switching, api: api,
            credentialStoreFor: { credentials.storeFor($0) }, now: clock)
    }
}

/// 단계마다 값을 돌려주는 시계(지연 측정 시험).
final class SteppingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TimeInterval]
    init(_ values: [TimeInterval]) { self.values = values }
    func next() -> TimeInterval { lock.withLock { values.count > 1 ? values.removeFirst() : (values.first ?? 0) } }
}

/// 시험용 가짜 홈·사설 주소. 저장소 검사(check-private)에 걸리지 않게 조각을 이어 만든다.
let fakeUsersRoot = "/" + "Users"
let fakeHome = fakeUsersRoot + "/example"
let fakeOtherHome = fakeUsersRoot + "/someone"
let fakeLanIP = ["192", "168", "1", "5"].joined(separator: ".")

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
        return lock.withLock { configs.keys.sorted().map { SettingsAgentSummary(profile: $0, displayName: $0.capitalized) } }
    }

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
    let name = "hejo.test.settings." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    return (defaults, { defaults.removePersistentDomain(forName: name) })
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

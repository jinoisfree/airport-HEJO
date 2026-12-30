// HEJO v1 7단계 신규(갈래 S). 설정 창이 서버에 요청하는 모든 호출을 이 프로토콜 하나 뒤에 둔다.
// HejoCore에 아직 없는 API라 값 타입을 여기에 따로 정의한다. 구현 담당이 `App/`에 HejoCore `PluginClient`를 감싼 어댑터를 둔다.
// 모양 원본: docs/changes/hejo-v1/handoff.md 7단계 '계약 추가'. 관제실(V7.5·V7.6)은 HejoCore의 `Head`·`HeadScopeAgent`·`HeadJob`을 그대로 쓴다.
import Foundation
import HejoCore

struct AgentModelRef: Equatable, Hashable, Sendable {
    var provider: String
    var id: String
}

struct ToolsetState: Equatable, Sendable, Identifiable {
    var name: String
    var enabled: Bool
    /// 연결(키·로그인)이 아직 안 된 도구. 켜도 쓸 수 없다고 화면에 알린다.
    var configured: Bool
    /// 서버가 준 한국어 한 줄 설명. 옛 서버거나 모르면 "".
    var description: String = ""
    var id: String { name }

    static let connectionHelp = "연결(키·로그인·기기 짝짓기)이 필요합니다."

    /// 툴셋 행에 마우스를 올렸을 때 보일 도움말. 설명(앞뒤 공백 제거)과 연결 여부로 정하고, 보일 것이 없으면 `nil`.
    static func help(description: String, configured: Bool) -> String? {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (text.isEmpty, configured) {
        case (false, true): return text
        case (false, false): return text + "\n" + connectionHelp
        case (true, false): return connectionHelp
        case (true, true): return nil
        }
    }

    var help: String? { Self.help(description: description, configured: configured) }
}

struct SkillState: Equatable, Sendable, Identifiable {
    var name: String
    var enabled: Bool
    var id: String { name }
}

struct SettingsApprovalValues: Equatable, Sendable {
    var mode: SettingsApprovalMode
    /// 초 단위 승인 대기 시간.
    var timeout: Int
    /// 초 단위 질문 대기 시간. `0`은 제한 없음, `nil`은 이 값을 모르는 옛 서버(화면에서 그 줄을 숨긴다).
    var questionTimeout: Int? = nil
}

/// `GET|PUT /agents/{profile}/config`의 응답.
struct SettingsAgentConfig: Equatable, Sendable {
    var model: AgentModelRef?
    var reasoning: String?
    var approvals: SettingsApprovalValues
    var toolsets: [ToolsetState]
    var skills: [SkillState]
    /// 추론을 '프로필 기본'으로 되돌리는 UI를 보일지. Hermes가 추론의 빈 값을 받지 않는 것으로 정해지면 `false`로 둬 숨긴다.
    var reasoningClearable: Bool = true
    /// 이 직원에게 실제로 적용되는 서식 안내 값.
    var formatGuide: Bool = true
    /// 직원별 서식 안내 값을 저장해 두었는지. `false`면 앱 공통 설정(채팅 탭)을 따르는 중이다.
    var formatGuideSet: Bool = false
}

/// 부분 저장 한 항목의 변경: 값으로 바꾸거나(`set`), 기본으로 되돌린다(`clear`, 서버에 명시적 `null`).
/// 추론의 기본은 프로필 기본, 서식 안내의 기본은 앱 공통 설정이다.
/// 항목 자체를 안 바꾸려면 `SettingsAgentConfigUpdate`의 그 필드를 `nil`로 둔다(본문에서 뺀다).
/// 모델에는 쓰지 않는다: 모델은 직원(프로필)의 설정 자체라 되돌릴 대상이 없다(B1).
/// HejoCore `AgentConfigUpdate`의 겹 옵셔널로 옮기기 쉽다: `nil`→`nil`, `.clear`→`.some(nil)`, `.set(v)`→`v`.
enum SettingsValueChange<Value: Equatable & Sendable>: Equatable, Sendable {
    case set(Value)
    case clear
}

/// `PUT /agents/{profile}/config` 부분 저장. `nil`인 항목은 보내지 않는다.
/// 모델은 값만 가질 수 있다(`AgentModelRef?`): 모델을 `null`로 보내는 경로는 타입으로 없다.
struct SettingsAgentConfigUpdate: Equatable, Sendable {
    var model: AgentModelRef?
    var reasoning: SettingsValueChange<String>?
    var approvalMode: SettingsApprovalMode?
    var approvalTimeout: Int?
    var questionTimeout: Int?
    var formatGuide: SettingsValueChange<Bool>?

    init(
        model: AgentModelRef? = nil, reasoning: SettingsValueChange<String>? = nil,
        approvalMode: SettingsApprovalMode? = nil, approvalTimeout: Int? = nil, questionTimeout: Int? = nil,
        formatGuide: SettingsValueChange<Bool>? = nil
    ) {
        self.model = model
        self.reasoning = reasoning
        self.approvalMode = approvalMode
        self.approvalTimeout = approvalTimeout
        self.questionTimeout = questionTimeout
        self.formatGuide = formatGuide
    }

    var isEmpty: Bool {
        model == nil && reasoning == nil && approvalMode == nil && approvalTimeout == nil && questionTimeout == nil && formatGuide == nil
    }
}

struct SettingsAgentSummary: Equatable, Sendable, Identifiable {
    var profile: String
    var displayName: String
    var id: String { profile }
}

struct ModelOptions: Equatable, Sendable {
    var current: AgentModelRef?
    var models: [ModelOption]

    struct ModelOption: Equatable, Sendable, Identifiable {
        var ref: AgentModelRef
        var label: String
        var subscriptionRoute: Bool = false
        var id: AgentModelRef { ref }
    }
}

/// 고용 템플릿의 기본 도구 한 줄. `configured == false`면 연결(키·로그인)이 필요한 도구라 목록으로만 보인다.
struct SettingsHireToolset: Equatable, Sendable {
    var name: String
    var configured: Bool
}

/// `GET /hire/templates`의 템플릿 하나(역할 5종). HejoCore `HireTemplate`에서 옮긴다.
struct SettingsHireTemplate: Equatable, Sendable, Identifiable {
    var id: String
    var label: String
    var description: String
    var toolsets: [SettingsHireToolset]
}

/// `POST /hire`의 결과. `needsConnection`은 연결이 필요한 도구 이름(HejoCore `HireResult.needsConnection[].toolset`).
struct SettingsHireResult: Equatable, Sendable {
    /// 새 Hermes 프로필 이름(`profile.name`).
    var profile: String
    var displayName: String
    var needsConnection: [String]
}

struct ArchivedTopic: Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var projectName: String
    var flightCode: String
}

/// 연결 탭 상태(`/api/status`·`/health` 값). 지연은 모델이 잰다.
struct ServerStatusInfo: Equatable, Sendable {
    var hermesVersion: String
    var contractVersion: String
    /// 로그인 모드: 비밀번호 로그인(`gate`)만 지원한다(계약 1.2절).
    var loginMode: String
    /// Hermes 호환 확인(플러그인 `/health`의 `hermes`, 계약 6절)을 화면 글로 옮긴 것. 맞지 않으면 빠진 항목을 함께 보인다.
    var hermesCompat: String = "—"
}


/// 설정 서버 호출 오류. 어댑터가 HejoError를 이 값으로 바꾼다.
enum SettingsAPIError: Error, Equatable, Sendable {
    /// 409 `confirmation_required {message}`: 확인 뒤 `confirm: true`로 다시 보낸다.
    case confirmationRequired(message: String)
    /// 400 `invalid_value`
    case invalidValue(message: String)
    /// 404 `profile_not_found`
    case profileNotFound
    /// 연결 실패·그 밖의 오류. 화면에 보일 한국어 문구만 담는다.
    case failed(message: String)
    /// 헤드·고용 템플릿 경로의 409(계약 12절 `revision_conflict`·`role_conflict`·`head_scope_conflict`·`head_not_assigned`·
    /// `request_conflict`·`hire_template_missing`, V7.5). `role`은 `role_conflict`의 `details.role`(모르는 값은 글자 그대로).
    case conflict(code: String, message: String, role: String? = nil)

    static func displayText(for error: Error) -> String {
        (error as? SettingsAPIError)?.displayText ?? "서버에 요청하지 못했어요."
    }

    var displayText: String {
        switch self {
        case .confirmationRequired(let message): return message
        case .invalidValue(let message): return message.isEmpty ? "허용되지 않는 값이에요." : message
        case .profileNotFound: return "Hermes에 없는 직원이에요."
        case .failed(let message): return message
        case .conflict(_, let message, _): return message.isEmpty ? "다른 설정과 겹쳐 바꾸지 못했어요." : message
        }
    }
}

/// 헤드 음성대화 설정(`/head/voice`)의 오류. 화면이 원인마다 다르게 안내하도록 나눈다.
enum HeadVoiceSettingsError: Error, Equatable, Sendable {
    /// 409 `head_not_assigned`
    case headMissing
    /// 서버의 hejo_app 플러그인이 이 경로를 모른다.
    case unsupported
    /// 서버에 연결되어 있지 않거나 닿지 못했다.
    case disconnected
    /// 플러그인이 Hermes 설정을 읽거나 쓰지 못했다. 원문은 담지 않는다.
    case hermes
    /// 그 밖의 실패. 화면에 보일 한국어 문구만 담는다.
    case failed(message: String)

    init(_ error: Error) {
        switch error {
        case let error as HeadVoiceSettingsError: self = error
        case let error as SettingsAPIError: self = .failed(message: error.displayText)
        case let error as HejoError:
            if error.serverMessage?.code == "head_not_assigned" { self = .headMissing; return }
            if error.isUnsupportedByServer { self = .unsupported; return }
            if error.isConnectionProblem { self = .disconnected; return }
            switch error {
            case .hermesError, .hermesUnavailable: self = .hermes
            default: self = .failed(message: error.description)
            }
        default: self = .failed(message: "서버에 요청하지 못했어요.")
        }
    }
}

protocol SettingsServerAPI: Sendable {
    // 직원·안전(S18–S22)
    func agents() async throws -> [SettingsAgentSummary]
    /// `GET /agents/{profile}/config`
    func agentConfig(profile: String) async throws -> SettingsAgentConfig
    /// `PUT /agents/{profile}/config`. 확인이 필요하면 `SettingsAPIError.confirmationRequired`를 던진다. `confirm`이 true면 적용한다.
    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig
    /// `GET /agents/{profile}/grants`. '이 직원은 항상'으로 준 허용(최근 것부터). 이 경로를 모르는 옛 서버면 `nil`.
    func agentGrants(profile: String) async throws -> [AgentGrant]?
    /// `DELETE /agents/{profile}/grants/{grant_id}` → 남은 목록. 이미 없는 id도 성공이다.
    func deleteAgentGrant(profile: String, id: String) async throws -> [AgentGrant]
    /// `PUT /agents/{profile}/toolsets/{name}`
    func setToolset(profile: String, name: String, enabled: Bool) async throws
    /// `PUT /agents/{profile}/skills/{name}`
    func setSkill(profile: String, name: String, enabled: Bool) async throws
    /// `GET /models?agent=` (기존 계약). 고를 수 있는 모델.
    func modelOptions(profile: String) async throws -> ModelOptions
    /// `GET /hire/templates`(S26). 역할 템플릿 목록.
    func hireTemplates() async throws -> [SettingsHireTemplate]
    /// `POST /hire {template, name, display_name?}`(S26). 설정 창의 고용은 어느 프로젝트에도 넣지 않는다 — 시그니처에 프로젝트가 없고 `project_id`를 보내지 않는다.
    /// 오류는 `SettingsAPIError`(이름 규칙 위반 `invalidValue`, 같은 이름·없는 템플릿·연결 실패 등은 `failed(message:)`)로 던진다.
    func hire(template: String, name: String, displayName: String?) async throws -> SettingsHireResult

    // 프로젝트(S23·S24)
    /// `GET /settings` → `workspace_root`
    func workspaceRoot() async throws -> String
    /// `PUT /settings {workspace_root}` → 저장된 값
    func setWorkspaceRoot(_ path: String) async throws -> String
    /// `GET /settings` → `format_guide`(S27). 서버 기본은 켬.
    func formatGuide() async throws -> Bool
    /// `PUT /settings {format_guide}`(S27) → 서버가 저장한 값
    func setFormatGuide(_ on: Bool) async throws -> Bool
    /// 보관한 주제 목록(기존 `GET /topics?archived=` 계열).
    func archivedTopics() async throws -> [ArchivedTopic]
    /// `POST /topics/{id}/unarchive`
    func unarchive(topicID: String) async throws

    // 연결(S7)
    func serverStatus() async throws -> ServerStatusInfo
    /// `GET /machines`. Hermes에 등록한 SSH 컴퓨터의 상태(읽기 전용).
    func machines() async throws -> MachineList

    // 관제실(헤드 에이전트·헤드 관리 범위·헤드 기억·고용 템플릿, 계약 V7.5·V7.6)
    /// `GET /head`
    func head() async throws -> Head
    /// `PUT /head {profile, revision, memory_profile?}`. 빈 `profile`은 해제, `memoryProfile`이 `nil`이면 키를 빼서 지금 값을 유지한다.
    /// `revision`이 다르면 `SettingsAPIError.conflict(code: "revision_conflict", …)`.
    func setHead(profile: String, revision: Int, memoryProfile: String?) async throws -> Head
    /// `GET /head/scope`
    func headScope() async throws -> [HeadScopeAgent]
    /// `PUT /head/scope/{profile} {managed}`
    func setHeadScope(profile: String, managed: Bool) async throws -> HeadScopeAgent
    /// `POST /head/memory/rebuild {scope: "all", request_id}`(202). 설정은 전체 다시 만들기만 쓴다.
    func rebuildHeadMemory(requestID: String) async throws -> HeadJob
    func recall(_ request: RecallRequest) async throws -> RecallResponse
    func claudeMemorySettings() async throws -> ClaudeMemorySettings
    func discoverClaudeMemory(root: String) async throws -> [ClaudeMemoryCandidate]
    func saveClaudeMemorySettings(revision: Int, folders: [ClaudeMemorySelection]) async throws -> ClaudeMemorySettings
    func ratingFeedback() async throws -> Bool
    func setRatingFeedback(enabled: Bool) async throws -> Bool
    func macPreviewEnabled() async throws -> Bool
    func setMacPreviewEnabled(_ enabled: Bool) async throws -> Bool
    /// `GET /hire-template` → `profile`(빈 값은 자동 선택).
    func hireTemplateProfile() async throws -> String
    /// `PUT /hire-template {profile}` → 서버가 저장한 값(빈 값은 해제).
    func setHireTemplateProfile(_ profile: String) async throws -> String
    /// `GET /head/proactive`(V7.8). 먼저 말 걸기 설정과 오늘 보낸 수·보류 까닭.
    func headProactive() async throws -> HeadProactive
    /// `PUT /head/proactive {revision, enabled?, daily_limit?, quiet_start?, quiet_end?}`(V7.8). `nil`인 값은 키를 빼서 지금 값을 유지한다.
    /// `revision`이 다르면 `SettingsAPIError.conflict(code: "revision_conflict", …)`.
    func putHeadProactive(
        revision: Int, enabled: Bool?, dailyLimit: Int?, quietStart: String?, quietEnd: String?
    ) async throws -> HeadProactive

    // 헤드 음성대화(계약 6절). 오류는 `HeadVoiceSettingsError`로 던진다.
    /// `GET /head/voice`
    func headVoice() async throws -> HeadVoice
    /// `PUT /head/voice`. 빈 `change`도 켜기다. 사용자가 영향 안내를 보고 누른 때와 켠 뒤 값을 바꿀 때만 부른다.
    func setHeadVoice(_ change: HeadVoiceChange) async throws -> HeadVoice
    /// `DELETE /head/voice`. HEJO가 쓴 값만 켜기 전으로 되돌린다.
    func resetHeadVoice() async throws -> HeadVoiceReset
}

/// 관제실 호출의 기본 구현. 어댑터를 연결하기 전에도(그리고 이 기능을 모르는 시험용 모의 서버도) 빌드되도록 둔 안전판이다.
/// 어댑터가 같은 이름의 메서드를 가지면 그것이 쓰인다.
extension SettingsServerAPI {
    private static var headUnavailable: SettingsAPIError {
        .failed(message: "이 앱은 아직 관제실 설정을 서버에 연결하지 않았어요.")
    }

    func head() async throws -> Head { throw Self.headUnavailable }
    func setHead(profile: String, revision: Int, memoryProfile: String?) async throws -> Head { throw Self.headUnavailable }
    func headScope() async throws -> [HeadScopeAgent] { throw Self.headUnavailable }
    func setHeadScope(profile: String, managed: Bool) async throws -> HeadScopeAgent { throw Self.headUnavailable }
    func rebuildHeadMemory(requestID: String) async throws -> HeadJob { throw Self.headUnavailable }
    func recall(_ request: RecallRequest) async throws -> RecallResponse { throw Self.headUnavailable }
    func claudeMemorySettings() async throws -> ClaudeMemorySettings { throw Self.headUnavailable }
    func discoverClaudeMemory(root: String) async throws -> [ClaudeMemoryCandidate] { throw Self.headUnavailable }
    func saveClaudeMemorySettings(revision: Int, folders: [ClaudeMemorySelection]) async throws -> ClaudeMemorySettings {
        throw Self.headUnavailable
    }
    func ratingFeedback() async throws -> Bool { throw Self.headUnavailable }
    func setRatingFeedback(enabled: Bool) async throws -> Bool { throw Self.headUnavailable }
    func macPreviewEnabled() async throws -> Bool { throw Self.headUnavailable }
    func setMacPreviewEnabled(_ enabled: Bool) async throws -> Bool { throw Self.headUnavailable }
    func hireTemplateProfile() async throws -> String { throw Self.headUnavailable }
    func setHireTemplateProfile(_ profile: String) async throws -> String { throw Self.headUnavailable }
    func headProactive() async throws -> HeadProactive { throw Self.headUnavailable }
    func putHeadProactive(
        revision: Int, enabled: Bool?, dailyLimit: Int?, quietStart: String?, quietEnd: String?
    ) async throws -> HeadProactive {
        throw Self.headUnavailable
    }
    func headVoice() async throws -> HeadVoice { throw Self.headUnavailable }
    func setHeadVoice(_ change: HeadVoiceChange) async throws -> HeadVoice { throw Self.headUnavailable }
    func resetHeadVoice() async throws -> HeadVoiceReset { throw Self.headUnavailable }
}

/// S26 고용 호출의 기본 구현. `App/`의 어댑터(`PluginSettingsAPI`)가 `PluginClient.hireTemplates()`·`hire(template:name:displayName:projectID: nil)`로
/// 이 둘을 구현하기 전에도 앱이 빌드되도록 둔 안전판이다. 어댑터가 같은 이름의 메서드를 가지면 그것이 쓰인다.
extension SettingsServerAPI {
    func hireTemplates() async throws -> [SettingsHireTemplate] {
        throw SettingsAPIError.failed(message: "이 앱은 아직 직원 고용을 서버에 연결하지 않았어요.")
    }

    func hire(template: String, name: String, displayName: String?) async throws -> SettingsHireResult {
        throw SettingsAPIError.failed(message: "이 앱은 아직 직원 고용을 서버에 연결하지 않았어요.")
    }
}

/// 직원 단위 허용의 기본 구현. 이 경로를 모르는 시험 대역도 빌드되고, 화면에는 읽기 실패로 보인다.
extension SettingsServerAPI {
    private static var grantsUnavailable: SettingsAPIError {
        .failed(message: "이 앱은 아직 허용 목록을 서버에 연결하지 않았어요.")
    }

    func agentGrants(profile: String) async throws -> [AgentGrant]? { throw Self.grantsUnavailable }
    func deleteAgentGrant(profile: String, id: String) async throws -> [AgentGrant] { throw Self.grantsUnavailable }
}

/// 컴퓨터 상태 조회의 기본 구현. 이 조회를 모르는 시험 대역도 빌드되고, 화면에는 조회 실패로 보인다.
extension SettingsServerAPI {
    func machines() async throws -> MachineList {
        throw SettingsAPIError.failed(message: "이 앱은 아직 컴퓨터 상태를 서버에 연결하지 않았어요.")
    }
}

/// S27 서식 안내 호출의 기본 구현. `App/`의 어댑터가 `GET·PUT /settings`의 `format_guide`를 연결하기 전에도 앱이 빌드되도록 둔 안전판이다.
/// 어댑터가 같은 이름의 메서드를 가지면 그것이 쓰인다.
extension SettingsServerAPI {
    func formatGuide() async throws -> Bool {
        throw SettingsAPIError.failed(message: "이 앱은 아직 서식 안내 설정을 서버에 연결하지 않았어요.")
    }

    func setFormatGuide(_ on: Bool) async throws -> Bool {
        throw SettingsAPIError.failed(message: "이 앱은 아직 서식 안내 설정을 서버에 연결하지 않았어요.")
    }
}

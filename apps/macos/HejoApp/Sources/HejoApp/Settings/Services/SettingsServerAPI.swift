// HEJO v1 7단계 신규(갈래 S). 설정 창이 서버에 요청하는 모든 호출을 이 프로토콜 하나 뒤에 둔다.
// HejoCore에 아직 없는 API라 값 타입을 여기에 따로 정의한다. 구현 담당이 `App/`에 HejoCore `PluginClient`를 감싼 어댑터를 둔다.
// 모양 원본: docs/changes/hejo-v1/handoff.md 7단계 '계약 추가'.
import Foundation

struct AgentModelRef: Equatable, Hashable, Sendable {
    var provider: String
    var id: String
}

struct ToolsetState: Equatable, Sendable, Identifiable {
    var name: String
    var enabled: Bool
    /// 연결(키·로그인)이 아직 안 된 도구. 켜도 쓸 수 없다고 화면에 알린다.
    var configured: Bool
    var id: String { name }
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
}

/// 추론의 부분 저장 한 항목의 변경: 값으로 바꾸거나(`set`), 프로필 기본으로 되돌린다(`clear`, 서버에 명시적 `null`).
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

    init(
        model: AgentModelRef? = nil, reasoning: SettingsValueChange<String>? = nil,
        approvalMode: SettingsApprovalMode? = nil, approvalTimeout: Int? = nil
    ) {
        self.model = model
        self.reasoning = reasoning
        self.approvalMode = approvalMode
        self.approvalTimeout = approvalTimeout
    }

    var isEmpty: Bool { model == nil && reasoning == nil && approvalMode == nil && approvalTimeout == nil }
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
        var id: AgentModelRef { ref }
    }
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
    /// 로그인 모드: 예 `loopback`·`gate`.
    var loginMode: String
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

    var displayText: String {
        switch self {
        case .confirmationRequired(let message): return message
        case .invalidValue(let message): return message.isEmpty ? "허용되지 않는 값이에요." : message
        case .profileNotFound: return "Hermes에 없는 직원이에요."
        case .failed(let message): return message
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
    /// `PUT /agents/{profile}/toolsets/{name}`
    func setToolset(profile: String, name: String, enabled: Bool) async throws
    /// `PUT /agents/{profile}/skills/{name}`
    func setSkill(profile: String, name: String, enabled: Bool) async throws
    /// `GET /models?agent=` (기존 계약). 고를 수 있는 모델.
    func modelOptions(profile: String) async throws -> ModelOptions

    // 프로젝트(S23·S24)
    /// `GET /settings` → `workspace_root`
    func workspaceRoot() async throws -> String
    /// `PUT /settings {workspace_root}` → 저장된 값
    func setWorkspaceRoot(_ path: String) async throws -> String
    /// 보관한 주제 목록(기존 `GET /topics?archived=` 계열).
    func archivedTopics() async throws -> [ArchivedTopic]
    /// `POST /topics/{id}/unarchive`
    func unarchive(topicID: String) async throws

    // 연결(S7)
    func serverStatus() async throws -> ServerStatusInfo
}

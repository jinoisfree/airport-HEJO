import Foundation

// 7단계(설정 창): 직원 목록·직원 설정(프로필 범위)·작업 폴더 루트. 주제 단위 설정(`AgentSettings`)과는 다른 것이다.
// 직원 설정은 Hermes 프로필 자체의 값(모델·추론·승인 모드·도구·스킬)이고 어느 주제에도 매이지 않는다.

/// `GET /agents`의 항목: 앱에서 고를 수 있는 Hermes 프로필.
/// `avatarVersion`은 직원 사진의 판 표시다(`nil` = 사진 없음, 값은 뜻 없는 글자이고 사진이 바뀌면 바뀐다).
/// 키가 없는 응답(사진을 모르는 서버)도 `nil`로 읽는다.
public struct AgentSummary: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var profile: String
    public var displayName: String
    public var role: String?
    public var avatarVersion: String?
    public var id: String { profile }

    public init(profile: String, displayName: String, role: String? = nil, avatarVersion: String? = nil) {
        self.profile = profile
        self.displayName = displayName
        self.role = role
        self.avatarVersion = avatarVersion
    }

    enum CodingKeys: String, CodingKey {
        case profile, role
        case displayName = "display_name"
        case avatarVersion = "avatar_version"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(role, forKey: .role)
        try c.encode(avatarVersion, forKey: .avatarVersion)
    }
}

/// `GET /agents/{profile}/avatar`의 결과. 사진이 없는 직원(`404 avatar_not_found`)은 오류가 아니라 `.noPicture`다.
public enum AgentAvatar: Sendable, Equatable {
    /// PNG 바이트(그대로, 해석하지 않았다).
    case png(Data)
    case noPicture
}

/// Hermes `approvals.mode`.
public enum ApprovalMode: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
    case manual, smart, off
}

/// 승인 설정: 모드와 응답 대기 시간(초).
/// `questionTimeout`은 직원이 질문의 답을 기다리는 시간(초, `0`은 제한 없음)이다. 옛 서버는 키를 보내지 않아 `nil`이고, 그러면 UI는 그 설정을 숨긴다.
public struct ApprovalConfig: Sendable, Codable, Equatable, Hashable {
    public var mode: ApprovalMode
    public var timeout: Int
    public var questionTimeout: Int?

    public init(mode: ApprovalMode, timeout: Int, questionTimeout: Int? = nil) {
        self.mode = mode
        self.timeout = timeout
        self.questionTimeout = questionTimeout
    }

    enum CodingKeys: String, CodingKey {
        case mode, timeout
        case questionTimeout = "question_timeout"
    }
}

/// `GET|PUT /agents/{profile}/config`의 응답.
/// `model == nil`·`reasoning == nil`은 "프로필 기본을 따름"(서버가 `null`을 준다).
/// `formatGuide`는 이 직원에게 실제로 적용되는 서식 안내 값이고, `formatGuideSet`은 직원별 값을 저장해 두었는지다
/// (`false`면 앱 공통 설정 `WorkspaceSettings.formatGuide`를 따르는 중이라 `formatGuide`가 그 값과 같다).
public struct AgentConfig: Sendable, Codable, Equatable {
    public var profile: String
    public var model: ModelRef?
    public var reasoning: String?
    public var approvals: ApprovalConfig
    public var toolsets: [AgentToolset]
    public var skills: [AgentSkill]
    public var formatGuide: Bool
    public var formatGuideSet: Bool

    public init(
        profile: String, model: ModelRef? = nil, reasoning: String? = nil, approvals: ApprovalConfig,
        toolsets: [AgentToolset] = [], skills: [AgentSkill] = [], formatGuide: Bool = true, formatGuideSet: Bool = false
    ) {
        self.profile = profile
        self.model = model
        self.reasoning = reasoning
        self.approvals = approvals
        self.toolsets = toolsets
        self.skills = skills
        self.formatGuide = formatGuide
        self.formatGuideSet = formatGuideSet
    }

    enum CodingKeys: String, CodingKey {
        case profile, model, reasoning, approvals, toolsets, skills
        case formatGuide = "format_guide"
        case formatGuideSet = "format_guide_set"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(String.self, forKey: .profile)
        model = try c.decodeIfPresent(ModelRef.self, forKey: .model)
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        approvals = try c.decode(ApprovalConfig.self, forKey: .approvals)
        toolsets = try c.decode([AgentToolset].self, forKey: .toolsets)
        skills = try c.decode([AgentSkill].self, forKey: .skills)
        // 직원별 서식 안내를 모르는 서버는 두 키를 보내지 않는다. 그런 서버는 앱 공통 값만 쓰고 그 기본이 켬이므로
        // "켬, 직원별 값 없음(앱 공통 설정을 따름)"으로 읽는다.
        formatGuide = try c.decodeIfPresent(Bool.self, forKey: .formatGuide) ?? true
        formatGuideSet = try c.decodeIfPresent(Bool.self, forKey: .formatGuideSet) ?? false
    }

    /// 계약은 `model`·`reasoning`을 항상 싣고 값이 없으면 `null`이다.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(model, forKey: .model)
        try c.encode(reasoning, forKey: .reasoning)
        try c.encode(approvals, forKey: .approvals)
        try c.encode(toolsets, forKey: .toolsets)
        try c.encode(skills, forKey: .skills)
        try c.encode(formatGuide, forKey: .formatGuide)
        try c.encode(formatGuideSet, forKey: .formatGuideSet)
    }
}

/// `approvals`의 부분 저장. `nil`인 항목은 본문에서 뺀다(서버는 보낸 항목만 바꾼다).
public struct ApprovalUpdate: Sendable, Equatable, Encodable {
    public var mode: ApprovalMode?
    public var timeout: Int?
    public var questionTimeout: Int?

    public init(mode: ApprovalMode? = nil, timeout: Int? = nil, questionTimeout: Int? = nil) {
        self.mode = mode
        self.timeout = timeout
        self.questionTimeout = questionTimeout
    }

    enum CodingKeys: String, CodingKey {
        case mode, timeout
        case questionTimeout = "question_timeout"
    }
}

/// `PUT /agents/{profile}/config` 본문(부분 저장). 항목마다 세 가지 상태를 구분한다.
///
/// 추론은 겹 옵셔널(`String??`)이다. 모델은 값만 보낼 수 있다(`ModelRef?`): 직원(프로필)의 모델 설정을 비우는(null) 경로는 없다(계약 6절, 8단계 B1).
/// - `nil`(바깥쪽이 `nil`): 보내지 않는다. 서버가 그 항목을 바꾸지 않는다.
/// - `.some(nil)`: 명시적 `null`을 보낸다. 프로필 기본으로 되돌린다.
/// - `.some(.some(값))`(그냥 값을 넘겨도 된다): 그 값으로 바꾼다.
///
/// 함정: `AgentConfigUpdate(reasoning: nil)`은 "보내지 않음"이다. 추론을 되돌리려면 `.some(nil)` 또는 `AgentConfigUpdate.clearReasoning`을 쓴다. 모델은 되돌릴 수 없다(서버가 `400 invalid_value`).
/// 서식 안내(`formatGuide`)도 겹 옵셔널(`Bool??`)이다: `nil`은 보내지 않음, `.some(nil)`은 직원별 값을 지우고 앱 공통 설정을 따름
/// (`AgentConfigUpdate.followCommonFormatGuide`), `.some(true|false)`는 이 직원의 값으로 저장. 이 값은 Hermes 프로필이 아니라 플러그인 DB에 저장된다.
/// `approvals`는 홑겹이다(`nil`이면 키 생략, 안의 `mode`·`timeout`·`questionTimeout`도 각각 `nil`이면 생략).
/// `reasoning`의 값은 `ContractConstants.agentReasoningValues`(계약 1.5절)다. 확인 응답(`confirm`)은 본문이 아니라 `PluginClient.updateAgentConfig`의 인자다.
public struct AgentConfigUpdate: Sendable, Equatable, Encodable {
    public var model: ModelRef?
    public var reasoning: String??
    public var approvals: ApprovalUpdate?
    public var formatGuide: Bool??

    public init(model: ModelRef? = nil, reasoning: String?? = nil, approvals: ApprovalUpdate? = nil, formatGuide: Bool?? = nil) {
        self.model = model
        self.reasoning = reasoning
        self.approvals = approvals
        self.formatGuide = formatGuide
    }

    /// 추론을 프로필 기본으로 되돌린다(본문 `{"reasoning": null}`).
    public static var clearReasoning: AgentConfigUpdate { AgentConfigUpdate(reasoning: .some(nil)) }

    /// 직원별 서식 안내 값을 지우고 앱 공통 설정을 따르게 한다(본문 `{"format_guide": null}`).
    public static var followCommonFormatGuide: AgentConfigUpdate { AgentConfigUpdate(formatGuide: .some(nil)) }

    /// 보낼 항목이 하나도 없다. 서버는 `{}`를 오류로 보지 않고 아무것도 바꾸지 않은 채 현재 값을 돌려준다(그래도 화면은 보내지 않는 편이 낫다).
    public var isEmpty: Bool {
        model == nil && reasoning == nil && formatGuide == nil && (approvals == nil || approvals == ApprovalUpdate())
    }

    enum CodingKeys: String, CodingKey {
        case model, reasoning, approvals
        case formatGuide = "format_guide"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(model, forKey: .model)
        if let reasoning {
            if let value = reasoning { try c.encode(value, forKey: .reasoning) } else { try c.encodeNil(forKey: .reasoning) }
        }
        try c.encodeIfPresent(approvals, forKey: .approvals)
        if let formatGuide {
            if let value = formatGuide { try c.encode(value, forKey: .formatGuide) } else { try c.encodeNil(forKey: .formatGuide) }
        }
    }
}

/// `GET|PUT /settings`: 앱 공통 설정. `workspaceRoot`는 새 프로젝트의 기본 작업 폴더 루트(서버 절대 경로, `~` 펼친 값),
/// `formatGuide`는 직원 답 서식 안내를 첫 전달에 붙일지(10단계 추가 7). 옛 서버는 키를 보내지 않으므로 `nil`일 수 있다
/// (UI는 `nil`을 기본값 켬으로 본다).
public struct WorkspaceSettings: Sendable, Codable, Equatable {
    public var workspaceRoot: String
    public var formatGuide: Bool?

    public init(workspaceRoot: String, formatGuide: Bool? = nil) {
        self.workspaceRoot = workspaceRoot
        self.formatGuide = formatGuide
    }

    enum CodingKeys: String, CodingKey {
        case workspaceRoot = "workspace_root"
        case formatGuide = "format_guide"
    }
}

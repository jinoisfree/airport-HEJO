import Foundation

// 설정·모델·컨텍스트·고용·요약·상태 확인(계약 6절).

/// 모델 지정 `{provider, id}`.
public struct ModelRef: Sendable, Equatable, Codable, Hashable {
    public var provider: String
    public var id: String

    public init(provider: String, id: String) {
        self.provider = provider
        self.id = id
    }
}

/// 항목 하나의 저장 값과 적용 여부. 값이 유효하면 항상 저장되고, Hermes가 지원하지 않으면 `applied == false`.
/// `value`가 `nil`이면 "프로필 기본을 따름"(모델·추론의 기본값).
public struct AppliedSetting<Value: Sendable & Codable & Equatable>: Sendable, Equatable, Codable {
    public var value: Value?
    public var applied: Bool
    /// 적용하지 못한 이유(예: `unsupported_by_hermes`). 없으면 키가 없다.
    public var reason: String?

    public init(value: Value?, applied: Bool, reason: String? = nil) {
        self.value = value
        self.applied = applied
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey { case value, applied, reason }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
        try c.encode(applied, forKey: .applied)
        try c.encodeIfPresent(reason, forKey: .reason)
    }
}

/// (주제, 직원)의 입력창 설정(AC8).
public struct AgentSettings: Sendable, Equatable, Codable {
    public var topicID: String
    public var profile: String
    public var model: AppliedSetting<ModelRef>
    public var reasoning: AppliedSetting<ReasoningLevel>
    public var permission: AppliedSetting<PermissionMode>
    public var updatedAt: String

    public init(
        topicID: String, profile: String, model: AppliedSetting<ModelRef>,
        reasoning: AppliedSetting<ReasoningLevel>, permission: AppliedSetting<PermissionMode>,
        updatedAt: String
    ) {
        self.topicID = topicID
        self.profile = profile
        self.model = model
        self.reasoning = reasoning
        self.permission = permission
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case profile, model, reasoning, permission
        case topicID = "topic_id"
        case updatedAt = "updated_at"
    }
}

/// `PUT .../settings` 본문. 부분 저장이라 값을 준 항목만 전송한다(`nil`은 보내지 않는다).
/// 모델·추론을 프로필 기본으로 되돌리려면 `clearModel`·`clearReasoning`을 켠다: 명시적 `null`을 보낸다(계약 6절).
/// 같은 항목에 값과 `clear`를 함께 주면 `clear`가 이긴다.
public struct SettingsUpdate: Sendable, Equatable, Codable {
    public var model: ModelRef?
    public var reasoning: ReasoningLevel?
    public var permission: PermissionMode?
    public var clearModel: Bool
    public var clearReasoning: Bool

    public init(
        model: ModelRef? = nil,
        reasoning: ReasoningLevel? = nil,
        permission: PermissionMode? = nil,
        clearModel: Bool = false,
        clearReasoning: Bool = false
    ) {
        self.model = model
        self.reasoning = reasoning
        self.permission = permission
        self.clearModel = clearModel
        self.clearReasoning = clearReasoning
    }

    enum CodingKeys: String, CodingKey { case model, reasoning, permission }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            model: try c.decodeIfPresent(ModelRef.self, forKey: .model),
            reasoning: try c.decodeIfPresent(ReasoningLevel.self, forKey: .reasoning),
            permission: try c.decodeIfPresent(PermissionMode.self, forKey: .permission)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if clearModel { try c.encodeNil(forKey: .model) } else { try c.encodeIfPresent(model, forKey: .model) }
        if clearReasoning { try c.encodeNil(forKey: .reasoning) } else { try c.encodeIfPresent(reasoning, forKey: .reasoning) }
        try c.encodeIfPresent(permission, forKey: .permission)
    }
}

public struct ModelOption: Sendable, Equatable, Codable, Hashable {
    public var provider: String
    public var providerName: String
    public var id: String
    public var label: String
    public var contextWindow: Int?
    public var subscriptionRoute: Bool

    public init(
        provider: String, providerName: String, id: String, label: String,
        contextWindow: Int? = nil, subscriptionRoute: Bool = false
    ) {
        self.provider = provider
        self.providerName = providerName
        self.id = id
        self.label = label
        self.contextWindow = contextWindow
        self.subscriptionRoute = subscriptionRoute
    }

    public var ref: ModelRef { ModelRef(provider: provider, id: id) }

    enum CodingKeys: String, CodingKey {
        case provider, id, label
        case providerName = "provider_name"
        case contextWindow = "context_window"
        case subscriptionRoute = "subscription_route"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            provider: try c.decode(String.self, forKey: .provider),
            providerName: try c.decode(String.self, forKey: .providerName),
            id: try c.decode(String.self, forKey: .id),
            label: try c.decode(String.self, forKey: .label),
            contextWindow: try c.decodeIfPresent(Int.self, forKey: .contextWindow),
            subscriptionRoute: try c.decodeIfPresent(Bool.self, forKey: .subscriptionRoute) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(providerName, forKey: .providerName)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(contextWindow, forKey: .contextWindow)
        try c.encode(subscriptionRoute, forKey: .subscriptionRoute)
    }
}

/// `GET /models?agent=`: 그 직원이 고를 수 있는 모델 목록.
public struct ModelList: Sendable, Equatable, Codable {
    public var agent: String
    public var current: ModelRef?
    public var models: [ModelOption]

    public init(agent: String, current: ModelRef? = nil, models: [ModelOption]) {
        self.agent = agent
        self.current = current
        self.models = models
    }

    enum CodingKeys: String, CodingKey { case agent, current, models }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(agent, forKey: .agent)
        try c.encode(current, forKey: .current)
        try c.encode(models, forKey: .models)
    }
}

/// 컨텍스트 사용량. 모르면 해당 값이 `nil`(오류가 아니다).
public struct AgentContext: Sendable, Equatable, Codable {
    public var topicID: String
    public var profile: String
    public var used: Int?
    public var limit: Int?
    public var percent: Int?
    public var estimated: Bool?
    public var source: ContextSource?
    public var updatedAt: String?

    public init(
        topicID: String, profile: String, used: Int? = nil, limit: Int? = nil, percent: Int? = nil,
        estimated: Bool? = nil, source: ContextSource? = nil, updatedAt: String? = nil
    ) {
        self.topicID = topicID
        self.profile = profile
        self.used = used
        self.limit = limit
        self.percent = percent
        self.estimated = estimated
        self.source = source
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case profile, used, limit, percent, estimated, source
        case topicID = "topic_id"
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(profile, forKey: .profile)
        try c.encode(used, forKey: .used)
        try c.encode(limit, forKey: .limit)
        try c.encode(percent, forKey: .percent)
        try c.encode(estimated, forKey: .estimated)
        try c.encode(source, forKey: .source)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// 직원 정보의 도구 묶음 하나. `configured == false`면 연결(키 설정)이 필요하다.
/// `description`은 서버가 붙인 한국어 한 줄 설명(1~120자, 모르면 ""). 옛 서버는 키를 빼므로 ""로 읽는다(계약 6절).
public struct AgentToolset: Sendable, Codable, Equatable {
    public var name: String
    public var configured: Bool
    public var enabled: Bool
    public var description: String

    public init(name: String, configured: Bool, enabled: Bool, description: String = "") {
        self.name = name
        self.configured = configured
        self.enabled = enabled
        self.description = description
    }

    private enum CodingKeys: String, CodingKey {
        case name, configured, enabled, description
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        configured = try c.decode(Bool.self, forKey: .configured)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
    }
}

public struct AgentSkill: Sendable, Codable, Equatable {
    public var name: String
    public var enabled: Bool

    public init(name: String, enabled: Bool) {
        self.name = name
        self.enabled = enabled
    }
}

/// `GET /agents/{profile}`: 직원 이름·역할과 도구·스킬(Hermes 프로필 기준, 주제와 무관).
public struct AgentInfo: Sendable, Codable, Equatable {
    public var profile: String
    public var displayName: String
    public var role: String?
    public var toolsets: [AgentToolset]
    public var skills: [AgentSkill]

    public init(
        profile: String, displayName: String, role: String? = nil,
        toolsets: [AgentToolset] = [], skills: [AgentSkill] = []
    ) {
        self.profile = profile
        self.displayName = displayName
        self.role = role
        self.toolsets = toolsets
        self.skills = skills
    }

    enum CodingKeys: String, CodingKey {
        case profile, role, toolsets, skills
        case displayName = "display_name"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(role, forKey: .role)
        try c.encode(toolsets, forKey: .toolsets)
        try c.encode(skills, forKey: .skills)
    }
}

/// `POST /topics/{id}/agents/{profile}/compress`의 응답: 컨텍스트 응답 모양에 `compressed`를 더한 평평한 JSON.
/// 세션이 없으면 `compressed == false`이고 `context`는 조회와 같다.
public struct CompressResult: Sendable, Equatable, Codable {
    public var compressed: Bool
    public var context: AgentContext

    public init(compressed: Bool, context: AgentContext) {
        self.compressed = compressed
        self.context = context
    }

    enum CodingKeys: String, CodingKey { case compressed }

    public init(from decoder: Decoder) throws {
        compressed = try decoder.container(keyedBy: CodingKeys.self).decode(Bool.self, forKey: .compressed)
        context = try AgentContext(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(compressed, forKey: .compressed)
        try context.encode(to: encoder)
    }
}

// MARK: - 고용

public struct ToolsetRef: Sendable, Equatable, Codable, Hashable {
    public var name: String
    /// `false`면 연결(키 설정)이 필요하다. 목록으로만 표시한다.
    public var configured: Bool

    public init(name: String, configured: Bool) {
        self.name = name
        self.configured = configured
    }
}

public struct HireTemplate: Sendable, Equatable, Codable, Identifiable {
    /// `researcher`·`writer`·`developer`·`assistant`·`analyst`·`dev_lead`.
    public var id: String
    public var label: String
    public var description: String
    public var toolsets: [ToolsetRef]
    public var skills: [String]

    public init(id: String, label: String, description: String, toolsets: [ToolsetRef], skills: [String]) {
        self.id = id
        self.label = label
        self.description = description
        self.toolsets = toolsets
        self.skills = skills
    }
}

public struct HireTemplateList: Sendable, Equatable, Codable {
    public var templates: [HireTemplate]

    public init(templates: [HireTemplate]) { self.templates = templates }
}

public struct HiredProfile: Sendable, Equatable, Codable {
    public var name: String
    public var displayName: String
    public var role: String?

    public init(name: String, displayName: String, role: String? = nil) {
        self.name = name
        self.displayName = displayName
        self.role = role
    }

    enum CodingKeys: String, CodingKey {
        case name, role
        case displayName = "display_name"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(role, forKey: .role)
    }
}

public struct NeedsConnection: Sendable, Equatable, Codable {
    public var toolset: String

    public init(toolset: String) { self.toolset = toolset }
}

public struct HireResult: Sendable, Equatable, Codable {
    public var profile: HiredProfile
    public var projectID: String?
    public var toolsetsEnabled: [String]
    public var toolsetsUnavailable: [String]
    public var needsConnection: [NeedsConnection]
    public var skillsEnabled: [String]
    public var skillsUnavailable: [String]

    public init(
        profile: HiredProfile, projectID: String? = nil, toolsetsEnabled: [String] = [],
        toolsetsUnavailable: [String] = [], needsConnection: [NeedsConnection] = [],
        skillsEnabled: [String] = [], skillsUnavailable: [String] = []
    ) {
        self.profile = profile
        self.projectID = projectID
        self.toolsetsEnabled = toolsetsEnabled
        self.toolsetsUnavailable = toolsetsUnavailable
        self.needsConnection = needsConnection
        self.skillsEnabled = skillsEnabled
        self.skillsUnavailable = skillsUnavailable
    }

    enum CodingKeys: String, CodingKey {
        case profile
        case projectID = "project_id"
        case toolsetsEnabled = "toolsets_enabled"
        case toolsetsUnavailable = "toolsets_unavailable"
        case needsConnection = "needs_connection"
        case skillsEnabled = "skills_enabled"
        case skillsUnavailable = "skills_unavailable"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(toolsetsEnabled, forKey: .toolsetsEnabled)
        try c.encode(toolsetsUnavailable, forKey: .toolsetsUnavailable)
        try c.encode(needsConnection, forKey: .needsConnection)
        try c.encode(skillsEnabled, forKey: .skillsEnabled)
        try c.encode(skillsUnavailable, forKey: .skillsUnavailable)
    }
}

// MARK: - 요약·상태·삭제

/// `GET /summary`: 오늘 이륙(주제가 DEPARTED로 바뀐 횟수) 수. 활주로 TODAY 표시용.
public struct Summary: Sendable, Equatable, Codable {
    public var date: String
    public var utcOffsetMinutes: Int
    public var departedToday: Int

    public init(date: String, utcOffsetMinutes: Int, departedToday: Int) {
        self.date = date
        self.utcOffsetMinutes = utcOffsetMinutes
        self.departedToday = departedToday
    }

    enum CodingKeys: String, CodingKey {
        case date
        case utcOffsetMinutes = "utc_offset_minutes"
        case departedToday = "departed_today"
    }
}

public struct PluginHealth: Sendable, Equatable, Codable {
    public var plugin: String
    public var version: String
    public var contractVersion: String
    /// 계약 6절. 옛 서버는 이 필드를 보내지 않으며 재인코딩할 때도 생략한다.
    public var supportsReplySplit: Bool?
    public var schemaVersion: Int
    public var dbEpoch: String
    /// Hermes 호환 확인 결과(계약 6절, hejo-v1-5). 이 필드가 없는 옛 플러그인이면 `nil`.
    public var hermes: HermesCompatibility?

    public init(plugin: String, version: String, contractVersion: String, schemaVersion: Int, dbEpoch: String,
                hermes: HermesCompatibility? = nil, supportsReplySplit: Bool? = nil) {
        self.plugin = plugin
        self.version = version
        self.contractVersion = contractVersion
        self.schemaVersion = schemaVersion
        self.dbEpoch = dbEpoch
        self.hermes = hermes
        self.supportsReplySplit = supportsReplySplit
    }

    enum CodingKeys: String, CodingKey {
        case plugin, version, hermes
        case contractVersion = "contract_version"
        case supportsReplySplit = "supports_reply_split"
        case schemaVersion = "schema_version"
        case dbEpoch = "db_epoch"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plugin = try c.decode(String.self, forKey: .plugin)
        version = try c.decode(String.self, forKey: .version)
        contractVersion = try c.decode(String.self, forKey: .contractVersion)
        supportsReplySplit = try c.decodeIfPresent(Bool.self, forKey: .supportsReplySplit)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        dbEpoch = try c.decode(String.self, forKey: .dbEpoch)
        hermes = try c.decodeIfPresent(HermesCompatibility.self, forKey: .hermes)
    }
}

/// `GET /health`의 `hermes`: `status`는 `ok`·`incompatible`·`unknown`, `missing`은 빠진 필수 표면 이름, `version`은 모르면 `nil`(계약 6절).
public struct HermesCompatibility: Sendable, Equatable, Codable {
    public enum Status: String, Sendable, Equatable, Codable {
        case ok, incompatible, unknown
    }

    public var status: Status
    public var version: String?
    public var missing: [String]

    public init(status: Status, version: String?, missing: [String]) {
        self.status = status
        self.version = version
        self.missing = missing
    }

    enum CodingKeys: String, CodingKey { case status, version, missing }

    /// `version`은 모르면 `null`로 보낸다(키를 빼지 않는다, 계약 6절).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(version, forKey: .version)
        try c.encode(missing, forKey: .missing)
    }
}

/// `DELETE /projects/{id}`의 응답.
public struct DeletedResource: Sendable, Equatable, Codable {
    public var id: String
    public var deleted: Bool

    public init(id: String, deleted: Bool) {
        self.id = id
        self.deleted = deleted
    }
}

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

    public init(provider: String, providerName: String, id: String, label: String, contextWindow: Int? = nil) {
        self.provider = provider
        self.providerName = providerName
        self.id = id
        self.label = label
        self.contextWindow = contextWindow
    }

    public var ref: ModelRef { ModelRef(provider: provider, id: id) }

    enum CodingKeys: String, CodingKey {
        case provider, id, label
        case providerName = "provider_name"
        case contextWindow = "context_window"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(providerName, forKey: .providerName)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(contextWindow, forKey: .contextWindow)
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
    /// `researcher`·`writer`·`developer`·`assistant`·`analyst`.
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
    public var schemaVersion: Int
    public var dbEpoch: String

    public init(plugin: String, version: String, contractVersion: String, schemaVersion: Int, dbEpoch: String) {
        self.plugin = plugin
        self.version = version
        self.contractVersion = contractVersion
        self.schemaVersion = schemaVersion
        self.dbEpoch = dbEpoch
    }

    enum CodingKeys: String, CodingKey {
        case plugin, version
        case contractVersion = "contract_version"
        case schemaVersion = "schema_version"
        case dbEpoch = "db_epoch"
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

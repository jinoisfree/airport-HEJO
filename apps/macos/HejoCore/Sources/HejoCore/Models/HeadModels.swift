import Foundation

// 계약 5절 Head·HeadMemoryStatus·HeadScopeAgent·Memory·MemoryDetail·HeadJob과 6절 "고용 템플릿"·"헤드 에이전트"·
// "헤드 관리 범위"·"헤드 기억"(V7.5). 계약이 "모르는 값은 글자 그대로"라고 한 값(kind·status·action·reason 등)은 문자열로 둔다.
// 값이 없으면 `null`인 필드는 부호화할 때도 키를 `null`로 낸다(계약 5절: 항상 존재).

/// 헤드 지정과 헤드 기억 상태(`GET`·`PUT /head`).
public struct Head: Sendable, Equatable, Codable {
    /// 헤드 프로필. 빈 값은 미지정.
    public var profile: String
    /// 정리 담당 프로필. 빈 값이면 헤드 프로필의 정리 전용 세션에서 정리한다.
    public var memoryProfile: String
    /// 지정 판(처음 0, 지정을 바꿀 때마다 1씩). `PUT /head`에 그대로 보낸다.
    public var revision: Int
    /// `ready` 또는 `unsupported`(모르는 값은 글자 그대로).
    public var tool: String
    public var memory: HeadMemoryStatus
    /// 관제실(헤드 전용 내장 프로젝트, V7.6)의 프로젝트 id. 헤드를 한 번도 지정하지 않았거나 옛 응답이면 `nil`.
    public var projectID: String?

    public init(profile: String, memoryProfile: String, revision: Int, tool: String, memory: HeadMemoryStatus,
                projectID: String? = nil) {
        self.profile = profile
        self.memoryProfile = memoryProfile
        self.revision = revision
        self.tool = tool
        self.memory = memory
        self.projectID = projectID
    }

    /// 헤드가 지정돼 있는가.
    public var isAssigned: Bool { !profile.isEmpty }

    enum CodingKeys: String, CodingKey {
        case profile, revision, tool, memory
        case memoryProfile = "memory_profile"
        case projectID = "project_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(memoryProfile, forKey: .memoryProfile)
        try c.encode(revision, forKey: .revision)
        try c.encode(tool, forKey: .tool)
        try c.encode(memory, forKey: .memory)
        try c.encode(projectID, forKey: .projectID)  // 없으면 `null`(계약 5절: 항상 존재)
    }
}

/// 헤드 기억 상태(숫자와 시각만).
public struct HeadMemoryStatus: Sendable, Equatable, Codable {
    /// 현재 항목(`active`·`stale`) 수.
    public var items: Int
    public var queued: Int
    public var failed: Int
    public var lastSummaryAt: String?
    public var lastConsolidatedAt: String?
    public var gen: Int
    public var paused: Bool
    /// `paused`일 때 사유 코드(`rate_limit`·`memory_profile_missing`, 모르는 코드는 글자 그대로).
    public var pauseReason: String?
    public var fallbackReason: String?

    public init(
        items: Int, queued: Int, failed: Int, lastSummaryAt: String? = nil, lastConsolidatedAt: String? = nil,
        gen: Int, paused: Bool, pauseReason: String? = nil, fallbackReason: String? = nil
    ) {
        self.items = items
        self.queued = queued
        self.failed = failed
        self.lastSummaryAt = lastSummaryAt
        self.lastConsolidatedAt = lastConsolidatedAt
        self.gen = gen
        self.paused = paused
        self.pauseReason = pauseReason
        self.fallbackReason = fallbackReason
    }

    enum CodingKeys: String, CodingKey {
        case items, queued, failed, gen, paused
        case lastSummaryAt = "last_summary_at"
        case lastConsolidatedAt = "last_consolidated_at"
        case pauseReason = "pause_reason"
        case fallbackReason = "fallback_reason"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(queued, forKey: .queued)
        try c.encode(failed, forKey: .failed)
        try c.encode(lastSummaryAt, forKey: .lastSummaryAt)
        try c.encode(lastConsolidatedAt, forKey: .lastConsolidatedAt)
        try c.encode(gen, forKey: .gen)
        try c.encode(paused, forKey: .paused)
        try c.encode(pauseReason, forKey: .pauseReason)
        try c.encodeIfPresent(fallbackReason, forKey: .fallbackReason)
    }
}

/// 직원 한 명의 헤드 관리 켬/끔(`/head/scope`).
public struct HeadScopeAgent: Sendable, Equatable, Codable, Identifiable {
    public var profile: String
    public var displayName: String
    /// 헤드 관리 켬(정한 적이 없으면 `true`).
    public var managed: Bool
    /// 지금의 헤드인가(헤드는 늘 `managed`).
    public var head: Bool

    public var id: String { profile }

    public init(profile: String, displayName: String, managed: Bool, head: Bool) {
        self.profile = profile
        self.displayName = displayName
        self.managed = managed
        self.head = head
    }

    enum CodingKeys: String, CodingKey {
        case profile, managed, head
        case displayName = "display_name"
    }
}

/// `GET /head/scope`의 응답(직원 목록과 같은 출처·순서, 내부 프로필 없음).
public struct HeadScopeList: Sendable, Equatable, Codable {
    public var agents: [HeadScopeAgent]

    public init(agents: [HeadScopeAgent]) {
        self.agents = agents
    }
}

/// 헤드 기억 항목 하나(`mem_…`).
public struct Memory: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// `topic_summary`·`project_summary`·`decision`·`open_item`·`user_fact`·`conflict`·`record`(기록, 능동 헤드)
    /// (모르는 값은 글자 그대로).
    public var kind: String
    /// 목차 한 줄.
    public var line: String
    public var body: String
    public var keywords: [String]
    public var projectID: String?
    public var topicID: String?
    /// 금융 표시(내장 금융 공간 주제에서 나온 항목).
    public var sensitive: Bool
    /// `active`·`stale`·`archived`·`superseded`·`removed`(모르는 값은 글자 그대로).
    public var status: String
    public var validFrom: String?
    public var validTo: String?
    public var supersededBy: String?
    /// 사용자가 고쳤거나 사용자 지시로 적은 항목.
    public var userConfirmed: Bool
    public var useCount: Int
    public var lastUsedAt: String?
    public var version: Int
    public var gen: Int
    public var createdAt: String
    public var updatedAt: String
    /// 다시 볼 날짜(능동 헤드). 대기 중일 때만 있고, 없으면 JSON에서 키가 빠진다(계약 5절 `remind_at?: ts`).
    public var remindAt: String?

    public init(
        id: String, kind: String, line: String, body: String = "", keywords: [String] = [],
        projectID: String? = nil, topicID: String? = nil, sensitive: Bool = false, status: String,
        validFrom: String? = nil, validTo: String? = nil, supersededBy: String? = nil,
        userConfirmed: Bool = false, useCount: Int = 0, lastUsedAt: String? = nil,
        version: Int = 1, gen: Int = 1, createdAt: String, updatedAt: String, remindAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.line = line
        self.body = body
        self.keywords = keywords
        self.projectID = projectID
        self.topicID = topicID
        self.sensitive = sensitive
        self.status = status
        self.validFrom = validFrom
        self.validTo = validTo
        self.supersededBy = supersededBy
        self.userConfirmed = userConfirmed
        self.useCount = useCount
        self.lastUsedAt = lastUsedAt
        self.version = version
        self.gen = gen
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.remindAt = remindAt
    }

    /// 현재 항목(`active`·`stale`)인가.
    public var isCurrent: Bool { status == "active" || status == "stale" }

    enum CodingKeys: String, CodingKey {
        case id, kind, line, body, keywords, sensitive, status, version, gen
        case projectID = "project_id"
        case topicID = "topic_id"
        case validFrom = "valid_from"
        case validTo = "valid_to"
        case supersededBy = "superseded_by"
        case userConfirmed = "user_confirmed"
        case useCount = "use_count"
        case lastUsedAt = "last_used_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case remindAt = "remind_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(line, forKey: .line)
        try c.encode(body, forKey: .body)
        try c.encode(keywords, forKey: .keywords)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(sensitive, forKey: .sensitive)
        try c.encode(status, forKey: .status)
        try c.encode(validFrom, forKey: .validFrom)
        try c.encode(validTo, forKey: .validTo)
        try c.encode(supersededBy, forKey: .supersededBy)
        try c.encode(userConfirmed, forKey: .userConfirmed)
        try c.encode(useCount, forKey: .useCount)
        try c.encode(lastUsedAt, forKey: .lastUsedAt)
        try c.encode(version, forKey: .version)
        try c.encode(gen, forKey: .gen)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(remindAt, forKey: .remindAt)  // 대기일 때만 키가 있다(없으면 생략)
    }
}

/// 기억 항목의 출처: 주제의 메시지 번호 범위와 그 범위에서 답한 직원·받는 직원.
public struct MemorySource: Sendable, Equatable, Codable {
    public var topicID: String
    public var seqFrom: Int
    public var seqTo: Int
    public var profiles: [String]

    public init(topicID: String, seqFrom: Int, seqTo: Int, profiles: [String]) {
        self.topicID = topicID
        self.seqFrom = seqFrom
        self.seqTo = seqTo
        self.profiles = profiles
    }

    enum CodingKeys: String, CodingKey {
        case profiles
        case topicID = "topic_id"
        case seqFrom = "seq_from"
        case seqTo = "seq_to"
    }
}

/// 기억 사이 연결 하나.
public struct MemoryLink: Sendable, Equatable, Codable {
    public var fromID: String
    public var toID: String
    /// `related`·`supersedes`·`conflicts`·`merged_into`·`derived_from`(모르는 값은 글자 그대로).
    public var relation: String
    public var note: String

    public init(fromID: String, toID: String, relation: String, note: String = "") {
        self.fromID = fromID
        self.toID = toID
        self.relation = relation
        self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case relation, note
        case fromID = "from_id"
        case toID = "to_id"
    }
}

/// 바뀌기 전 판의 기록 하나(판의 본문은 API로 오지 않는다).
public struct MemoryHistoryEntry: Sendable, Equatable, Codable {
    public var version: Int
    /// 그 변경을 만든 정리 시간 실행 id.
    public var runID: String?
    /// 바뀐 까닭 코드(`summarize`·`user_edit`·`consolidate`·`revert` 등, 모르는 값은 글자 그대로).
    public var reason: String
    public var createdAt: String

    public init(version: Int, runID: String? = nil, reason: String, createdAt: String) {
        self.version = version
        self.runID = runID
        self.reason = reason
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case version, reason
        case runID = "run_id"
        case createdAt = "created_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(runID, forKey: .runID)
        try c.encode(reason, forKey: .reason)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 기억 항목 상세 = `Memory` + 출처·연결·이력(`GET`·`PATCH /head/memory/{memory_id}`).
public struct MemoryDetail: Sendable, Equatable, Codable, Identifiable {
    public var memory: Memory
    public var sources: [MemorySource]
    public var links: [MemoryLink]
    /// 오래된 판부터.
    public var history: [MemoryHistoryEntry]

    public var id: String { memory.id }

    public init(memory: Memory, sources: [MemorySource] = [], links: [MemoryLink] = [], history: [MemoryHistoryEntry] = []) {
        self.memory = memory
        self.sources = sources
        self.links = links
        self.history = history
    }

    enum CodingKeys: String, CodingKey { case sources, links, history }

    /// `Memory`의 필드와 같은 높이에 `sources`·`links`·`history`가 있다.
    public init(from decoder: Decoder) throws {
        memory = try Memory(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sources = try c.decode([MemorySource].self, forKey: .sources)
        links = try c.decode([MemoryLink].self, forKey: .links)
        history = try c.decode([MemoryHistoryEntry].self, forKey: .history)
    }

    public func encode(to encoder: Encoder) throws {
        try memory.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sources, forKey: .sources)
        try c.encode(links, forKey: .links)
        try c.encode(history, forKey: .history)
    }
}

/// `GET /head/memory`의 응답.
public struct MemoryList: Sendable, Equatable, Codable {
    public var items: [Memory]
    /// 조건에 맞는 전체 수(이 쪽에 든 수가 아니다).
    public var total: Int
    public var limit: Int
    public var offset: Int

    public init(items: [Memory], total: Int, limit: Int, offset: Int) {
        self.items = items
        self.total = total
        self.limit = limit
        self.offset = offset
    }
}

/// `DELETE /head/memory/{memory_id}`의 응답(`status`는 `removed`).
public struct MemoryRemoval: Sendable, Equatable, Codable {
    public var id: String
    public var status: String

    public init(id: String, status: String) {
        self.id = id
        self.status = status
    }
}

/// 기억 다시 만들기 범위(`POST /head/memory/rebuild`의 `scope`·`topic_id`).
public enum HeadRebuildScope: Sendable, Equatable {
    case all
    /// 지금 정리 방식 세대보다 낮은 항목이 있는 주제만.
    case outdated
    case topic(String)
}

/// 헤드 정리 작업(`hjob_…`).
public struct HeadJob: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// `summarize`·`rebuild`·`backfill`·`purge`·`consolidate`(모르는 값은 글자 그대로).
    public var kind: String
    /// `rebuild`면 `all`·`outdated`·주제 id.
    public var target: String
    /// `queued`·`running`·`done`·`failed`(모르는 값은 글자 그대로).
    public var state: String
    public var attempts: Int
    public var errorCode: String?
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String, kind: String, target: String, state: String, attempts: Int = 0, errorCode: String? = nil,
        createdAt: String, updatedAt: String
    ) {
        self.id = id
        self.kind = kind
        self.target = target
        self.state = state
        self.attempts = attempts
        self.errorCode = errorCode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, target, state, attempts
        case errorCode = "error_code"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(target, forKey: .target)
        try c.encode(state, forKey: .state)
        try c.encode(attempts, forKey: .attempts)
        try c.encode(errorCode, forKey: .errorCode)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// `POST /head/memory/rebuild`의 `202` 응답.
public struct HeadRebuildResult: Sendable, Equatable, Codable {
    public var job: HeadJob

    public init(job: HeadJob) {
        self.job = job
    }
}

/// 정리 시간 보고의 바뀐 일 하나.
public struct ConsolidationChange: Sendable, Equatable, Codable {
    /// `stale`·`archive`·`merge`·`conflict`·`promote`·`project_summary`·`link`·`resummarize` 등(모르는 값은 글자 그대로).
    public var action: String
    /// id가 없는 변경(미리 보기에서 새로 만들 항목 등)이면 `nil`.
    public var memoryID: String?
    public var kind: String
    public var line: String

    public init(action: String, memoryID: String? = nil, kind: String, line: String) {
        self.action = action
        self.memoryID = memoryID
        self.kind = kind
        self.line = line
    }

    enum CodingKeys: String, CodingKey {
        case action, kind, line
        case memoryID = "memory_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        try c.encode(memoryID, forKey: .memoryID)
        try c.encode(kind, forKey: .kind)
        try c.encode(line, forKey: .line)
    }
}

/// `POST /head/memory/consolidations`의 응답(`dryRun`이면 아무것도 바뀌지 않은 보고).
public struct ConsolidationReport: Sendable, Equatable, Codable {
    public var runID: String
    public var dryRun: Bool
    public var changes: [ConsolidationChange]

    public init(runID: String, dryRun: Bool, changes: [ConsolidationChange]) {
        self.runID = runID
        self.dryRun = dryRun
        self.changes = changes
    }

    enum CodingKeys: String, CodingKey {
        case changes
        case runID = "run_id"
        case dryRun = "dry_run"
    }
}

/// `POST /head/memory/consolidations/{run_id}/revert`의 응답(되돌린 항목 수).
public struct ConsolidationRevert: Sendable, Equatable, Codable {
    public var runID: String
    public var reverted: Int

    public init(runID: String, reverted: Int) {
        self.runID = runID
        self.reverted = reverted
    }

    enum CodingKeys: String, CodingKey {
        case reverted
        case runID = "run_id"
    }
}

/// 먼저 말 걸기 설정과 상태(`GET`·`PUT /head/proactive`, 계약 5절 HeadProactive, V7.8).
public struct HeadProactive: Sendable, Equatable, Codable {
    /// 설정 판(처음 0, 바뀔 때마다 1씩). `PUT /head/proactive`에 그대로 보낸다.
    public var revision: Int
    /// 헤드가 먼저 말을 거는가.
    public var enabled: Bool
    /// 하루에 헤드가 먼저 거는 말의 최대 수(0이면 부탁한 알림만 나간다).
    public var dailyLimit: Int
    /// 조용한 시간 시작(`HH:MM`, 서버의 헤드 시간대).
    public var quietStart: String
    /// 조용한 시간 끝(`HH:MM`). 시작과 같으면 조용한 시간이 없고, 시작보다 이르면 자정을 넘는 구간이다.
    public var quietEnd: String
    /// 오늘 한도에 센 깨우기 수.
    public var sentToday: Int
    /// 깨우기를 보류 중인 까닭(`guard_unavailable`·`retry_wait`, 모르는 값은 글자 그대로). 보류가 아니면 `nil`.
    /// 모르는 값은 보류 중으로만 다룬다(`isHeld`).
    public var hold: String?

    public init(
        revision: Int, enabled: Bool, dailyLimit: Int, quietStart: String, quietEnd: String, sentToday: Int = 0,
        hold: String? = nil
    ) {
        self.revision = revision
        self.enabled = enabled
        self.dailyLimit = dailyLimit
        self.quietStart = quietStart
        self.quietEnd = quietEnd
        self.sentToday = sentToday
        self.hold = hold
    }

    /// 깨우기가 보류 중인가(까닭이 모르는 값이어도 참).
    public var isHeld: Bool { hold != nil }

    enum CodingKeys: String, CodingKey {
        case revision, enabled, hold
        case dailyLimit = "daily_limit"
        case quietStart = "quiet_start"
        case quietEnd = "quiet_end"
        case sentToday = "sent_today"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(revision, forKey: .revision)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(dailyLimit, forKey: .dailyLimit)
        try c.encode(quietStart, forKey: .quietStart)
        try c.encode(quietEnd, forKey: .quietEnd)
        try c.encode(sentToday, forKey: .sentToday)
        try c.encode(hold, forKey: .hold)  // 없으면 `null`(계약 5절: 항상 존재)
    }
}

/// 고용 템플릿(새 직원의 복제 원본 프로필, `GET`·`PUT /hire-template`). 역할 템플릿 `HireTemplate`과 다르다.
public struct HireTemplateProfile: Sendable, Equatable, Codable {
    /// 빈 값은 자동(전용 프로필 `hejo-hire`를 복제한다).
    public var profile: String

    public init(profile: String) {
        self.profile = profile
    }

    public var isAssigned: Bool { !profile.isEmpty }
}

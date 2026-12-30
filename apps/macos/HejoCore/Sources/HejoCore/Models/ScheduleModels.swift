import Foundation

// 예약 화면이 읽고 쓰는 자료형과 통신 규약(계약 1.1절 예약 경로, 6절 **예약**).
// Hermes 응답 가운데 화면이 쓰는 칸만 읽는다. `hermes_home`, `system_prompt`, `model_config`, `cwd`, `origin_json`,
// `user_id`, `chat_id`는 읽지 않는다. `origin`은 있는지만 본다.

/// 예약에서만 구별하는 실패. 그 밖의 실패는 `HejoError` 그대로 던진다.
public enum ScheduleError: Error, Equatable, Sendable {
    /// 연결한 Hermes에 예약 경로가 없다. 예약 화면만 끈다.
    case unavailable
    /// Hermes에 그 예약이 없다(`Job not found`).
    case jobGone
    /// 저장은 됐지만 실행기 등록을 확인하지 못했다(424). 다시 만들지 않는다.
    case savedNotRegistered(jobID: String)
    /// 다른 직원의 예약이 돌아왔다. 받은 값을 쓰지 않는다.
    case profileMismatch
}

// MARK: 예약 한 건

public struct ScheduleTiming: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case cron, interval, once
        /// 이 앱이 모르는 종류. `display`만 보인다.
        case other(String)
    }
    public var kind: Kind
    /// `cron`의 식.
    public var expr: String?
    /// `interval`의 분.
    public var minutes: Int?
    /// `once`의 시각.
    public var runAt: Date?
    public var display: String

    public init(kind: Kind, expr: String? = nil, minutes: Int? = nil, runAt: Date? = nil, display: String = "") {
        self.kind = kind
        self.expr = expr
        self.minutes = minutes
        self.runAt = runAt
        self.display = display
    }
}

/// 실행 장부의 한 행(`latest_execution`, `live_execution`).
public struct ScheduleExecution: Sendable, Equatable, Identifiable {
    public var id: String
    public var source: String?
    /// `claimed`, `running`, `completed`, `failed`, `unknown`, `cancelled`, `missed`. 모르는 값도 그대로 둔다.
    public var status: String
    public var claimedAt: Date?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var scheduledInstant: Date?
    public var error: String?
    /// `delivered`, `failed`, `queued`, `suppressed`, `suppressed_acked`, `not_configured`.
    public var deliveryOutcome: String?

    public init(
        id: String, source: String? = nil, status: String, claimedAt: Date? = nil, startedAt: Date? = nil,
        finishedAt: Date? = nil, scheduledInstant: Date? = nil, error: String? = nil, deliveryOutcome: String? = nil
    ) {
        self.id = id
        self.source = source
        self.status = status
        self.claimedAt = claimedAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.scheduledInstant = scheduledInstant
        self.error = error
        self.deliveryOutcome = deliveryOutcome
    }
}

public struct ScheduleJob: Sendable, Equatable, Identifiable {
    public var id: String
    public var profile: String
    public var name: String
    public var prompt: String
    public var skills: [String] = []
    public var model: String?
    public var provider: String?
    public var baseURL: String?
    public var script: String?
    public var noAgent = false
    public var monitorScript: String?
    public var monitorURL: String?
    /// 같은 직원의 예약 번호 또는 `self`.
    public var contextFrom: [String] = []
    public var timing: ScheduleTiming
    public var repeatTimes: Int?
    public var repeatCompleted = 0
    public var enabled = true
    public var state = "scheduled"
    public var pausedAt: Date?
    public var pausedReason: String?
    public var createdAt: Date?
    public var nextRunAt: Date?
    public var lastRunAt: Date?
    public var lastStatus: String?
    public var lastError: String?
    public var lastDeliveryError: String?
    /// 실행기에 넘기지 못한 기록(`last_fire_error.detail`). 마지막 결과와 별개다.
    public var lastFireError: String?
    public var failureStreak = 0
    /// 쉼표로 이은 받을 곳. 처음 보는 값도 그대로 둔다.
    public var deliver = "local"
    public var failureDeliver: String?
    /// 직원이 대화 중에 만든 예약이다(`origin`이 있다).
    public var hasOrigin = false
    /// `nil`은 직원 설정 그대로, `[]`는 도구 없음.
    public var enabledToolsets: [String]?
    public var attachToSession = false
    public var workdir: String?
    public var reasoningEffort: String?
    public var interpreter: String?
    public var timezone: String?
    public var graceMinutes: Int?
    public var catchUp: Bool?
    public var wrapResponse: Bool?
    /// 실행기의 마지막 신호가 몇 초 전인가. 모르면 `nil`.
    public var heartbeatAge: Double?
    /// 목록 응답에만 있다.
    public var latest: ScheduleExecution?
    public var live: ScheduleExecution?

    public init(id: String, profile: String, name: String, prompt: String = "", timing: ScheduleTiming) {
        self.id = id
        self.profile = profile
        self.name = name
        self.prompt = prompt
        self.timing = timing
    }
}

/// 지난 실행 한 건(`GET /api/cron/jobs/{id}/runs`).
public struct ScheduleRun: Sendable, Equatable, Identifiable {
    public var id: String
    /// `cron`이면 직원 세션, `cron_output`이면 세션 없는 실행(놓침, 시작 실패, 스크립트만).
    public var source: String
    public var title: String?
    /// 직원 세션이면 답이 아니라 할 일의 앞부분이다. 스크립트만 돌린 실행이면 출력의 앞부분이다.
    public var preview: String?
    public var startedAt: Date?
    public var endedAt: Date?
    public var isActive = false
    public var executionID: String?
    /// `execution_outcome.status`. Hermes 1.0.2에는 없다.
    public var outcome: String?
    public var deliveryOutcome: String?
    public var endReason: String?

    public init(id: String, source: String, title: String? = nil, preview: String? = nil, startedAt: Date? = nil) {
        self.id = id
        self.source = source
        self.title = title
        self.preview = preview
        self.startedAt = startedAt
    }
}

// MARK: 쓰기

/// Hermes에 쓰는 칸의 이름. `enabled`는 넣지 않는다(멈춤·켜기 경로만 쓴다).
public enum ScheduleField: String, Sendable, Hashable, CaseIterable {
    case name, prompt, schedule, deliver, skills, model, provider, script, timezone, workdir, interpreter, pinned
    case failureDeliver = "failure_deliver"
    case repeatTimes = "repeat"
    case baseURL = "base_url"
    case reasoningEffort = "reasoning_effort"
    case monitorScript = "monitor_script"
    case monitorURL = "monitor_url"
    case contextFrom = "context_from"
    case enabledToolsets = "enabled_toolsets"
    case attachToSession = "attach_to_session"
    case noAgent = "no_agent"
    case graceMinutes = "grace_minutes"
    case catchUp = "catch_up"
    case wrapResponse = "wrap_response"

    /// 만들기 요청이 조용히 버리는 칸. 만든 뒤 `update`로 넣는다.
    public static let updateOnly: Set<ScheduleField> = [
        .failureDeliver, .reasoningEffort, .pinned, .monitorScript, .monitorURL, .interpreter, .attachToSession,
    ]
}

/// 바꿀 칸과 값. 들어 있는 칸만 보낸다. `.null`은 명시적인 `null`(비우기)이다.
public typealias ScheduleChanges = [ScheduleField: JSONValue]

/// 중지 요청의 결과. 실제로 멈춘 것은 목록에서 같은 실행이 `cancelled`가 됐을 때다.
public struct ScheduleCancel: Sendable, Equatable {
    public var cancelled: Bool
    public var executionID: String?

    public init(cancelled: Bool, executionID: String? = nil) {
        self.cancelled = cancelled
        self.executionID = executionID
    }
}

public struct DeliveryTarget: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// 거짓이면 연결은 됐지만 받을 채널을 정하지 않아 보내지 못한다.
    public var ready: Bool

    public init(id: String, name: String, ready: Bool = true) {
        self.id = id
        self.name = name
        self.ready = ready
    }
}

public struct ScheduleBlueprint: Sendable, Equatable, Identifiable {
    public struct Field: Sendable, Equatable, Identifiable {
        public var name: String
        /// `time`, `enum`, `text`, `weekdays`.
        public var type: String
        public var label: String
        public var defaultValue: String
        public var options: [String]
        public var optional: Bool
        public var id: String { name }

        public init(name: String, type: String, label: String, defaultValue: String = "", options: [String] = [], optional: Bool = false) {
            self.name = name
            self.type = type
            self.label = label
            self.defaultValue = defaultValue
            self.options = options
            self.optional = optional
        }
    }
    /// 기본값으로 채운 예약. Hermes가 만들지 못하면 `nil`.
    public struct Prefill: Sendable, Equatable {
        public var name: String
        public var prompt: String
        public var schedule: String
        public var deliver: String
        public var skills: [String]

        public init(name: String, prompt: String, schedule: String, deliver: String = "local", skills: [String] = []) {
            self.name = name
            self.prompt = prompt
            self.schedule = schedule
            self.deliver = deliver
            self.skills = skills
        }
    }
    public var key: String
    public var title: String
    public var summary: String
    public var category: String
    public var fields: [Field]
    public var scheduleHuman: String
    public var prefill: Prefill?
    public var id: String { key }

    public init(
        key: String, title: String, summary: String = "", category: String = "", fields: [Field] = [],
        scheduleHuman: String = "", prefill: Prefill? = nil
    ) {
        self.key = key
        self.title = title
        self.summary = summary
        self.category = category
        self.fields = fields
        self.scheduleHuman = scheduleHuman
        self.prefill = prefill
    }
}

/// Hermes 예약 경로. 모든 호출이 직원(`profile`)을 받는다. `ScheduleClient`가 구현한다.
/// 경로가 없으면 `ScheduleError.unavailable`, 예약이 없으면 `.jobGone`을 던진다. 없는 직원의 404는 `HejoError` 그대로다.
public protocol ScheduleService: Sendable {
    /// 한 직원의 예약 전부(멈춘 것 포함). 다른 직원의 예약이 섞여 오면 뺀다.
    func jobs(profile: String) async throws -> [ScheduleJob]
    /// 새것부터. `limit`은 1~100.
    func runs(profile: String, jobID: String, limit: Int) async throws -> [ScheduleRun]
    /// 직원 세션(`source`가 `cron`)의 마지막 답. 답이 없으면 `nil`.
    func answer(profile: String, runID: String) async throws -> String?
    /// 언제나 멈춘 채 만든다. `ScheduleField.updateOnly` 칸이 들어 있으면 보내지 않고 던진다.
    func create(profile: String, fields: ScheduleChanges, pausedReason: String) async throws -> ScheduleJob
    func update(profile: String, jobID: String, changes: ScheduleChanges) async throws -> ScheduleJob
    func pause(profile: String, jobID: String) async throws -> ScheduleJob
    func resume(profile: String, jobID: String) async throws -> ScheduleJob
    /// 실행이 끝날 때까지 답이 오지 않을 수 있다. 시간 초과는 실패가 아니다. 다시 보내지 않는다.
    func trigger(profile: String, jobID: String) async throws
    func cancel(profile: String, jobID: String) async throws -> ScheduleCancel
    func delete(profile: String, jobID: String) async throws
    func targets(profile: String) async throws -> [DeliveryTarget]
    func blueprints(profile: String) async throws -> [ScheduleBlueprint]
}

// MARK: 플러그인

/// 예약과 HEJO 대화의 연결 정보.
public struct ScheduleLink: Sendable, Equatable, Codable {
    public enum Signal: String, Sendable, Codable { case finance, artifact }
    public enum Destination: String, Sendable, Codable {
        case topic, none
        /// 받을 대화가 지워졌다.
        case lost
    }
    public var profile: String
    public var jobID: String
    public var name: String
    public var destination: Destination
    public var topicID: String?
    public var pauseNote: String?
    public var pausedAt: String?
    public var seenExecutionID: String?
    /// 결과를 30분 넘게 읽지 못했으면 처음 못 읽은 시각. 아니면 응답에 키가 없다.
    public var unreadSince: String?
    public var signal: Signal?
    public var artifactID: String?
    /// 고르기 카드만 대화에 싣는다. 키가 없는 옛 연결은 꺼짐이다.
    public var choiceOnly: Bool

    public init(
        profile: String, jobID: String, name: String, destination: Destination = .none, topicID: String? = nil,
        pauseNote: String? = nil, pausedAt: String? = nil, seenExecutionID: String? = nil, unreadSince: String? = nil,
        signal: Signal? = nil, artifactID: String? = nil,
        choiceOnly: Bool = false
    ) {
        self.profile = profile
        self.jobID = jobID
        self.name = name
        self.destination = destination
        self.topicID = topicID
        self.pauseNote = pauseNote
        self.pausedAt = pausedAt
        self.seenExecutionID = seenExecutionID
        self.unreadSince = unreadSince
        self.signal = signal
        self.artifactID = artifactID
        self.choiceOnly = choiceOnly
    }

    enum CodingKeys: String, CodingKey {
        case profile, name, destination
        case jobID = "job_id"
        case topicID = "topic_id"
        case pauseNote = "pause_note"
        case pausedAt = "paused_at"
        case seenExecutionID = "seen_execution_id"
        case unreadSince = "unread_since"
        case signal
        case artifactID = "artifact_id"
        case choiceOnly = "choice_only"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(String.self, forKey: .profile)
        jobID = try c.decode(String.self, forKey: .jobID)
        name = try c.decode(String.self, forKey: .name)
        destination = try c.decode(Destination.self, forKey: .destination)
        topicID = try c.decodeIfPresent(String.self, forKey: .topicID)
        pauseNote = try c.decodeIfPresent(String.self, forKey: .pauseNote)
        pausedAt = try c.decodeIfPresent(String.self, forKey: .pausedAt)
        seenExecutionID = try c.decodeIfPresent(String.self, forKey: .seenExecutionID)
        unreadSince = try c.decodeIfPresent(String.self, forKey: .unreadSince)
        signal = try c.decodeIfPresent(Signal.self, forKey: .signal)
        artifactID = try c.decodeIfPresent(String.self, forKey: .artifactID)
        choiceOnly = try c.decodeIfPresent(Bool.self, forKey: .choiceOnly) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(jobID, forKey: .jobID)
        try c.encode(name, forKey: .name)
        try c.encode(destination, forKey: .destination)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(pauseNote, forKey: .pauseNote)
        try c.encode(pausedAt, forKey: .pausedAt)
        try c.encode(seenExecutionID, forKey: .seenExecutionID)
        try c.encodeIfPresent(unreadSince, forKey: .unreadSince)
        try c.encodeIfPresent(signal, forKey: .signal)
        try c.encodeIfPresent(artifactID, forKey: .artifactID)
        if choiceOnly { try c.encode(true, forKey: .choiceOnly) }
    }
}

public struct ScheduleLinks: Sendable, Equatable, Codable {
    public var schedules: [ScheduleLink]
    /// 아직 Hermes로 옮기지 못한 매일 예약의 수. 신호로 넘어갈 금융·아티팩트 예약은 세지 않는다.
    public var moving: Int
    public var choiceSupported: Bool

    public init(schedules: [ScheduleLink] = [], moving: Int = 0, choiceSupported: Bool = false) {
        self.schedules = schedules
        self.moving = moving
        self.choiceSupported = choiceSupported
    }

    enum CodingKeys: String, CodingKey {
        case schedules, moving
        case choiceSupported = "choice_supported"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schedules = try c.decode([Lenient<ScheduleLink>].self, forKey: .schedules).compactMap(\.value)
        moving = try c.decode(Int.self, forKey: .moving)
        choiceSupported = try c.decodeIfPresent(Bool.self, forKey: .choiceSupported) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schedules, forKey: .schedules)
        try c.encode(moving, forKey: .moving)
        if choiceSupported { try c.encode(true, forKey: .choiceSupported) }
    }
}

/// 연결 정보에서 바꿀 값. 바깥 `nil`은 보내지 않음, `.some(nil)`은 `null`(비우기)이다.
public struct ScheduleLinkChanges: Sendable, Equatable {
    public var name: String?
    public var topicID: String??
    public var pauseNote: String??
    public var pausedAt: String??
    public var seenExecutionID: String??
    public var choiceOnly: Bool?

    public init(
        name: String? = nil, topicID: String?? = nil, pauseNote: String?? = nil, pausedAt: String?? = nil,
        seenExecutionID: String?? = nil, choiceOnly: Bool? = nil
    ) {
        self.name = name
        self.topicID = topicID
        self.pauseNote = pauseNote
        self.pausedAt = pausedAt
        self.seenExecutionID = seenExecutionID
        self.choiceOnly = choiceOnly
    }
}

/// 메모장의 한 줄.
public struct ScheduleNote: Sendable, Equatable, Codable, Identifiable {
    public var key: String
    public var value: String
    public var updatedAt: String?
    /// 거짓이면 값을 온전히 읽지 못했다. 보여 주기만 하고 고치지 않는다.
    public var editable: Bool
    public var id: String { key }

    public init(key: String, value: String, updatedAt: String? = nil, editable: Bool = true) {
        self.key = key
        self.value = value
        self.updatedAt = updatedAt
        self.editable = editable
    }

    enum CodingKeys: String, CodingKey {
        case key, value, editable
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(value, forKey: .value)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(editable, forKey: .editable)
    }
}

/// 문제 기록 한 건.
public struct ScheduleIncident: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// `detected`, `alerted`, `resolved`, `closed`. 모르는 값도 그대로 둔다.
    public var state: String
    public var jobID: String?
    public var failureType: String?
    public var firstSeenAt: String?
    public var lastSeenAt: String?
    public var error: String?

    public init(
        id: String, state: String, jobID: String? = nil, failureType: String? = nil,
        firstSeenAt: String? = nil, lastSeenAt: String? = nil, error: String? = nil
    ) {
        self.id = id
        self.state = state
        self.jobID = jobID
        self.failureType = failureType
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case id, state, error
        case jobID = "job_id"
        case failureType = "failure_type"
        case firstSeenAt = "first_seen_at"
        case lastSeenAt = "last_seen_at"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(state, forKey: .state)
        try c.encode(jobID, forKey: .jobID)
        try c.encode(failureType, forKey: .failureType)
        try c.encode(firstSeenAt, forKey: .firstSeenAt)
        try c.encode(lastSeenAt, forKey: .lastSeenAt)
        try c.encode(error, forKey: .error)
    }
}

/// 플러그인의 예약 경로 9개. `ScheduleLinkClient`가 구현한다. 옛 플러그인이면 `HejoError.isUnsupportedByServer`가 참인 404다.
public protocol ScheduleLinkService: Sendable {
    func links() async throws -> ScheduleLinks
    @discardableResult
    func setLink(profile: String, jobID: String, changes: ScheduleLinkChanges) async throws -> ScheduleLink
    func notes(profile: String, jobID: String) async throws -> [ScheduleNote]
    /// `value`가 `nil`이면 지운다. 바뀐 메모 전부를 돌려준다.
    func setNote(profile: String, jobID: String, key: String, value: String?) async throws -> [ScheduleNote]
    /// 이유를 적어 중지한다. 돌고 있는 실행이 없으면 거짓.
    func cancel(profile: String, jobID: String, reason: String) async throws -> Bool
    /// 멈춘 예약을 켜고 다음 실행 시각을 받는다.
    func resume(profile: String, jobID: String) async throws -> Date
    /// 끝난 한 번짜리를 새 시각으로 되살린다. 다음 실행 시각을 돌려준다.
    func rearm(profile: String, jobID: String, at: Date) async throws -> Date?
    func incidents(profile: String) async throws -> [ScheduleIncident]
    func acknowledge(profile: String, incidentID: String) async throws
}

/// 예약 결과로 들어온 글의 표시(`Message.schedule`). 예약이 지워져도 남는다.
public struct MessageSchedule: Sendable, Equatable, Codable {
    public var profile: String
    public var jobID: String
    public var name: String
    public var ok: Bool

    public init(profile: String, jobID: String, name: String, ok: Bool) {
        self.profile = profile
        self.jobID = jobID
        self.name = name
        self.ok = ok
    }

    enum CodingKeys: String, CodingKey {
        case profile, name, ok
        case jobID = "job_id"
    }
}

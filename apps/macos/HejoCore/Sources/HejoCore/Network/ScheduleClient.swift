import Foundation

/// 예약 요청(`ScheduleService`)의 실제 구현. Hermes 표준 경로 `/api/cron/…`를 `HermesClient`의 연결로 부른다.
/// 모든 요청에 직원을 `?profile=`로 넣는다. Hermes는 이것을 힌트로만 쓰므로(그 직원에게 없으면 다른 직원의 예약을 찾아간다)
/// 돌아온 예약의 `profile`을 확인한다. 어떤 요청도 자동으로 다시 보내지 않는다.
public struct ScheduleClient: ScheduleService {
    /// 쓰기의 제한 시간(초). Hermes는 예약 저장소의 잠금을 30초까지 기다린다.
    static let writeTimeout: TimeInterval = 40
    /// `trigger`의 제한 시간(초). 게이트웨이를 깨워 맡기는 시간까지는 기다린다. 구성에 따라 실행이 끝나야 답이 오므로
    /// 시간 초과(`HejoError.connectionFailed(.timeout)`)는 실패가 아니다. 더 길면 같은 서버로 가는 다른 요청의 연결을 붙잡는다.
    static let triggerTimeout: TimeInterval = 120

    let core: HTTPCore

    public init(hermes: HermesClient) { core = hermes.core }

    // MARK: 읽기

    public func jobs(profile: String) async throws -> [ScheduleJob] {
        let response = try await send("GET", "/api/cron/jobs", profile: profile)
        return try core.decode([ScheduleLossy<JobReply>].self, from: response)
            .compactMap(\.value?.job).filter { $0.profile == profile }
    }

    public func runs(profile: String, jobID: String, limit: Int) async throws -> [ScheduleRun] {
        struct Reply: Decodable { let runs: [ScheduleLossy<RunReply>] }
        let response = try await send(
            "GET", try Self.path(jobID, "/runs"), profile: profile, query: [("limit", String(min(max(limit, 1), 100)))])
        let rows = try core.decode(Reply.self, from: response).runs.compactMap(\.value)
        // 한 응답은 한 예약의 기록이다. `cron_output` 행에는 직원이 없으므로 한 행이라도 다르면 모두 쓰지 않는다.
        guard rows.allSatisfy({ $0.profile == nil || $0.profile == profile }) else { throw ScheduleError.profileMismatch }
        return rows.map(\.run)
    }

    public func answer(profile: String, runID: String) async throws -> String? {
        struct Row: Decodable {
            let role: String
            let content: String?
            let kind: String?
            enum CodingKeys: String, CodingKey { case role, content, kind = "display_kind" }
        }
        struct Reply: Decodable { let profile: String?; let messages: [ScheduleLossy<Row>] }
        let response = try await send(
            "GET", "/api/sessions/\(try scheduleSegment(runID))/messages", profile: profile,
            query: [("limit", "50"), ("order", "latest"), ("inline_images", "false")])
        let reply = try core.decode(Reply.self, from: response)
        guard reply.profile == nil || reply.profile == profile else { throw ScheduleError.profileMismatch }
        for row in reply.messages.compactMap(\.value).reversed() where row.role == "assistant" {
            // Hermes가 실패한 차례를 닫은 안내문이다. 그 앞의 글도 답이 아니다.
            if row.kind == "failed_turn" { return nil }
            let text = (row.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return Self.shown(text) }
        }
        return nil
    }

    /// 직원이 Hermes에게 남긴 표시는 보이지 않는다. 알릴 것이 없다는 표시만 있으면 답이 없는 것이다.
    private static func shown(_ text: String) -> String? {
        if text.uppercased() == "[SILENT]" { return nil }
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard lines[0].trimmingCharacters(in: .whitespaces) == "[CRON_FAILURE]" else { return text }
        let reason = lines.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return reason.isEmpty ? nil : reason
    }

    public func targets(profile: String) async throws -> [DeliveryTarget] {
        struct Reply: Decodable { let targets: [ScheduleLossy<TargetReply>] }
        let response = try await send("GET", "/api/cron/delivery-targets", profile: profile)
        return try core.decode(Reply.self, from: response).targets.compactMap(\.value?.target)
    }

    public func blueprints(profile: String) async throws -> [ScheduleBlueprint] {
        struct Reply: Decodable { let blueprints: [ScheduleLossy<BlueprintReply>] }
        let response = try await send("GET", "/api/cron/blueprints", profile: profile)
        return try core.decode(Reply.self, from: response).blueprints.compactMap(\.value?.blueprint)
    }

    // MARK: 쓰기

    public func create(profile: String, fields: ScheduleChanges, pausedReason: String) async throws -> ScheduleJob {
        // Hermes가 오류 없이 버리는 칸이다. 저장된 것으로 알게 두지 않는다.
        guard ScheduleField.updateOnly.isDisjoint(with: fields.keys) else {
            throw HejoError.unexpected("만들 때 보낼 수 없는 칸이 들어 있다")
        }
        var body = try Self.checked(fields)
        body["paused"] = .bool(true)
        body["paused_reason"] = .string(pausedReason)
        return try await job("POST", "/api/cron/jobs", profile: profile, body: body)
    }

    public func update(profile: String, jobID: String, changes: ScheduleChanges) async throws -> ScheduleJob {
        try await job(
            "PUT", try Self.path(jobID), profile: profile, body: ["updates": .object(try Self.checked(changes))])
    }

    public func pause(profile: String, jobID: String) async throws -> ScheduleJob {
        try await job("POST", try Self.path(jobID, "/pause"), profile: profile)
    }

    public func resume(profile: String, jobID: String) async throws -> ScheduleJob {
        try await job("POST", try Self.path(jobID, "/resume"), profile: profile)
    }

    /// 200은 "시작했거나 끝났다"는 뜻뿐이다. 본문에서는 직원만 확인하고, 읽지 못해도 실패로 보지 않는다.
    public func trigger(profile: String, jobID: String) async throws {
        struct Reply: Decodable { let profile: String? }
        let response = try await send(
            "POST", try Self.path(jobID, "/trigger"), profile: profile, timeout: Self.triggerTimeout)
        let owner = (try? core.decode(Reply.self, from: response))?.profile
        guard owner == nil || owner == profile else { throw ScheduleError.profileMismatch }
    }

    public func cancel(profile: String, jobID: String) async throws -> ScheduleCancel {
        struct Reply: Decodable {
            let cancelled: Bool
            let executionID: String?
            let profile: String?
            enum CodingKeys: String, CodingKey { case cancelled, profile, executionID = "execution_id" }
        }
        let response = try await send(
            "POST", try Self.path(jobID, "/cancel"), profile: profile, timeout: Self.writeTimeout)
        let reply = try core.decode(Reply.self, from: response)
        guard reply.profile == nil || reply.profile == profile else { throw ScheduleError.profileMismatch }
        return ScheduleCancel(cancelled: reply.cancelled, executionID: reply.executionID)
    }

    public func delete(profile: String, jobID: String) async throws {
        _ = try await send("DELETE", try Self.path(jobID), profile: profile, timeout: Self.writeTimeout)
    }

    // MARK: 전송

    private static func path(_ jobID: String, _ action: String = "") throws -> String {
        "/api/cron/jobs/\(try scheduleSegment(jobID))\(action)"
    }

    /// Hermes가 거절하지 않고 잘못 저장하는 조합을 막는다(핸드오프 4.2절). `repeat: 0`은 무한이 되고 `schedule: null`은 500이다.
    private static func checked(_ changes: ScheduleChanges) throws -> [String: JSONValue] {
        if changes[.schedule] == .null { throw HejoError.unexpected("일정은 비울 수 없다") }
        if case .number(let times)? = changes[.repeatTimes], times < 1 { throw HejoError.unexpected("횟수는 1 이상이다") }
        if changes[.pinned] != nil, changes[.model] != nil {
            throw HejoError.unexpected("모델 고정과 모델 이름은 함께 보낼 수 없다")
        }
        return Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value) })
    }

    /// 예약 한 건을 돌려주는 쓰기.
    private func job(
        _ method: String, _ path: String, profile: String, body: [String: JSONValue]? = nil
    ) async throws -> ScheduleJob {
        let response = try await send(
            method, path, profile: profile, body: try body.map(HTTPCore.encodeBody), timeout: Self.writeTimeout)
        let job = try core.decode(JobReply.self, from: response).job
        guard job.profile == profile else { throw ScheduleError.profileMismatch }
        return job
    }

    private func send(
        _ method: String, _ path: String, profile: String, query: HTTPCore.Query = [], body: Data? = nil,
        timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> HTTPResponse {
        // 비면 Hermes가 모든 직원(목록)이나 기본 직원(쓰기)을 대상으로 삼는다.
        guard !profile.isEmpty else { throw HejoError.unexpected("직원을 고르지 않았다") }
        let response = try await core.sendRaw(
            method: method, path: path, query: query + [("profile", profile)], body: body, timeout: timeout)
        guard (200..<300).contains(response.status) else { throw Self.failure(response) }
        return response
    }

    /// 경로 없음, 예약 없음, 저장은 된 424만 예약의 오류로 바꾼다. 없는 직원의 404를 비롯한 나머지는 `HejoError` 그대로다.
    private static func failure(_ response: HTTPResponse) -> any Error {
        if response.status == 424, let saved = try? JSONDecoder().decode(SavedReply.self, from: response.body) {
            return ScheduleError.savedNotRegistered(jobID: saved.detail.jobID)
        }
        let error = HejoError.classify(status: response.status, body: response.body)
        guard case .http(let status, let message) = error, message.code == nil else { return error }
        if status == 404, message.message == "Job not found" { return ScheduleError.jobGone }
        // Hermes 웹앱은 모든 주소를 받는 GET 경로가 있어, 없는 경로로 보낸 쓰기에 404가 아니라 405로 답한다.
        if status == 405 || (status == 404 && SkillHubClient.isMissingRoute(message.message)) {
            return ScheduleError.unavailable
        }
        return error
    }
}

/// 번호나 직원 이름을 경로 한 칸으로 만든다. 다른 경로를 가리킬 수 있는 값(빈 값, `.`, `..`, `/`)은 보내지 않는다.
func scheduleSegment(_ value: String) throws -> String {
    guard !value.isEmpty, value != ".", value != "..", !value.contains("/") else {
        throw HejoError.unexpected("경로에 넣을 수 없는 값")
    }
    return pathSegment(value)
}

/// 목록의 한 칸. 읽지 못한 칸은 `nil`이 되어 나머지를 막지 않는다.
struct ScheduleLossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

// MARK: - 응답 해독
// 화면이 쓰는 칸의 이름만 있다. `ScheduleModels.swift` 머리에 적은 읽지 않는 칸은 여기에도 적지 않는다.

private extension KeyedDecodingContainer {
    /// 없거나 `null`이거나 모양이 다르면 `nil`.
    func soft<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// 예약과 실행 장부는 오프셋이 붙은 ISO 글자, 실행 기록은 초 단위 숫자다.
    func softDate(_ key: Key) -> Date? {
        if let seconds = soft(Double.self, key) { return Date(timeIntervalSince1970: seconds) }
        return soft(String.self, key).flatMap(Timestamp.date(from:))
    }

    /// 글자 목록. 옛 기록에는 글자 하나로 들어 있기도 하다.
    func softList(_ key: Key) -> [String]? {
        soft([String].self, key) ?? soft(String.self, key).map { $0.isEmpty ? [] : [$0] }
    }
}

private extension JSONValue {
    /// 견본의 기본값과 고를 값은 숫자로도 온다.
    var plainText: String? {
        if case .number(let number) = self { return Int(exactly: number).map(String.init) ?? String(number) }
        return stringValue
    }
}

/// 424의 본문. 번호는 `detail` 안에 있다.
private struct SavedReply: Decodable {
    struct Detail: Decodable {
        let jobID: String
        enum CodingKeys: String, CodingKey { case jobID = "job_id" }
    }
    let detail: Detail
}

private struct TimingReply: Decodable {
    var timing: ScheduleTiming

    enum CodingKeys: String, CodingKey { case kind, expr, minutes, display, runAt = "run_at" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind: ScheduleTiming.Kind = switch c.soft(String.self, .kind) {
        case "cron": .cron
        case "interval": .interval
        case "once": .once
        case let other: .other(other ?? "")
        }
        timing = ScheduleTiming(
            kind: kind, expr: c.soft(String.self, .expr), minutes: c.soft(Int.self, .minutes),
            runAt: c.softDate(.runAt), display: c.soft(String.self, .display) ?? "")
    }
}

private struct ExecutionReply: Decodable {
    let execution: ScheduleExecution

    enum CodingKeys: String, CodingKey {
        case id, source, status, error
        case claimedAt = "claimed_at"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case scheduledInstant = "scheduled_instant"
        case deliveryOutcome = "delivery_outcome"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        execution = ScheduleExecution(
            id: try c.decode(String.self, forKey: .id), source: c.soft(String.self, .source),
            status: try c.decode(String.self, forKey: .status), claimedAt: c.softDate(.claimedAt),
            startedAt: c.softDate(.startedAt), finishedAt: c.softDate(.finishedAt),
            scheduledInstant: c.softDate(.scheduledInstant), error: c.soft(String.self, .error),
            deliveryOutcome: c.soft(String.self, .deliveryOutcome))
    }
}

/// 번호와 직원만 필수다. 나머지는 빠졌거나 모양이 달라도 그 칸만 비운다.
private struct JobReply: Decodable {
    let job: ScheduleJob

    struct Repeat: Decodable { let times: Int?; let completed: Int? }
    struct FireError: Decodable { let detail: String }

    enum CodingKeys: String, CodingKey {
        case id, profile, name, prompt, skills, model, provider, script, schedule, `repeat`, enabled, state, deliver, origin
        case workdir, interpreter, timezone
        case baseURL = "base_url"
        case noAgent = "no_agent"
        case monitorScript = "monitor_script"
        case monitorURL = "monitor_url"
        case contextFrom = "context_from"
        case scheduleDisplay = "schedule_display"
        case pausedAt = "paused_at"
        case pausedReason = "paused_reason"
        case createdAt = "created_at"
        case nextRunAt = "next_run_at"
        case lastRunAt = "last_run_at"
        case lastStatus = "last_status"
        case lastError = "last_error"
        case lastDeliveryError = "last_delivery_error"
        case lastFireError = "last_fire_error"
        case failureStreak = "failure_streak"
        case failureDeliver = "failure_deliver"
        case enabledToolsets = "enabled_toolsets"
        case attachToSession = "attach_to_session"
        case reasoningEffort = "reasoning_effort"
        case graceMinutes = "grace_minutes"
        case catchUp = "catch_up"
        case wrapResponse = "wrap_response"
        case heartbeatAge = "scheduler_heartbeat_age_s"
        case latest = "latest_execution"
        case live = "live_execution"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var timing = c.soft(TimingReply.self, .schedule)?.timing ?? ScheduleTiming(kind: .other(""))
        timing.display = c.soft(String.self, .scheduleDisplay) ?? timing.display
        var job = ScheduleJob(
            id: try c.decode(String.self, forKey: .id), profile: try c.decode(String.self, forKey: .profile),
            name: c.soft(String.self, .name) ?? "", prompt: c.soft(String.self, .prompt) ?? "", timing: timing)
        job.skills = c.softList(.skills) ?? []
        job.model = c.soft(String.self, .model)
        job.provider = c.soft(String.self, .provider)
        job.baseURL = c.soft(String.self, .baseURL)
        job.script = c.soft(String.self, .script)
        job.noAgent = c.soft(Bool.self, .noAgent) ?? job.noAgent
        job.monitorScript = c.soft(String.self, .monitorScript)
        job.monitorURL = c.soft(String.self, .monitorURL)
        job.contextFrom = c.softList(.contextFrom) ?? []
        let count = c.soft(Repeat.self, .repeat)
        job.repeatTimes = count?.times
        job.repeatCompleted = count?.completed ?? job.repeatCompleted
        job.enabled = c.soft(Bool.self, .enabled) ?? job.enabled
        job.state = c.soft(String.self, .state) ?? job.state
        job.pausedAt = c.softDate(.pausedAt)
        job.pausedReason = c.soft(String.self, .pausedReason)
        job.createdAt = c.softDate(.createdAt)
        job.nextRunAt = c.softDate(.nextRunAt)
        job.lastRunAt = c.softDate(.lastRunAt)
        job.lastStatus = c.soft(String.self, .lastStatus)
        job.lastError = c.soft(String.self, .lastError)
        job.lastDeliveryError = c.soft(String.self, .lastDeliveryError)
        job.lastFireError = c.soft(FireError.self, .lastFireError)?.detail
        job.failureStreak = c.soft(Int.self, .failureStreak) ?? job.failureStreak
        job.deliver = c.softList(.deliver)?.joined(separator: ",") ?? job.deliver
        job.failureDeliver = c.softList(.failureDeliver)?.joined(separator: ",")
        job.hasOrigin = c.contains(.origin) && (try? c.decodeNil(forKey: .origin)) == false
        job.enabledToolsets = c.soft([String].self, .enabledToolsets)
        job.attachToSession = c.soft(Bool.self, .attachToSession) ?? job.attachToSession
        job.workdir = c.soft(String.self, .workdir)
        job.reasoningEffort = c.soft(String.self, .reasoningEffort)
        job.interpreter = c.soft(String.self, .interpreter)
        job.timezone = c.soft(String.self, .timezone)
        job.graceMinutes = c.soft(Int.self, .graceMinutes)
        job.catchUp = c.soft(Bool.self, .catchUp)
        job.wrapResponse = c.soft(Bool.self, .wrapResponse)
        job.heartbeatAge = c.soft(Double.self, .heartbeatAge)
        job.latest = c.soft(ExecutionReply.self, .latest)?.execution
        job.live = c.soft(ExecutionReply.self, .live)?.execution
        self.job = job
    }
}

private struct RunReply: Decodable {
    let run: ScheduleRun
    /// 세션이 있는 실행에만 있다.
    let profile: String?

    struct Outcome: Decodable {
        let status: String?
        let delivery: String?
        enum CodingKeys: String, CodingKey { case status, delivery = "delivery_outcome" }
    }

    enum CodingKeys: String, CodingKey {
        case id, source, title, preview, profile
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case isActive = "is_active"
        case executionID = "cron_execution_id"
        case outcome = "execution_outcome"
        case endReason = "end_reason"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var run = ScheduleRun(
            id: try c.decode(String.self, forKey: .id), source: try c.decode(String.self, forKey: .source),
            title: c.soft(String.self, .title), preview: c.soft(String.self, .preview), startedAt: c.softDate(.startedAt))
        run.endedAt = c.softDate(.endedAt)
        run.isActive = c.soft(Bool.self, .isActive) ?? false
        run.executionID = c.soft(String.self, .executionID)
        let outcome = c.soft(Outcome.self, .outcome)
        run.outcome = outcome?.status
        run.deliveryOutcome = outcome?.delivery
        run.endReason = c.soft(String.self, .endReason)
        self.run = run
        profile = c.soft(String.self, .profile)
    }
}

private struct TargetReply: Decodable {
    let target: DeliveryTarget

    enum CodingKeys: String, CodingKey { case id, name, ready = "home_target_set" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        target = DeliveryTarget(id: id, name: c.soft(String.self, .name) ?? id, ready: c.soft(Bool.self, .ready) ?? true)
    }
}

private struct BlueprintReply: Decodable {
    let blueprint: ScheduleBlueprint

    /// 이름이나 종류를 읽지 못한 빈칸이 있으면 견본을 통째로 뺀다. 빈칸 하나가 빠진 채로는 잘못 채운다.
    struct Field: Decodable {
        let field: ScheduleBlueprint.Field
        enum CodingKeys: String, CodingKey { case name, type, label, options, optional, defaultValue = "default" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let name = try c.decode(String.self, forKey: .name)
            field = ScheduleBlueprint.Field(
                name: name, type: try c.decode(String.self, forKey: .type), label: c.soft(String.self, .label) ?? name,
                defaultValue: c.soft(JSONValue.self, .defaultValue)?.plainText ?? "",
                options: (c.soft([JSONValue].self, .options) ?? []).compactMap(\.plainText),
                optional: c.soft(Bool.self, .optional) ?? false)
        }
    }

    struct Prefill: Decodable {
        let name: String
        let prompt: String
        let schedule: String
        let deliver: String?
        let skills: [String]?
    }

    enum CodingKeys: String, CodingKey {
        case key, title, category, fields, scheduleHuman, prefill
        case summary = "description"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let key = try c.decode(String.self, forKey: .key)
        blueprint = .init(
            key: key, title: c.soft(String.self, .title) ?? key, summary: c.soft(String.self, .summary) ?? "",
            category: c.soft(String.self, .category) ?? "",
            fields: try c.decodeIfPresent([Field].self, forKey: .fields)?.map(\.field) ?? [],
            scheduleHuman: c.soft(String.self, .scheduleHuman) ?? "",
            prefill: c.soft(Prefill.self, .prefill).map {
                ScheduleBlueprint.Prefill(
                    name: $0.name, prompt: $0.prompt, schedule: $0.schedule, deliver: $0.deliver ?? "local",
                    skills: $0.skills ?? [])
            })
    }
}

// T2(모델) 시험의 가짜 Hermes·플러그인·시계. Hermes의 규칙은 `cron/jobs.py`와 `web_routers/cron.py`에서 읽은 것이다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

// MARK: 요청 붙잡기와 실패

/// 요청 기록, 붙잡기, 차례로 줄 실패. 가짜 Hermes와 가짜 플러그인이 함께 쓴다.
final class ScheduleFakeGate: @unchecked Sendable {
    struct Failure {
        let error: any Error
        /// 서버에서는 됐지만 답이 오지 않았다.
        let applied: Bool
    }
    private let lock = NSLock()
    private var log: [String] = []
    private var held: Set<String> = []
    private var parked: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var failures: [String: [Failure]] = [:]
    private var broken: [String: any Error] = [:]

    var calls: [String] { lock.withLock { log } }
    /// `이름`이나 `이름 직원/번호`로 센다.
    func count(_ call: String) -> Int { calls.count { $0 == call || $0.hasPrefix(call + " ") } }
    func clear() { lock.withLock { log = [] } }

    /// 다음 한 번만 실패한다.
    func fail(_ method: String, _ error: any Error, applied: Bool = false) {
        lock.withLock { failures[method, default: []].append(Failure(error: error, applied: applied)) }
    }
    /// 풀어 줄 때까지 계속 실패한다. `메서드 직원`으로 직원 하나만 고를 수 있다.
    func breaks(_ key: String, _ error: (any Error)?) { lock.withLock { broken[key] = error } }

    func hold(_ method: String) { lock.withLock { _ = held.insert(method) } }
    func release(_ method: String) {
        let waiting = lock.withLock {
            held.remove(method)
            return parked.removeValue(forKey: method) ?? []
        }
        waiting.forEach { $0.resume() }
    }
    /// 앞의 요청은 붙잡아 둔 채 뒤의 것만 답하게 한다.
    func releaseLast(_ method: String) { lock.withLock { parked[method]?.popLast() }?.resume() }
    func waiting(_ method: String) -> Int { lock.withLock { parked[method]?.count ?? 0 } }

    func enter(_ method: String, _ target: String, _ detail: String = "") async throws -> Failure? {
        lock.withLock { log.append([method, target, detail].filter { !$0.isEmpty }.joined(separator: " ")) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let park = lock.withLock {
                guard held.contains(method) else { return false }
                parked[method, default: []].append(continuation)
                return true
            }
            if !park { continuation.resume() }
        }
        return try lock.withLock {
            let profile = target.split(separator: "/").first.map(String.init) ?? ""
            if let error = broken[method] ?? broken["\(method) \(profile)"] { throw error }
            guard var queue = failures[method], !queue.isEmpty else { return nil }
            let next = queue.removeFirst()
            failures[method] = queue
            if !next.applied { throw next.error }
            return next
        }
    }
}

// MARK: 가짜 Hermes

final class ScheduleFakeCron: ScheduleService, @unchecked Sendable {
    let gate = ScheduleFakeGate()
    private let lock = NSLock()
    private var store: [String: [ScheduleJob]]
    private var history: [String: [ScheduleRun]] = [:]
    private var said: [String: String] = [:]
    private var places: [String: [DeliveryTarget]] = [:]
    private var templates: [ScheduleBlueprint] = []
    private var sent: [(profile: String, jobID: String, changes: ScheduleChanges)] = []
    private var made: [ScheduleChanges] = []
    private var serial = 0
    /// 켰을 때의 다음 실행 시각.
    static let next = ScheduleFixture.date(2026, 12, 25, 9)

    init(_ jobs: [ScheduleJob] = []) { store = Dictionary(grouping: jobs, by: \.profile) }

    func all(_ profile: String = "atlas") -> [ScheduleJob] { lock.withLock { store[profile] ?? [] } }
    var updates: [ScheduleChanges] { lock.withLock { sent.map(\.changes) } }
    var creations: [ScheduleChanges] { lock.withLock { made } }
    func edit(_ id: String, _ change: (inout ScheduleJob) -> Void) {
        lock.withLock {
            for (profile, jobs) in store {
                if let index = jobs.firstIndex(where: { $0.id == id }) { change(&store[profile]![index]) }
            }
        }
    }
    func add(_ job: ScheduleJob) { lock.withLock { store[job.profile, default: []].append(job) } }
    func drop(_ id: String) { lock.withLock { for profile in store.keys { store[profile]?.removeAll { $0.id == id } } } }
    func setRuns(_ id: String, _ runs: [ScheduleRun]) { lock.withLock { history[id] = runs } }
    /// 세션 번호로 찾는 마지막 답.
    func setAnswer(_ runID: String, _ text: String) { lock.withLock { said[runID] = text } }
    func setTargets(_ profile: String, _ targets: [DeliveryTarget]) { lock.withLock { places[profile] = targets } }
    func setBlueprints(_ blueprints: [ScheduleBlueprint]) { lock.withLock { templates = blueprints } }

    // MARK: 읽기

    func jobs(profile: String) async throws -> [ScheduleJob] {
        _ = try await gate.enter("jobs", profile)
        return all(profile)
    }
    func runs(profile: String, jobID: String, limit: Int) async throws -> [ScheduleRun] {
        _ = try await gate.enter("runs", "\(profile)/\(jobID)", "\(limit)")
        return lock.withLock { Array((history[jobID] ?? []).prefix(limit)) }
    }
    func answer(profile: String, runID: String) async throws -> String? {
        _ = try await gate.enter("answer", "\(profile)/\(runID)")
        return lock.withLock { said[runID] }
    }
    func targets(profile: String) async throws -> [DeliveryTarget] {
        _ = try await gate.enter("targets", profile)
        return lock.withLock { places[profile] ?? [] }
    }
    func blueprints(profile: String) async throws -> [ScheduleBlueprint] {
        _ = try await gate.enter("blueprints", profile)
        return lock.withLock { templates }
    }

    // MARK: 쓰기

    func create(profile: String, fields: ScheduleChanges, pausedReason: String) async throws -> ScheduleJob {
        let lost = try await gate.enter("create", profile)
        let job = try lock.withLock {
            guard ScheduleField.updateOnly.isDisjoint(with: fields.keys) else { throw Self.refusal(400, "field is dropped on create") }
            guard case .string(let name)? = fields[.name], case .string(let schedule)? = fields[.schedule] else {
                throw Self.refusal(400, "invalid schedule")
            }
            serial += 1
            made.append(fields)
            var job = ScheduleJob(id: "made\(serial)", profile: profile, name: name, timing: Self.timing(schedule))
            try Self.apply(fields, to: &job)
            job.enabled = false
            job.state = "paused"
            job.pausedReason = pausedReason
            store[profile, default: []].append(job)
            return job
        }
        if let lost {
            if case ScheduleError.savedNotRegistered = lost.error { throw ScheduleError.savedNotRegistered(jobID: job.id) }
            throw lost.error
        }
        return job
    }

    func update(profile: String, jobID: String, changes: ScheduleChanges) async throws -> ScheduleJob {
        lock.withLock { sent.append((profile, jobID, changes)) }
        return try await write("update", profile, jobID) { job in
            if changes[.schedule] != nil, job.state == "completed" { throw Self.refusal(400, "Cannot activate terminal job") }
            guard changes[.pinned] == nil || changes[.model] == nil else { throw Self.refusal(400, "pinned with model") }
            try Self.apply(changes, to: &job)
        }
    }
    func pause(profile: String, jobID: String) async throws -> ScheduleJob {
        try await write("pause", profile, jobID) {
            $0.enabled = false
            $0.state = "paused"
            $0.pausedAt = ScheduleFixture.now
        }
    }
    func resume(profile: String, jobID: String) async throws -> ScheduleJob {
        try await write("resume", profile, jobID) { job in
            if job.timing.kind == .once, let at = job.timing.runAt, at < ScheduleFixture.now { throw Self.refusal(400, "job has finished") }
            Self.turnOn(&job)
        }
    }
    func trigger(profile: String, jobID: String) async throws {
        _ = try await write("trigger", profile, jobID) { if !$0.enabled { Self.turnOn(&$0) } }
    }
    func cancel(profile: String, jobID: String) async throws -> ScheduleCancel {
        let job = try await write("cancel", profile, jobID) { _ in }
        return ScheduleCancel(cancelled: job.live != nil, executionID: job.live?.id)
    }
    func delete(profile: String, jobID: String) async throws {
        let lost = try await gate.enter("delete", "\(profile)/\(jobID)")
        guard all(profile).contains(where: { $0.id == jobID }) else { throw ScheduleError.jobGone }
        drop(jobID)
        if let lost { throw lost.error }
    }

    private func write(
        _ method: String, _ profile: String, _ jobID: String, _ change: (inout ScheduleJob) throws -> Void
    ) async throws -> ScheduleJob {
        let lost = try await gate.enter(method, "\(profile)/\(jobID)")
        var job = try lock.withLock {
            guard let index = store[profile]?.firstIndex(where: { $0.id == jobID }), var job = store[profile]?[index] else { throw ScheduleError.jobGone }
            try change(&job)
            store[profile]?[index] = job
            return job
        }
        if let lost { throw lost.error }
        // 한 건 응답에는 실행 기록이 없다.
        if method != "cancel" { (job.latest, job.live) = (nil, nil) }
        return job
    }

    // MARK: Hermes의 규칙

    static func refusal(_ status: Int, _ message: String) -> HejoError { .http(status: status, ServerMessage(message: message)) }

    private static func turnOn(_ job: inout ScheduleJob) {
        job.enabled = true
        job.state = "scheduled"
        job.pausedAt = nil
        job.pausedReason = nil
        job.nextRunAt = job.timing.kind == .once ? job.timing.runAt : next
    }

    static func timing(_ schedule: String) -> ScheduleTiming {
        if let match = schedule.wholeMatch(of: #/every (\d+)(m|h)/#), let count = Int(match.1) {
            return ScheduleTiming(kind: .interval, minutes: match.2 == "h" ? count * 60 : count, display: schedule)
        }
        if let at = Timestamp.date(from: schedule) { return ScheduleTiming(kind: .once, runAt: at, display: schedule) }
        return ScheduleTiming(kind: .cron, expr: schedule, display: schedule)
    }

    static func apply(_ changes: ScheduleChanges, to job: inout ScheduleJob) throws {
        func text(_ value: JSONValue) -> String? { value.stringValue }
        func flag(_ value: JSONValue) -> Bool? { if case .bool(let flag) = value { flag } else { nil } }
        func number(_ value: JSONValue) -> Int? { if case .number(let number) = value { Int(number) } else { nil } }
        func list(_ value: JSONValue) -> [String]? { if case .array(let list) = value { list.compactMap(\.stringValue) } else { nil } }
        for (field, value) in changes {
            switch field {
            case .name: job.name = text(value) ?? ""
            case .prompt: job.prompt = text(value) ?? ""
            case .schedule:
                guard let schedule = text(value) else { throw refusal(500, "schedule") }
                job.timing = timing(schedule)
            case .deliver: job.deliver = text(value) ?? "local"
            case .skills: job.skills = list(value) ?? []
            case .model: job.model = text(value)
            case .provider: job.provider = text(value)
            case .script: job.script = text(value)
            case .timezone: job.timezone = text(value)
            case .workdir: job.workdir = text(value)
            case .interpreter: job.interpreter = text(value)
            case .failureDeliver: job.failureDeliver = text(value)
            case .repeatTimes: job.repeatTimes = number(value)
            case .baseURL: job.baseURL = text(value)
            case .reasoningEffort: job.reasoningEffort = text(value)
            case .monitorScript: job.monitorScript = text(value)
            case .monitorURL: job.monitorURL = text(value)
            case .contextFrom: job.contextFrom = list(value) ?? []
            // 빈 목록은 `null`로 되돌아가지 않는다.
            case .enabledToolsets: job.enabledToolsets = list(value) ?? (job.enabledToolsets == [] ? [] : nil)
            case .attachToSession: job.attachToSession = flag(value) ?? false
            case .noAgent: job.noAgent = flag(value) ?? false
            case .graceMinutes: job.graceMinutes = number(value)
            case .catchUp: job.catchUp = flag(value)
            case .wrapResponse: job.wrapResponse = flag(value)
            case .pinned: (job.provider, job.model) = ("openrouter", "live-model")
            }
        }
        if job.graceMinutes != nil, job.timing.kind != .cron { throw refusal(400, "grace_minutes only applies to cron schedules") }
    }
}

// MARK: 가짜 플러그인

final class ScheduleFakeLinks: ScheduleLinkService, @unchecked Sendable {
    let gate = ScheduleFakeGate()
    private let lock = NSLock()
    private var reply = ScheduleLinks()
    private var changes: [ScheduleLinkChanges] = []
    private var pad: [ScheduleNote] = []
    private var ledger: [String: [ScheduleIncident]] = [:]
    private var reasons: [String] = []
    /// 되살리기와 이유를 적은 중지는 같은 Hermes를 바꾼다.
    private let cron: ScheduleFakeCron

    init(_ cron: ScheduleFakeCron) { self.cron = cron }

    func edit(_ change: (inout ScheduleLinks) -> Void) { lock.withLock { change(&reply) } }
    func setNotes(_ notes: [ScheduleNote]) { lock.withLock { pad = notes } }
    func setIncidents(_ profile: String, _ incidents: [ScheduleIncident]) { lock.withLock { ledger[profile] = incidents } }
    var sent: [ScheduleLinkChanges] { lock.withLock { changes } }
    var resumeAnswersOnly = false
    var cancelReasons: [String] { lock.withLock { reasons } }
    func link(_ jobID: String) -> ScheduleLink? { lock.withLock { reply.schedules.first { $0.jobID == jobID } } }

    func links() async throws -> ScheduleLinks {
        _ = try await gate.enter("links", "")
        return lock.withLock { reply }
    }
    func setLink(profile: String, jobID: String, changes: ScheduleLinkChanges) async throws -> ScheduleLink {
        let lost = try await gate.enter("setLink", "\(profile)/\(jobID)")
        let link = lock.withLock {
            self.changes.append(changes)
            var link = reply.schedules.first { $0.jobID == jobID } ?? ScheduleLink(profile: profile, jobID: jobID, name: "")
            if let name = changes.name { link.name = name }
            if let topic = changes.topicID {
                link.topicID = topic
                link.destination = topic == nil ? .none : .topic
            }
            if let note = changes.pauseNote { link.pauseNote = note }
            if let at = changes.pausedAt { link.pausedAt = at }
            if let seen = changes.seenExecutionID { link.seenExecutionID = seen }
            if let choiceOnly = changes.choiceOnly { link.choiceOnly = choiceOnly }
            reply.schedules.removeAll { $0.jobID == jobID }
            reply.schedules.append(link)
            return link
        }
        if let lost { throw lost.error }
        return link
    }
    func notes(profile: String, jobID: String) async throws -> [ScheduleNote] {
        _ = try await gate.enter("notes", "\(profile)/\(jobID)")
        return lock.withLock { pad }
    }
    func setNote(profile: String, jobID: String, key: String, value: String?) async throws -> [ScheduleNote] {
        _ = try await gate.enter("setNote", "\(profile)/\(jobID)", key)
        return lock.withLock {
            pad.removeAll { $0.key == key }
            if let value { pad.append(ScheduleNote(key: key, value: value)) }
            return pad
        }
    }
    func cancel(profile: String, jobID: String, reason: String) async throws -> Bool {
        _ = try await gate.enter("cancel", "\(profile)/\(jobID)")
        lock.withLock { reasons.append(reason) }
        return cron.all(profile).first { $0.id == jobID }?.live != nil
    }
    func resume(profile: String, jobID: String) async throws -> Date {
        let lost = try await gate.enter("resume", "\(profile)/\(jobID)")
        // 서버가 다음 시각을 답해도 Hermes 목록에서는 멈춰 있는 경우.
        if resumeAnswersOnly { return ScheduleFixture.date(2026, 12, 25, 9) }
        let job = try await cron.resume(profile: profile, jobID: jobID)
        if let lost { throw lost.error }
        guard let at = job.nextRunAt else { throw HejoError.unexpected("다음 시각이 없어요.") }
        return at
    }
    func rearm(profile: String, jobID: String, at: Date) async throws -> Date? {
        let lost = try await gate.enter("rearm", "\(profile)/\(jobID)")
        cron.edit(jobID) {
            $0.timing.runAt = at
            $0.nextRunAt = at
            $0.enabled = true
            $0.state = "scheduled"
            $0.repeatCompleted = 0
        }
        if let lost { throw lost.error }
        return at
    }
    func incidents(profile: String) async throws -> [ScheduleIncident] {
        _ = try await gate.enter("incidents", profile)
        return lock.withLock { ledger[profile] ?? [] }
    }
    func acknowledge(profile: String, incidentID: String) async throws {
        _ = try await gate.enter("acknowledge", "\(profile)/\(incidentID)")
    }
}

// MARK: 가짜 시계

/// 기다리기를 붙잡아 두고 시험이 깨운다. 실제 시간은 흐르지 않는다.
final class ScheduleFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [UUID: (duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = [:]
    private var date = ScheduleFixture.now
    private static let polls: Set<Duration> = [.seconds(5), .seconds(30), .seconds(60)]

    var now: Date { lock.withLock { date } }
    func set(_ date: Date) { lock.withLock { self.date = date } }
    /// 목록을 다시 읽기까지 기다리는 시간.
    var polling: [Duration] { lock.withLock { parked.values.map(\.duration).filter(Self.polls.contains) } }
    var others: Int { lock.withLock { parked.values.count { !Self.polls.contains($0.duration) } } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = lock.withLock {
                    if Task.isCancelled { return true }
                    parked[id] = (duration, continuation)
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            lock.withLock { parked.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
        }
    }

    /// 그만큼 기다리던 것을 모두 깨운다.
    func fire(_ duration: Duration) {
        let due = lock.withLock {
            let due = parked.filter { $0.value.duration == duration }
            due.keys.forEach { parked[$0] = nil }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
    func poll() { Self.polls.forEach(fire) }
}

// MARK: 한 벌

/// 모델과 가짜들. 직원 셋(아틀라스는 헤드), 관제실과 `HJ029 공부`, 새 대화를 만들 프로젝트 둘.
@MainActor
final class ScheduleRig {
    let cron: ScheduleFakeCron
    let links: ScheduleFakeLinks
    let clock = ScheduleFakeClock()
    let model: ScheduleModel
    var staff = [ScheduleFixture.head, ScheduleFixture.mira, ScheduleFixture.nova]
    var topics = [ScheduleRig.control, ScheduleRig.study]
    var artifacts: [Artifact] = []
    var waiting: Set<ScheduleHost.Answer> = []
    var toolsets: [AgentToolset] = []
    var createdTopics: [String] = []
    var topicFailure: (error: any Error, applied: Bool)?
    var turnedOff: [String] = []
    var turnOffFailure: (any Error)?
    var opened: [String] = []
    var talks: [ScheduleTalk?] = []

    static let control = ScheduleTopicChoice(
        id: "t-head", projectID: "p-head", flightCode: "HJ001", title: "관제실", projectName: "관제실", isHead: true, members: ["atlas"])
    static let study = ScheduleTopicChoice(
        id: "t-study", projectID: "p-study", flightCode: "HJ029", title: "영어", projectName: "공부", members: ["mira"])
    static let projects = [
        ScheduleProjectChoice(id: "p-study", name: "공부", members: ["mira"]), ScheduleProjectChoice(id: "p-work", name: "회사 일", members: ["nova"]),
    ]

    init(_ jobs: [ScheduleJob] = [], links setup: [ScheduleLink] = []) {
        cron = ScheduleFakeCron(jobs)
        links = ScheduleFakeLinks(cron)
        links.edit { $0.schedules = setup }
        model = ScheduleModel(calendar: ScheduleFixture.calendar, now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) })
        model.host = host()
    }

    /// 시험이 끝난 뒤에 온 늦은 답도 받을 수 있게 가짜를 놓지 않는다.
    private func host() -> ScheduleHost {
        var host = ScheduleHost()
        host.staff = { [self] in staff }
        host.topics = { [self] in topics }
        host.projects = { Self.projects }
        host.makeTopic = { [self] project, title in
            let failure = topicFailure
            topicFailure = nil
            if let failure, !failure.applied { throw failure.error }
            let id = "t-new\(createdTopics.count + 1)"
            createdTopics.append(project)
            topics.append(.init(id: id, projectID: project, flightCode: "HJ040", title: title, projectName: "공부", members: ["mira"]))
            if let failure { throw failure.error }
            return id
        }
        host.toolsets = { [self] _ in toolsets }
        host.skills = { _ in ["요약"] }
        host.dailyArtifacts = { [self] in artifacts }
        host.turnOffDaily = { [self] id in
            if let turnOffFailure { throw turnOffFailure }
            turnedOff.append(id)
        }
        host.waitingAnswers = { [self] in waiting }
        host.openArtifact = { [self] in opened.append($0) }
        host.showTalk = { [self] in talks.append($0) }
        return host
    }

    var state: ScheduleState { model.state }

    /// 연결하고 화면을 연 뒤 목록에 딸린 것까지 다 읽을 때까지 기다린다.
    @discardableResult
    func open(visible: Bool = true) async -> Self {
        model.connect(cron, links: links, serverID: "server-1")
        if visible { model.setVisible(true) }
        await idle()
        return self
    }

    /// 보낸 요청이 모두 끝나고 다음 주기만 기다린다. 되돌리기처럼 시계를 기다리는 일은 남아 있을 수 있다.
    func idle() async {
        let settled = await waitUntil {
            self.model.tasks.count == self.clock.others && (self.model.poll == nil || self.clock.polling.count == 1)
        }
        if !settled { Issue.record("일이 끝나지 않았다: \(cron.gate.calls.suffix(8)) \(links.gate.calls.suffix(8))") }
    }

    func send(_ action: ScheduleAction) async {
        model.send(action)
        await idle()
    }

    /// 다음 주기까지 시간을 보낸다.
    func poll() async {
        clock.poll()
        await idle()
    }

    func row(_ jobID: String) -> ScheduleRow? {
        state.list.sections.flatMap(\.rows).first { if case .job(_, jobID) = $0.id { true } else { false } }
    }
    func section(_ jobID: String) -> ScheduleSection.Kind? {
        state.list.sections.first { $0.rows.contains { if case .job(_, jobID) = $0.id { true } else { false } } }?.kind
    }

    /// 새 예약 창을 열고 저장할 값을 준다.
    func draft(_ edit: (inout ScheduleDraft) -> Void = { _ in }) async -> ScheduleDraft {
        await send(.newSchedule(text: "", profile: nil))
        var draft = state.editor?.initial ?? ScheduleDraft()
        draft.name = "아침 브리핑"
        draft.ask = "오늘 일정을 정리해 줘"
        draft.rule = ScheduleRuleDraft(kind: .daily, time: 9 * 60, timeZone: "Asia/Seoul")
        draft.destination = .none
        edit(&draft)
        return draft
    }
}

extension ScheduleID {
    static func atlas(_ id: String) -> ScheduleID { .job(profile: "atlas", jobID: id) }
}

extension ScheduleExecution {
    static func at(_ hour: Int, id: String = "e1", _ status: String, delivery: String? = nil) -> ScheduleExecution {
        at(hour, 0, id: id, status, delivery: delivery)
    }

    static func at(_ hour: Int, _ minute: Int, id: String = "e1", _ status: String, delivery: String? = nil) -> ScheduleExecution {
        let start = ScheduleFixture.date(2026, 12, 24, hour, minute)
        return .init(id: id, status: status, claimedAt: start, startedAt: start,
                     finishedAt: ["claimed", "running"].contains(status) ? nil : start.addingTimeInterval(60),
                     scheduledInstant: start, deliveryOutcome: delivery)
    }
}

extension ScheduleRun {
    static func at(_ date: Date, execution: String, _ outcome: String = "completed", delivery: String? = nil) -> ScheduleRun {
        var run = ScheduleRun(id: "s-\(execution)", source: "cron", startedAt: date)
        run.endedAt = date.addingTimeInterval(72)
        run.executionID = execution
        run.outcome = outcome
        run.deliveryOutcome = delivery
        return run
    }
}

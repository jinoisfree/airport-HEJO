// 목록 읽기: 직원마다의 예약과 연결 정보를 합치고, 주기를 정하고, 목록에 딸린 것(최근 실행, 받을 곳, 대화 이름)을 채운다.
import Foundation
import HejoCore

extension ScheduleModel {
    // MARK: 주기

    /// 지금 다시 읽고, 거기서부터 다시 주기를 센다.
    func refresh() {
        poll?.cancel()
        // 취소된 읽기가 남긴 답을 쓰지 않는다.
        epoch += 1
        guard service != nil else { return poll = nil }
        let sleep = sleep
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let pause = await self?.load(), (try? await sleep(pause)) != nil else { return }
            }
        }
    }

    /// 보일 때 30초, 도는 예약이 있으면 5초, 안 보이면 배지용으로 60초.
    private var interval: Duration {
        guard visible else { return .seconds(60) }
        let running = !raw.launches.isEmpty || !raw.stopping.isEmpty || raw.jobs.values.joined().contains { $0.live != nil }
        return .seconds(running ? 5 : 30)
    }

    // MARK: 목록

    /// 목록을 한 번 읽는다. 다음에 읽을 때까지의 시간을 돌려준다.
    @discardableResult
    func load() async -> Duration {
        guard let service else { return interval }
        epoch += 1
        let turn = epoch, host = host, links = links
        let staff: [ScheduleStaff]
        do {
            staff = try await host.staff()
        } catch {
            if turn == epoch, !raw.loaded { state.phase = .failed(ScheduleErrorText.korean(error)) }
            return interval
        }
        async let linkReply = Self.attempt { try await links?.links() }
        async let artifactReply = Self.attempt { try await host.dailyArtifacts() }
        let replies = await Self.each(staff.map(\.profile)) { try await service.jobs(profile: $0) }
        let (known, artifacts) = await (linkReply, artifactReply)
        guard turn == epoch else { return interval }

        raw.staff = staff
        raw.jobs = raw.jobs.filter { profile, _ in staff.contains { $0.profile == profile } }
        if case .success(let links?) = known {
            raw.links = Dictionary(links.schedules.map { (.job(profile: $0.profile, jobID: $0.jobID), $0) }) { $1 }
            raw.linksRead = true
            raw.moving = links.moving
            raw.choiceSupported = links.choiceSupported
            state.editor?.choiceSupported = links.choiceSupported
        }
        if case .success(let artifacts) = artifacts { raw.artifacts = artifacts }
        guard receive(replies) else { return interval }
        raw.loaded = true
        state.phase = .ready
        settleRuns()
        dropMissing()
        render()
        fill()
        return interval
    }

    /// 직원마다의 답을 넣는다. 보일 것이 없으면 까닭을 `phase`에 적고 거짓을 돌려준다.
    private func receive(_ replies: [String: Result<[ScheduleJob], any Error>]) -> Bool {
        var failures: [String: any Error] = [:]
        for (profile, reply) in replies {
            switch reply {
            case .success(let jobs): raw.jobs[profile] = jobs
            case .failure(let error): failures[profile] = error
            }
        }
        raw.unreadable = Set(failures.keys)
        if replies.isEmpty {
            state.phase = .noStaff
        } else if failures.count == replies.count, failures.values.allSatisfy({ $0 as? ScheduleError == .unavailable }) {
            state.phase = .unavailable
        } else if failures.count == replies.count, !raw.loaded, let error = raw.staff.lazy.compactMap({ failures[$0.profile] }).first {
            state.phase = .failed(ScheduleErrorText.korean(error))
        } else {
            return true
        }
        // 배지가 보이지 않는 예약을 세지 않게 한다.
        raw.loaded = false
        raw.jobs = [:]
        render()
        return false
    }

    /// 목록에서 사라진 예약을 놓는다. 읽지 못한 직원의 것은 그대로 둔다.
    private func dropMissing() {
        guard let id = state.selected, entry(id) == nil else { return raw.revealed = nil }
        if case .job(let profile, _) = id, raw.unreadable.contains(profile) { return }
        state.selected = nil
        raw.pane = nil
        if raw.revealed == id { say("지워진 예약이에요.") }
        raw.revealed = nil
    }

    // MARK: 목록에 딸린 것

    /// 화면이 보일 때만 모자란 것을 읽는다. 하나를 읽지 못해도 목록은 보인다.
    private func fill() {
        guard visible else { return }
        if !raw.topicsRead { work { [self] in await readTopics() } }
        let wanted = raw.jobs.filter { $0.value.contains { !ScheduleFields.targets($0.deliver).isEmpty } }.keys
        let missing = wanted.filter { raw.targets[$0] == nil }
        if !missing.isEmpty { work { [self] in await readTargets(Array(missing)) } }
        readLogs()
    }

    /// 화면을 연 뒤 처음이면 대화 목록을 읽는다.
    func readTopics() async {
        guard !raw.topicsRead, let topics = try? await stay(await host.topics()) else { return }
        raw.topicsRead = true
        raw.topics = topics
        showTopics()
        let known = Set(topics.map(\.id))
        for link in raw.links.values where link.destination == .topic {
            guard let id = link.topicID, !known.contains(id), raw.otherTopics[id] == nil else { continue }
            guard let topic = try? await stay(await host.topic(id)) else { continue }
            raw.otherTopics[id] = topic
        }
        showTopics()
    }

    /// 읽은 대화를 열린 창과 견본에도 보인다.
    private func showTopics() {
        state.templates.topics = raw.topics
        if let destination = state.editor?.initial.destination { state.editor?.topics = topicChoices(including: destination) }
        render()
    }

    func readTargets(_ profiles: [String]) async {
        guard let service else { return }
        let scope = scope
        let replies = await Self.each(profiles) { try await service.targets(profile: $0) }
        guard scope == self.scope else { return }
        for (profile, reply) in replies { if case .success(let targets) = reply { raw.targets[profile] = targets } }
        render()
    }

    // MARK: 최근 실행

    /// 마지막 실행이 달라진 예약의 기록만 네 개씩 나눠 읽는다.
    private func readLogs() {
        var queue: [ScheduleJob] = []
        for job in raw.jobs.values.joined() {
            let id = ScheduleID(job), stamp = Self.stamp(job), log = raw.logs[id]
            if isSignal(job) || !Self.hasRun(job) {
                raw.logs[id] = ScheduleLog(stamp: stamp, limit: ScheduleRaw.recentPage, phase: .ready)
            } else if log == nil || log?.stamp != stamp || log?.phase.isFailed == true, log?.phase != .loading {
                queue.append(job)
            }
        }
        // 안내판에 먼저 필요한 최근 것부터.
        queue.sort { ($0.lastRunAt ?? .distantFuture) > ($1.lastRunAt ?? .distantFuture) }
        for start in 0..<min(4, queue.count) {
            work { [self] in
                for index in stride(from: start, to: queue.count, by: 4) { await readLog(queue[index]) }
            }
        }
        render()
    }

    func readLog(_ job: ScheduleJob, limit: Int? = nil) async {
        let id = ScheduleID(job)
        guard let service, !isSignal(job), raw.logs[id]?.phase != .loading else { return }
        var log = raw.logs[id] ?? ScheduleLog(stamp: "", limit: ScheduleRaw.recentPage)
        log.stamp = Self.stamp(job)
        log.limit = limit ?? log.limit
        log.phase = .loading
        raw.logs[id] = log
        do {
            log.runs = try await stay(await service.runs(profile: job.profile, jobID: job.id, limit: log.limit))
            log.phase = .ready
        } catch is CancellationError {
            return
        } catch {
            log.phase = .failed(ScheduleErrorText.korean(error))
        }
        raw.logs[id] = log
        render()
    }

    func readSelected() {
        guard let job = state.selected.flatMap(entry)?.job, Self.hasRun(job), raw.logs[ScheduleID(job)]?.phase != .ready else { return }
        work { [self] in await readLog(job) }
    }

    /// 한 번도 돌지 않은 예약의 기록은 묻지 않는다.
    private static func hasRun(_ job: ScheduleJob) -> Bool { job.latest != nil || job.live != nil || job.lastRunAt != nil }

    func retryRuns() {
        guard let job = state.selected.flatMap(entry)?.job else { return }
        work { [self] in await readLog(job) }
    }

    func loadMoreRuns() {
        guard let job = state.selected.flatMap(entry)?.job, let log = raw.logs[ScheduleID(job)] else { return }
        raw.runsShown = min(100, raw.runsShown + ScheduleRaw.recentPage)
        if raw.runsShown > log.limit, log.runs.count >= log.limit {
            let limit = min(100, raw.runsShown)
            work { [self] in await readLog(job, limit: limit) }
        }
        render()
    }

    /// 목록만으로 새 실행이 생겼는지 아는 값. Hermes 1.0.2의 장부에 행이 없어도 마지막 시각은 바뀐다.
    static func stamp(_ job: ScheduleJob) -> String {
        [job.latest.map { "\($0.id) \($0.status)" }, job.live?.id, job.lastRunAt.map { "\($0.timeIntervalSince1970)" }]
            .map { $0 ?? "-" }.joined(separator: "|")
    }

    // MARK: 함께 부르기

    static func attempt<T: Sendable>(_ request: @Sendable () async throws -> T) async -> Result<T, any Error> {
        do { return .success(try await request()) } catch { return .failure(error) }
    }

    /// 직원마다 동시에 부른다. 한 직원의 실패가 다른 직원을 막지 않는다.
    static func each<T: Sendable>(
        _ profiles: [String], _ request: @escaping @Sendable (String) async throws -> T
    ) async -> [String: Result<T, any Error>] {
        await withTaskGroup(of: (String, Result<T, any Error>).self) { group in
            for profile in profiles { group.addTask { (profile, await attempt { try await request(profile) }) } }
            var replies: [String: Result<T, any Error>] = [:]
            for await (profile, reply) in group { replies[profile] = reply }
            return replies
        }
    }
}

extension ScheduleID {
    init(_ job: ScheduleJob) { self = .job(profile: job.profile, jobID: job.id) }
}

private extension ScheduleLoadPhase {
    var isFailed: Bool { if case .failed = self { true } else { false } }
}

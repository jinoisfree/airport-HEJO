// 예약 하나를 바꾸는 일: 켜고 끄기, 지금 실행, 중지, 한 번짜리 사본과 되살리기, 넘어가기, 지우기.
import Foundation
import HejoCore

extension ScheduleModel {
    // MARK: 함께 쓰는 것

    func online() throws -> any ScheduleService {
        guard let service else { throw ScheduleNotice.offline }
        return service
    }

    /// 예약 하나를 바꾼다. 같은 예약은 한 번에 하나만 하고, 끝나면 목록을 다시 읽는다.
    private func change(_ id: ScheduleID, turning: Bool? = nil, _ body: @escaping @MainActor () async throws -> Void) {
        guard !isBusy(id) else { return }
        guard service != nil else { return fail(id, ScheduleNotice.offline) }
        raw.busy.insert(id)
        raw.turning[id] = turning
        raw.detailError = nil
        render()
        let scope = scope
        work { [self] in
            var failure: (any Error)?
            do { try await body() } catch { failure = error }
            guard scope == self.scope else { return }
            raw.busy.remove(id)
            raw.turning[id] = nil
            if let failure { fail(id, failure) }
            render()
            refresh()
        }
    }

    /// 보고 있는 예약이면 상세에, 아니면 알림줄에 적는다.
    func fail(_ id: ScheduleID, _ error: any Error) {
        let reason = ScheduleErrorText.korean(error)
        guard state.selected == id, state.talk == nil, state.tab != .templates else { return say(reason) }
        raw.detailError = reason
        render()
    }

    /// 바뀐 예약을 목록에 넣는다. 한 건 응답에는 실행 기록이 없어 앞의 것을 이어 쓴다.
    func adopt(_ job: ScheduleJob) {
        var job = job
        guard let index = raw.jobs[job.profile]?.firstIndex(where: { $0.id == job.id }), let old = raw.jobs[job.profile]?[index]
        else { return raw.jobs[job.profile, default: []].append(job) }
        job.latest = job.latest ?? old.latest
        job.live = job.live ?? old.live
        raw.jobs[job.profile]?[index] = job
    }

    /// 그 직원의 목록을 다시 읽어 넣는다. 답을 받지 못한 요청이 됐는지 볼 때도 쓴다.
    func reread(_ profile: String) async throws -> [ScheduleJob] {
        let jobs = try await stay(await online().jobs(profile: profile))
        raw.jobs[profile] = jobs
        return jobs
    }

    /// 요청의 답을 받지 못했으면 목록에서 됐는지 확인한다. 확실한 거절은 그대로 던진다.
    func confirmed(
        _ profile: String, _ jobID: String, _ done: (ScheduleJob) -> Bool, _ request: (any ScheduleService) async throws -> ScheduleJob
    ) async throws -> ScheduleJob {
        do {
            return try await stay(await request(online()))
        } catch where !(error is CancellationError || error is ScheduleNotice || ScheduleErrorText.isRefusal(error)) {
            guard let job = try? await reread(profile).first(where: { $0.id == jobID }), done(job) else { throw error }
            return job
        }
    }

    /// 연결 정보를 고친다. 결과 글에 이름이 비지 않게 이름을 언제나 함께 보낸다.
    func putLink(_ profile: String, _ jobID: String, _ changes: ScheduleLinkChanges) async throws {
        guard let links else { throw ScheduleNotice.offline }
        raw.links[.job(profile: profile, jobID: jobID)] = try await stay(
            await links.setLink(profile: profile, jobID: jobID, changes: changes))
    }

    // MARK: 켜고 끄기

    /// 켜기는 플러그인이 다음 차례를 정한다. 답이 유실돼도 쓰기를 반복하지 않고 Hermes 목록으로 확인한다.
    func changeActivation(_ profile: String, _ jobID: String, on: Bool) async throws -> ScheduleJob {
        try await confirmed(profile, jobID, { $0.enabled == on }) { service in
            if !on { return try await service.pause(profile: profile, jobID: jobID) }
            guard let links else { throw ScheduleNotice.offline }
            do {
                _ = try await stay(await links.resume(profile: profile, jobID: jobID))
            } catch let error as HejoError where error.isUnsupportedByServer {
                // 0.8.19 플러그인에는 이 경로가 없다. 그 판의 앱처럼 Hermes에서 바로 켠다.
                return try await service.resume(profile: profile, jobID: jobID)
            }
            guard let job = try await reread(profile).first(where: { $0.id == jobID }), job.enabled else {
                throw ScheduleNotice("예약이 켜졌는지 확인하지 못했어요. 예약 목록을 확인해 주세요.")
            }
            return job
        }
    }

    func setOn(_ id: ScheduleID, _ on: Bool) {
        if case .artifact = id { return on ? () : turnOffDaily(id) }
        guard let entry = entry(id), entry.isEditable, let job = entry.job, job.enabled != on, !isBusy(id) else { return }
        guard !entry.isFinished else { return fail(id, ScheduleNotice("이미 끝난 예약이에요. ‘다시 예약’에서 시각을 정해 주세요.")) }
        change(id, turning: on) { [self] in
            let changed = try await changeActivation(job.profile, job.id, on: on)
            adopt(changed)
            if on, entry.link?.pauseNote != nil {
                // 메모를 지우지 못해도 켜진 것은 그대로다. 옛 메모는 멈춘 시각이 달라 보이지 않는다.
                try? await putLink(job.profile, job.id, .init(name: job.name, pauseNote: .some(nil), pausedAt: .some(nil)))
            }
            let next = changed.nextRunAt.map { " 다음 실행은 \(text.full($0))이에요." } ?? ""
            say(on ? "‘\(job.name)’ 예약을 다시 켰어요.\(next)" : "‘\(job.name)’ 예약을 멈췄어요.")
        }
    }

    func setPauseNote(_ id: ScheduleID, _ note: String) {
        guard let entry = entry(id), entry.isEditable, let job = entry.job, !job.enabled else { return }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let at = (job.pausedAt ?? now()).formatted(.iso8601)
        change(id) { [self] in
            try await putLink(job.profile, job.id, .init(
                name: job.name, pauseNote: .some(note.isEmpty ? nil : note), pausedAt: .some(note.isEmpty ? nil : at)))
        }
    }

    func turnOffDaily(_ id: ScheduleID) {
        guard case .artifact(let artifact) = id, let name = entry(id)?.name else { return }
        change(id) { [self] in
            try await stay(await host.turnOffDaily(artifact))
            raw.artifacts.removeAll { $0.id == artifact }
            if state.selected == id { state.selected = nil }
            say("‘\(name)’ 매일 새로 만들기를 껐어요.")
        }
    }

    // MARK: 지금 실행

    func run(_ id: ScheduleID) {
        guard let entry = entry(id), entry.isEditable, let job = entry.job, job.live == nil, raw.launches[id] == nil, !isBusy(id)
        else { return }
        // Hermes는 끝난 예약을 실행하지 않는다.
        if entry.isFinished { return onceMore(id) }
        guard service != nil else { return fail(id, ScheduleNotice.offline) }
        if job.enabled { return launch(id) }
        ask(.runPaused(id, name: job.name)) { [weak self] in self?.launch(id) }
    }

    /// 요청의 답은 실행이 끝나야 올 수도 있다. 시작과 끝은 목록의 실행으로 판정한다.
    private func launch(_ id: ScheduleID) {
        guard case .job(let profile, let jobID) = id, let entry = entry(id), entry.isEditable,
              let job = entry.job, job.live == nil, raw.launches[id] == nil else { return }
        guard let service else { return fail(id, ScheduleNotice.offline) }
        raw.launches[id] = ScheduleLaunch(before: Self.stamp(job))
        raw.detailError = nil
        render()
        work { [self] in
            var checks = 3, failure: String?
            do {
                try await stay(await service.trigger(profile: profile, jobID: jobID))
            } catch is CancellationError {
                return
            } catch where ScheduleErrorText.isRefusal(error) {
                raw.launches[id] = nil
                fail(id, error)
                return refresh()
            } catch HejoError.connectionFailed {
                // 시간이 넘은 것은 실패가 아니다.
            } catch {
                checks = 1
                failure = ScheduleErrorText.korean(error)
            }
            raw.launches[id]?.checksLeft = checks
            raw.launches[id]?.failure = failure
            refresh()
        }
        refresh()
    }

    /// 새로 읽은 목록으로 `지금 실행`과 `멈추기`의 결과를 정한다.
    func settleRuns() {
        let inFlight: Set<String?> = ["claimed", "running"]
        for (id, launch) in raw.launches {
            guard case .job(let profile, let jobID) = id, !raw.unreadable.contains(profile) else { continue }
            guard let job = raw.jobs[profile]?.first(where: { $0.id == jobID }) else {
                raw.launches[id] = nil
                continue
            }
            if job.live != nil {
                raw.launches[id]?.seen = true
            } else if launch.seen || Self.stamp(job) != launch.before, !inFlight.contains(job.latest?.status) {
                raw.launches[id] = nil
                if let result = ended(job) { say(result) }
            } else if let left = launch.checksLeft {
                raw.launches[id]?.checksLeft = left - 1
                if left <= 1 {
                    raw.launches[id] = nil
                    fail(id, ScheduleNotice(launch.failure ?? "실행이 시작됐는지 확인하지 못했어요. 잠시 뒤에 최근 실행을 확인해 주세요."))
                }
            }
        }
        for (id, runID) in raw.stopping {
            guard case .job(let profile, let jobID) = id, !raw.unreadable.contains(profile) else { continue }
            let job = raw.jobs[profile]?.first { $0.id == jobID }
            if job?.live?.id == runID || job?.latest?.id == runID && inFlight.contains(job?.latest?.status) { continue }
            raw.stopping[id] = nil
            if job?.latest?.id == runID, job?.latest?.status == "cancelled" {
                say(job?.timing.kind == .once ? "실행을 멈췄어요." : "실행을 멈췄어요. 다음 예약은 그대로예요.")
            } else {
                say("멈추기 전에 실행이 끝났어요.")
            }
        }
    }

    private func ended(_ job: ScheduleJob) -> String? {
        switch ScheduleStatus.of(job, link: raw.links[ScheduleID(job)], needsAnswer: false, now: now()).last {
        case .stopped: nil
        case .failed: "‘\(job.name)’ 실행이 실패했어요."
        case .undelivered: "‘\(job.name)’ 실행은 끝났지만 결과를 보내지 못했어요."
        default: "‘\(job.name)’ 실행을 마쳤어요."
        }
    }

    // MARK: 중지

    /// 중지는 요청이다. 같은 실행이 `cancelled`로 끝난 것을 목록에서 봐야 멈춘 것이다.
    func stop(_ id: ScheduleID, reason: String) {
        guard case .job(let profile, let jobID) = id, let entry = entry(id), entry.isEditable,
              let live = entry.job?.live, raw.stopping[id] == nil else { return }
        guard let service else { return fail(id, ScheduleNotice.offline) }
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines), links = links
        raw.stopping[id] = live.id
        raw.detailError = nil
        render()
        work { [self] in
            do {
                var runID: String? = live.id, found: Bool
                if reason.isEmpty {
                    let reply = try await stay(await service.cancel(profile: profile, jobID: jobID))
                    (found, runID) = (reply.cancelled, reply.executionID ?? runID)
                } else {
                    guard let links else { throw ScheduleNotice.offline }
                    found = try await stay(await links.cancel(profile: profile, jobID: jobID, reason: reason))
                }
                if state.selected == id, raw.pane == .stop { raw.pane = nil }
                raw.stopping[id] = found && raw.stopping[id] != nil ? runID : nil
                if !found { say("지금은 실행 중이 아니에요.") }
            } catch is CancellationError {
                return
            } catch {
                raw.stopping[id] = nil
                fail(id, error)
            }
            render()
            refresh()
        }
    }

    // MARK: 한 번 더 실행

    func runWith(_ id: ScheduleID, _ extra: String) {
        let extra = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !extra.isEmpty else { return fail(id, ScheduleNotice("덧붙일 말을 적어 주세요.")) }
        copy(id, at: now().addingTimeInterval(30), adding: extra, done: "1분 안에 시작해요.")
    }

    func runAt(_ id: ScheduleID, _ date: Date) {
        guard let entry = entry(id) else { return }
        guard date > now() else { return fail(id, ScheduleNotice("지금보다 뒤의 시각을 골라 주세요.")) }
        if entry.isFinished, entry.job?.timing.kind == .once {
            revive(id, at: date, done: "\(text.full(date))에 실행해요.")
        } else {
            copy(id, at: date, done: "\(text.full(date))에 한 번 더 실행해요. 원래 일정은 그대로예요.")
        }
    }

    func onceMore(_ id: ScheduleID) {
        guard let entry = entry(id), entry.isFinished, entry.job?.timing.kind == .once else { return }
        revive(id, at: now().addingTimeInterval(30), done: "1분 안에 시작해요.")
    }

    /// 같은 설정의 한 번짜리 예약을 하나 만든다. 만들다 실패하면 다시 눌렀을 때 같은 예약으로 이어 간다.
    private func copy(_ id: ScheduleID, at date: Date, adding extra: String? = nil, done: String) {
        guard let entry = entry(id), entry.isEditable, let job = entry.job else { return }
        let making = raw.copies[id] ?? ScheduleMaking()
        let draft = ScheduleFields.draft(of: job, link: entry.link)
        change(id) { [self] in
            if let problem = choiceRefusal(draft, making) { throw ScheduleNotice(problem) }
            raw.copies[id] = making
            _ = try await build(
                making, profile: job.profile, fields: ScheduleFields.copy(of: job, at: date, adding: extra, zone: calendar.timeZone),
                destination: draft.destination, choiceOnly: draft.choiceOnly, paused: false)
            raw.copies[id] = nil
            finishPane(id, done)
        }
    }

    /// 끝난 한 번짜리를 새 시각으로 되살린다. 멈춘 채 시각이 지난 것은 끝난 것이 아니라서 일정을 고쳐 켠다.
    private func revive(_ id: ScheduleID, at date: Date, done: String) {
        guard let entry = entry(id), entry.isEditable, let job = entry.job else { return }
        change(id) { [self] in
            if job.state == "completed" || job.state == "error" {
                guard let links else { throw ScheduleNotice.offline }
                do {
                    _ = try await stay(await links.rearm(profile: job.profile, jobID: job.id, at: date))
                } catch where !(error is CancellationError || ScheduleErrorText.isRefusal(error)) {
                    let found = try? await reread(job.profile).first { $0.id == job.id }
                    guard let next = found?.nextRunAt, found?.enabled == true, abs(next.timeIntervalSince(date)) < 60 else { throw error }
                }
            } else {
                let schedule = ScheduleFields.copy(of: job, at: date, zone: calendar.timeZone)[.schedule]
                var changed = try await stay(await online().update(
                    profile: job.profile, jobID: job.id, changes: [.schedule: schedule ?? .null, .graceMinutes: .null]))
                if !changed.enabled {
                    changed = try await changeActivation(job.profile, job.id, on: true)
                }
                adopt(changed)
            }
            finishPane(id, done)
        }
    }

    private func finishPane(_ id: ScheduleID, _ done: String) {
        if state.selected == id { raw.pane = nil }
        say(done)
    }

    // MARK: 넘어가기

    /// 그 실행 하나만 확인할 일에서 뺀다. 다음 실패는 다시 나온다.
    func skip(_ id: ScheduleID) {
        guard let entry = entry(id), entry.isEditable, let job = entry.job, let run = entry.status.executionID else { return }
        change(id) { [self] in
            try await putLink(job.profile, job.id, .init(name: job.name, seenExecutionID: .some(run)))
        }
    }

    // MARK: 지우기

    /// 7초 동안 숨겼다가 지운다. 그 사이 되돌리거나 앱이 꺼지거나 연결이 끊기면 지우지 않는다.
    func remove(_ id: ScheduleID) {
        guard let entry = entry(id), entry.isEditable, !isBusy(id) else { return }
        guard service != nil else { return fail(id, ScheduleNotice.offline) }
        if let waiting = raw.removal { work { [self] in await erase(waiting) } }
        let removal = ScheduleRemoval(id: id, name: entry.name, selected: state.selected)
        if state.selected == id {
            state.selected = neighbor(of: id)
            raw.pane = nil
            raw.detailError = nil
        }
        raw.laterToast = nil
        raw.removal = removal
        state.toast = ScheduleToast("‘\(entry.name)’ 예약을 지웠어요.", undo: true)
        render()
        readSelected()
        work { [self] in
            try? await sleep(.seconds(7))
            guard !Task.isCancelled, raw.removal?.token == removal.token else { return }
            await erase(removal)
        }
    }

    private func neighbor(of id: ScheduleID) -> ScheduleID? {
        let rows = state.list.sections.flatMap(\.rows).map(\.id)
        guard let index = rows.firstIndex(of: id) else { return nil }
        return index + 1 < rows.count ? rows[index + 1] : index > 0 ? rows[index - 1] : nil
    }

    func undoRemoval() {
        guard let removal = raw.removal else { return }
        endRemoval()
        if removal.selected == removal.id { return select(removal.id) }
        render()
    }

    /// 되돌리기를 거두고 밀린 알림을 보인다.
    func endRemoval() {
        raw.removal = nil
        state.toast = raw.laterToast.map { ScheduleToast($0) }
        raw.laterToast = nil
    }

    private func erase(_ removal: ScheduleRemoval) async {
        guard case .job(let profile, let jobID) = removal.id else { return }
        raw.erasing.insert(removal.id)
        if raw.removal?.token == removal.token { endRemoval() }
        render()
        do {
            try await delete(profile, jobID)
        } catch is CancellationError {
            return
        } catch {
            say("‘\(removal.name)’ 예약을 지우지 못했어요. \(ScheduleErrorText.korean(error))")
        }
        raw.erasing.remove(removal.id)
        render()
        refresh()
    }

    /// Hermes는 직원을 힌트로만 써서, 지우기 직전에 그 직원의 예약인지 목록으로 확인한다. 이미 없으면 지운 것이다.
    func delete(_ profile: String, _ jobID: String) async throws {
        guard try await reread(profile).contains(where: { $0.id == jobID }) else { return }
        do {
            try await stay(await online().delete(profile: profile, jobID: jobID))
        } catch ScheduleError.jobGone {
        } catch where !(error is CancellationError || error is ScheduleNotice || ScheduleErrorText.isRefusal(error)) {
            guard let jobs = try? await reread(profile), !jobs.contains(where: { $0.id == jobID }) else { throw error }
        }
        raw.jobs[profile]?.removeAll { $0.id == jobID }
        raw.links[.job(profile: profile, jobID: jobID)] = nil
    }
}

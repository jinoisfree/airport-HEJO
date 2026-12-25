// 점검: 실행기의 신호, 밀린 예약, 예약 검사, 문제 기록, 최근 실행.
import Foundation
import HejoCore

extension ScheduleModel {
    // MARK: 화면 값

    func renderCheck(_ entries: [ScheduleEntry]) {
        guard state.tab == .check else { return }
        state.check.runner = runner(entries)
        state.check.overdue = entries.count(where: isOverdue)
        state.check.findings = entries.filter(\.isEditable).flatMap(findings)
        state.check.incidents = incidentRows()
        state.check.moving = raw.moving
        state.check.unreadable = raw.staff.filter { raw.unreadable.contains($0.profile) || raw.incidentsUnreadable.contains($0.profile) }.map(\.name)
        renderRecent(entries)
    }

    /// 가장 오래된 신호로 본다. 끊긴 동안의 옛 신호로는 판단하지 않는다.
    private func runner(_ entries: [ScheduleEntry]) -> ScheduleCheckState.Runner {
        guard state.isOnline, let age = entries.compactMap({ $0.job?.enabled == true ? $0.job?.heartbeatAge : nil }).max() else { return .unknown }
        return age > ScheduleStatus.heartbeatLimit ? .stalled(seconds: Int(age)) : .alive(seconds: Int(age))
    }

    /// 제시간에 돌지 못했거나 정한 시각이 15분 넘게 지났다.
    private func isOverdue(_ entry: ScheduleEntry) -> Bool {
        guard let job = entry.job, job.enabled, entry.isEditable, !entry.isRunning, !entry.isFinished, raw.launches[entry.id] == nil
        else { return false }
        if entry.status.problem != nil, entry.status.last == .missed { return true }
        return entry.next.map { $0.addingTimeInterval(15 * 60) < now() } ?? false
    }

    private func findings(_ entry: ScheduleEntry) -> [ScheduleFinding] {
        guard let job = entry.job, job.enabled, !entry.isFinished else { return [] }
        var findings: [ScheduleFinding] = []
        func add(_ key: String, _ text: String, _ fix: ScheduleEditorState.Tab?) {
            findings.append(.init(id: "\(entry.id.token).\(key)", job: entry.id, name: entry.name, text: text, fix: fix))
        }
        if entry.link?.destination == .lost { add("topic", "결과를 받을 대화가 없어졌어요", .basic) }
        for place in places(entry) where place.warning != nil {
            add("place.\(place.id)", "\(place.title) 받을 곳을 아직 정하지 않았어요", .results)
        }
        if entry.status.condition == .broken {
            add("rule", "일정이 잘못돼서 실행하지 못해요", .basic)
        } else if job.nextRunAt == nil, !entry.isRunning {
            add("rule", "다음 실행 시각이 정해지지 않았어요", .basic)
        } else if let problem = entry.status.problem, entry.status.last != .needsAnswer {
            add("last", problem, entry.status.last == .undelivered ? .results : nil)
        }
        if job.noAgent, job.script?.isEmpty != false { add("script", "실행할 스크립트가 없어요", .materials) }
        if job.graceMinutes != nil, job.timing.kind != .cron { add("grace", "늦어도 되는 시간은 시각이 정해진 예약에만 쓸 수 있어요", .rules) }
        if job.contextFrom.contains(where: { $0 != "self" && jobName($0, profile: job.profile) == nil }) {
            add("context", "참고하던 예약이 지워졌어요", .materials)
        }
        return findings
    }

    // MARK: 최근 실행

    private func renderRecent(_ entries: [ScheduleEntry]) {
        let runs = entries.flatMap { entry in
            runItems(entry).map {
                ScheduleRecentRun(id: "\(entry.id.token)@\($0.id)", job: entry.id, runID: $0.id, name: entry.name, at: $0.at, mark: $0.mark,
                                  duration: $0.duration)
            }
        }
        .filter { !state.check.onlyProblems || $0.mark.isProblem }
        .sorted { ($1.at, $0.id) < ($0.at, $1.id) }
        state.check.recent = Array(runs.prefix(raw.recentShown))
        state.check.canLoadMore = runs.count > raw.recentShown
        let phases = entries.compactMap { raw.logs[$0.id]?.phase }
        if phases.contains(.ready) || phases.isEmpty {
            state.check.recentPhase = .ready
        } else {
            state.check.recentPhase = phases.contains(.loading) ? .loading : phases[0]
        }
    }

    // MARK: 문제 기록

    func loadIncidents() {
        work { [self] in await readIncidents() }
    }

    private func readIncidents() async {
        guard let links else { return }
        let scope = scope
        if raw.incidents.isEmpty { state.check.incidentsPhase = .loading }
        let replies = await Self.each(raw.staff.map(\.profile)) { try await links.incidents(profile: $0) }
        guard scope == self.scope else { return }
        raw.incidentsUnreadable = []
        var failure: (any Error)?
        for (profile, reply) in replies {
            switch reply {
            case .success(let list): raw.incidents[profile] = list
            case .failure(let error):
                raw.incidentsUnreadable.insert(profile)
                failure = error
            }
        }
        if let failure, raw.incidentsUnreadable.count == replies.count {
            // 모두 읽지 못했으면 직원 이름을 늘어놓지 않고 까닭 하나만 보인다.
            raw.incidentsUnreadable = []
            state.check.incidentsPhase = .failed(ScheduleErrorText.korean(failure))
        } else {
            state.check.incidentsPhase = .ready
        }
        render()
    }

    /// 아직 확인하지 않은 것부터, 같으면 새것부터.
    private func incidentRows() -> [ScheduleIncidentRow] {
        raw.staff.flatMap { staff in
            (raw.incidents[staff.profile] ?? []).map { incident in
                let id = "\(staff.profile).\(incident.id)"
                return ScheduleIncidentRow(
                    id: id, profile: staff.profile, incidentID: incident.id,
                    name: incident.jobID.flatMap { jobName($0, profile: staff.profile) } ?? "지운 예약",
                    kind: Self.kinds[incident.failureType ?? ""] ?? "실패", detail: incident.error.flatMap(Self.detail),
                    lastSeen: incident.lastSeenAt.flatMap(Timestamp.date), state: Self.states[incident.state] ?? .open,
                    busy: raw.acknowledging.contains(id))
            }
        }
        .sorted { ($0.state == .closed ? 1 : 0, $1.lastSeen ?? .distantPast) < ($1.state == .closed ? 1 : 0, $0.lastSeen ?? .distantPast) }
    }

    /// 원문에는 서버의 경로가 섞일 수 있어, 실행 기록과 같은 쉬운 말로 바꾼다.
    private static func detail(_ error: String) -> String? {
        ScheduleStatus.text(of: ScheduleRun(id: "", source: "cron_output", title: "FAILED · \(error)"))
    }

    private static let kinds = [
        "rate_limit": "사용량", "timeout": "시간 초과", "auth": "로그인", "delivery": "보내기", "delivery_failed": "보내기", "config": "설정",
        "script": "스크립트", "agent": "직원",
    ]
    private static let states: [String: ScheduleIncidentRow.State] = [
        "detected": .open, "alerted": .alerted, "resolved": .resolved, "closed": .closed,
    ]

    func acknowledge(_ id: String) {
        guard let row = incidentRows().first(where: { $0.id == id }), row.state != .closed, !row.busy else { return }
        guard let links else { return say(ScheduleNotice.offline.text) }
        raw.acknowledging.insert(id)
        render()
        work { [self] in
            do {
                try await stay(await links.acknowledge(profile: row.profile, incidentID: row.incidentID))
                if let index = raw.incidents[row.profile]?.firstIndex(where: { $0.id == row.incidentID }) {
                    raw.incidents[row.profile]?[index].state = "closed"
                }
                say("확인했어요. 같은 문제는 다시 알리지 않아요.")
            } catch is CancellationError {
                return
            } catch {
                say(ScheduleErrorText.korean(error))
            }
            raw.acknowledging.remove(id)
            render()
        }
    }

    // MARK: 하는 일

    /// 밀린 예약을 하나씩 차례로 실행한다. 답이 늦는 것은 실패가 아니다.
    func runOverdue() {
        guard !state.check.runningOverdue else { return }
        guard service != nil else { return say(ScheduleNotice.offline.text) }
        let waiting = state.staff.flatMap { raw.jobs[$0.profile] ?? [] }.map { ScheduleID($0) }.filter { entry($0).map(isOverdue) == true }
        guard !waiting.isEmpty else { return }
        state.check.runningOverdue = true
        let scope = scope
        work { [self] in
            var asked = 0, refused = 0
            for id in waiting {
                // 앞의 것을 기다리는 동안 이미 돌았거나 멈춘 예약은 건너뛴다.
                guard case .job(let profile, let jobID) = id, let entry = entry(id), isOverdue(entry), !isBusy(id) else { continue }
                raw.busy.insert(id)
                render()
                do {
                    try await stay(await online().trigger(profile: profile, jobID: jobID))
                    asked += 1
                } catch {
                    guard scope == self.scope else { return }
                    if error is ScheduleNotice || ScheduleErrorText.isRefusal(error) { refused += 1 } else { asked += 1 }
                }
                raw.busy.remove(id)
                refresh()
            }
            state.check.runningOverdue = false
            render()
            say("밀린 예약 \(asked)개에 실행을 요청했어요." + (refused > 0 ? " \(refused)개는 하지 못했어요." : ""))
        }
    }

    func recheck() {
        guard !state.check.checking else { return }
        guard service != nil else { return say(ScheduleNotice.offline.text) }
        state.check.checking = true
        let scope = scope
        work { [self] in
            await load()
            await readTargets(raw.staff.map(\.profile))
            await readIncidents()
            guard scope == self.scope else { return }
            state.check.checking = false
            render()
            let count = state.check.findings.count
            say(count == 0 ? state.check.noFindingsText + "." : "고칠 것이 \(count)개 있어요.")
        }
    }
}

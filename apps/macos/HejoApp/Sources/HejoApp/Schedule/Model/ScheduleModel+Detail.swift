// 상세의 화면 값(받을 곳, 설정, 최근 실행, 단추)과 상세 안의 작은 창, 메모장.
import Foundation
import HejoCore

extension ScheduleModel {
    func detail(_ entry: ScheduleEntry) -> ScheduleDetailState {
        let log = raw.logs[entry.id], items = runItems(entry)
        var detail = ScheduleDetailState(
            id: entry.id, name: entry.name, staff: entry.staff, source: entry.source, condition: entry.status.condition,
            caption: caption(entry), next: entry.next, alert: alert(entry),
            ask: entry.source == .signal ? "예약을 바꾸거나 멈추려면 헤드에게 요청하세요." : entry.job?.prompt ?? "이 아티팩트의 새 판을 만들어요.",
            when: when(entry), weekdays: ScheduleRule.weekdays(entry.rule))
        detail.places = places(entry)
        detail.facts = entry.source == .signal ? [] : entry.job.map(facts) ?? []
        detail.pauseNote = entry.source == .signal ? "" : pauseNote(entry)
        // 다시 읽는 동안에도 읽은 기록은 그대로 보인다.
        detail.runsPhase = items.isEmpty ? log?.phase ?? .idle : .ready
        detail.runs = Array(items.prefix(raw.runsShown))
        detail.canLoadMoreRuns = items.count > raw.runsShown || log.map { $0.limit < 100 && $0.runs.count >= $0.limit } == true
        detail.openRun = raw.openRun
        detail.primary = primary(entry)
        detail.secondary = secondary(entry)
        detail.menu = menu(entry)
        detail.pane = entry.isEditable ? raw.pane : nil
        detail.busy = isBusy(entry.id)
        detail.error = raw.detailError
        return detail
    }

    func when(_ entry: ScheduleEntry) -> String {
        if entry.source == .artifact, entry.rule.kind == nil { return "일정 확인 중" }
        return ScheduleRule.words(entry.rule, local: calendar.timeZone)
    }

    private func caption(_ entry: ScheduleEntry) -> String {
        switch entry.source {
        case .user: place(entry)
        case .agent: "직원이 스스로 만든 예약"
        case .artifact: "아티팩트 갱신"
        case .signal: "보기 전용"
        case .hejoInternal: "HEJO 내부용"
        }
    }

    private func alert(_ entry: ScheduleEntry) -> ScheduleDetailState.Alert? {
        let status = entry.status
        guard let problem = status.problem else { return nil }
        // 실행 번호가 없는 문제는 마지막 실행의 결과가 아니라 일정이나 실행기, 결과 가져오기의 문제다.
        guard status.executionID != nil || status.last?.isProblem == true, status.condition != .broken, let mark = status.last else {
            let mark: ScheduleMark = status.condition == .broken ? .failed : entry.job?.lastFireError != nil ? .missed : .undelivered
            return .init(mark: mark, at: nil, detail: problem, canSkip: false)
        }
        return .init(mark: mark, at: status.lastAt, detail: problem, canSkip: entry.isEditable && status.executionID != nil && mark != .needsAnswer)
    }

    // MARK: 단추

    private func primary(_ entry: ScheduleEntry) -> ScheduleDetailState.Primary {
        guard let job = entry.job else { return .openArtifact }
        if !entry.isEditable { return .none }
        if let live = job.live { return raw.stopping[entry.id] == live.id ? .stopping : .stop }
        if raw.launches[entry.id] != nil { return .starting }
        if entry.status.last == .needsAnswer { return .answer }
        if entry.isFinished { return job.timing.kind == .once ? .onceMore : .none }
        return entry.status.problem == nil || entry.status.condition == .broken ? .run : .rerun
    }

    private func secondary(_ entry: ScheduleEntry) -> ScheduleDetailState.Secondary {
        switch entry.source {
        case .artifact: .turnOffDaily
        case .hejoInternal, .signal: .none
        case .user, .agent: entry.isFinished ? .reschedule : .edit
        }
    }

    private func menu(_ entry: ScheduleEntry) -> [ScheduleDetailState.MenuItem] {
        guard let job = entry.job, entry.isEditable else { return [] }
        return ScheduleDetailState.MenuItem.allCases.filter { item in
            switch item {
            case .runWith: !entry.isRunning && !job.noAgent
            case .notes, .at, .delete: true
            case .pause: job.enabled && !entry.isFinished
            case .resume: !job.enabled && !entry.isFinished
            }
        }
    }

    /// 이번 멈춤에 적은 이유. 앞서 멈췄을 때의 메모와 HEJO가 쓰는 표시는 보이지 않는다.
    private func pauseNote(_ entry: ScheduleEntry) -> String {
        guard let job = entry.job, !job.enabled else { return "" }
        if let note = entry.link?.pauseNote {
            let written = entry.link?.pausedAt.flatMap(Timestamp.date)
            if written == nil || job.pausedAt == nil || written! >= job.pausedAt!.addingTimeInterval(-5) { return note }
        }
        return job.pausedReason.flatMap { $0.hasPrefix("HEJO ") ? nil : $0 } ?? ""
    }

    // MARK: 받을 곳

    func places(_ entry: ScheduleEntry) -> [SchedulePlace] {
        if entry.source == .signal { return [.init(id: "signal", kind: .local, title: "헤드에게 확인하세요.")] }
        guard let job = entry.job else { return [.init(id: "artifact", kind: .artifact, title: "아티팩트 새 판으로 저장")] }
        var places: [SchedulePlace] = []
        if entry.link?.destination == .topic, let topic = entry.link?.topicID {
            places.append(.init(id: "topic", kind: .topic(topic), title: topicTitle(topic)))
        } else if entry.link?.destination == .lost {
            places.append(.init(id: "topic", kind: .lost, title: "받을 대화가 없어졌어요"))
        }
        for target in ScheduleFields.targets(job.deliver) where !places.contains(where: { $0.id == target }) {
            let missing = raw.targets[job.profile]?.first { $0.id == target }?.ready == false
            places.append(.init(id: target, kind: .messenger, title: targetName(target, profile: job.profile),
                                warning: missing ? "받을 곳을 아직 정하지 않았어요" : nil))
        }
        return places.isEmpty ? [.init(id: "local", kind: .local, title: "저장만 해요. 아래 최근 실행에서 볼 수 있어요.")] : places
    }

    /// 목록과 안내판에 쓰는 짧은 이름.
    func place(_ entry: ScheduleEntry) -> String {
        if entry.source == .signal { return "헤드에게 요청" }
        let places = places(entry)
        let first = switch places[0].kind {
        case .artifact: "아티팩트"
        case .local: "저장만"
        case .topic, .lost, .messenger: places[0].title
        }
        return places.count > 1 ? "\(first) 외 \(places.count - 1)곳" : first
    }

    /// `HJ029 공부`. 관제실은 이름만 쓴다.
    func topicTitle(_ id: String) -> String {
        guard let topic = raw.topics.first(where: { $0.id == id }) ?? raw.otherTopics[id].flatMap(\.self) else { return "HEJO 대화" }
        return topic.isHead ? "관제실" : "\(topic.flightCode) \(topic.projectName)"
    }

    private func targetName(_ id: String, profile: String) -> String {
        ScheduleWords.place(id, targets: raw.targets[profile] ?? [], staff: raw.staff)
    }

    // MARK: 설정

    /// 기본값과 다른 설정만.
    private func facts(_ job: ScheduleJob) -> [ScheduleFact] {
        var facts: [ScheduleFact] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.isEmpty { facts.append(.init(label: label, value: value)) }
        }
        add("실패 알림", job.failureDeliver.flatMap { place in
            place.isEmpty ? nil : place == "local" ? "보내지 않음"
                : ScheduleFields.targets(place).map { targetName($0, profile: job.profile) }.joined(separator: ", ")
        })
        add("머리말", job.wrapResponse.map { $0 ? "붙임" : "빼고 답만" })
        add("답장", job.attachToSession ? "답장하면 이어서 대화해요" : nil)
        add("스킬", job.skills.joined(separator: ", "))
        add("지난 결과", job.contextFrom.contains("self") ? "기억하고 이어서 해요" : nil)
        add("참고 예약", job.contextFrom.filter { $0 != "self" }.map { jobName($0, profile: job.profile) ?? "지운 예약" }.joined(separator: ", "))
        add("바뀔 때만", [job.monitorURL, job.monitorScript].compactMap(\.self).first { !$0.isEmpty })
        add("스크립트", job.script.map { $0.isEmpty ? "" : $0 + (job.noAgent ? " (AI 없이)" : "") })
        add("파이썬", job.interpreter)
        add("작업 폴더", job.workdir)
        add("모델 제공자", job.provider)
        add("모델", job.model)
        add("모델 주소", job.baseURL)
        add("생각 깊이", job.reasoningEffort.map { ScheduleDraft.Effort(rawValue: $0).map(ScheduleWords.effort) ?? $0 })
        add("도구", job.enabledToolsets.map { $0.isEmpty ? "쓰지 않음" : $0.map(ScheduleWords.tool).joined(separator: ", ") })
        add("놓쳤을 때", job.catchUp.map { $0 ? "켜지면 한 번 실행" : "건너뜀" })
        add("늦은 실행", job.graceMinutes.map { "\($0)분까지" })
        if job.timing.kind != .once { add("횟수", job.repeatTimes.map { "\($0)번 중 \(job.repeatCompleted)번 실행" }) }
        return facts
    }

    func jobName(_ id: String, profile: String) -> String? { raw.jobs[profile]?.first { $0.id == id }?.name }

    // MARK: 최근 실행

    func runItems(_ entry: ScheduleEntry) -> [ScheduleRunRow] { runRecords(entry).map(\.row) }

    /// 새것부터. 도는 실행이 기록에 아직 없으면 맨 위에 더한다(`run`이 없다).
    private func runRecords(_ entry: ScheduleEntry) -> [(row: ScheduleRunRow, run: ScheduleRun?)] {
        guard entry.source != .signal, let job = entry.job else { return [] }
        let received = entry.link?.destination == .topic
        var rows: [(row: ScheduleRunRow, run: ScheduleRun?)] = [], seen: Set<String> = []
        if let live = job.live, let at = live.startedAt ?? live.claimedAt,
           raw.logs[entry.id]?.runs.contains(where: { $0.executionID == live.id }) != true {
            rows.append((.init(id: live.id, at: at, mark: .running), nil))
            seen.insert(live.id)
        }
        for run in raw.logs[entry.id]?.runs ?? [] {
            guard let at = run.startedAt ?? run.endedAt else { continue }
            var id = run.executionID ?? (run.source == "cron_output" ? "output@\(Int(at.timeIntervalSince1970))" : run.id)
            while !seen.insert(id).inserted { id += "+" }
            var mark = ScheduleStatus.mark(of: run), text = ScheduleStatus.text(of: run)
            // 대화로 받는 예약은 Hermes가 받을 곳을 몰라도 결과가 온다.
            if mark == .undelivered, received, run.deliveryOutcome == "not_configured" { (mark, text) = (.ok, nil) }
            // 마지막 실행의 까닭은 목록에 더 자세히 있다.
            if mark.isProblem, mark == entry.status.last, let problem = entry.status.problem, run.executionID != nil,
               run.executionID == entry.status.executionID { text = problem }
            rows.append((.init(
                id: id, at: at, mark: mark, duration: mark == .running ? nil : run.endedAt.map { max(0, $0.timeIntervalSince(at)) }, text: text,
                answer: answer(of: run, mark: mark, profile: job.profile),
                opensTopic: received && run.source == "cron" && (mark == .ok || mark == .failed)), run))
        }
        return rows
    }

    /// 직원 세션의 답은 따로 읽는다. 스크립트만 돌린 실행은 출력이 기록에 함께 온다.
    private func answer(of run: ScheduleRun, mark: ScheduleMark, profile: String) -> ScheduleRunRow.Answer? {
        if run.source == "cron" { return run.endReason == "cron_complete" ? raw.answers["\(profile)/\(run.id)"] ?? .unread : nil }
        guard mark == .ok || mark == .undelivered || mark == .sending, let output = run.preview, !output.isEmpty else { return nil }
        return .text(output)
    }

    func readAnswer(_ rowID: String) {
        guard let entry = state.selected.flatMap(entry), let profile = entry.job?.profile,
              let (row, run) = runRecords(entry).first(where: { $0.row.id == rowID }), let run, let answer = row.answer
        else { return }
        switch answer {
        case .loading, .text, .empty: return
        case .unread, .failed: break
        }
        let key = "\(profile)/\(run.id)"
        raw.answers[key] = .loading
        render()
        work { [self] in
            do {
                let text = try await stay(await online().answer(profile: profile, runID: run.id))
                raw.answers[key] = text.map(ScheduleRunRow.Answer.text) ?? .empty
            } catch is CancellationError {
                return
            } catch {
                raw.answers[key] = .failed(ScheduleErrorText.korean(error))
            }
            render()
        }
    }

    // MARK: 작은 창

    func openPane(_ item: ScheduleDetailState.MenuItem) {
        guard let id = state.selected, let entry = entry(id), entry.isEditable else { return }
        switch item {
        case .runWith: setPane(.runWith)
        case .notes:
            setPane(.notes(.init()))
            loadNotes()
        case .pause: setOn(id, false)
        case .resume: setOn(id, true)
        case .at: setPane(.at(revive: entry.isFinished && entry.job?.timing.kind == .once))
        case .delete: remove(id)
        }
    }

    func setPane(_ pane: SchedulePane?) {
        raw.pane = pane
        raw.detailError = nil
        render()
    }

    // MARK: 메모장

    private func editNotes(_ change: (inout ScheduleNotesState) -> Void) {
        guard case .notes(var notes)? = raw.pane else { return }
        change(&notes)
        raw.pane = .notes(notes)
        render()
    }

    func loadNotes() {
        guard case .notes? = raw.pane, case .job(let profile, let jobID)? = state.selected else { return }
        editNotes { $0.phase = .loading; $0.error = nil }
        noteWork(profile, jobID) { try await $0.notes(profile: profile, jobID: jobID) } failed: { notes, reason in
            notes.phase = .failed(reason)
        }
    }

    /// `value`가 `nil`이면 지운다.
    func writeNote(_ key: String, _ value: String?) {
        guard case .notes(let notes)? = raw.pane, notes.saving == nil, case .job(let profile, let jobID)? = state.selected,
              state.selected.flatMap(entry)?.isEditable == true else { return }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return editNotes { $0.error = "메모의 이름을 적어 주세요." } }
        editNotes { $0.saving = key; $0.error = nil }
        noteWork(profile, jobID) { try await $0.setNote(profile: profile, jobID: jobID, key: key, value: value) } failed: { notes, reason in
            notes.error = reason
        }
    }

    /// 다른 예약을 고르거나 창을 닫은 뒤에 온 답은 버린다.
    private func noteWork(
        _ profile: String, _ jobID: String, _ request: @escaping (any ScheduleLinkService) async throws -> [ScheduleNote],
        failed: @escaping (inout ScheduleNotesState, String) -> Void
    ) {
        work { [self] in
            let reply: Result<[ScheduleNote], any Error>
            do {
                guard let links else { throw ScheduleNotice.offline }
                reply = .success(try await stay(await request(links)))
            } catch is CancellationError {
                return
            } catch {
                reply = .failure(error)
            }
            guard state.selected == .job(profile: profile, jobID: jobID) else { return }
            editNotes { notes in
                notes.saving = nil
                switch reply {
                case .success(let list):
                    notes.notes = list
                    notes.phase = .ready
                case .failure(let error): failed(&notes, ScheduleErrorText.korean(error))
                }
            }
        }
    }
}

// 화면 값 만들기: 읽은 자료(`raw`)에서 목록, 안내판, 주간, 배지를 다시 만든다. 서버를 부르지 않는다.
import Foundation
import HejoCore

/// 예약 하나를 화면에 보일 때 필요한 것을 모은 값. 목록·안내판·주간·상세가 함께 쓴다.
struct ScheduleEntry {
    let id: ScheduleID
    let name: String
    let staff: ScheduleStaff
    let source: ScheduleSource
    /// 아티팩트의 `매일 새로 만들기`면 `nil`이다.
    let job: ScheduleJob?
    let link: ScheduleLink?
    let rule: ScheduleRuleDraft
    let status: ScheduleStatus
    /// 켜져 있고 끝나지 않은 예약의 다음 실행 시각.
    let next: Date?

    var isRunning: Bool { status.condition == .running }
    var isFinished: Bool { status.condition == .finished }
    /// 사용자가 고치고 지울 수 있는 예약인가.
    var isEditable: Bool { source == .user || source == .agent }
}

extension ScheduleModel {
    func render() {
        guard raw.loaded else {
            state.attentionCount = 0
            return
        }
        let now = now()
        let entries = entries()
        state.now = now
        state.staff = raw.staff
        state.staffCounts = Dictionary(grouping: entries, by: \.staff.profile).mapValues(\.count)
        state.attentionCount = entries.count { $0.status.problem != nil }
        let filtered = filter(entries)
        state.list = ScheduleListState(
            sections: sections(filtered), total: entries.count,
            filtered: !searchWords.isEmpty || state.staffFilter != nil)
        state.board = board(entries, now: now)
        if state.tab == .week { state.week.days = week(filtered, now: now) }
        state.detail = state.selected.flatMap { id in entries.first { $0.id == id } }.map(detail)
        renderCheck(entries)
    }

    // MARK: 예약 모으기

    private func entries() -> [ScheduleEntry] {
        let waiting = host.waitingAnswers()
        let artifacts = Dictionary(raw.artifacts.map { ($0.id, $0) }) { _, latest in latest }
        var matched: [String: ScheduleEntry] = [:], jobs: [ScheduleEntry] = []
        for staff in raw.staff {
            for job in raw.jobs[staff.profile] ?? [] {
                let item = entry(job, staff: staff, waiting: waiting)
                if item.link?.signal == .artifact, let id = item.link?.artifactID, artifacts[id]?.profile == staff.profile {
                    matched[id] = item
                } else {
                    jobs.append(item)
                }
            }
        }
        jobs += artifacts.values.map { entry($0, signal: matched[$0.id]) }
        return jobs.filter { $0.id != raw.removal?.id && !raw.erasing.contains($0.id) }
    }

    func entry(_ id: ScheduleID) -> ScheduleEntry? {
        entries().first { $0.id == id }
    }

    /// 연결 목록을 받지 못하거나 만들기 중인 때에도 공용 스크립트를 일반 편집기로 열지 않는다.
    func isSignal(_ job: ScheduleJob) -> Bool {
        raw.links[ScheduleID(job)]?.signal != nil || job.script?.split(separator: "/").last == "hejo-signal.py"
    }

    private func entry(_ job: ScheduleJob, staff: ScheduleStaff, waiting: Set<ScheduleHost.Answer>) -> ScheduleEntry {
        let id = ScheduleID(job), link = raw.links[id]
        let signal = isSignal(job)
        let topic = link?.destination == .topic ? link?.topicID : nil
        let needsAnswer = !signal && job.latest != nil && topic.map { waiting.contains(.init(topicID: $0, profile: job.profile)) } == true
        let status = ScheduleStatus.of(job, link: link, needsAnswer: needsAnswer, now: now())
        let stopped: [ScheduleCondition] = [.finished, .paused, .broken]
        return ScheduleEntry(
            id: id, name: signal ? (link?.name ?? "예약 신호") : job.name, staff: staff,
            source: signal ? .signal : job.name.hasPrefix("hejo-recall") ? .hejoInternal : job.hasOrigin ? .agent : .user,
            job: job, link: link, rule: ScheduleRule.draft(of: job), status: status,
            next: job.enabled && !stopped.contains(status.condition) ? job.nextRunAt : nil)
    }

    /// 신호로 넘어간 것은 실제 일정과 다음 시각이 같은 직원의 연결된 신호에 있다. 넘어가지 않은 것은 HEJO 실행기가 매일 아침 8시(서울)에
    /// 돌린다. 연결 정보나 그 직원의 예약을 읽지 못해 어느 쪽인지 모르면 비워 둔다.
    private func entry(_ artifact: Artifact, signal: ScheduleEntry?) -> ScheduleEntry {
        let known = raw.linksRead && !raw.links.values.contains { $0.artifactID == artifact.id }
        let daily = known ? ScheduleRuleDraft(kind: .daily, time: 8 * 60, timeZone: "Asia/Seoul") : ScheduleRuleDraft()
        return ScheduleEntry(
            id: .artifact(artifact.id), name: artifact.title,
            staff: raw.staff.first { $0.profile == artifact.profile } ?? ScheduleStaff(profile: artifact.profile, name: artifact.profile),
            source: .artifact, job: nil, link: signal?.link, rule: signal?.rule ?? daily,
            status: signal?.status ?? ScheduleStatus(condition: .scheduled, section: .upcoming),
            next: signal.map(\.next) ?? (known ? ScheduleOccurrences.next(daily, after: now(), count: 1)?.first : nil))
    }

    // MARK: 목록

    private var searchWords: String { Self.plain(state.query) }

    private static func plain(_ text: String) -> String { text.filter { !$0.isWhitespace }.lowercased() }

    private func filter(_ entries: [ScheduleEntry]) -> [ScheduleEntry] {
        let words = searchWords
        return entries.filter { entry in
            guard state.staffFilter == nil || entry.staff.profile == state.staffFilter else { return false }
            if words.isEmpty { return true }
            let texts = [entry.name, entry.job?.prompt ?? "", entry.staff.name, when(entry)] + places(entry).map(\.title)
            return texts.contains { Self.plain($0).contains(words) }
        }
    }

    private func sections(_ entries: [ScheduleEntry]) -> [ScheduleSection] {
        let kinds: [ScheduleSection.Kind] = [.attention, .upcoming, .paused, .finished]
        return kinds.compactMap { kind in
            let members = entries.filter { $0.status.section == kind }
            guard !members.isEmpty else { return nil }
            let sorted = switch kind {
            case .attention:
                members.sorted { (Self.urgency($0), $1.status.lastAt ?? .distantPast) < (Self.urgency($1), $0.status.lastAt ?? .distantPast) }
            case .upcoming:
                members.sorted { ($0.isRunning ? 0 : 1, $0.next ?? .distantFuture, $0.name) < ($1.isRunning ? 0 : 1, $1.next ?? .distantFuture, $1.name) }
            case .paused, .finished:
                members.sorted { ($1.status.lastAt ?? .distantPast, $0.name) < ($0.status.lastAt ?? .distantPast, $1.name) }
            }
            return ScheduleSection(kind: kind, rows: sorted.map(row))
        }
    }

    /// 내가 답해야 할 것부터.
    private static func urgency(_ entry: ScheduleEntry) -> Int {
        switch entry.status.last {
        case .needsAnswer: 0
        case .failed: 1
        case .undelivered: 2
        case .missed: 3
        default: 4
        }
    }

    private func row(_ entry: ScheduleEntry) -> ScheduleRow {
        let status = entry.status
        return ScheduleRow(
            id: entry.id, name: entry.name, staff: entry.staff, source: entry.source, condition: status.condition,
            last: status.last, lastAt: status.lastAt, next: entry.next, rhythm: ScheduleRule.rhythm(entry.rule),
            place: place(entry), problem: status.problem, quick: quick(entry),
            isOn: raw.turning[entry.id] ?? (entry.job?.enabled ?? true) && !entry.isFinished,
            canToggle: (entry.isEditable || entry.source == .artifact) && !entry.isFinished,
            busy: isBusy(entry.id) || raw.launches[entry.id] != nil)
    }

    private func quick(_ entry: ScheduleEntry) -> ScheduleRow.Quick? {
        guard entry.status.problem != nil, entry.isEditable else { return nil }
        if entry.status.last == .needsAnswer { return .answer }
        return entry.status.condition == .broken || entry.isFinished ? nil : .rerun
    }

    func isBusy(_ id: ScheduleID) -> Bool { raw.busy.contains(id) || raw.turning[id] != nil }

    // MARK: 오늘 안내판

    private func board(_ entries: [ScheduleEntry], now: Date) -> ScheduleBoardState {
        let start = calendar.startOfDay(for: now)
        let events = entries.flatMap { entry -> [ScheduleBoardState.Event] in
            let day = runs(entry, from: start, to: dayAfter(start), now: now)
            let repeats = day.count > 1 && ScheduleRule.repeatsWithinDay(entry.rule)
            return day.marks.enumerated().map { index, run in
                .init(id: "\(entry.id.token)@\(run.id)", job: entry.id, name: entry.name, at: run.at, mark: run.mark,
                      repeats: repeats, count: repeats && index == 0 ? day.count : nil)
            }
        }
        return ScheduleBoardState(headline: headline(entries, now: now), events: events.sorted { $0.at < $1.at })
    }

    /// 실행 중인 예약, 없으면 가장 먼저 실행할 예약.
    private func headline(_ entries: [ScheduleEntry], now: Date) -> ScheduleBoardState.Headline? {
        func line(_ entry: ScheduleEntry, _ at: Date, running: Bool) -> ScheduleBoardState.Headline {
            .init(id: entry.id, name: entry.name, staff: entry.staff, place: place(entry), at: at, running: running)
        }
        let live = entries.compactMap { entry in entry.job?.live.map { (entry, $0.startedAt ?? $0.claimedAt ?? now) } }
        if let (entry, at) = live.max(by: { $0.1 < $1.1 }) { return line(entry, at, running: true) }
        let coming = entries.compactMap { entry in entry.next.map { (entry, $0) } }
        return coming.min { ($0.1, $0.0.name) < ($1.1, $1.0.name) }.map { line($0.0, $0.1, running: false) }
    }

    // MARK: 주간

    /// 월요일부터 이레. 하루에 여러 번이면 한 묶음으로 보인다.
    private func week(_ entries: [ScheduleEntry], now: Date) -> [ScheduleWeekState.Day] {
        let today = calendar.startOfDay(for: now)
        let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
        return (0..<7).map { index in
            let date = calendar.date(byAdding: .day, value: index - sinceMonday + state.week.offset * 7, to: today) ?? today
            let items = entries.flatMap { entry -> [ScheduleWeekState.Item] in
                let day = runs(entry, from: date, to: dayAfter(date), now: now)
                func item(_ run: Mark, _ mark: ScheduleMark, count: Int? = nil) -> ScheduleWeekState.Item {
                    .init(id: "\(entry.id.token)@\(run.id)", job: entry.id, name: entry.name, at: run.at, mark: mark, count: count)
                }
                guard day.count > 1, ScheduleRule.repeatsWithinDay(entry.rule), let first = day.marks.first, let last = day.marks.last
                else { return day.marks.map { item($0, $0.mark) } }
                return [item(first, last.mark, count: day.count)]
            }
            return .init(date: date, isToday: date == today, items: items.sorted { ($0.at, $0.name) < ($1.at, $1.name) })
        }
    }

    // MARK: 하루의 실행

    private struct Mark {
        let id: String
        let at: Date
        let mark: ScheduleMark
    }

    private func dayAfter(_ date: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: date) ?? date }

    /// `from`부터 `to` 전까지의 지난 실행과 예정(이른 것부터). 읽은 기록보다 많이 돈 날은 일정으로 센 횟수를 준다.
    private func runs(_ entry: ScheduleEntry, from: Date, to: Date, now: Date) -> (marks: [Mark], count: Int) {
        var past = runItems(entry).filter { $0.at >= from && $0.at < to }.map { Mark(id: $0.id, at: $0.at, mark: $0.mark) }
        if past.isEmpty, raw.logs[entry.id]?.phase != .ready, let last = entry.status.last, let at = entry.status.lastAt, at >= from, at < to {
            past = [Mark(id: entry.job?.latest?.id ?? "last", at: at, mark: last)]
        }
        let coming = to > now ? planned(entry, from: from, to: to).map { Mark(id: "next.\(Int($0.timeIntervalSince1970))", at: $0, mark: .next) } : []
        let marks = past.sorted { $0.at < $1.at } + coming
        guard let limit = raw.logs[entry.id]?.limit, past.count >= limit else { return (marks, marks.count) }
        let whole = ScheduleOccurrences.between(entry.rule, from: from.addingTimeInterval(-1), to: to.addingTimeInterval(-1),
                                                anchor: entry.next, zone: calendar.timeZone)
        return (marks, max(marks.count, whole?.count ?? 0))
    }

    /// 앞으로의 실행 시각. 계산한 첫 시각이 Hermes가 준 다음 시각과 다르면 준 시각만 쓴다.
    private func planned(_ entry: ScheduleEntry, from: Date, to: Date) -> [Date] {
        guard let next = entry.next, next < to else { return [] }
        let first = next >= from ? [next] : []
        let zone = calendar.timeZone, end = to.addingTimeInterval(-1)
        guard let match = ScheduleOccurrences.next(entry.rule, after: next.addingTimeInterval(-60), count: 1, anchor: next, zone: zone)?.first,
              abs(match.timeIntervalSince(next)) < 60 else { return first }
        // 횟수를 정한 예약은 남은 만큼만 센다.
        if let times = entry.job?.repeatTimes, let done = entry.job?.repeatCompleted {
            let rest = ScheduleOccurrences.between(entry.rule, from: next, to: end, anchor: next, zone: zone, limit: max(0, times - done - 1))
            return first + (rest ?? []).filter { $0 >= from }
        }
        return first + (ScheduleOccurrences.between(entry.rule, from: max(next, from.addingTimeInterval(-1)), to: end, anchor: next, zone: zone) ?? [])
    }
}

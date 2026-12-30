// 예약 화면의 유일한 상태. 서버 호출과 판정은 여기서만 한다. 연결마다 하나이고 화면을 떠나도 살아 있다.
// 이 파일: 연결, 화면이 넘긴 일 나누기, 떠나기, 알림줄. 읽기는 `+Load`, 화면 값은 `+Render`·`+Detail`·`+Check`,
// 예약 하나를 바꾸는 일은 `+Actions`, 다섯 칸 창과 견본은 `+Editor`, 만들고 켜는 순서는 `+Making`에 있다.
import Foundation
import HejoCore
import Observation

/// 서버에서 읽은 자료와 아직 끝나지 않은 일. 화면 값은 `render()`가 여기서 다시 만든다. 다른 서버로 바뀌면 통째로 비운다.
struct ScheduleRaw {
    // 읽은 것
    /// 목록을 한 번이라도 읽었다.
    var loaded = false
    var staff: [ScheduleStaff] = []
    var jobs: [String: [ScheduleJob]] = [:]
    var links: [ScheduleID: ScheduleLink] = [:]
    /// 연결 정보를 한 번이라도 읽었다.
    var linksRead = false
    var choiceSupported = false
    var moving = 0
    var artifacts: [Artifact] = []
    /// 이번 읽기에서 예약을 읽지 못한 직원.
    var unreadable: Set<String> = []
    var topics: [ScheduleTopicChoice] = []
    /// 화면을 연 뒤 대화 목록을 읽었다.
    var topicsRead = false
    /// 최근 대화 목록에 없는 대화. 찾지 못했으면 값이 `nil`이다.
    var otherTopics: [String: ScheduleTopicChoice?] = [:]
    var targets: [String: [DeliveryTarget]] = [:]
    var logs: [ScheduleID: ScheduleLog] = [:]
    /// 펼쳐서 읽은 실행의 답. 열쇠는 `직원/세션 번호`다.
    var answers: [String: ScheduleRunRow.Answer] = [:]
    var incidents: [String: [ScheduleIncident]] = [:]
    var incidentsUnreadable: Set<String> = []

    // 진행 중인 일
    /// 켜거나 끄는 중인 예약과 바꿀 값.
    var turning: [ScheduleID: Bool] = [:]
    /// 다른 요청이 진행 중인 예약.
    var busy: Set<ScheduleID> = []
    var launches: [ScheduleID: ScheduleLaunch] = [:]
    /// 중지를 요청한 실행의 번호.
    var stopping: [ScheduleID: String] = [:]
    var removal: ScheduleRemoval?
    /// 서버에서 지우는 중이다.
    var erasing: Set<ScheduleID> = []
    var acknowledging: Set<String> = []
    var nudged = false

    // 보고 있는 것
    /// 다른 화면에서 열어 달라고 한 예약. 지워졌으면 알린다.
    var revealed: ScheduleID?
    var pane: SchedulePane?
    var detailError: String?
    var openRun: String?
    var runsShown = Self.firstRuns
    var recentShown = Self.recentPage
    static let firstRuns = 6
    static let recentPage = 20

    // 쓰는 중인 예약
    var making: ScheduleMaking?
    var dirty = false
    /// 한 번짜리 사본을 만들다 실패했다. 다시 누르면 이어 간다.
    var copies: [ScheduleID: ScheduleMaking] = [:]
    var template: (draft: ScheduleDraft, making: ScheduleMaking)?
    /// 되묻는 창에서 확인을 누르면 할 일.
    var onConfirm: (@MainActor () -> Void)?
    /// 되돌리기가 떠 있는 동안 밀린 알림.
    var laterToast: String?
}

/// 한 예약의 최근 실행.
struct ScheduleLog {
    /// 읽을 때 목록에 있던 마지막 실행. 달라지면 다시 읽는다.
    var stamp: String
    var limit: Int
    var runs: [ScheduleRun] = []
    var phase: ScheduleLoadPhase = .loading
}

/// `지금 실행`을 누른 뒤 목록에서 시작과 끝을 확인할 때까지.
struct ScheduleLaunch {
    /// 누르기 전의 마지막 실행.
    let before: String
    /// 도는 것을 보았다.
    var seen = false
    /// 요청이 끝난 뒤 목록을 몇 번 더 볼지. 요청 중이면 `nil`.
    var checksLeft: Int?
    var failure: String?
}

struct ScheduleRemoval {
    let id: ScheduleID
    let name: String
    let token = UUID()
    /// 지우기 전에 골랐던 예약.
    let selected: ScheduleID?
}

@MainActor
@Observable
final class ScheduleModel {
    /// 화면은 읽기만 한다. 쓰는 곳은 이 모델(여러 파일로 나눈 확장)뿐이다.
    var state = ScheduleState()
    @ObservationIgnored var host = ScheduleHost()
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let calendar: Calendar

    @ObservationIgnored var service: (any ScheduleService)?
    @ObservationIgnored var links: (any ScheduleLinkService)?
    @ObservationIgnored var serverID: String?
    @ObservationIgnored var raw = ScheduleRaw()
    @ObservationIgnored var visible = false
    /// 다른 서버로 바뀌면 오른다. 그 전에 보낸 요청의 답은 쓰지 않는다.
    @ObservationIgnored var scope = 0
    /// 목록을 읽을 때마다 오른다. 늦게 온 앞선 답은 버린다.
    @ObservationIgnored var epoch = 0
    @ObservationIgnored var choicesEpoch = 0
    @ObservationIgnored var poll: Task<Void, Never>?
    @ObservationIgnored var tasks: [UUID: Task<Void, Never>] = [:]

    init(
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.calendar = calendar
        self.now = now
        self.sleep = sleep
        state.now = now()
    }

    var text: ScheduleText { ScheduleText(calendar: calendar) }

    // MARK: 연결

    /// 연결이 되거나(값) 끊기면(`nil`) 부른다. `serverID`가 다르면 다른 서버로 보고 불러온 것을 비운다.
    func connect(_ schedules: (any ScheduleService)?, links: (any ScheduleLinkService)?, serverID: String?) {
        guard let schedules, let serverID else { return disconnect() }
        if let old = self.serverID, old != serverID { forget() }
        self.serverID = serverID
        service = schedules
        self.links = links
        state.isOnline = true
        if !raw.loaded { state.phase = .loading }
        refresh()
    }

    private func disconnect() {
        guard service != nil else { return }
        service = nil
        links = nil
        poll?.cancel()
        poll = nil
        epoch += 1
        state.isOnline = false
        if !raw.loaded { state.phase = .offline }
        raw.launches = [:]
        raw.stopping = [:]
        if raw.removal != nil {
            endRemoval()
            say("연결이 끊겨서 지우지 않았어요. 예약은 그대로 있어요.")
        }
        render()
    }

    private func forget() {
        scope += 1
        epoch += 1
        poll?.cancel()
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        raw = ScheduleRaw()
        state = ScheduleState()
        state.now = now()
    }

    /// 화면이 보이거나 가려졌다. 보이는 동안만 자주 읽는다.
    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        // 고른 대화는 터미널이 화면을 떠날 때 되돌린다.
        if !visible { state.talk = nil }
        if visible { raw.topicsRead = false }
        refresh()
    }

    /// 결과가 새로 들어왔거나(`Message.schedule`) 허락·질문이 바뀌었다. 잇따라 오면 한 번만 다시 읽는다.
    func resultsChanged() {
        guard raw.loaded else { return }
        render()
        guard service != nil, !raw.nudged else { return }
        raw.nudged = true
        work { [self] in
            try? await sleep(.seconds(1))
            guard !Task.isCancelled else { return }
            raw.nudged = false
            refresh()
        }
    }

    // MARK: 떠나기와 되묻기

    /// 떠나도 되면 `go`를 부른다. 쓰던 예약이 있으면 먼저 묻는다.
    func requestLeave(_ go: @escaping @MainActor () -> Void) {
        guard let editor = state.editor, !editor.saving else { return go() }
        guard raw.dirty else {
            dropEditor()
            return go()
        }
        ask(.discardDraft) { [weak self] in
            self?.dropEditor()
            go()
        }
    }

    /// 다른 화면(결과 글의 `예약 · 이름`)에서 그 예약을 고른다.
    func reveal(_ id: ScheduleID) {
        requestLeave { [weak self] in
            guard let self else { return }
            raw.revealed = id
            show(id)
        }
    }

    func ask(_ prompt: SchedulePrompt, then confirm: @escaping @MainActor () -> Void) {
        raw.onConfirm = confirm
        state.prompt = prompt
    }

    private func answerPrompt(_ confirmed: Bool) {
        let confirm = raw.onConfirm
        raw.onConfirm = nil
        state.prompt = nil
        if confirmed { confirm?() }
    }

    // MARK: 알림줄

    /// 되돌리기가 떠 있으면 그 뒤에 보인다.
    func say(_ text: String) {
        if raw.removal != nil {
            raw.laterToast = text
        } else {
            state.toast = ScheduleToast(text)
        }
    }

    // MARK: 하는 일

    /// 다른 서버로 바뀌면 취소되는 일.
    func work(_ body: @escaping @MainActor () async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            await body()
            self?.tasks[id] = nil
        }
    }

    /// 기다리는 동안 다른 서버로 바뀌었으면 답을 쓰지 않는다.
    func stay<T>(_ request: @autoclosure () async throws -> T) async throws -> T {
        let scope = scope
        let reply = try await request()
        guard scope == self.scope else { throw CancellationError() }
        return reply
    }

    func send(_ action: ScheduleAction) {
        switch action {
        case .reload:
            if !raw.loaded, service != nil { state.phase = .loading }
            refresh()
        case .reconnect: host.reconnect()
        case .openHire: host.openHire()
        case .selectTab(let tab): selectTab(tab)
        case .setQuery(let query):
            state.query = query
            render()
        case .filterStaff(let profile):
            state.staffFilter = profile
            render()
        case .clearFilters:
            state.query = ""
            state.staffFilter = nil
            render()
        case .select(let id): select(id)
        case .showWeek(let offset):
            state.week.offset = offset
            render()
        case .undo: undoRemoval()
        case .dismissToast(let id):
            if state.toast?.id == id, state.toast?.undo == false { state.toast = nil }
        case .confirmPrompt: answerPrompt(true)
        case .cancelPrompt: answerPrompt(false)

        case .setOn(let id, let on): setOn(id, on)
        case .run(let id): run(id)
        case .runWith(let id, let extra): runWith(id, extra)
        case .stop(let id, let reason): stop(id, reason: reason)
        case .runAt(let id, let date): runAt(id, date)
        case .onceMore(let id): onceMore(id)
        case .skip(let id): skip(id)
        case .delete(let id): remove(id)
        case .turnOffDaily(let id): turnOffDaily(id)
        case .openArtifact(let id):
            if case .artifact(let artifact) = id { host.openArtifact(artifact) }
        case .setPauseNote(let id, let note): setPauseNote(id, note)
        case .loadMoreRuns: loadMoreRuns()
        case .retryRuns: retryRuns()
        case .readAnswer(let runID): readAnswer(runID)
        case .openPane(let item): openPane(item)
        case .openStopPane: setPane(.stop)
        case .closePane: setPane(nil)
        case .reloadNotes: loadNotes()
        case .setNote(let key, let value): writeNote(key, value)
        case .removeNote(let key): writeNote(key, nil)

        case .talkToHead: talk(.head)
        case .openTopic(let id): openTopic(id)
        case .closeTalk: talk(nil)

        case .newSchedule(let text, let profile): newSchedule(text: text, profile: profile)
        case .newFromDraft(let draft): openNew(draft)
        case .edit(let id, let tab): edit(id, tab)
        case .loadChoices(let profile): loadChoices(profile)
        case .setEditorDirty(let dirty): raw.dirty = dirty
        case .save(let draft, let paused): save(draft, paused: paused)
        case .closeEditor: requestLeave {}

        case .createFromTemplate(let draft): createFromTemplate(draft)
        case .retryTemplates: loadTemplates()

        case .runOverdue: runOverdue()
        case .recheck: recheck()
        case .acknowledge(let incident): acknowledge(incident)
        case .showOnlyProblems(let only):
            state.check.onlyProblems = only
            raw.recentShown = ScheduleRaw.recentPage
            render()
        case .loadMoreRecent:
            raw.recentShown += ScheduleRaw.recentPage
            render()
        case .openRun(let id, let runID): openRun(id, runID)
        }
    }

    // MARK: 고르기

    func selectTab(_ tab: ScheduleTab) {
        state.tab = tab
        state.query = ""
        raw.openRun = nil
        if state.talk != nil { talk(nil) }
        render()
        switch tab {
        case .templates: if state.templates.phase != .ready { loadTemplates() }
        case .check: loadIncidents()
        case .list, .week: break
        }
    }

    func select(_ id: ScheduleID) {
        if state.selected != id { raw.runsShown = ScheduleRaw.firstRuns }
        state.selected = id
        raw.pane = nil
        raw.detailError = nil
        raw.openRun = nil
        if state.talk != nil { talk(nil) }
        render()
        readSelected()
    }

    /// 조건을 걷고 목록에서 그 예약을 보인다.
    func show(_ id: ScheduleID) {
        if state.tab != .list, state.tab != .week { state.tab = .list }
        state.query = ""
        state.staffFilter = nil
        select(id)
    }

    private func openRun(_ id: ScheduleID, _ runID: String) {
        select(id)
        raw.openRun = runID
        if let entry = entry(id), let index = runItems(entry).firstIndex(where: { $0.id == runID }) {
            raw.runsShown = max(raw.runsShown, index + 1)
        }
        render()
    }

    // MARK: 대화 칸

    func talk(_ talk: ScheduleTalk?) {
        guard state.talk != talk else { return }
        // 견본과 점검에서 말하기를 누르면 목록으로 간다. 만들어지는 예약이 옆에 보인다.
        if talk != nil, state.tab != .week { state.tab = .list }
        state.talk = talk
        render()
        host.showTalk(talk)
    }

    private func openTopic(_ id: ScheduleID) {
        if case .artifact(let artifact) = id { return host.openArtifact(artifact) }
        guard let entry = entry(id) else { return }
        guard let topic = entry.link?.topicID, entry.link?.destination == .topic else {
            return say(entry.link?.destination == .lost ? "결과를 받을 대화가 없어졌어요. ‘고치기’에서 다른 대화를 골라 주세요."
                : "대화로 받지 않는 예약이에요.")
        }
        if state.selected != id { select(id) }
        talk(.topic(topic, title: "\(topicTitle(topic)), \(entry.staff.name)"))
    }
}

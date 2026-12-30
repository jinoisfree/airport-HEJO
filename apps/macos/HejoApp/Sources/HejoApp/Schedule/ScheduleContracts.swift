// 예약 화면의 화면 규약: 모델이 만들어 주는 값(State)과 화면이 넘기는 일(Action).
// 화면은 값을 보여 주고 `send`로 누른 일만 넘긴다. 서버 호출과 판정은 `ScheduleModel`만 한다.
import Foundation
import HejoCore

typealias ScheduleSend = @MainActor (ScheduleAction) -> Void

// MARK: 공통

enum ScheduleTab: String, Equatable, CaseIterable { case list, week, templates, check }

/// 목록의 한 줄이 가리키는 것. 아티팩트의 `매일 새로 만들기`는 Hermes 예약이 아니다.
enum ScheduleID: Hashable, Sendable {
    case job(profile: String, jobID: String)
    case artifact(String)

    /// 접근성 이름과 시험에 쓰는 글자.
    var token: String {
        switch self {
        case .job(let profile, let jobID): "\(profile).\(jobID)"
        case .artifact(let id): "artifact.\(id)"
        }
    }
}

struct ScheduleStaff: Identifiable, Hashable, Sendable {
    let profile: String
    let name: String
    var id: String { profile }
}

enum ScheduleSource: Equatable {
    case user
    /// 직원이 대화 중에 스스로 만들었다.
    case agent
    /// 아티팩트의 `매일 새로 만들기`. 끄기만 된다.
    case artifact
    /// 금융 또는 연결 정보를 확인하지 못한 예약 신호. 보기만 된다.
    case signal
    /// HEJO가 쓰는 예약(`hejo-recall…`). 바꾸거나 지울 수 없다.
    case hejoInternal
}

/// 지금 상태(핸드오프 REQ-SP-02 AC-01의 순서).
enum ScheduleCondition: Equatable {
    case running, finished, paused
    /// 일정이 잘못돼 실행되지 않는다.
    case broken
    /// 실행기의 신호가 끊겼다.
    case stalled
    case scheduled
}

/// 실행 한 번의 결과 또는 예정.
enum ScheduleMark: Equatable, Sendable {
    case next, running, ok, failed, missed, stopped
    /// 메신저로 보내는 중.
    case sending
    /// 실행은 됐지만 받을 곳에 못 보냈다.
    case undelivered
    case unknown
    /// 결과를 받은 대화에 직원의 허락·질문이 남아 있다.
    case needsAnswer

    /// `확인 필요`에 넣는 결과인가.
    var isProblem: Bool {
        switch self {
        case .failed, .missed, .undelivered, .needsAnswer: true
        default: false
        }
    }
}

enum ScheduleLoadPhase: Equatable {
    case idle, loading, ready
    case failed(String)
}

// MARK: 위쪽 안내판 (V1)

struct ScheduleBoardState: Equatable {
    struct Headline: Equatable {
        let id: ScheduleID
        let name: String
        let staff: ScheduleStaff
        /// 결과를 받을 곳의 짧은 이름.
        let place: String
        /// 실행 중이면 시작한 시각, 아니면 다음 실행 시각.
        let at: Date
        let running: Bool
    }
    /// 오늘의 실행 하나.
    struct Event: Identifiable, Equatable {
        let id: String
        let job: ScheduleID
        let name: String
        let at: Date
        let mark: ScheduleMark
        /// 하루에 여러 번 도는 예약. 작은 점으로 그린다.
        var repeats = false
        /// 여러 번 도는 예약의 첫 점에만 오늘 전체 횟수가 있다. 이름표는 이 점에만 붙인다.
        var count: Int?
    }
    var headline: Headline?
    var events: [Event] = []
}

// MARK: 목록 (V1)

struct ScheduleRow: Identifiable, Equatable {
    enum Quick: Equatable { case answer, rerun }
    let id: ScheduleID
    var name: String
    var staff: ScheduleStaff
    var source: ScheduleSource = .user
    var condition: ScheduleCondition
    /// 마지막 실행의 결과와 시각. 없으면 `기록 없음`.
    var last: ScheduleMark?
    var lastAt: Date?
    var next: Date?
    /// `매일`, `평일`, `3시간마다`.
    var rhythm: String
    var place: String
    /// 확인이 필요한 까닭 한 줄.
    var problem: String?
    var quick: Quick?
    var isOn: Bool
    /// 켜고 끌 수 있는가. 끝난 예약과 HEJO 내부용은 거짓이다.
    var canToggle = true
    /// 켜기·끄기·실행 요청이 진행 중이다.
    var busy = false
}

struct ScheduleSection: Identifiable, Equatable {
    enum Kind: String, Equatable { case attention, upcoming, paused, finished }
    let kind: Kind
    var rows: [ScheduleRow]
    var id: Kind { kind }
}

struct ScheduleListState: Equatable {
    var sections: [ScheduleSection] = []
    /// 조건 없이 센 예약 수. 0이면 빈 화면을 보인다.
    var total = 0
    /// 찾기나 직원 고르기가 걸려 있다.
    var filtered = false
}

// MARK: 주간 (V1)

struct ScheduleWeekState: Equatable {
    struct Item: Identifiable, Equatable {
        let id: String
        let job: ScheduleID
        let name: String
        let at: Date
        let mark: ScheduleMark
        /// 하루에 여러 번이면 그날의 횟수. 이때 `at`은 첫 시각이다.
        var count: Int?
    }
    struct Day: Identifiable, Equatable {
        let date: Date
        var isToday: Bool
        var items: [Item]
        var id: Date { date }
    }
    /// 이번 주가 0이다.
    var offset = 0
    var days: [Day] = []
}

// MARK: 상세 (V2)

struct SchedulePlace: Identifiable, Equatable {
    enum Kind: Equatable {
        /// 누르면 대화를 연다.
        case topic(String)
        /// 받을 대화가 지워졌다.
        case lost
        case local
        case artifact
        case messenger
    }
    let id: String
    let kind: Kind
    let title: String
    /// 받을 채널을 정하지 않은 메신저처럼 덧붙일 말.
    var warning: String?
}

struct ScheduleFact: Identifiable, Equatable {
    let label: String
    let value: String
    var id: String { label }
}

struct ScheduleRunRow: Identifiable, Equatable {
    /// 직원의 답. 기록에는 오지 않아 펼칠 때 읽는다.
    enum Answer: Equatable {
        case unread, loading
        case text(String)
        /// 답 없이 끝났다.
        case empty
        case failed(String)
    }
    let id: String
    let at: Date
    let mark: ScheduleMark
    var duration: TimeInterval?
    /// 실패하거나 쉰 까닭. 잘 끝났으면 없다.
    var text: String?
    /// 답이 있을 수 없는 실행(놓침, 시작 실패, 실행 중)이면 `nil`.
    var answer: Answer?
    /// 결과가 들어간 대화가 있다. `대화에서 보기`를 보인다.
    var opensTopic = false
}

/// 상세 안의 작은 창. 쓰는 글은 화면이 들고 있는다.
enum SchedulePane: Equatable {
    /// 이번만 덧붙여 실행.
    case runWith
    /// 다음 실행 시각 정하기. `revive`면 끝난 예약을 되살린다.
    case at(revive: Bool)
    case notes(ScheduleNotesState)
    /// 실행 멈추기. 이유를 적을 수 있다.
    case stop
}

struct ScheduleNotesState: Equatable {
    var phase: ScheduleLoadPhase = .loading
    var notes: [ScheduleNote] = []
    /// 저장 중인 메모의 이름.
    var saving: String?
    var error: String?
}

struct ScheduleDetailState: Equatable {
    /// 아래쪽 큰 단추.
    enum Primary: Equatable {
        case run, rerun, starting, stop, stopping
        /// 대화에서 답하기.
        case answer
        /// 끝난 예약을 지금부터 30초 뒤로 되살린다.
        case onceMore
        /// 아티팩트 열기.
        case openArtifact
        /// 단추를 보이지 않는다(HEJO 내부용).
        case none
    }
    /// 큰 단추 옆.
    enum Secondary: Equatable {
        case edit
        /// 끝난 예약을 새 예약처럼 다시 쓴다.
        case reschedule
        /// 아티팩트의 매일 새로 만들기를 끈다.
        case turnOffDaily
        case none
    }
    enum MenuItem: String, Equatable, CaseIterable { case runWith, notes, pause, resume, at, delete }
    struct Alert: Equatable {
        let mark: ScheduleMark
        let at: Date?
        let detail: String
        /// `이번은 넘어가기`를 보인다.
        var canSkip = true
    }

    let id: ScheduleID
    var name: String
    var staff: ScheduleStaff
    var source: ScheduleSource = .user
    var condition: ScheduleCondition
    /// 탑승권 머리의 윗줄.
    var caption: String
    var next: Date?
    var alert: Alert?
    var ask: String
    /// `평일 오후 2:00`.
    var when: String
    /// 요일 점(일요일 0). 요일로 나타낼 수 없으면 `nil`.
    var weekdays: Set<Int>?
    var places: [SchedulePlace] = []
    /// 기본값과 다른 설정만.
    var facts: [ScheduleFact] = []
    /// 멈춘 예약의 이유. 비어 있으면 적는 칸만 보인다.
    var pauseNote = ""
    var runsPhase: ScheduleLoadPhase = .idle
    var runs: [ScheduleRunRow] = []
    var canLoadMoreRuns = false
    /// 점검에서 고른 실행의 번호. 그 기록을 펼치고 보이는 자리로 옮긴다. 다른 예약을 고르면 비운다.
    var openRun: String?
    var primary: Primary = .run
    var secondary: Secondary = .edit
    var menu: [MenuItem] = []
    var pane: SchedulePane?
    var busy = false
    var error: String?
}

// MARK: 일정과 새 예약

/// 다섯 칸 창의 일정. 화면이 고치고 `ScheduleRule`이 Hermes 일정으로 바꾼다.
struct ScheduleRuleDraft: Equatable, Sendable {
    enum Kind: String, Equatable, CaseIterable, Sendable { case once, daily, weekdays, weekly, monthly, every, cron }
    enum Unit: String, Equatable, CaseIterable, Sendable { case minutes, hours, days }
    struct Window: Equatable, Sendable {
        var from: Int
        var to: Int
    }
    /// 고르지 않았으면 `nil`.
    var kind: Kind?
    /// 자정부터 센 분. 정하지 않았으면 `nil`.
    var time: Int?
    /// 일요일 0. `weekly`에서만 쓴다.
    var weekdays: Set<Int> = [1]
    /// `monthly`의 날.
    var dayOfMonth = 1
    /// `once`의 날짜(`timeZone`의 연·월·일).
    var date: DateComponents?
    var interval = 3
    var unit: Unit = .hours
    /// 시간대 정하기. `every`의 분·시간에서만 쓴다.
    var window: Window?
    var cron = "0 9 * * *"
    /// IANA 이름. `nil`이면 직원의 Hermes 기본 시간대.
    var timeZone: String?
}

struct ScheduleDraft: Equatable, Sendable {
    enum Destination: Equatable, Sendable {
        /// HEJO 대화로 받지 않는다.
        case none
        case topic(String)
        case newTopic(projectID: String)
    }
    enum FailureDelivery: Equatable, Sendable { case same, silent, to(String) }
    enum Monitor: Equatable, Sendable { case off, url(String), script(String) }
    enum Effort: String, Equatable, CaseIterable, Sendable { case none, minimal, low, medium, high, xhigh, max, ultra }
    enum Model: Equatable, Sendable {
        case inherit
        /// 지금 모델로 고정. 저장하면 그 모델 이름이 된다.
        case pinCurrent
        case named(String)
    }
    enum Tools: Equatable, Sendable { case inherit, only([String]) }

    // 기본
    /// 사용자가 쓴 문장 그대로.
    var text = ""
    /// 문장에서 일정을 뺀 할 일. 이것이 직원에게 간다.
    var ask = ""
    var rule = ScheduleRuleDraft()
    /// 일정을 손으로 골랐다. 문장을 고쳐도 일정을 바꾸지 않는다.
    var ruleIsManual = false
    var profile = ""
    var name = ""
    var destination: Destination = .none
    // 결과 보내기
    /// HEJO에 예약 결과 원문을 옮기지 않고 고르기 카드만 받는다.
    var choiceOnly = false
    /// HEJO 대화 말고 받을 곳(`telegram`, `all`, `room:<번호>`, `telegram:<대화방>` …). 비면 저장만 한다. 처음 보는 값도 그대로 든다.
    var deliver: [String] = []
    var failure: FailureDelivery = .same
    /// `nil`은 Hermes 기본.
    var wrap: Bool?
    var attach = false
    // 참고할 것
    var skills: [String] = []
    /// 지난 결과를 기억한다(`context_from`의 `self`).
    var remembers = false
    /// 결과를 참고할 같은 직원의 예약 번호.
    var references: [String] = []
    var monitor: Monitor = .off
    var script = ""
    var scriptOnly = false
    var interpreter = ""
    var workdir = ""
    // AI
    var provider = ""
    var model: Model = .inherit
    var baseURL = ""
    var effort: Effort?
    var tools: Tools = .inherit
    // 실행 규칙
    /// `nil`은 Hermes 기본.
    var catchUp: Bool?
    var graceMinutes: Int?
    /// `nil`은 계속.
    var repeatTimes: Int?

    /// 일반 예약은 관제실에서도 받지만 카드는 직원이 참여하는 일반 대화에서만 받는다.
    func canUse(_ topic: ScheduleTopicChoice) -> Bool {
        if topic.isHead { return !choiceOnly }
        return topic.members.contains(profile) && (!choiceOnly || topic.acceptsCards)
    }

    func choiceProblem(topics: [ScheduleTopicChoice], projects: [ScheduleProjectChoice], canDisconnect: Bool) -> String? {
        guard choiceOnly else { return nil }
        if scriptOnly { return "고르기 카드를 쓰려면 스크립트만 실행하는 설정을 꺼 주세요" }
        if !deliver.isEmpty { return "고르기 카드를 쓰려면 받을 곳에서 HEJO 대화 외의 선택을 해제해 주세요" }
        if case .to = failure { return "실패 알림을 ‘같은 곳에 알리기’ 또는 ‘알리지 않기’로 바꿔 주세요" }
        let allowed = switch destination {
        case .none: canDisconnect
        case .topic(let id): topics.contains { $0.id == id && canUse($0) }
        case .newTopic(let id): projects.contains { $0.id == id && $0.members.contains(profile) }
        }
        return allowed ? nil : "고르기 카드를 받을 직원이 있는 일반 대화를 골라 주세요"
    }
}

/// 결과를 받을 수 있는 HEJO 대화.
struct ScheduleTopicChoice: Identifiable, Equatable, Sendable {
    let id: String
    let projectID: String
    let flightCode: String
    let title: String
    let projectName: String
    /// 관제실(헤드와의 대화).
    var isHead = false
    /// 이 대화를 쓸 수 있는 직원.
    let members: [String]
    var acceptsCards = true
}

struct ScheduleProjectChoice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let members: [String]
}

/// 고른 직원에 따라 달라지는 선택지.
struct ScheduleChoices: Equatable {
    struct Job: Identifiable, Equatable { let id: String; let name: String }
    var profile = ""
    var phase: ScheduleLoadPhase = .idle
    var targets: [DeliveryTarget] = []
    var skills: [String] = []
    var models: [ModelOption] = []
    var tools: [AgentToolset] = []
    /// 같은 직원의 다른 예약.
    var jobs: [Job] = []
}

/// 다섯 칸 창. 쓰는 글(`ScheduleDraft`)은 화면이 들고 있고 모델은 저장할 때만 받는다.
struct ScheduleEditorState: Equatable {
    enum Mode: Equatable {
        case create
        case edit(ScheduleID)
    }
    enum Tab: String, Equatable, CaseIterable { case basic, results, materials, ai, rules }
    /// 창을 열 때마다 달라진다. 화면은 이것이 바뀔 때만 `initial`을 다시 읽는다.
    let session: UUID
    var mode: Mode
    var tab: Tab = .basic
    var initial: ScheduleDraft
    var topics: [ScheduleTopicChoice] = []
    var projects: [ScheduleProjectChoice] = []
    var choiceSupported = false
    var choices = ScheduleChoices()
    /// 멈춘 예약을 고치는 중이면 저장해도 켜지 않는다.
    var paused = false
    /// 저장된 도구 목록이 비어 있어 `직원 설정 그대로`가 켜진 도구를 모두 적는 것으로 바뀐다.
    var toolsCannotInherit = false
    var saving = false
    /// 저장하지 못한 까닭. 쓴 글은 그대로 둔다.
    var error: String?
    /// 멈춘 예약이 남았다. `이어서 저장`이 같은 예약으로 이어 간다.
    var canContinue = false
}

// MARK: 견본 (V4)

struct ScheduleTemplatesState: Equatable {
    var phase: ScheduleLoadPhase = .idle
    /// Hermes가 준 견본 전부. 화면이 한국어 16종과 짝을 맞추고, 짝이 없는 것은 원문 그대로 뒤에 보인다.
    var blueprints: [ScheduleBlueprint] = []
    var topics: [ScheduleTopicChoice] = []
    var saving = false
    var error: String?
}

// MARK: 점검 (V4)

struct ScheduleFinding: Identifiable, Equatable {
    let id: String
    let job: ScheduleID
    let name: String
    let text: String
    /// 고칠 칸이 있으면 `고치기`, 없으면 `보기`를 보인다.
    var fix: ScheduleEditorState.Tab?
}

struct ScheduleIncidentRow: Identifiable, Equatable {
    enum State: Equatable { case open, alerted, resolved, closed }
    /// 직원과 번호를 이은 값.
    let id: String
    let profile: String
    let incidentID: String
    let name: String
    let kind: String
    let detail: String?
    let lastSeen: Date?
    var state: State
    var busy = false
}

struct ScheduleRecentRun: Identifiable, Equatable {
    let id: String
    let job: ScheduleID
    let runID: String
    let name: String
    let at: Date
    let mark: ScheduleMark
    var duration: TimeInterval?
}

struct ScheduleCheckState: Equatable {
    enum Runner: Equatable {
        case unknown
        /// 마지막 신호가 몇 초 전인가.
        case alive(seconds: Int)
        case stalled(seconds: Int)
    }
    var runner: Runner = .unknown
    var overdue = 0
    /// 밀린 예약을 차례로 실행하는 중.
    var runningOverdue = false
    var checking = false
    var findings: [ScheduleFinding] = []
    var incidentsPhase: ScheduleLoadPhase = .idle
    var incidents: [ScheduleIncidentRow] = []
    var recentPhase: ScheduleLoadPhase = .idle
    var recent: [ScheduleRecentRun] = []
    var onlyProblems = false
    var canLoadMore = false
    /// 예약을 읽지 못한 직원의 이름.
    var unreadable: [String] = []
    var noFindingsText: String { unreadable.isEmpty ? "고칠 것이 없어요" : "읽은 예약 가운데 고칠 것은 없어요" }
    /// 아직 Hermes로 옮기지 못한 매일 예약의 수.
    var moving = 0
}

// MARK: 대화 칸·알림·확인 창

/// 오른쪽 칸에 여는 실제 대화.
enum ScheduleTalk: Equatable {
    /// 관제실. `헤드에게 말하기`.
    case head
    case topic(String, title: String)
}

struct ScheduleToast: Identifiable, Equatable {
    let id: UUID
    let text: String
    /// `되돌리기`를 보인다(지우기 7초).
    var undo = false

    init(_ text: String, undo: Bool = false, id: UUID = UUID()) {
        self.id = id
        self.text = text
        self.undo = undo
    }
}

/// 되묻는 창. 하나씩만 뜬다.
enum SchedulePrompt: Equatable {
    /// 멈춘 예약을 실행하면 다시 켜진다.
    case runPaused(ScheduleID, name: String)
    /// 쓰던 예약이 있는데 다른 곳으로 가려 한다.
    case discardDraft
}

// MARK: 전체

enum SchedulePhase: Equatable {
    /// 연결된 적이 없다. 한 번 읽은 뒤의 끊김은 `isOnline`으로만 알린다.
    case offline
    case loading
    case ready
    /// 이 Hermes에 예약 경로가 없다.
    case unavailable
    /// 직원이 한 명도 없다.
    case noStaff
    case failed(String)
}

struct ScheduleState: Equatable {
    var phase: SchedulePhase = .offline
    /// 거짓이면 불러온 것은 보이고 바꾸는 단추만 잠근다.
    var isOnline = false
    var tab: ScheduleTab = .list
    var query = ""
    /// 고른 직원의 프로필. `nil`이면 모든 직원.
    var staffFilter: String?
    var staff: [ScheduleStaff] = []
    /// 직원마다의 예약 수.
    var staffCounts: [String: Int] = [:]
    /// 화면 값을 만든 시각. `오늘`, `몇 분 뒤`는 모두 이것을 기준으로 한다.
    var now = Date(timeIntervalSince1970: 0)
    var selected: ScheduleID?
    var board = ScheduleBoardState()
    var list = ScheduleListState()
    var week = ScheduleWeekState()
    var detail: ScheduleDetailState?
    var templates = ScheduleTemplatesState()
    var check = ScheduleCheckState()
    var editor: ScheduleEditorState?
    var talk: ScheduleTalk?
    var toast: ScheduleToast?
    var prompt: SchedulePrompt?
    /// 메뉴 배지.
    var attentionCount = 0
}

/// 화면이 넘기는 일 전부.
enum ScheduleAction: Equatable {
    // 전체
    case reload
    case reconnect
    case openHire
    case selectTab(ScheduleTab)
    case setQuery(String)
    case filterStaff(String?)
    /// 조건 지우기.
    case clearFilters
    case select(ScheduleID)
    case showWeek(Int)
    case undo
    case dismissToast(UUID)
    case confirmPrompt
    case cancelPrompt
    // 목록과 상세
    case setOn(ScheduleID, Bool)
    case run(ScheduleID)
    case runWith(ScheduleID, String)
    case stop(ScheduleID, reason: String)
    /// 반복 예약이면 한 번짜리를 하나 더 만들고, 끝난 예약이면 그 시각으로 되살린다.
    case runAt(ScheduleID, Date)
    case onceMore(ScheduleID)
    case skip(ScheduleID)
    case delete(ScheduleID)
    case turnOffDaily(ScheduleID)
    case openArtifact(ScheduleID)
    case setPauseNote(ScheduleID, String)
    case loadMoreRuns
    case retryRuns
    /// 실행 하나의 답을 읽는다.
    case readAnswer(runID: String)
    case openPane(ScheduleDetailState.MenuItem)
    case openStopPane
    case closePane
    case reloadNotes
    case setNote(key: String, value: String)
    case removeNote(key: String)
    // 대화
    case talkToHead
    /// 예약의 결과가 온 대화를 오른쪽 칸에 연다.
    case openTopic(ScheduleID)
    case closeTalk
    // 다섯 칸 창
    /// 빈 창. 글이 있으면 문장을 읽어 채운다.
    case newSchedule(text: String, profile: String?)
    /// 견본의 `자세히 고치기`.
    case newFromDraft(ScheduleDraft)
    case edit(ScheduleID, ScheduleEditorState.Tab)
    case loadChoices(profile: String)
    /// 쓰던 내용이 있는지. 모델은 글을 들지 않고 떠날 때 물을지만 정한다.
    case setEditorDirty(Bool)
    /// `paused`면 멈춘 채 저장한다.
    case save(ScheduleDraft, paused: Bool)
    case closeEditor
    // 견본
    case createFromTemplate(ScheduleDraft)
    case retryTemplates
    // 점검
    case runOverdue
    case recheck
    case acknowledge(incident: String)
    case showOnlyProblems(Bool)
    case loadMoreRecent
    case openRun(ScheduleID, runID: String)
}

// MARK: 바깥과의 연결

/// 터미널이 채워 주는 읽기와 이동. 통신은 이미 있는 경로만 쓴다.
@MainActor
struct ScheduleHost {
    struct Answer: Hashable { let topicID: String; let profile: String }

    var staff: @MainActor () async throws -> [ScheduleStaff] = { [] }
    /// 결과를 받을 수 있는 대화(관제실이 맨 앞)와 새 대화를 만들 프로젝트.
    var topics: @MainActor () async -> [ScheduleTopicChoice] = { [] }
    var projects: @MainActor () -> [ScheduleProjectChoice] = { [] }
    /// 목록에 없는 대화 하나의 이름. 찾지 못하면 `nil`.
    var topic: @MainActor (String) async -> ScheduleTopicChoice? = { _ in nil }
    /// 새 대화를 만들고 번호를 돌려준다.
    var makeTopic: @MainActor (_ projectID: String, _ title: String) async throws -> String = { _, _ in throw CancellationError() }
    var skills: @MainActor (_ profile: String) async throws -> [String] = { _ in [] }
    var models: @MainActor (_ profile: String) async throws -> [ModelOption] = { _ in [] }
    var toolsets: @MainActor (_ profile: String) async throws -> [AgentToolset] = { _ in [] }
    /// 매일 새로 만드는 아티팩트. 서버가 이 기능을 모르면 빈 목록이다.
    var dailyArtifacts: @MainActor () async throws -> [Artifact] = { [] }
    var turnOffDaily: @MainActor (_ artifactID: String) async throws -> Void = { _ in }
    /// 직원이 허락이나 답을 기다리는 대화.
    var waitingAnswers: @MainActor () -> Set<Answer> = { [] }
    var openArtifact: @MainActor (_ artifactID: String) -> Void = { _ in }
    var openHire: @MainActor () -> Void = {}
    var reconnect: @MainActor () -> Void = {}
    /// 오른쪽 칸의 대화가 바뀌었다. 닫으면 `nil`.
    var showTalk: @MainActor (ScheduleTalk?) -> Void = { _ in }
}

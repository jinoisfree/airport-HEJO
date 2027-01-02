import AppKit
import Foundation
import HejoCore
import Observation

/// 수동 대화 압축의 진행. 요청은 유휴 작업에서 한 번만 하고 결과는 status의 timeline으로만 판정한다.
enum StudioCompaction: Equatable, Sendable {
    case idle
    case requested(at: Date, after: Int)
    case completed, failed, cancelled, expired

    var pending: Bool {
        if case .requested = self { return true }
        return false
    }

    var notice: String? {
        switch self {
        case .idle: nil
        case .requested: "대화 압축을 요청했어요. 완료를 확인하는 중이에요."
        case .completed: "대화를 압축했어요."
        case .failed: "대화 압축에 실패했어요."
        case .cancelled: "대화 압축이 취소됐어요."
        case .expired: "180초 안에 압축 완료를 확인하지 못했어요."
        }
    }
}

/// 아직 서버 작업이 없는 New Project. 첫 전송이 create가 되고, 응답을 받으면 서버 작업으로 바뀐다.
struct StudioDraftTopic: Equatable, Sendable {
    let id: String
    var beneficiary: String?
    var target = "tool"
}

enum StudioPickerKind: String, Identifiable, Sendable {
    case model, reasoning
    var id: String { rawValue }
}

struct StudioModelEvidence: Equatable {
    let execution: StudioDevExecution?
    let usageGauge: StudioDevUsageGauge?

    init(execution: StudioDevExecution? = nil, usageGauge: StudioDevUsageGauge? = nil) {
        self.execution = execution
        self.usageGauge = usageGauge
    }
}

/// AI 개발실 화면 모델. 서버의 /studio/jobs만 `StudioSessionClient`로 부른다.
/// 모델·추론·사용률·허용 동작은 모두 서버 응답에서만 오고, 앱이 대신 채우지 않는다.
@Observable @MainActor
final class StudioWorkspaceModel: TopicDeletionObserver {
    static let compactionTimeout: TimeInterval = 180
    static let targets: [(id: String, label: String)] = [("tool", "도구"), ("skill", "스킬")]

    struct Choice: Equatable {
        var model: String?
        var reasoning: String?
    }

    /// 보내기와 탭 멈춤의 답. tab은 새로 만든 탭의 id이고, 새 탭을 만들 때만 있다.
    private typealias Answer = (job: StudioDevJob, tab: String?)

    @ObservationIgnored private(set) var client: any StudioSessionClient
    /// 확정 범위의 격리 실행 조정자. 없으면(nil) 격리 실행을 하지 않는다.
    @ObservationIgnored let runner: StudioDevelopmentRunner?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let makeID: @Sendable () -> String
    /// 응답을 받지 못한 버튼 명령의 request_id. 서버가 답할 때까지 같은 요청에 다시 쓴다.
    @ObservationIgnored private var pendingIDs: [String: String] = [:]
    /// 결과를 아직 모르는 보내기. 입력창 자리(textKey)마다 하나이고, 같은 자리에서 다시 보내면 처음의 request_id와 본문 그대로 부른다.
    @ObservationIgnored private var pendingSends: [String: @MainActor () async throws -> Answer] = [:]
    /// 생성 응답 대신 목록에서 작업을 찾아도 처음 보낸 글과 사진만 초안에서 뺀다.
    @ObservationIgnored private var pendingCreates: [String: (requestID: String, body: String, photoIDs: Set<String>)] = [:]
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var linkedRoom: HeadDevRoomIdentity?
    private var linkedJobID: String? { linkedRoom?.jobID }
    /// 화면을 닫아도 연결과 초안은 남는다. 이전 노출에서 시작한 읽기는 이 값으로 걸러낸다.
    @ObservationIgnored private var roomScope: UUID?
    private struct DetailRead: Equatable {
        let room: UUID?
        let connectionGeneration: UUID
        let selection: UUID
        let jobID: String
        let session: String?
        let tab: String?
    }
    private struct PrimaryModelObservation: Equatable {
        let read: DetailRead
        let revision: Int?
        let workflow: String?
        let flowID: String?
        let value: StudioModelEvidence

        func matches(_ job: StudioDevJob?) -> Bool {
            guard let job else { return false }
            return !job.isArchived && job.jobID == read.jobID && job.session == read.session
                && job.reportedRevision == revision && job.workflow == workflow && job.flow?.workflowID == flowID
        }
    }
    @ObservationIgnored private var modelEvidenceSelection = UUID()
    @ObservationIgnored private var latestModelEvidenceRequest: UInt64 = 0
    private var primaryModelObservation: PrimaryModelObservation?
    @ObservationIgnored private var roomDetail: (read: DetailRead, request: UInt64, task: Task<Void, Never>)?
    @ObservationIgnored private var roomOverview: (scope: UUID, generation: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var connectionID: UUID?
    /// 같은 DB에 다시 연결해도 읽은 대화와 아직 오지 않은 읽기 응답은 공유하지 않는다.
    private(set) var readGeneration = UUID()
    let readingPositions = StudioReadingPositions()
    @ObservationIgnored private var readingConnection: UUID?
    /// connectionID로 확인한 서버의 DB 번호. 다시 연결한 곳이 같은 서버인지 이 값으로 정한다.
    @ObservationIgnored private(set) var dbEpoch: String?
    // 주제와 작업은 어느 쪽의 삭제 알림이 먼저 와도 이전 목록·명령 응답에 다시 나타나지 않는다.
    @ObservationIgnored private var deletedJobs = Set<String>()
    @ObservationIgnored private var deletedTopics = Set<String>()

    private(set) var developer: String?
    private(set) var server = ""
    /// 담당·서버가 바뀌면 새 값이 된다. 이전 값으로 시작한 응답은 버린다.
    private(set) var generation = UUID()
    @ObservationIgnored private var responseOrder = StudioJobResponseOrder()
    private(set) var jobs: [StudioDevJob] = [] {
        didSet {
            if let observation = primaryModelObservation, !observation.matches(selectedJob) {
                primaryModelObservation = nil
            }
        }
    }
    private(set) var drafts: [StudioDraftTopic] = []
    private(set) var selectedID: String? {
        didSet {
            if oldValue != selectedID {
                if let selectedID, selectedJob != nil { responseOrder.beginSelection(selectedID) }
                clearModelEvidenceSelection()
                statusFailure = nil
                flightDisclosure = StudioFlightDisclosure()
            }
        }
    }
    private(set) var flightDisclosure = StudioFlightDisclosure()

    /// 탑승권의 짝이 확인된 주 탭만 일지를 쓴다. 다른 주제나 세션 기록을 섞지 않는다.
    func flightJob(for link: DevLink) -> StudioDevJob? {
        guard otherTab == nil, let job = leadJob, job.jobID == link.jobID else { return nil }
        return job
    }

    /// 일지에는 별도의 주제별 글 사본을 두지 않는다. 권한 회수와 복원은 timeline과 함께 일어난다.
    var flightEntries: [StudioFlightEntry] { StudioFlightEntry.entries(timeline) }

    private enum StatusFailure {
        case transient(String), unavailable(String)

        var message: String {
            switch self {
            case .transient(let message), .unavailable(let message): message
            }
        }
    }
    private var statusFailure: StatusFailure?
    var statusError: String? { statusFailure?.message }
    var transientStatusFailure: String? {
        if case .transient(let message)? = statusFailure { return message }
        return nil
    }
    private(set) var listError: String?
    /// 연결된 방에서 최신 상태를 읽지 못한 동안의 보내기·승인 차단 이유. 화면·초안·검토 창은 그대로 둔다.
    /// 가려진 동안의 명령은 `canReadRoom`이 막는다.
    var roomReadBlocker: String? { linkedRoom == nil ? nil : statusError ?? listError }
    var hasReadTimeline: Bool {
        otherTab == nil ? changes != nil : tabTimelineID == selectedTab
    }
    // 다시 고른 주제의 조회가 실패하면 대화 글만 복원한다. 옛 결정 카드는 복원하지 않는다.
    @ObservationIgnored private var leadHistory: [String: [StudioDevTimelineItem]] = [:]
    private(set) var timeline: [StudioDevTimelineItem] = []
    private(set) var changes: StudioDevChanges?
    /// 가장 최근 목록·상태 응답의 모델 목록. 아직 작업이 없는 New Project에만 쓴다.
    private(set) var catalog: [StudioDevModel] = []
    /// 가장 최근 목록 응답의 개발 준비 상태. readiness가 없는 이전 서버면 nil(모름)이고 동작을 바꾸지 않는다.
    private(set) var readiness: StudioDevReadiness?
    private(set) var loading = false
    private var commandError: String?
    private(set) var error: String? {
        get { commandError ?? listError }
        set { commandError = newValue }
    }
    private(set) var compaction: [String: StudioCompaction] = [:]
    /// 요청이 오가는 주제. 같은 주제에서 겹쳐 보내지 않는다.
    private(set) var inFlight: Set<String> = []
    private var texts: [String: String] = [:] { didSet { dropChangedSends(oldValue, texts, empty: "") } }
    /// 시작 선택·질문·실행자 카드의 쓰다 만 입력. 카드 뷰가 내려갔다 올라와도 남고, 바뀌어도 화면을 다시 그리지 않는다.
    @ObservationIgnored let cardDrafts = StudioCardDrafts()
    /// 입력창 자리(textKey)마다 붙인 보내지 않은 사진. 메모리에만 있다(계약 **개발실 사진**, StudioPhotos.swift).
    var photoDrafts: [String: [StudioPhoto]] = [:] { didSet { dropChangedSends(oldValue, photoDrafts, empty: []) } }
    /// 기록 사진의 축소본(작업·탭·사진 id). 메모리에만 두고 디스크에 쓰지 않는다.
    @ObservationIgnored var photoCache: [String: NSImage] = [:]
    /// "+" 버튼의 파일 고르기. 시험은 고른 파일을 돌려주는 대역을 넣는다.
    @ObservationIgnored var pickPhotoFiles: @MainActor () -> [URL] = StudioPhotoRules.openPanel
    private var choices: [String: Choice] = [:]
    /// 아직 작업이 없는 새 주제의 권한 모드. 없으면 사용자 승인(approve)이다.
    private var accessChoices: [String: String] = [:]

    // MARK: 세션 탭·보관 상태

    /// 주제마다 고른 탭. 없거나 그 탭이 목록에서 사라졌으면 주 탭이다.
    private var tabChoices: [String: String] = [:]
    /// 주 탭이 아닌 탭의 진행 기록과 그 세션의 대기 요청. tabTimelineID가 그 탭이다.
    private(set) var tabTimeline: [StudioDevTimelineItem] = []
    private(set) var tabQuestions: [StudioDevQuestionRequest] = []
    private(set) var tabTimelineID: String?
    /// 입력창이 새 탭(새 세션)의 첫 글을 받는 중인 주제.
    private(set) var composingTab: String?
    /// "진행 중인 작업을 멈추고 보관할까요?" 확인을 기다리는 주제.
    private(set) var archiveConfirmation: String?
    /// "개발팀장으로 고정"·"개발팀장 선택" 확인을 기다리는 직원.
    var pinCandidate: SettingsAgentSummary?
    /// 마지막으로 성공한 팀장 고정. 화면은 이 값이 바뀌면 담당을 새 팀장으로 바꾼다.
    private(set) var pinned: StudioPin?
    /// 열려 있는 푸시 검토 화면의 작업. 상단 Push 버튼과 흐름의 푸시 승인 카드가 같은 값을 연다.
    var reviewing: StudioDevJob?
    var search = ""
    var filter = TopicListFilter.all
    var agents: [SettingsAgentSummary] = []

    // MARK: 개발팀장(계약 "개발팀장과 외주")

    /// 이 서버의 개발팀장. 목록 응답의 lead 그대로이고, 없거나 이전 서버면 nil이다.
    private(set) var lead: StudioDevLead?
    /// 팀장 만들기 안내를 이 서버에서 닫았는가. 메모리에만 있다.
    var leadSetupDismissed = false
    /// 팀장 지정 요청이 오가는 중.
    private(set) var leadBusy = false
    /// lead 작업마다 고른 받는 쪽(lead 또는 paseo). 없으면 팀장이다.
    var recipients: [String: String] = [:] { didSet { dropChangedSends(oldValue, recipients, empty: "lead") } }
    /// 열려 있는 등록·부여 시트의 제안.
    var granting: StudioDevProposal?
    /// 개발실 화면이 떠 있는 중인가. 창이 가려지거나 최소화돼도 참이다.
    var visible = true {
        didSet {
            if roomScope != nil, !visible, oldValue {
                roomScope = UUID()
                loading = false
            }
        }
    }
    /// 현재 개발 입력칸에서 한글 등의 입력기 조합을 하는 중이다.
    var inputComposing = false
    @ObservationIgnored private var inputCompositionOwner: UUID?
    /// 사용자가 창을 보고 있는가(맨 앞). `visible`과 함께 참일 때만 고른 주제의 주의 변화를 알리지 않는다.
    @ObservationIgnored var windowSeen: @MainActor () -> Bool = { true }
    /// 작업마다 마지막으로 본 attention(""은 없음). 처음 본 값은 기준으로만 쓰고 알리지 않는다.
    @ObservationIgnored var attentions: [String: String] = [:]
    @ObservationIgnored let notifier: any StudioAttentionNotifier
    /// 일반 채팅의 "개발실에 맡기기" 초안함.
    @ObservationIgnored let inbox: StudioDevRoomInbox

    init(client: any StudioSessionClient, runner: StudioDevelopmentRunner? = nil,
         now: @escaping @Sendable () -> Date = { Date() },
         makeID: @escaping @Sendable () -> String = { UUID().uuidString },
         notifier: (any StudioAttentionNotifier)? = nil, inbox: StudioDevRoomInbox? = nil) {
        self.client = client
        self.runner = runner
        self.now = now
        self.makeID = makeID
        self.notifier = notifier ?? StudioSilentAttentionNotifier()
        self.inbox = inbox ?? StudioDevRoomInbox()
        TopicDeletionNotice.observe(self)
        runner?.refresh = { [weak self] in
            await self?.reload()
            await self?.refreshStatus()
        }
    }

    // MARK: 담당·서버

    func bindRoom(to identity: HeadDevRoomIdentity) {
        guard linkedRoom == nil else { return }
        linkedRoom = identity
        roomScope = UUID()
    }

    private func canReadRoom(_ scope: UUID?) -> Bool {
        scope == nil || (visible && roomScope == scope)
    }

    private func observeConnection(_ id: UUID?) {
        guard id != readingConnection else { return }
        readGeneration = UUID()
        readingConnection = id
        connectionID = nil
        timeline = []
        changes = nil
        leadHistory = [:]
        photoCache = [:]
        clearTabTimeline()
        listError = nil
        loading = false
    }

    func connectionEnded(_ id: UUID) {
        guard readingConnection == id else { return }
        observeConnection(nil)
        jobs = []
    }

    func acceptsRead(_ token: UUID) async -> Bool {
        guard token == readGeneration else { return false }
        let current = await client.deletionConnectionID()
        guard token == readGeneration else { return false }
        observeConnection(current)
        return token == readGeneration && current == connectionID
    }

    /// 담당이나 서버가 바뀌면 모든 화면 상태를 비우고 다시 불러온다. 이전 응답은 세대 값으로 무시한다.
    /// 연결만 바뀌었으면 비울지는 `reload()`가 정한다.
    func configure(developer: String?, server: String, client: (any StudioSessionClient)? = nil) async {
        let token = readGeneration
        let room = roomScope
        let id = await (client ?? self.client).deletionConnectionID()
        guard token == readGeneration, canReadRoom(room), !Task.isCancelled else { return }
        if let client { self.client = client }
        if developer != self.developer || server != self.server {
            self.developer = developer
            self.server = server
            dropWork()
        } else if client == nil, id == connectionID {
            return
        }
        observeConnection(id)
        // 설정에서 다시 열면 같은 연결이어도 화면을 떠난 동안 바뀐 목록을 갱신한다.
        await reload()
    }

    /// 쓰던 글·사진·결과를 모르는 요청까지 모든 화면 상태를 비우고 연결한 서버를 잊는다.
    func dropWork() {
        generation = UUID()
        responseOrder = StudioJobResponseOrder()
        latestModelEvidenceRequest = 0
        readGeneration = UUID()
        readingConnection = nil
        connectionID = nil
        dbEpoch = nil
        deletedJobs = []
        deletedTopics = []
        leadHistory = [:]
        listError = nil
        photoCache = [:]
        photoDrafts = [:]
        cardDrafts.clear()
        pendingIDs = [:]
        pendingSends = [:]
        pendingCreates = [:]
        jobs = []; drafts = []; selectedID = nil; timeline = []; changes = nil; catalog = []; readiness = nil
        error = nil; compaction = [:]; inFlight = []; texts = [:]; choices = [:]; accessChoices = [:]
        search = ""; filter = .all; loading = false; reviewing = nil
        lead = nil; leadSetupDismissed = false; leadBusy = false; recipients = [:]; granting = nil; attentions = [:]
        tabChoices = [:]; clearTabTimeline(); composingTab = nil; archiveConfirmation = nil; pinCandidate = nil
        inputCompositionOwner = nil
        inputComposing = false
    }

    /// 입력칸이 먼저 조합 내용을 초안에 남기고 자기 보호를 해제한다. 옛 입력칸의 해제는 새 입력칸에 적용하지 않는다.
    func updateInputComposition(owner: UUID, composing: Bool) {
        if composing {
            guard visible else { return }
            inputCompositionOwner = owner
            if !inputComposing { inputComposing = true }
        } else if inputCompositionOwner == owner {
            inputCompositionOwner = nil
            inputComposing = false
        }
    }

    var hasUnsentWork: Bool {
        texts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || photoDrafts.values.contains { !$0.isEmpty } || !cardDrafts.isEmpty
    }

    var protectsRoom: Bool {
        visible || inputComposing || composingTab != nil || reviewing != nil || granting != nil
            || archiveConfirmation != nil || !inFlight.isEmpty
            || texts.values.contains { !$0.isEmpty } || photoDrafts.values.contains { !$0.isEmpty }
            || !cardDrafts.isEmpty
    }

    // MARK: 목록

    var rows: [TopicRowData] {
        drafts.map { draft in
            let text = texts[draft.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return TopicRowData(id: draft.id, title: "새 프로젝트",
                                preview: text.isEmpty ? "첫 메시지를 보내면 작업이 만들어져요." : Self.title(text),
                                completed: false, busy: inFlight.contains(draft.id))
        } + jobs.map { job in
            // 사용자 결정이 필요한 작업은 목록의 진행 표시(맥박)와 미리보기 앞 글로 드러낸다. 보관된 주제는 진행 표시가 없다.
            let archived = job.isArchived
            let mark = archived ? nil : Self.attentionLabel(job.attention)
            return TopicRowData(id: job.jobID, title: job.title,
                                preview: mark.map { $0 + " · " + job.preview } ?? job.preview,
                                completed: job.completed || job.finished, busy: !archived && (job.busy || (mark != nil && !job.completed)),
                                archived: archived)
        }
    }

    /// 개발실 목록의 탭: 전체·진행·완료·보관(짧은 표기).
    static let topicFilters: [TopicListFilter] = [.all, .active, .completed, .archived]

    var selectedJob: StudioDevJob? { jobs.first { $0.jobID == selectedID } }
    var selectedDraft: StudioDraftTopic? { drafts.first { $0.id == selectedID } }

    /// 상세만 주는 값은 같은 작업·선택·주 세션의 목록 갱신 동안 유지한다.
    var currentModelEvidence: StudioModelEvidence {
        guard let observation = primaryModelObservation, observation.read == detailRead else { return StudioModelEvidence() }
        let evidence = observation.value
        let gauge = evidence.usageGauge.flatMap { $0.canDisplay(at: now()) ? $0 : nil }
        return StudioModelEvidence(execution: evidence.execution, usageGauge: gauge)
    }

    /// 목록을 다시 받는다. 연결이 바뀌었으면 먼저 DB 번호로 같은 서버인지 본다. 같으면 쓰던 것을 그대로 두고 다르면 비운다.
    /// 읽지 못하면 연결 번호도 그대로 두어 다음에 다시 확인한다.
    func reload() async {
        guard let room = roomScope else {
            await fetchOverview(room: nil)
            return
        }
        let generation = generation
        while canReadRoom(room), let pending = roomOverview {
            let joins = pending.scope == room && pending.generation == generation
            await pending.task.value
            guard !joins, !Task.isCancelled, generation == self.generation else { return }
        }
        guard canReadRoom(room) else { return }
        let task = Task {
            defer { roomOverview = nil }
            guard generation == self.generation else { return }
            await fetchOverview(room: room)
        }
        roomOverview = (room, generation, task)
        await task.value
    }

    private func fetchOverview(room: UUID?) async {
        guard let developer, canReadRoom(room) else { return }
        var token = readGeneration
        var evidenceRead: DetailRead?
        var overviewRequest: UInt64?
        loading = true
        do {
            let current = await client.deletionConnectionID()
            guard token == readGeneration, canReadRoom(room) else { return }
            observeConnection(current)
            token = readGeneration
            loading = true
            let reconnecting = current != connectionID
            if reconnecting {
                let epoch = try await client.dbEpoch()
                guard token == readGeneration, canReadRoom(room) else { return }
                if let dbEpoch, dbEpoch != epoch {
                    dropWork()
                    observeConnection(current)
                    token = readGeneration
                    loading = true
                }
                connectionID = current
                dbEpoch = epoch
                error = nil
            }
            let requested = Set(jobs.map(\.jobID))
            // 목록·모델·준비 상태를 한 번의 list로 받는다.
            let request = responseOrder.issue()
            evidenceRead = detailRead
            overviewRequest = request
            let overview = try await client.overview(developer: developer)
            let latest = await client.deletionConnectionID()
            guard token == readGeneration, canReadRoom(room) else { return }
            loading = false
            guard latest == connectionID else {
                observeConnection(latest)
                return
            }
            listError = nil
            readiness = overview.readiness
            lead = overview.lead
            let listed = linkedJobID.map { id in overview.jobs.filter { $0.jobID == id } } ?? overview.jobs
            if linkedRoom != nil, !listed.allSatisfy(validateRoomJob) { return }
            let returned = Set(listed.map(\.jobID))
            if let evidenceRead, !returned.contains(evidenceRead.jobID) {
                applyModelEvidence(nil, read: evidenceRead, request: request)
            }
            // 연결된 방에서는 일시적인 목록 누락만으로 짝을 삭제하지 않는다. 삭제와 접근 거부는 별도로 반영한다.
            let missing = jobs.filter {
                $0.jobID != linkedJobID && requested.contains($0.jobID) && !returned.contains($0.jobID)
                    && !responseOrder.superseded($0.jobID, request: request)
            }
            let lostSelection = missing.contains { $0.jobID == selectedID }
            for job in missing {
                discard(job)
                if let connectionID {
                    TopicDeletionNotice(connectionID: connectionID, topicID: job.topicID, jobID: job.jobID).post(from: self)
                }
            }
            // 삭제 후 재조회하는 사이 만든 작업은 이 응답보다 새롭다. 선택과 입력 중인 글도 함께 지킨다.
            let created = jobs.filter { !returned.contains($0.jobID) }
            let previousJobs = Dictionary(jobs.map { ($0.jobID, $0) }, uniquingKeysWith: { a, _ in a })
            let refreshed = listed.compactMap { job -> StudioDevJob? in
                guard !wasDeleted(job) else { return nil }
                return responseOrder.accept(job, request: request) ? job : previousJobs[job.jobID]
            }
            let first = apply(created + refreshed)
            if lostSelection, selectedID == nil { selectedID = TopicResults(rows, search: search).rows(filter).first?.id }
            if catalog.isEmpty, !overview.models.isEmpty { catalog = overview.models }
            syncRunner()
            if first || ((reconnecting || lostSelection) && selectedJob != nil) { await refreshStatus() }
        } catch {
            guard token == readGeneration else { return }
            if let id = linkedJobID {
                let latest = await client.deletionConnectionID()
                guard token == readGeneration else { return }
                guard latest == readingConnection else {
                    observeConnection(latest)
                    return
                }
                if revokeRoomAccess(error, jobID: id) { return }
            }
            guard canReadRoom(room) else { return }
            if let evidenceRead, let overviewRequest {
                applyModelEvidence(nil, read: evidenceRead, request: overviewRequest)
            }
            loading = false
            listError = "개발 작업 목록을 읽지 못했어요."
        }
    }

    /// 보내기 직전에 부른다. 연결이 바뀌었으면 목록을 다시 받으며 같은 서버인지 확인한다. 확인하지 못했거나 비웠으면 거짓이다.
    private func confirmServer() async -> Bool {
        let token = generation
        if await client.deletionConnectionID() == connectionID { return token == generation }
        await reload()
        let current = await client.deletionConnectionID()
        return token == generation && current == connectionID
    }

    /// 처음 고른 작업이 생기면 참을 돌려 상태를 불러오게 한다.
    private func apply(_ list: [StudioDevJob]) -> Bool {
        jobs = list
        list.forEach(observeAttention)
        list.forEach(pruneTab)
        list.forEach { cardDrafts.settle($0) }
        if let models = list.first(where: { !$0.models.isEmpty })?.models { catalog = models }
        // 응답을 잃은 create가 실제로 만들어졌으면 같은 request_id의 작업으로 바꾼다.
        for draft in drafts {
            if let pending = pendingCreates[draft.id], let job = list.first(where: { $0.requestID == pending.requestID }) {
                adopt(draft: draft.id, job: job)
            }
        }
        // 저절로 고르는 첫 주제는 보관되지 않은 것이다(보관된 주제는 보관 탭에서 직접 고른다).
        if selectedID == nil, drafts.isEmpty, filter != .archived,
           let first = TopicResults(rows, search: search).rows(filter).first {
            selectedID = first.id
            return true
        } else if selectedID != nil, selectedJob == nil, selectedDraft == nil {
            selectedID = nil
            timeline = []
            changes = nil
            clearTabTimeline()
        }
        return false
    }

    func select(_ id: String) async {
        guard linkedJobID == nil || id == linkedJobID else { return }
        guard id != selectedID, rows.contains(where: { $0.id == id }) else { return }
        selectedID = id
        timeline = []
        changes = nil
        clearTabTimeline()
        composingTab = nil
        error = nil
        if selectedJob != nil { await refreshStatus() }
    }

    // MARK: 주제 삭제

    func deletionTarget(for id: String, isCurrent: @escaping @MainActor () -> Bool = { true }) -> TopicDeletionTarget? {
        guard let job = jobs.first(where: { $0.jobID == id }) else { return nil }
        let token = generation
        let connection = connectionID
        var confirming = false
        var note: (@MainActor () async -> String?)?
        if let topicID = job.topicID {
            note = { [client] in await client.keptArtifactsText(topicID: topicID) }
        }
        return TopicDeletionTarget(id: id, title: job.title, detail: "개발 작업 \(id) · \(job.developer)", note: note) { [weak self] in
            guard !confirming else { return }
            confirming = true
            Task { @MainActor [weak self] in
                defer { confirming = false }
                guard let self else { return }
                let current = await self.client.deletionConnectionID()
                guard self.generation == token, isCurrent(), self.connectionID == connection,
                      let connection, current == connection, self.developer == job.developer,
                      self.jobs.first(where: { $0.jobID == id }) == job else {
                    if self.generation == token, isCurrent(), let current, current != self.connectionID {
                        await self.reload()
                    }
                    self.error = "연결이나 작업이 바뀌었어요. 삭제할 주제를 다시 확인하세요."
                    return
                }
                await self.delete(job, connection: connection)
            }
        }
    }

    private func delete(_ job: StudioDevJob, connection: UUID) async {
        let id = job.jobID
        guard canReadRoom(roomScope) else { return }
        guard !inFlight.contains(id), compaction[id]?.pending != true, reviewing?.jobID != id,
              !job.busy, !["queued", "running", "unknown"].contains(job.state), !job.isCheckingPush,
              job.questions.isEmpty, job.tabs?.contains(where: { $0.isRunning || $0.pending > 0 || $0.state == "unknown" }) != true,
              selectedID != id || visibleTabQuestions.isEmpty else {
            error = "진행 중이거나 응답을 기다리는 작업은 삭제할 수 없어요."
            return
        }
        guard job.can("delete") else {
            error = "이 서버나 현재 작업 상태에서는 주제를 삭제할 수 없어요."
            return
        }
        let notice = TopicDeletionNotice(connectionID: connection, topicID: job.topicID, jobID: id)
        guard notice.begin() else {
            error = "다른 창에서 이 주제를 삭제하고 있어요."
            return
        }
        defer { notice.finish() }
        let token = generation
        let client = client
        inFlight.insert(id)
        defer { if token == generation { inFlight.remove(id) } }
        error = nil
        do {
            try await client.delete(requestID: makeID(), job: job, connectionID: connection)
        } catch {
            guard token == generation, !wasDeleted(job) else { return }
            if revokeRoomAccess(error, jobID: id, reading: false) { return }
            // 응답을 잃거나 이미 없는 작업이면 삭제를 다시 보내지 않고 같은 연결의 전체 목록을 확인한다.
            switch error as? HejoError {
            case nil, .connectionFailed?, .decoding?, .unexpected?, .notFound?, .internalError?, .http(404, _)?, .http(500..., _)?:
                self.error = "삭제 결과를 확인하지 못했어요. 연결을 확인하고 다시 불러오세요."
                guard await client.deletionConnectionID() == connection,
                      let list = try? await client.jobs(developer: job.developer),
                      await client.deletionConnectionID() == connection, token == generation else { return }
                if let current = list.first(where: { $0.jobID == id }) {
                    replace(current)
                    self.error = "작업이 삭제되지 않았어요. 다시 확인하세요."
                    return
                }
                self.error = "이미 삭제된 작업이라 목록을 갱신했어요."
            default:
                self.error = Self.message(error)
                if Self.isConflict(error) { await reload() }
                return
            }
        }
        notice.post(from: self)
        topicWasDeleted(notice)
    }

    private func wasDeleted(_ job: StudioDevJob) -> Bool {
        deletedJobs.contains(job.jobID) || job.topicID.map(deletedTopics.contains) == true
    }

    func topicWasDeleted(_ notice: TopicDeletionNotice) {
        guard notice.connectionID == connectionID else { return }
        if let id = notice.jobID { deletedJobs.insert(id) }
        if let id = notice.topicID { deletedTopics.insert(id) }
        guard let job = jobs.first(where: { wasDeleted($0) }) else { return }
        let selected = selectedID == job.jobID
        discard(job)
        if selected { selectedID = TopicResults(rows, search: search).rows(filter).first?.id }
        let token = generation
        let next = selectedID
        Task { [weak self] in
            guard let self, token == self.generation else { return }
            await self.reload()
            if selected, token == self.generation, next == self.selectedID { await self.refreshStatus() }
        }
    }

    private func discard(_ job: StudioDevJob) {
        let id = job.jobID
        responseOrder.discard(id)
        deletedJobs.insert(id)
        if let topicID = job.topicID { deletedTopics.insert(topicID) }
        jobs.removeAll { $0.jobID == id }
        texts = texts.filter { $0.key != id && !$0.key.hasPrefix(id + "|") }
        photoDrafts = photoDrafts.filter { $0.key != id && !$0.key.hasPrefix(id + "|") }
        photoCache = photoCache.filter { !$0.key.hasPrefix(id + "|") }
        leadHistory[id] = nil
        cardDrafts.clear(job: id)
        pendingIDs = pendingIDs.filter {
            let parts = $0.key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            return parts.count != 3 || parts[1] != id
        }
        pendingSends = pendingSends.filter { $0.key != id && !$0.key.hasPrefix(id + "|") }
        inFlight.remove(id)
        compaction[id] = nil
        choices[id] = nil
        accessChoices[id] = nil
        tabChoices[id] = nil
        recipients[id] = nil
        attentions[id] = nil
        if archiveConfirmation == id { archiveConfirmation = nil }
        if reviewing?.jobID == id { reviewing = nil }
        if selectedID == id {
            granting = nil
            composingTab = nil
            clearTabTimeline()
            timeline = []
            changes = nil
            selectedID = nil
        }
    }

    /// 비어 있는 새 주제가 이미 있으면 그것을 고른다. 서버 호출은 첫 전송 때 한 번만 한다.
    func newProject() {
        guard developer != nil else { return }
        if let empty = drafts.first(where: {
            (texts[$0.id] ?? "").isEmpty && photoDrafts[$0.id]?.isEmpty != false && pendingCreates[$0.id] == nil
        }) {
            selectedID = empty.id
        } else {
            let draft = StudioDraftTopic(id: "draft-" + makeID())
            drafts.insert(draft, at: 0)
            selectedID = draft.id
        }
        timeline = []
        changes = nil
        clearTabTimeline()
        composingTab = nil
        error = nil
    }

    // MARK: 개발 준비 상태와 대화 모드

    static let chatModeNote = "대화 모드는 직원 기본 설정을 써요"
    static let chatPushBlocker = "개발 준비가 안 돼 대화 모드에서는 푸시할 수 없어요"

    /// 서버가 준비되지 않았다고 알린 경우만 참. readiness가 없으면(이전 서버) 모름으로 보고 거짓이다.
    var notReady: Bool { readiness.map { !$0.isReady } ?? false }

    /// 고른 주제가 대화 모드인가. 작업은 서버의 mode를, 아직 작업이 없는 새 주제는 준비 상태를 따른다.
    var chatMode: Bool {
        if let job = selectedJob { return job.isChat }
        return selectedDraft != nil && notReady
    }

    /// 서버가 준 안내 주소 중 https이고 호스트가 있는 것만. 앱이 주소를 만들거나 바꾸지 않는다.
    var guideURL: URL? {
        guard let text = readiness?.guideURL, let url = URL(string: text),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// "다시 확인": 목록과 준비 상태를 다시 받는다.
    func recheckReadiness() async {
        error = nil
        await reload()
    }

    // MARK: 초안

    /// 주제(그리고 그 주제의 탭·새 탭)마다 따로 두는 보내지 않은 글. 메모리에만 있다.
    var text: String {
        get { textKey.flatMap { texts[$0] } ?? "" }
        set { if let textKey { texts[textKey] = newValue } }
    }

    /// 입력창 글의 자리. 주 탭은 주제 id, 다른 탭은 주제와 탭, 새 탭의 첫 글은 따로 둔다.
    var textKey: String? {
        guard let selectedID else { return nil }
        if composingNewTab { return selectedID + "|new" }
        if let tab = otherTab { return selectedID + "|tab|" + tab.id }
        return selectedID
    }

    func draftText(_ id: String) -> String { texts[id] ?? "" }

    /// 사진을 붙이지 못한 이유를 알림 줄에 보인다(StudioPhotos.swift).
    func notePhoto(_ reason: String) { error = reason }

    func setBeneficiary(_ profile: String) {
        guard let index = drafts.firstIndex(where: { $0.id == selectedID }),
              agents.contains(where: { $0.profile == profile }) else { return }
        drafts[index].beneficiary = profile
    }

    func setTarget(_ target: String) {
        guard let index = drafts.firstIndex(where: { $0.id == selectedID }),
              Self.targets.contains(where: { $0.id == target }) else { return }
        drafts[index].target = target
    }

    // MARK: 모델·추론·사용률

    /// 작업의 models, 아직 작업이 없으면 가장 최근 서버 응답의 models. 앱에 내장한 목록은 없다.
    var availableModels: [StudioDevModel] {
        if let job = selectedJob { return job.models }
        return selectedDraft == nil || chatMode ? [] : catalog
    }

    var selectedModel: StudioDevModel? {
        let models = availableModels
        let id = selectedID.flatMap { choices[$0]?.model } ?? selectedJob?.model
        return models.first { $0.id == id } ?? models.first
    }

    var availableReasoning: [StudioDevModel.Reasoning] { selectedModel?.reasoning ?? [] }

    var selectedReasoning: StudioDevModel.Reasoning? {
        let levels = availableReasoning
        let choice = selectedID.flatMap { choices[$0] }
        let fallback = choice?.model == nil || choice?.model == selectedJob?.model ? selectedJob?.reasoning : nil
        let id = choice?.reasoning ?? fallback ?? selectedModel?.defaultReasoning
        return levels.first { $0.id == id } ?? levels.first { $0.id == selectedModel?.defaultReasoning } ?? levels.first
    }

    func chooseModel(_ id: String) {
        guard let selectedID, availableModels.contains(where: { $0.id == id }) else { return }
        choices[selectedID] = Choice(model: id, reasoning: nil)
    }

    func chooseReasoning(_ id: String) {
        guard let selectedID, availableReasoning.contains(where: { $0.id == id }) else { return }
        choices[selectedID] = Choice(model: selectedModel?.id, reasoning: id)
    }

    /// 검증된 사용량만. 원본이 없거나 분모가 0이면 nil이고 숫자를 보이지 않는다.
    var usage: Double? { selectedJob?.usage?.fraction }

    // MARK: 허용 여부와 이유

    /// 주제도 새 프로젝트 초안도 고르지 않았을 때의 입력창 안내.
    static let noTopicNote = "왼쪽에서 주제를 고르거나 + New Project로 시작하세요."

    var sendBlocker: String? {
        if let roomReadBlocker { return roomReadBlocker }
        guard developer != nil else { return "개발 담당 직원을 먼저 선택하세요." }
        guard let selectedID else { return Self.noTopicNote }
        if inFlight.contains(selectedID) { return "요청을 처리하는 중이에요." }
        if let draft = selectedDraft {
            // 대화 모드 생성은 모델 목록을 요구하지 않는다(모델·추론은 직원 기본 설정).
            if catalog.isEmpty, !notReady { return "서버에서 개발 모델 목록을 받지 못해 보낼 수 없어요." }
            if draft.beneficiary == nil { return "만든 결과를 쓸 직원을 고르세요." }
            return nil
        }
        guard let job = selectedJob else { return Self.noTopicNote }
        if job.isArchived { return Self.archivedNote }
        if composingNewTab { return tabCreateBlocker }
        if job.completed { return "완료된 작업이에요. 다시 열면 이어서 보낼 수 있어요." }
        if !job.can("message") {
            return switch job.state {
            case "paused": "일시정지된 작업이에요. 재개하면 보낼 수 있어요."
            case "cancelled": "취소된 작업이에요."
            case "unknown": "작업 상태를 확인할 수 없어 보낼 수 없어요."
            default: "지금은 이 작업에 메시지를 보낼 수 없어요."
            }
        }
        // 다른 탭에는 글만 보낸다(그 세션 설정 그대로). 팀장에게 보내는 글도 개발 모델 목록이 필요 없다.
        if otherTab != nil { return nil }
        if job.models.isEmpty, !job.isChat, !(job.isLead && recipient(for: job) == "lead") {
            return "서버에서 개발 모델 목록을 받지 못해 보낼 수 없어요."
        }
        return nil
    }

    var canSend: Bool {
        // 붙인 사진을 실을 수 없는 자리(예: 받는 쪽을 팀장으로 바꿈)면 사진을 지울 때까지 보내지 않는다.
        sendBlocker == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (photos.isEmpty || photoBlocker == nil)
    }

    var stopCommand: StudioJobControl? {
        guard let job = selectedJob else { return nil }
        if job.can("pause") { return .pause }
        if job.can("cancel") { return .cancel }
        return nil
    }

    var completionBlocker: String? {
        guard let job = selectedJob else { return "작업이 만들어진 뒤에 완료 처리할 수 있어요." }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        if job.isArchived { return Self.archivedNote }
        if job.completed { return job.can("reopen") ? nil : "지금은 다시 열 수 없어요." }
        if job.can("complete") { return nil }
        return job.busy ? "진행 중인 작업은 멈춘 뒤 완료 처리할 수 있어요." : "지금 상태에서는 완료 처리할 수 없어요."
    }

    var compactBlocker: String? {
        guard let job = selectedJob else { return "작업이 만들어진 뒤에 압축할 수 있어요." }
        if compaction[job.jobID]?.pending == true { return "대화 압축을 기다리는 중이에요." }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        if job.busy { return "작업이 쉬고 있을 때만 대화를 압축할 수 있어요." }
        if !job.can("compact") { return "지금 상태에서는 서버가 대화 압축을 받지 않아요." }
        return nil
    }

    var pushBlocker: String? {
        guard let job = selectedJob else { return "작업을 고르면 푸시를 검토할 수 있어요." }
        if let roomReadBlocker { return roomReadBlocker }
        if job.isArchived { return Self.archivedNote }
        if job.isChat { return Self.chatPushBlocker }
        if job.isCheckingPush { return StudioPushReviewModel.checkingNote }
        return job.can("prepare_push") ? nil : "지금 상태에서는 푸시를 준비할 수 없어요."
    }

    var resumeBlocker: String? {
        guard let job = selectedJob else { return "작업을 고르면 재개할 수 있어요." }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        if job.isArchived { return Self.archivedNote }
        return job.can("resume") ? nil : "지금 상태에서는 재개할 수 없어요."
    }

    var canResume: Bool { resumeBlocker == nil }

    // MARK: 보관(계약 archive·unarchive)

    static let archivedNote = "보관된 작업이에요. 보관 해제하면 이어서 할 수 있어요."
    static let archiveOldServerNote = "서버 플러그인을 업데이트하면 보관할 수 있어요"
    static let archivePushNote = "푸시 결과를 확인한 뒤 보관할 수 있어요"

    /// 보관 버튼을 누를 수 없는 이유(AC-3.8, 위에서부터 먼저 맞는 것 하나). nil이면 누를 수 있다.
    var archiveBlocker: String? {
        guard let job = selectedJob else { return "작업이 만들어진 뒤에 보관할 수 있어요." }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        if job.archived == true { return job.can("unarchive") ? nil : "지금은 보관 해제할 수 없어요." }
        if job.archived == nil { return Self.archiveOldServerNote }
        return job.isCheckingPush ? Self.archivePushNote : nil
    }

    /// 진행 중이거나 실행 중인 탭이 있으면 보관 전에 확인을 받는다.
    nonisolated static func archiveNeedsConfirmation(_ job: StudioDevJob) -> Bool {
        job.busy || job.tabs?.contains(where: \.isRunning) == true
    }

    /// 보관 처리·보관 해제. 진행 중인 주제는 확인 알림을 먼저 띄우고 아무것도 보내지 않는다.
    func toggleArchive() async {
        guard let job = selectedJob, archiveBlocker == nil else { return }
        if job.isArchived {
            await control(.unarchive, job)
        } else if Self.archiveNeedsConfirmation(job) {
            archiveConfirmation = job.jobID
        } else {
            await control(.archive, job)
        }
    }

    /// 확인 알림의 "멈추고 보관". 알림을 띄운 그 주제만 보관한다.
    func confirmArchive(_ jobID: String) async {
        guard archiveConfirmation == jobID || archiveConfirmation == nil else { return }
        archiveConfirmation = nil
        guard let job = jobs.first(where: { $0.jobID == jobID }), !job.isArchived, job.can("archive") else { return }
        await control(.archive, job)
    }

    func cancelArchive() { archiveConfirmation = nil }

    var notice: String? {
        guard let job = selectedJob else { return nil }
        if job.isCheckingPush { return StudioPushReviewModel.checkingNote }
        if let text = compaction[job.jobID]?.notice { return text }
        return switch job.state {
        case "failed": "작업이 실패했어요."
        case "unknown": "작업 상태를 확인할 수 없어요. 새 요청은 막아 두었어요."
        default: nil
        }
    }

    // MARK: 전송

    func send() async {
        guard canReadRoom(roomScope), let topic = selectedID, let slot = textKey, let developer, sendBlocker == nil else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let sentPhotos = photos
        guard sentPhotos.isEmpty || photoBlocker == nil else { return }
        let uploads = sentPhotos.map(\.upload)
        if let job = selectedJob {
            // 상태를 읽는 동안 다시 눌러도 또 보내지 않게 글을 먼저 비운다.
            let token = generation
            guard let answer = await perform(slot, job: job, request(body, images: uploads, to: job)),
                  token == generation else { return }
            clearPhotos(slot, sent: sentPhotos)
            if texts[slot]?.trimmingCharacters(in: .whitespacesAndNewlines) == body { texts[slot] = nil }
            if let tab = answer.tab {
                if composingTab == job.jobID { composingTab = nil }
                tabChoices[job.jobID] = tab
                if selectedID == job.jobID { clearTabTimeline() }
            }
            if selectedID == job.jobID { await refreshStatus() }
            return
        }
        let token = generation
        // 대화 모드 생성은 model·reasoning(직원 기본 설정을 쓴다)과 권한 모드(파일 범위가 없다)를 싣지 않는다.
        let model = chatMode ? nil : selectedModel?.id
        let reasoning = chatMode ? nil : selectedReasoning?.id
        let access = selectedAccess
        inFlight.insert(topic)
        let confirmed = await confirmServer()
        guard token == generation else { return }
        // 확인하며 받은 목록에 앞서 보낸 요청의 작업이 있으면 초안은 이미 그 작업으로 바뀌었다.
        guard confirmed, let draft = drafts.first(where: { $0.id == topic }), let beneficiary = draft.beneficiary else {
            inFlight.remove(topic)
            return
        }
        error = nil
        let requestID = pendingCreates[topic]?.requestID ?? makeID()
        let sent = (requestID: requestID, body: body, photoIDs: Set(sentPhotos.map(\.id)))
        if pendingCreates[topic] == nil { pendingCreates[topic] = sent }
        do {
            let job = try await client.create(requestID: requestID, developer: developer, beneficiary: beneficiary,
                                              target: draft.target, title: Self.title(body), prompt: body,
                                              model: model, reasoning: reasoning, access: access, images: uploads)
            guard token == generation else { return }
            inFlight.remove(topic)
            guard pendingCreates[topic] != nil else { return }
            pendingCreates[topic] = sent
            adopt(draft: draft.id, job: job)
            if selectedID == job.jobID { await refreshStatus() }
        } catch {
            guard token == generation else { return }
            defer { if token == generation { inFlight.remove(topic) } }
            guard pendingCreates[topic] != nil else { return }
            self.error = Self.message(error)
            if Self.answered(error) {
                if Self.isConflict(error) || Self.isUnavailable(error) { await reload() }
                // 503이면 만들어졌는지 모르므로 같은 request_id를 남긴다.
                if token == generation, !Self.isUnavailable(error) { pendingCreates[topic] = nil }
            }
        }
    }

    /// 지금 입력창 자리에서 작업에 글을 보내는 동작. 고른 모델·추론·받는 쪽과 작업의 revision을 붙잡아 다시 불러도 본문이 같다.
    private func request(_ body: String, images: [StudioDevImageUpload],
                         to job: StudioDevJob) -> @MainActor (String) async throws -> Answer {
        let client = client
        let model = selectedModel?.id
        let reasoning = selectedReasoning?.id
        if composingNewTab {
            // 새 탭: 그 주제의 작업 공간에 새 세션을 만들며 첫 글을 보낸다. 주 탭에서 고른 모델·추론을 싣는다.
            return { requestID in
                let created = try await client.createTab(requestID: requestID, job: job, prompt: body, model: model,
                                                         reasoning: reasoning, images: images)
                return (created.job, created.tab)
            }
        }
        if let tab = otherTab {
            // 다른 탭에는 글만 보낸다(그 세션 설정 그대로).
            return { requestID in
                (try await client.send(requestID: requestID, job: job, text: body, tab: tab.id, images: images), nil)
            }
        }
        if job.isLead {
            // lead 작업은 받는 쪽(팀장·Paseo)을 함께 싣는다. 팀장에게는 model·reasoning이 null이다(직원 기본 설정을 쓴다).
            let to = recipient(for: job)
            return { requestID in
                (try await client.send(requestID: requestID, job: job, text: body, model: to == "lead" ? nil : model,
                                       reasoning: to == "lead" ? nil : reasoning, to: to, images: images), nil)
            }
        }
        // 대화 모드도 model·reasoning이 null이다.
        return { requestID in
            (try await client.send(requestID: requestID, job: job, text: body, model: job.isChat ? nil : model,
                                   reasoning: job.isChat ? nil : reasoning, images: images), nil)
        }
    }

    /// 글·사진·받는 쪽이 바뀐 자리의 보내기를 버린다. 그 뒤에 보내는 글은 새 요청이다.
    private func dropChangedSends<Value: Equatable>(_ old: [String: Value], _ new: [String: Value], empty: Value) {
        pendingSends = pendingSends.filter { old[$0.key] ?? empty == new[$0.key] ?? empty }
    }

    /// 보내기와 탭 멈춤 공통. 열쇠에 남은 요청이 있으면 그것을 그대로 다시 부르고, 결과를 알 때까지 남긴다.
    /// 담당·서버가 바뀐 뒤의 응답은 버린다.
    private func perform(_ key: String, job: StudioDevJob,
                         _ call: @escaping @MainActor (String) async throws -> Answer) async -> Answer? {
        let room = roomScope
        guard canReadRoom(room), !inFlight.contains(job.jobID) else { return nil }
        let token = generation
        let send = pendingSends[key] ?? { [requestID = makeID()] in try await call(requestID) }
        pendingSends[key] = send
        inFlight.insert(job.jobID)
        guard await confirmServer(), canReadRoom(room) else {
            if token == generation { inFlight.remove(job.jobID) }
            return nil
        }
        error = nil
        do {
            let request = responseOrder.issue()
            let answer = try await send()
            guard token == generation else { return nil }
            guard answer.job.jobID == job.jobID else { throw HejoError.decoding("보낸 작업과 다른 작업의 응답") }
            guard validateRoomJob(answer.job) else { return nil }
            pendingSends[key] = nil
            inFlight.remove(job.jobID)
            replace(answer.job, request: request)
            return answer
        } catch {
            guard token == generation else { return nil }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
            return nil
        }
    }

    // MARK: 제어

    func stop() async {
        guard let job = selectedJob else { return }
        // 다른 탭은 그 세션만 멈춘다(tab_stop). 주 세션은 tab_stop을 받지 않으므로 기존 pause·cancel이다.
        if let tab = otherTab, !tab.main {
            await stopTab(job, tab: tab)
            return
        }
        guard let command = stopCommand else {
            error = "지금은 이 작업을 멈출 수 없어요."
            return
        }
        await control(command, job)
    }

    func resume() async {
        guard let job = selectedJob, job.can("resume") else { return }
        await control(.resume, job)
    }

    func toggleCompletion() async {
        guard let job = selectedJob, completionBlocker == nil else { return }
        await control(job.completed ? .reopen : .complete, job)
    }

    private func control(_ command: StudioJobControl, _ job: StudioDevJob) async {
        guard canReadRoom(roomScope), job.can(command.rawValue), !inFlight.contains(job.jobID) else { return }
        let token = generation
        let key = "\(command.rawValue)|\(job.jobID)|\(job.revision)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let updated = try await client.control(command, requestID: requestID, job: job)
            guard token == generation else { return }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            guard replace(updated, request: request) else { return }
            if command == .archive, updated.isArchived, selectedID == updated.jobID {
                // 보관된 주제는 선택이 풀리고 보관 탭에서만 보인다.
                selectedID = nil
                timeline = []
                changes = nil
                clearTabTimeline()
                composingTab = nil
            } else if selectedID == updated.jobID {
                await refreshStatus()
            }
        } catch {
            guard token == generation else { return }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
        }
    }

    // MARK: 세션 탭(계약 job.tabs, tab_create, tab_stop)

    /// 그 탭 세션의 실행만 멈춘다. 주제 state는 서버가 바꾸지 않는다.
    private func stopTab(_ job: StudioDevJob, tab: StudioTabItem) async {
        guard job.can("tab_stop") else {
            error = "지금은 이 탭을 멈출 수 없어요."
            return
        }
        let key = "\(job.jobID)|tab_stop|\(job.revision)|\(tab.id)"
        let answer = await perform(key, job: job) { [client] requestID in
            (try await client.stopTab(requestID: requestID, job: job, tab: tab.id), nil)
        }
        if answer != nil, selectedID == job.jobID { await refreshStatus() }
    }

    /// 고른 주제의 탭 목록. 이전 서버(tabs 없음)는 비어 있다. 팀장 주제는 앱이 첫 탭 "팀장"을 더한다.
    var tabItems: [StudioTabItem] { selectedJob.map(Self.tabItems) ?? [] }

    nonisolated static let leadTabID = "hejo-lead"
    nonisolated static let leadTabTitle = "팀장"

    nonisolated static func tabItems(_ job: StudioDevJob) -> [StudioTabItem] {
        guard let tabs = job.tabs else { return [] }
        let sessions = tabs.map {
            StudioTabItem(id: $0.id, title: $0.title, running: $0.isRunning, pending: $0.pending, main: $0.main, lead: false)
        }
        guard job.isLead else { return sessions }
        let lead = StudioTabItem(id: leadTabID, title: leadTabTitle, running: job.busy, pending: job.questions.count,
                                 main: false, lead: true)
        return [lead] + sessions
    }

    /// 주 탭: 팀장 주제는 "팀장" 탭, 그 밖은 main 탭. 탭이 없으면 nil(지금 화면 그대로).
    nonisolated static func primaryTab(_ job: StudioDevJob) -> String? {
        guard let tabs = job.tabs else { return nil }
        return job.isLead ? leadTabID : tabs.first(where: \.main)?.id
    }

    /// 탭 줄을 보이는가. 이전 서버면 없고, 탭이 하나뿐이고 새 탭을 만들 수 없으면 없다.
    var showsTabs: Bool {
        guard let job = selectedJob, job.tabs != nil else { return false }
        let items = Self.tabItems(job)
        return !items.isEmpty && (items.count > 1 || job.can("tab_create"))
    }

    /// 고른 탭 id. 주제마다 기억하고, 고른 탭이 목록에 없으면 주 탭이다.
    var selectedTab: String? {
        guard let job = selectedJob else { return nil }
        if let choice = tabChoices[job.jobID], Self.tabItems(job).contains(where: { $0.id == choice }) { return choice }
        return Self.primaryTab(job)
    }

    /// 주 탭이 아닌 탭을 보고 있으면 그 탭. 이때 흐름 카드·흐름 머리말·푸시·변경 요약은 없다.
    var otherTab: StudioTabItem? {
        guard let job = selectedJob, let id = selectedTab, id != Self.primaryTab(job) else { return nil }
        return Self.tabItems(job).first { $0.id == id }
    }

    /// 지금 탭의 기록(다른 탭을 보고 있을 때만).
    var visibleTabTimeline: [StudioDevTimelineItem] { otherTab != nil && tabTimelineID == selectedTab ? tabTimeline : [] }
    var visibleTabQuestions: [StudioDevQuestionRequest] { otherTab != nil && tabTimelineID == selectedTab ? tabQuestions : [] }

    func selectTab(_ id: String) async {
        guard let job = selectedJob, id != selectedTab, Self.tabItems(job).contains(where: { $0.id == id }) else { return }
        responseOrder.beginSelection(job.jobID)
        tabChoices[job.jobID] = id == Self.primaryTab(job) ? nil : id
        clearTabTimeline()
        composingTab = nil
        error = nil
        await refreshStatus()
    }

    /// 새 탭 "+"를 누를 수 없는 이유. nil이면 누를 수 있다.
    var tabCreateBlocker: String? {
        guard let job = selectedJob else { return "작업을 고르면 새 탭을 만들 수 있어요." }
        if job.isArchived { return Self.archivedNote }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        return job.can("tab_create") ? nil : "지금 상태에서는 새 탭을 만들 수 없어요."
    }

    var composingNewTab: Bool { composingTab != nil && composingTab == selectedJob?.jobID }

    /// 입력창이 새 세션의 첫 글을 받게 한다. 보내기 전에는 아무것도 보내지 않는다.
    func beginNewTab() {
        guard let job = selectedJob, tabCreateBlocker == nil else { return }
        composingTab = job.jobID
        error = nil
    }

    /// 새 탭 취소: 적던 첫 글도 버린다(보낸 것은 없다).
    func cancelNewTab() {
        if let id = composingTab {
            let key = id + "|new"
            texts[key] = nil
            photoDrafts[key] = nil
        }
        composingTab = nil
    }

    private func clearTabTimeline() {
        clearModelEvidenceSelection()
        statusFailure = nil
        tabTimeline = []
        tabQuestions = []
        tabTimelineID = nil
    }

    /// 고른 탭이 목록에서 사라졌으면 주 탭으로 돌아간다.
    private func pruneTab(_ job: StudioDevJob) {
        guard let choice = tabChoices[job.jobID], !Self.tabItems(job).contains(where: { $0.id == choice }) else { return }
        tabChoices[job.jobID] = nil
        if selectedID == job.jobID, tabTimelineID == choice { clearTabTimeline() }
    }

    /// 다른 탭의 기록. 다른 주제·탭을 고르거나 담당·서버가 바뀐 뒤 도착한 응답은 버린다.
    private func refreshTab(_ read: DetailRead, tab: String, request: UInt64) async -> Bool {
        let jobID = read.jobID
        do {
            let status = try await client.status(jobID: jobID, tab: tab)
            guard await acceptsRead(read.connectionGeneration), canReadRoom(read.room),
                  selectedID == jobID, selectedTab == tab, status.job.jobID == jobID else { return false }
            guard replace(status.job, request: request), selectedTab == tab else { return false }
            statusFailure = nil
            tabTimeline = status.timeline
            tabQuestions = status.tabQuestions ?? []
            tabTimelineID = tab
            cardDrafts.settle(tabQuestions, job: jobID, tab: tab)
        } catch {
            guard await acceptsRead(read.connectionGeneration), !revokeRoomAccess(error, jobID: jobID),
                  canReadRoom(read.room) else { return false }
            // 그 탭이 서버 목록에 없으면(404) 주 탭으로 돌아가 다시 읽는다.
            if case .notFound? = error as? HejoError {
                guard selectedID == jobID, selectedTab == tab, !responseOrder.superseded(jobID, request: request) else { return false }
                tabChoices[jobID] = nil
                clearTabTimeline()
                return true
            } else {
                handleReadFailure(error, jobID: jobID, request: request, tab: tab)
            }
        }
        return false
    }

    func compact() async {
        guard canReadRoom(roomScope), let job = selectedJob, compactBlocker == nil else { return }
        let token = generation
        let key = "compact|\(job.jobID)|\(job.revision)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        compaction[job.jobID] = .requested(at: now(), after: timeline.map(\.seq).max() ?? 0)
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let updated = try await client.compact(requestID: requestID, job: job)
            guard token == generation else { return }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            replace(updated, request: request)
            if selectedID == updated.jobID { await refreshStatus() }
        } catch {
            guard token == generation else { return }
            inFlight.remove(job.jobID)
            // 서버가 거절했으면 실패, 응답을 잃었으면 결과가 오거나 180초가 지날 때까지 기다린다.
            if Self.answered(error) { compaction[job.jobID] = .failed }
            await failed(error, key: key, jobID: job.jobID)
        }
    }

    private func failed(_ failure: Error, key: String, jobID: String) async {
        let answered = Self.answered(failure)
        if answered {
            pendingIDs[key] = nil
            // 503이면 보낸 글이 접수됐는지 모르므로 남긴다.
            if !Self.isUnavailable(failure) { pendingSends[key] = nil }
        }
        if revokeRoomAccess(failure, jobID: jobID, reading: false) { return }
        error = Self.message(failure)
        guard answered else { return }
        if Self.isConflict(failure), selectedID == jobID { await refreshStatus() }
        // 개발 세션 연결 불가(503)면 준비 상태가 바뀌었을 수 있어 목록을 다시 받는다.
        if Self.isUnavailable(failure) { await reload() }
    }

    // MARK: 권한 모드와 파일 범위

    static let accessOptions: [(id: String, label: String)] = [("approve", "사용자 승인"), ("auto", "자동 허용")]

    /// 공통 입력창 권한 칩의 값. 작업은 서버의 access, 새 주제는 고른 값(기본 사용자 승인). 대화 모드는 nil.
    var selectedAccess: String? {
        guard !chatMode else { return nil }
        if let job = selectedJob { return job.isPaseo ? nil : job.access }
        if let draft = selectedDraft { return accessChoices[draft.id] ?? "approve" }
        return nil
    }

    var accessLabel: String {
        let id = selectedAccess ?? "approve"
        return Self.accessOptions.first { $0.id == id }?.label ?? Self.accessOptions[0].label
    }

    /// 권한 칩을 고를 수 없는 이유. nil이면 고를 수 있다.
    var accessBlocker: String? {
        if chatMode { return Self.chatModeNote }
        if selectedJob?.isPaseo == true { return Self.paseoAccessNote }
        guard let selectedID, selectedAccess != nil else { return "주제를 고르거나 새 프로젝트를 시작하세요." }
        if inFlight.contains(selectedID) { return "요청을 처리하는 중이에요." }
        if let job = selectedJob, job.completed { return "완료된 작업이에요. 다시 열면 바꿀 수 있어요." }
        return nil
    }

    /// 권한 칩 선택. 새 주제는 다음 create에 싣고, 작업은 서버 access 명령으로 바꾼다(확정된 범위는 그대로다).
    func chooseAccess(_ access: String) async {
        guard canReadRoom(roomScope) else { return }
        guard Self.accessOptions.contains(where: { $0.id == access }), accessBlocker == nil else { return }
        if let draft = selectedDraft {
            accessChoices[draft.id] = access
            return
        }
        guard let job = selectedJob, job.access != access else { return }
        let token = generation
        let key = "access|\(job.jobID)|\(job.revision)|\(access)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let updated = try await client.setAccess(requestID: requestID, job: job, access: access)
            guard token == generation else { return }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            replace(updated, request: request)
            if selectedID == updated.jobID { await refreshStatus() }
        } catch {
            guard token == generation else { return }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
        }
    }

    /// 채팅 칸 아래(입력창 위)의 파일 범위 표시.
    enum ScopeDisplay: Equatable {
        /// 사용자 승인 모드에서 확정을 기다리는 제안. 버튼으로만 승인한다.
        case proposal(reason: String?, files: [String])
        /// 확정할 수 없는 제안. 버튼이 없다.
        case problem(String)
        /// 확정된 범위.
        case approved(count: Int)
    }

    static func problemText(_ code: String) -> String {
        switch code {
        case "outside_paths": "허용 폴더 밖 파일이 있어 열 수 없어요"
        case "too_many_files": "파일이 64개를 넘어요"
        case "invalid_path": "허용되지 않는 경로가 있어요"
        default: "이 파일 범위로는 시작할 수 없어요"
        }
    }

    /// Paseo 작업(runtime paseo)은 파일 범위가 없어(scope none) 카드를 그리지 않는다. 격리 작업만 보인다.
    var scopeDisplay: ScopeDisplay? {
        guard let job = selectedJob, !job.isChat, !job.isPaseo else { return nil }
        let scope = job.scope
        if let problem = scope.problem { return .problem(Self.problemText(problem)) }
        if scope.isApproved { return .approved(count: scope.files.count) }
        if scope.awaitsApproval, job.access == "approve" { return .proposal(reason: scope.reason, files: scope.files) }
        return nil
    }

    var approveBlocker: String? {
        guard let job = selectedJob, case .proposal = scopeDisplay else { return "승인할 파일 범위가 없어요." }
        if let roomReadBlocker { return roomReadBlocker }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        return nil
    }

    /// "이 파일들로 개발 시작" 버튼을 누른 직후에만 부른다. 제안 지문은 서버가 준 값 그대로 보낸다.
    func approveScope() async {
        guard canReadRoom(roomScope), let job = selectedJob, approveBlocker == nil,
              let proposal = job.scope.proposalSHA256 else { return }
        let token = generation
        let key = "approve_scope|\(job.jobID)|\(job.revision)|\(proposal)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let updated = try await client.approveScope(requestID: requestID, job: job)
            guard token == generation else { return }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            replace(updated, request: request)
            if selectedID == updated.jobID { await refreshStatus() }
        } catch {
            guard token == generation else { return }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
        }
    }

    /// 고른 작업의 격리 실행 상태 글(실행 중·시작 실패 등). 없으면 nil.
    var runnerNote: String? {
        guard let job = selectedJob else { return nil }
        return runner?.state(of: job.jobID)?.label
    }

    var runnerFailed: Bool {
        guard let job = selectedJob else { return false }
        return runner?.state(of: job.jobID)?.isFailure == true
    }

    /// 목록·상태를 받은 뒤 격리 실행을 맞춘다. VM 준비를 기다리느라 화면 갱신을 막지 않도록 따로 돈다.
    private func syncRunner() {
        guard let runner else { return }
        let list = jobs
        Task { await runner.sync(list) }
    }

    // MARK: Paseo 개발 흐름(카드 조작)

    static let paseoAccessNote = "Paseo 세션의 권한 설정을 그대로 써요"
    static let paseoPermissionLabel = "Paseo 권한"

    /// 흐름 카드·질문 카드를 누를 수 없는 이유. nil이면 보낼 수 있다.
    func flowBlocker(_ command: String) -> String? {
        guard let job = selectedJob, job.isPaseo else { return "Paseo 개발 작업에서만 쓸 수 있어요." }
        if let roomReadBlocker { return roomReadBlocker }
        if inFlight.contains(job.jobID) { return "요청을 처리하는 중이에요." }
        if !job.can(command) { return "지금 상태에서는 서버가 이 요청을 받지 않아요." }
        return nil
    }

    /// 카드 버튼을 누른 직후에만 부른다. 결과를 모르면 같은 조작을 다시 누를 때 같은 request_id를 쓴다(자동 재전송 없음).
    func flow(_ action: String, input: [String: JSONValue]) async -> StudioDevFlowResult? {
        guard canReadRoom(roomScope), let job = selectedJob else { return nil }
        if let blocker = flowBlocker("flow") { error = blocker; return nil }
        let token = generation
        let key = "flow|\(job.jobID)|\(job.revision)|\(action)|\(Self.canonical(input))"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let answer = try await client.flow(requestID: requestID, job: job, action: action, input: input)
            guard token == generation else { return nil }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            replace(answer.job, request: request)
            guard token == generation else { return nil }
            // 플러그인이 받지 않은 조작은 서버가 준 한 줄을 그대로 보인다.
            if !answer.result.ok { error = answer.result.detail }
            if selectedID == answer.job.jobID { await refreshStatus() }
            return answer.result
        } catch {
            guard token == generation else { return nil }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
            return nil
        }
    }

    /// 카드 선택지 읽기. 아무것도 바꾸지 않으므로 request_id와 revision이 없다.
    func flowOptions(what: String, provider: String?) async -> StudioDevFlowOptions? {
        guard let job = selectedJob, job.isPaseo else { return nil }
        guard job.can("flow_options") else {
            error = "지금 상태에서는 서버가 선택지를 주지 않아요."
            return nil
        }
        let token = generation
        do {
            let options = try await client.flowOptions(job: job, what: what, provider: provider)
            guard token == generation else { return nil }
            return options
        } catch {
            guard token == generation else { return nil }
            if revokeRoomAccess(error, jobID: job.jobID) { return nil }
            self.error = Self.message(error)
            return nil
        }
    }

    /// 시작 카드의 처음 값. 읽지 못해도 카드로 시작할 수 있어 화면 오류로 올리지 않고 카드가 알린다.
    func startDefaults() async -> StudioDevDefaults.Values? { try? await client.defaults().values }

    /// 세션의 질문·권한 요청에 답한다. answers와 actionID 중 하나만 보낸다.
    func answer(questionID: String, answers: [String: String]?, actionID: String?) async -> Bool {
        guard canReadRoom(roomScope), let job = selectedJob else { return false }
        if let blocker = flowBlocker("question") { error = blocker; return false }
        guard (answers == nil) != (actionID == nil) else {
            error = "답이나 허용 여부 중 하나만 골라 주세요."
            return false
        }
        let token = generation
        let body = actionID.map { "action:" + $0 } ?? Self.canonical((answers ?? [:]).mapValues(JSONValue.string))
        // 다른 탭의 질문은 그 탭(세션)으로 답한다.
        let tab = otherTab?.id
        let key = "question|\(job.jobID)|\(job.revision)|\(tab ?? "")|\(questionID)|\(body)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let updated = if let tab {
                try await client.answer(requestID: requestID, job: job, questionID: questionID,
                                        answers: answers, actionID: actionID, tab: tab)
            } else {
                try await client.answer(requestID: requestID, job: job, questionID: questionID,
                                        answers: answers, actionID: actionID)
            }
            guard token == generation else { return false }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            replace(updated, request: request)
            guard token == generation else { return false }
            if selectedID == updated.jobID { await refreshStatus() }
            return true
        } catch {
            guard token == generation else { return false }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
            return false
        }
    }

    /// 상단 Push 버튼과 푸시 승인 카드가 함께 쓰는 길. 검토 화면만 열고 아무것도 보내지 않는다.
    func openPushReview() {
        guard let job = selectedJob else { return }
        if let blocker = pushBlocker {
            error = blocker
            return
        }
        reviewing = job
    }

    /// 같은 조작인지 가리는 열쇠. 키 순서와 관계없이 같은 값이면 같은 글이다.
    nonisolated static func canonical(_ input: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(input) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: 개발팀장 지정과 제안

    /// 기존 직원을 개발팀장으로 지정한다(계약 lead_set). 결과를 모르면 같은 직원을 다시 고를 때 같은 request_id를 쓴다.
    /// 성공하면 지정된 팀장을 돌려주고 목록을 다시 받는다.
    /// 담당이 아직 없어도(서버 전환 뒤 팀장이 없을 때) 지정할 수 있다.
    func designateLead(_ profile: String) async -> StudioDevLead? {
        guard !leadBusy, agents.contains(where: { $0.profile == profile }) else { return nil }
        let token = generation
        let key = "lead_set|\(profile)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        leadBusy = true
        error = nil
        do {
            let designated = try await client.setLead(requestID: requestID, profile: profile)
            guard token == generation else { return nil }
            pendingIDs[key] = nil
            leadBusy = false
            lead = designated
            await reload()
            return designated
        } catch {
            guard token == generation else { return nil }
            leadBusy = false
            self.error = Self.message(error)
            if Self.answered(error) { pendingIDs[key] = nil }
            return nil
        }
    }

    /// 담당 메뉴의 "개발팀장으로 고정"과 팀장 안내의 "개발팀장 선택": 확인 알림을 띄울 직원을 정한다. 아무것도 보내지 않는다.
    func requestPin(_ profile: String) {
        guard !leadBusy, let agent = agents.first(where: { $0.profile == profile }) else { return }
        pinCandidate = agent
    }

    /// 확인 알림의 "바꾸기". lead_set을 한 번 보내고, 성공하면 pinned가 새 팀장으로 바뀐다(화면이 담당을 옮긴다).
    @discardableResult
    func confirmPin(_ profile: String) async -> StudioDevLead? {
        pinCandidate = nil
        guard let designated = await designateLead(profile) else { return nil }
        pinned = StudioPin(lead: designated)
        return designated
    }

    static func pinTitle(_ name: String) -> String { "개발팀장을 \(name)(으)로 바꿀까요?" }
    static let pinWarning = "이전 팀장과의 대화에서는 발주·진행 도구를 더 쓸 수 없어요."
    static let pinSuffix = " · 고정"

    /// 팀장 제안 카드의 수락·닫기(계약 proposal). 버튼을 누른 직후에만 부르고 스스로 다시 보내지 않는다.
    func proposal(_ proposalID: String, action: String) async -> Bool {
        guard canReadRoom(roomScope), let job = selectedJob, ["accept", "dismiss"].contains(action) else { return false }
        guard job.proposals.contains(where: { $0.id == proposalID && $0.isOpen }) else {
            error = "이미 처리된 제안이에요."
            return false
        }
        if let roomReadBlocker { error = roomReadBlocker; return false }
        if inFlight.contains(job.jobID) { error = "요청을 처리하는 중이에요."; return false }
        guard job.can("proposal") else { error = "지금 상태에서는 서버가 이 요청을 받지 않아요."; return false }
        let token = generation
        let key = "proposal|\(job.jobID)|\(job.revision)|\(proposalID)|\(action)"
        let requestID = pendingIDs[key] ?? makeID()
        pendingIDs[key] = requestID
        inFlight.insert(job.jobID)
        error = nil
        do {
            let request = responseOrder.issue()
            let updated = try await client.proposal(requestID: requestID, job: job, proposalID: proposalID, action: action)
            guard token == generation else { return false }
            pendingIDs[key] = nil
            inFlight.remove(job.jobID)
            replace(updated, request: request)
            guard token == generation else { return false }
            if selectedID == updated.jobID { await refreshStatus() }
            return true
        } catch {
            guard token == generation else { return false }
            inFlight.remove(job.jobID)
            await failed(error, key: key, jobID: job.jobID)
            return false
        }
    }

    // MARK: 상태 갱신

    private static func readFailure(_ error: Error) -> StatusFailure {
        switch error as? HejoError {
        case .connectionFailed(.timeout): .transient("서버 응답이 늦어 대화를 읽지 못했어요.")
        case .connectionFailed: .transient("서버에 연결하지 못해 대화를 읽지 못했어요.")
        case .hermesUnavailable, .hermesError, .databaseUnavailable, .internalError, .http(500..., _):
            .transient("개발 대화를 읽지 못했어요.")
        case .decoding: .unavailable("서버가 보낸 대화 형식을 읽지 못했어요.")
        case .notAMember: .unavailable("이 대화를 볼 권한이 없어요.")
        case .conflict(.topicDeleted, _): .unavailable("삭제된 주제예요.")
        case .http(404, _): .unavailable("작업을 찾지 못했어요.")
        case .unauthorized, .forbidden, .notFound: .unavailable(message(error))
        default: .unavailable("개발 대화를 읽지 못했어요.")
        }
    }

    private func revokeRoomAccess(_ error: Error, jobID: String, reading: Bool = true) -> Bool {
        guard linkedJobID == jobID else { return false }
        switch error as? HejoError {
        case .unauthorized, .forbidden, .http(401, _), .http(403, _): break
        case .notAMember where reading: break
        default: return false
        }
        lockRoom(jobID, message: "이 대화를 볼 권한이 없어요.")
        return true
    }

    private func validateRoomJob(_ job: StudioDevJob) -> Bool {
        guard let room = linkedRoom else { return true }
        guard job.jobID == room.jobID, job.developer == room.lead, job.topicID == room.leadTopicID else {
            lockRoom(room.jobID, message: "연결된 개발 작업을 확인할 수 없어요.")
            return false
        }
        return true
    }

    private func lockRoom(_ jobID: String, message: String) {
        readGeneration = UUID()
        generation = UUID()
        responseOrder.beginSelection(jobID)
        jobs = []
        selectedID = nil
        inFlight = []
        timeline = []
        changes = nil
        leadHistory = [:]
        photoCache = [:]
        reviewing = nil
        granting = nil
        archiveConfirmation = nil
        clearTabTimeline()
        loading = false
        commandError = nil
        listError = message
    }

    // 다른 주제를 보는 중에도 접근이 끊긴 작업의 저장 글은 지운다.
    private func handleReadFailure(_ error: Error, jobID: String, request: UInt64, tab: String? = nil) {
        switch error as? HejoError {
        case .notFound, .http(404, _), .pluginNotEnabled:
            guard !responseOrder.superseded(jobID, request: request) else { return }
            fallthrough
        case .unauthorized, .forbidden, .notAMember, .conflict(.topicDeleted, _):
            leadHistory[jobID] = nil
            guard selectedID == jobID else { return }
            flightDisclosure = StudioFlightDisclosure()
            timeline = []
            changes = nil
            clearTabTimeline()
        default:
            guard selectedID == jobID, otherTab?.id == tab, !responseOrder.superseded(jobID, request: request) else { return }
            if tab == nil, timeline.isEmpty, let previous = leadHistory[jobID] {
                timeline = previous
            }
        }
        responseOrder.recordFailure(jobID, request: request)
        statusFailure = Self.readFailure(error)
    }

    /// 고른 작업의 상태. 주제 전환 뒤에는 접근 거절만 반영하고 담당·서버 전환 뒤에는 모든 응답을 버린다.
    func refreshStatus() async {
        guard let read = detailRead else { return }
        if read.room == nil {
            await fetchDetail(read, request: responseOrder.issue())
            return
        }

        // 연결된 방의 상세 요청은 같은 선택이면 합류하고, 탭이나 노출이 바뀌면 앞선 요청이 끝난 뒤 읽는다.
        while let pending = roomDetail {
            let joins = pending.read == read && !responseOrder.superseded(read.jobID, request: pending.request)
            await pending.task.value
            guard !joins, !Task.isCancelled, detailRead == read else { return }
        }
        let request = responseOrder.issue()
        let task = Task {
            defer { roomDetail = nil }
            guard detailRead == read else { return }
            await fetchDetail(read, request: request)
        }
        roomDetail = (read, request, task)
        await task.value
    }

    private var detailRead: DetailRead? {
        guard let job = selectedJob, canReadRoom(roomScope) else { return nil }
        return DetailRead(room: roomScope, connectionGeneration: readGeneration, selection: modelEvidenceSelection,
                          jobID: job.jobID, session: job.session, tab: otherTab?.id)
    }

    private func clearModelEvidenceSelection() {
        modelEvidenceSelection = UUID()
        primaryModelObservation = nil
    }

    private func applyModelEvidence(_ job: StudioDevJob?, read: DetailRead, request: UInt64) {
        guard read.tab == nil, read == detailRead, request >= latestModelEvidenceRequest else { return }
        latestModelEvidenceRequest = request
        guard let job, let session = read.session, !session.isEmpty, job.session == session, !job.isArchived,
              job.execution != nil || job.usageGauge != nil else {
            primaryModelObservation = nil
            return
        }
        primaryModelObservation = PrimaryModelObservation(
            read: read, revision: job.reportedRevision, workflow: job.workflow, flowID: job.flow?.workflowID,
            value: StudioModelEvidence(execution: job.execution, usageGauge: job.usageGauge))
    }

    private func fetchDetail(_ read: DetailRead, request: UInt64) async {
        if let tab = read.tab {
            if await refreshTab(read, tab: tab, request: request), let lead = detailRead,
               lead.room == read.room, lead.connectionGeneration == read.connectionGeneration,
               lead.jobID == read.jobID, lead.tab == nil {
                _ = await refreshLead(lead, request: responseOrder.issue())
            }
            expireCompaction()
        } else {
            if await refreshLead(read, request: request) { expireCompaction() }
        }
    }

    private func refreshLead(_ read: DetailRead, request: UInt64) async -> Bool {
        let jobID = read.jobID
        do {
            let status = try await client.status(jobID: jobID)
            guard await acceptsRead(read.connectionGeneration), canReadRoom(read.room),
                  selectedID == jobID, otherTab == nil, status.job.jobID == jobID else { return false }
            let sameSelection = read == detailRead
            guard replace(status.job, request: request) else { return false }
            if sameSelection { applyModelEvidence(status.job, read: read, request: request) }
            statusFailure = nil
            timeline = status.timeline
            if status.job.isLead {
                leadHistory[jobID] = timeline.filter { $0.kind == "lead_message" }
            }
            changes = status.changes
            if !status.job.models.isEmpty { catalog = status.job.models }
            resolveCompaction(status)
            syncRunner()
        } catch {
            guard await acceptsRead(read.connectionGeneration), !revokeRoomAccess(error, jobID: jobID),
                  canReadRoom(read.room) else { return false }
            applyModelEvidence(nil, read: read, request: request)
            handleReadFailure(error, jobID: jobID, request: request)
            guard selectedID == jobID, otherTab == nil else { return false }
        }
        return true
    }

    /// 주기 갱신 한 번. 고른 작업(다른 탭을 보고 있으면 그 탭)은 매번, 진행 중인 다른 작업은 네 번에 한 번 목록으로 확인한다.
    /// Paseo 작업은 흐름이 살아 있거나 답을 기다리는 동안에도 진행 중으로 보아 카드가 따라 바뀌게 한다.
    /// 보관된 주제는 주기 확인 대상이 아니다.
    func tick() async {
        // 주소와 담당이 그대로여도 재인증으로 연결이 교체될 수 있다.
        let token = generation
        let room = roomScope
        guard canReadRoom(room) else { return }
        let current = await client.deletionConnectionID()
        guard token == generation, canReadRoom(room), !Task.isCancelled else { return }
        if current != connectionID {
            // 목록 재설정으로 현재 선택의 폴링이 취소돼도 다시 연결한 목록은 끝까지 받는다.
            if room != nil {
                await reload()
            } else {
                await Task { await reload() }.value
            }
            return
        }
        ticks += 1
        if selectedJob?.isArchived != true { await refreshStatus() }
        guard token == generation, canReadRoom(room) else { return }
        // 첫 목록은 서버의 준비 검사보다 먼저 올 수 있다. 작업이 없어도 초안에 쓸 모델을 다시 받는다.
        let waitingForModels = catalog.isEmpty && !notReady
        if ticks % 4 == 0, waitingForModels || jobs.contains(where: Self.needsPolling) { await reload() }
        expireCompaction()
    }

    /// 주기 확인이 필요한 작업: 진행 중이거나, Paseo 흐름이 끝나지 않았거나, 질문에 답을 기다린다. 보관된 주제는 아니다.
    nonisolated static func needsPolling(_ job: StudioDevJob) -> Bool {
        if job.isArchived { return false }
        if job.busy { return true }
        guard job.isPaseo, !job.completed else { return false }
        // 팀장 대화는 팀장 답과 진행 알림이 언제든 올 수 있어 끝나기 전까지 확인한다.
        if job.isLead || job.attention != nil { return true }
        if !job.questions.isEmpty { return true }
        guard let flow = job.flow else { return false }
        return !["completed", "error"].contains(flow.status)
    }

    func expireCompaction() {
        let current = now()
        for (id, state) in compaction {
            if case .requested(let at, _) = state, current.timeIntervalSince(at) >= Self.compactionTimeout {
                compaction[id] = .expired
            }
        }
    }

    private func resolveCompaction(_ status: StudioDevStatus) {
        let id = status.job.jobID
        guard case .requested(_, let after) = compaction[id] else { return }
        let outcome = status.timeline
            .filter { $0.seq > after && $0.kind.lowercased().contains("compact") }
            .compactMap(Self.compactionOutcome).last
        if let outcome {
            compaction[id] = outcome
        } else if status.job.state == "cancelled" {
            compaction[id] = .cancelled
        } else if status.job.state == "failed" {
            compaction[id] = .failed
        }
    }

    /// 압축 타임라인 항목의 결과. 시작·진행 중 항목은 nil(아직 기다림)이다.
    nonisolated static func compactionOutcome(_ item: StudioDevTimelineItem) -> StudioCompaction? {
        // Paseo의 summary는 압축을 시작한 이유이고 결과는 status에 있다.
        switch item.status?.lowercased() {
        case "loading", "running": return nil
        case "failed", "error": return .failed
        case "cancelled", "canceled": return .cancelled
        case "completed": return .completed
        default: break
        }
        let text = (item.kind + " " + item.summary).lowercased()
        if ["fail", "error", "실패"].contains(where: text.contains) { return .failed }
        if ["cancel", "취소"].contains(where: text.contains) { return .cancelled }
        if ["loading", "start", "request", "running", "진행", "요청", "시작"].contains(where: text.contains) { return nil }
        return .completed
    }

    // MARK: 내부

    @discardableResult
    private func replace(_ job: StudioDevJob, request: UInt64? = nil) -> Bool {
        let order = request ?? responseOrder.issue()
        guard validateRoomJob(job), !wasDeleted(job), responseOrder.accept(job, request: order) else { return false }
        observeAttention(job)
        pruneTab(job)
        cardDrafts.settle(job)
        if let index = jobs.firstIndex(where: { $0.jobID == job.jobID }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
        if !job.models.isEmpty { catalog = job.models }
        return true
    }

    private func adopt(draft id: String, job: StudioDevJob) {
        guard let sent = pendingCreates.removeValue(forKey: id), !wasDeleted(job) else { return }
        drafts.removeAll { $0.id == id }
        replace(job)
        if let rest = texts.removeValue(forKey: id), !rest.isEmpty,
           rest.trimmingCharacters(in: .whitespacesAndNewlines) != sent.body { texts[job.jobID] = rest }
        if let photos = photoDrafts.removeValue(forKey: id)?.filter({ !sent.photoIDs.contains($0.id) }),
           !photos.isEmpty { photoDrafts[job.jobID] = photos }
        if let choice = choices.removeValue(forKey: id) { choices[job.jobID] = choice }
        accessChoices[id] = nil
        if selectedID == id { selectedID = job.jobID }
    }

    nonisolated static func title(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 60 ? String(trimmed.prefix(60)) + "…" : trimmed
    }

    /// 서버가 답한 오류인가. 연결 실패·응답 해석 실패는 결과를 모르므로 같은 request_id를 남긴다.
    nonisolated static func answered(_ error: Error) -> Bool {
        guard let error = error as? HejoError else { return false }
        switch error {
        case .connectionFailed, .decoding, .unexpected: return false
        default: return true
        }
    }

    nonisolated static func isConflict(_ error: Error) -> Bool {
        if case .conflict? = error as? HejoError { return true }
        if case .http(409, _)? = error as? HejoError { return true }
        return false
    }

    nonisolated static func isUnavailable(_ error: Error) -> Bool {
        switch error as? HejoError {
        case .hermesUnavailable?, .databaseUnavailable?, .http(503, _)?: return true
        default: return false
        }
    }

    /// 계약 6절 **발주 전 대상 사본 확인**의 409 문장 앞부분. 코드는 다른 409와 같은 conflict라 문장으로 가린다.
    private nonisolated static let syncingPrefix = "작업 사본을 최신으로 맞추는 중"

    nonisolated static func message(_ error: Error) -> String {
        guard let error = error as? HejoError else { return "요청 결과를 확인하지 못했어요. 다시 보내면 같은 요청으로 확인해요." }
        switch error {
        case .connectionFailed, .decoding, .unexpected:
            return "요청 결과를 확인하지 못했어요. 다시 보내면 같은 요청으로 확인해요."
        case .unauthorized: return "다시 로그인해야 해요."
        case .forbidden: return "이 작업을 할 권한이 없어요."
        case .notFound: return "작업을 찾지 못했어요."
        // 발주가 작업 사본을 맞추는 동안의 거절은 작업이 바뀐 것이 아니라 잠시 뒤 다시 하면 되므로 서버 문장을 보인다.
        case .conflict(_, let server) where server.message?.hasPrefix(syncingPrefix) == true: return server.message ?? ""
        case .conflict, .http(409, _): return "작업 상태가 바뀌었어요. 최신 상태를 확인해 주세요."
        case .hermesUnavailable, .http(503, _): return "개발 세션에 연결할 수 없어요."
        case .invalidRequest, .invalidValue, .http(422, _): return "서버가 이 요청을 받지 않았어요."
        default: return "요청을 처리하지 못했어요."
        }
    }
}

/// 흐름 카드(Studio/Workflow)는 개발실 화면 모델을 조작 경계로 받는다.
extension StudioWorkspaceModel: StudioFlowActions {}

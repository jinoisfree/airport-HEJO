// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import Observation
import HejoCore

/// 입력창 메뉴(모델·추론·허용·컨텍스트)가 보여 주는 (주제, 직원) 설정 상태.
struct ComposerState: Equatable {
    /// 설정을 읽어 온 직원. 받는 직원이 바뀌면 다시 읽는다.
    var profile: String?
    var settings: AgentSettings?
    var profileConfig: AgentConfig?
    var models: ModelList?
    var context: AgentContext?
    /// 설정·모델·컨텍스트를 읽지 못했을 때의 안내(값은 이전 것을 그대로 둔다).
    var failure: String?

    var start: TopicStartSettings?

    var selection: AgentSelectionDisplay {
        AgentSelectionDisplay(settings: settings, profileConfig: profileConfig, models: models, start: start)
    }
}

/// 화면 전체에 겹쳐 뜨는 입력 카드.
enum TerminalOverlay: Equatable {
    case newProject
    case newTopic
    /// GATES 프로젝트 박스 메뉴(C6): 이름 바꾸기·삭제 확인. 값은 프로젝트 id.
    case renameProject(String)
    case confirmDeleteProject(String)
    /// 직원 카드 메뉴(C5): 프로젝트에서 빼기 확인. 값은 직원 프로필.
    case confirmRemoveMember(String)
    /// 탑승권 머리 메뉴(C7): 주제 제목 바꾸기. 값은 주제 id.
    case renameTopic(String)
    /// 프로젝트 박스 메뉴(G8): 작업 폴더 바꾸기. 값은 프로젝트 id.
    case changeWorkspace(String)
    /// 프로젝트 '고객 채널' 켜기·끄기(10단계). 값은 프로젝트 id.
    case customerChannel(String)
    /// 선택 모드(C7)에서 고른 주제 영구 삭제 확인. 값은 고른 개수.
    case confirmDeleteTopics(Int)
}

/// DEPARTURES 선택 모드(C7)의 상태: 여러 주제를 골라 한 번에 보관한다. 체크 순서는 누른 순서다.
/// 켠 프로젝트(`projectID`)를 벗어나면 꺼진 것으로 본다.
struct TopicBulk: Equatable {
    let projectID: String
    var checked: [String] = []
    /// 요청이 오가는 중(체크·끄기·다시 실행을 막는다).
    var busy = false

    func isChecked(_ id: String) -> Bool { checked.contains(id) }
}

/// 직원 입장·퇴장 팝오버(C1, 10단계 추가 4)의 내용과 불러오는 상태.
struct CrewManagerState: Equatable {
    enum Phase: Equatable { case loading, loaded([AgentSummary]), failed(String) }
    var phase: Phase = .loading
    /// 퇴장 확인을 기다리는 직원 프로필(확인 전에는 요청을 보내지 않는다).
    var pendingRemoval: String?
    /// 요청이 오가는 중인 직원 프로필.
    var busy: Set<String> = []
    /// 마지막 요청 결과 안내(409 `member_busy` 등). 성공하면 지운다.
    var message: String?
}

/// 직원 정보 팝오버(C8)가 보여 줄 내용과 불러오는 상태.
struct AgentInfoPanel: Equatable {
    let requestID = UUID()
    enum Phase: Equatable { case loading, loaded, failed(String) }
    var profile: String
    var phase: Phase = .loading
    var info: AgentInfo?
    var settings: AgentSettings?
    var profileConfig: AgentConfig?
}

/// GATES 검색(G4) 상태. 불러온 목록만 걸러 보이므로 요청이 나가지 않는다.
/// 대화 복사(H9) 완료 안내. 복사한 주제에서만 보인다.
struct ConversationCopyStatus: Equatable {
    var topicID: String
    var text: String
}

struct ProjectSearch: Equatable {
    var isActive = false
    var query = ""
}

/// 금융 창에 들어가기 전에 보던 일반 채팅 자리.
struct GeneralSelection: Equatable {
    var projectID: String?
    var topicID: String?
    var filter: TopicFilter = .all
}

/// 터미널 주 화면의 상태 모델. HejoCore의 연결·페이지 로더·`PendingBoard`·이벤트 스트림을 소비한다.
/// 순수 판단(편명 글자판, 받는 직원, 이륙 중복, 재구독)은 `Logic/`의 값 타입이 맡고 이 모델은 그것들을 이어 붙인다.
@MainActor
@Observable
final class TerminalModel {
    let navigation = TerminalNavigation()
    let presentation = TerminalPresentation()
    let readingPositions = ChatReadingPosition()
    /// 짝이 있는 헤드 주제의 개발실 연결. 주제를 떠나도 뒷면의 초안이 남게 여기에 둔다.
    let devRooms = HeadDevRooms()
    private(set) var pendingLoaded = false
    @ObservationIgnored private var headRequest = UUID()
    private(set) var vaultApproval = VaultApprovalState()
    @ObservationIgnored nonisolated(unsafe) private var vaultPolling: Task<Void, Never>?

    private func resetVaultApproval() {
        vaultPolling?.cancel()
        vaultPolling = nil
        vaultApproval.cancel()
        vaultApproval = VaultApprovalState()
    }

    /// 설정 > 금고 탭이 보이는 금고 세션(예전 별도 창 'HEJO Vault'). 앱 진입점이 설정 context에 잇는다.
    @ObservationIgnored let vault: VaultSession

    private func startVaultPolling(_ plugin: PluginClient, _ fresh: Head) {
        guard presentation.mode == .full else { return }
        switch eventStream {
        case .reconnecting, .stopped: return
        case .idle, .live: break
        }
        guard !vault.protected, vaultPolling == nil, !fresh.profile.isEmpty,
              let projectID = fresh.projectID, headProject?.id == projectID,
              let signer = dependencies.approvalSigner else { return }
        let state = VaultApprovalState(signer: signer)
        vaultApproval = state
        vaultPolling = Task { await state.pollPending(client: plugin, head: fresh.profile) }
    }

    /// 금고를 연다: 설정을 열고 '금고' 탭으로 간다.
    func openVault() {
        vault.show(client: pluginClient, head: head?.profile)
        openVaultTab()
    }

    /// 헤드 승인 화면에서 직원 금고를 연다: 설정 '금고' 탭에서 그 직원의 보안 화면을 고른다.
    func openEmployeeVault(_ profile: String) {
        guard isHeadSelected, !isHeadSpaceReadOnly, let head = head?.profile, !head.isEmpty,
              !profile.isEmpty, head != profile else { return }
        if vault.hasOpenSheet {
            notice = "금고에서 진행 중인 편집이나 확인을 마치고 직원을 다시 선택하세요."
            openVaultTab()
            return
        }
        vault.show(client: pluginClient, head: head, employee: profile)
        openVaultTab()
    }

    private func openVaultTab() {
        navigation.openSettings(.vault)
        // 설정을 열지 못했으면(진행 중인 시트·확인 카드) 화면 없이 남은 금고를 버린다.
        let shown = navigation.showingSettings && navigation.context?.navigation.selected == .vault
        if !shown && !vault.visible { vault.close() }
    }

    func headVaultLockChanged(_ profile: String, pending: Bool) {
        vault.headLockChanged(profile, pending: pending)
    }

    // MARK: 보안 입력 카드(83~86차)

    /// 헤드 주제의 보안 입력 카드 상태. 채팅창 카드(전체·라이트)와 펫 말풍선이 이것 하나를 읽는다.
    let secureInputs = SecureInputCenter()
    /// 보안 입력 목록을 읽는 헤드 주제: 헤드 전달이 진행 중인 주제(가장 최근), 없으면 진행 중인 관제실 주제를 보고 있을 때 그 주제.
    /// 채팅창이 보이는지와 무관하다. 읽지 않으면 nil.
    private(set) var headSecureInputTopicID: String?
    @ObservationIgnored private var headDeliveries = HeadDeliveryWatch()
    /// 지금 보이는 채팅 주제가 보안 입력 목록 주제였는가(벗어나면 그림·키·선택을 지운다).
    @ObservationIgnored private var secureInputTopicOnScreen = false

    /// 헤드·선택·이벤트가 바뀔 때마다 부른다. 목록은 언제나 지금의 연결로 읽는다.
    private func syncSecureInputs() {
        let profile = head?.isAssigned == true ? head?.profile : nil
        let projectID = profile == nil ? nil : head?.projectID
        if headDeliveries.profile != profile || headDeliveries.projectID != projectID {
            headDeliveries.reset(profile: profile, projectID: projectID)
            secureInputs.stop()
            if profile != nil { seedHeadDeliveries() }
        }
        var target: String?
        if let plugin = pluginClient, profile != nil {
            if let active = headDeliveries.activeTopicID {
                target = active
            } else if isHeadSelected, let topic = selectedTopic, HeadDeliveryWatch.isRunning(topic.status) {
                target = topic.id
            }
            if let target { secureInputs.start(client: plugin, topicID: target) }
        }
        if target == nil { secureInputs.stop() }
        if headSecureInputTopicID != target { headSecureInputTopicID = target }
        // 카드가 보이던 주제를 떠나면 그림·키·선택 순서를 지운다(카드는 남고 다시 보면 그림을 새로 받는다).
        let onScreen = target != nil && selectedTopicID == target
        if secureInputTopicOnScreen && !onScreen { secureInputs.purgePictures() }
        secureInputTopicOnScreen = onScreen
    }

    /// 연결 직후·헤드를 알게 된 직후: 헤드는 카드 대기 중(최대 300초) 이벤트를 내지 않으므로, 관제실 주제 상태로
    /// 진행 중인 헤드 주제를 찾아 목록을 읽기 시작한다. 주제 상태를 못 읽으면 마지막 관제실 주제의 목록을 한 번 읽는다.
    private func seedHeadDeliveries() {
        guard let plugin = pluginClient, let head, head.isAssigned, let projectID = head.projectID else { return }
        let profile = head.profile
        let loaded = topics.items.filter { $0.projectID == projectID && HeadDeliveryWatch.isRunning($0.status) }.map(\.id)
        if !loaded.isEmpty { headDeliveries.seed(topicIDs: loaded) }
        let lastTopic = presentation.lastHeadTopic
        Task { @MainActor [weak self] in
            var found: [String] = []
            if let page = try? await plugin.topics(projectID: projectID, filter: .active) {
                found = page.items.filter { $0.projectID == projectID && HeadDeliveryWatch.isRunning($0.status) }.map(\.id)
            } else if let lastTopic, let items = try? await plugin.secureInputs(topicID: lastTopic), !items.isEmpty {
                found = [lastTopic]
            }
            guard let self, self.pluginClient?.connectionID == plugin.connectionID,
                  self.headDeliveries.profile == profile, !found.isEmpty else { return }
            self.headDeliveries.seed(topicIDs: found.filter { !self.deletedTopics.contains($0) })
            self.syncSecureInputs()
        }
    }

    private func observeSecureInputs(_ event: HejoEvent) {
        let activity = headDeliveries.observe(event)
        syncSecureInputs()
        if activity, headSecureInputTopicID != nil { Task { await secureInputs.refreshNow() } }
    }
    // MARK: 화면이 읽는 상태

    private(set) var phase: TerminalConnectionPhase = .connecting {
        didSet {
            syncArtifactConnection()
            switch phase {
            case .authRequired: needsLogin = true
            case .connected, .disconnected: needsLogin = false
            case .connecting: break
            }
            if case .connected = phase { return }
            browserHistory.clear()
            macMonitor.clear()
        }
    }
    /// 로그인해야 이어진다. 로그인을 시도하는 동안에도 참이라 로그인 창이 사라졌다 나타나지 않는다.
    private(set) var needsLogin = false
    private(set) var authProviders: [AuthProvider] = []
    private(set) var eventStream: EventStreamStatus = .idle {
        didSet {
            if eventStream != oldValue { syncArtifactConnection() }
            if eventStream == .live {
                if eventStream != oldValue {
                    liveDeliveryEpoch = UUID()
                    refreshDeliveryQueue()
                }
            } else {
                macMonitor.clear()
                if eventStream == .idle && oldValue != .idle { invalidateDeliveryEvidence() }
            }
        }
    }
    @ObservationIgnored private var liveDeliveryEpoch: UUID?
    @ObservationIgnored private var deliveryQueueRead: Task<Void, Never>?
    /// 현재 주제의 활성 일반 전달. nil은 아직 서버에서 확인할 수 없는 상태다.
    private(set) var deliveryQueue: [Delivery]?
    /// 고객 카드가 쓰는 최신 대화 페이지. 재연결 뒤에는 새 응답이 적용될 세대를 기다린다.
    private var customerPageGeneration: Int? = 1
    /// 아티팩트 화면의 상태와 보기 방식. 메뉴를 오가도 남고 연결이 바뀌면 비운다(`ArtifactDesk.swift`).
    let artifacts = ArtifactLibrary(host: nil)
    /// 예약 화면의 상태. 메뉴 배지에도 쓰므로 연결되면 바로 읽기 시작한다.
    let schedules = ScheduleModel()
    let artifactScreen = ArtifactScreenState()
    /// 열어 둔 결과물의 대화를 불러오지 못했다.
    var artifactTopicFailed = false
    /// 예약 화면의 오른쪽 대화를 불러오지 못했다.
    var scheduleTalkFailed = false
    /// 아티팩트나 예약 화면에 들어오기 전에 보던 대화.
    @ObservationIgnored var deskReturn: (projectID: String?, topicID: String?)?
    @ObservationIgnored var artifactStart: (key: String, clientMessageID: String)?
    private(set) var projects = ListState<Project>()
    private(set) var topics = ListState<Topic>() { didSet { syncTickets() } }
    private var instagram = InstagramActivity()
    private var replyReads = ReplyReadTracker()
    /// 상태가 바뀌지 않으면 topic.updated가 오지 않는다. 이 연결에서 직접 본 마지막 글 시각이다.
    private var messageTimes: [String: String] = [:]
    /// 목록 순서와 새 글 점이 같은 읽은 자리를 본다.
    @ObservationIgnored private(set) lazy var readReporter = makeReadReporter()
    @ObservationIgnored var unreadRefreshInterval: Duration = .seconds(30)
    /// 편명 페이지 밖의 우선 주제. 페이지 커서와 첫 대화 선택에는 영향을 주지 않는다.
    private var priorityRows: [String: Topic] = [:]
    @ObservationIgnored private var changedDuringPriorityRead: Set<String>?
    /// 주제 묶음과 찾기(출발 안내판). 안내판이 보일 때 연다.
    @ObservationIgnored private(set) lazy var topicGroups = makeTopicGroups()
    @ObservationIgnored private var pinRequests: [String: (pinned: Bool, received: Bool)] = [:]
    /// 주제 줄을 도는 비행기의 기억. 창 모드를 바꾸거나 다시 연결해도 남고, 다른 서버로 옮기면 비운다.
    let waitingFlights = WaitingFlightStore()
    @ObservationIgnored let subtaskBoard = SubtaskBoardMemory()
    private var deniedSubtaskProjects: Set<String> = []
    /// 이벤트를 놓쳤을 수 있다. 다음에 읽은 목록에 없는 주제의 비행은 끝났는지 알 길이 없어 버린다.
    @ObservationIgnored private var waitingFlightsStale = false
    /// 고른 주제에서 헤드가 맡긴 일의 탑승권 상태.
    let tickets = DelegationTickets()
    /// 목록을 읽는 동안 받은 고른 주제의 마지막 값. 늦은 응답이 옛 값을 되살리면 읽기가 끝난 뒤 다시 넣는다.
    @ObservationIgnored private var topicDuringReload: Topic?
    private(set) var instagramArrivalRevision = 0
    // 아직 페이지에 없는 주제도 표시한다. 서버의 편명 순서와 페이지 커서는 그대로 둔다.
    private var arrivalTopics: [String: Topic] = [:] { didSet { syncTickets() } }
    @ObservationIgnored private var arrivalOrder = 0
    @ObservationIgnored private var awaitingTopic: [String: (message: Message, order: Int)] = [:]
    @ObservationIgnored private var topicLookups: [String: Task<Void, Never>] = [:]
    private(set) var messages = ListState<Message>()
    private(set) var pending = PendingBoard() {
        didSet {
            guard pending.items != oldValue.items else { return }
            syncTickets()
            schedules.resultsChanged()
            if !answerDrafts.isEmpty {
                let remaining = Set(pending.items.map(\.id))
                answerDrafts = answerDrafts.filter { remaining.contains($0.key) }
            }
        }
    }
    // 같은 질문 카드를 다시 그릴 때에도 작성 중인 답은 요청 단위로 메모리에만 유지한다.
    private var answerDrafts: [String: [String: [String]]] = [:]
    // 같은 대기 카드가 헤드와 직원 대화, 펫에 함께 보일 수 있다.
    @ObservationIgnored private var respondingIDs: Set<String> = []
    /// 대기 목록 읽기가 실패한 뒤 다시 읽기까지 기다리는 초. 다 쓰면 다음 재연결 때 다시 읽는다.
    static let pendingRetryDelays: [TimeInterval] = [1, 3, 9]
    /// 대기 목록·헤드를 다시 읽거나 다시 연결하기 전의 기다림(시험에서 바꾼다).
    @ObservationIgnored var waitBeforePendingRetry: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    @ObservationIgnored private var pendingRetryTask: Task<Void, Never>?
    /// 진행 중인 대기 목록 읽기와, 그 읽기를 시작한 뒤 목록에 생긴 변경. 가장 나중에 시작한 읽기만 반영한다.
    @ObservationIgnored private var pendingRead: UUID?
    @ObservationIgnored private var pendingChanges: [(inout PendingBoard) -> Void] = []
    /// 읽기 실패로 띄운 안내. 다시 읽으면 이것만 지운다.
    @ObservationIgnored private var pendingFailureNotice: String?
    private(set) var selectedProjectID: String? { didSet { if oldValue != selectedProjectID { syncSecureInputs() } } }
    let browserHistory = BrowserPreviewHistory()
    let macMonitor = MacPreviewMonitor()

    func turnOffMacPreview(using client: PluginClient) {
        guard client.connectionID == macMonitor.target?.connection else { return }
        let target = macMonitor.target
        macMonitor.turnOff()
        Task { [weak self] in
            let stopped = try? await client.setMacPreviewEnabled(false)
            guard let self, self.pluginClient?.connectionID == client.connectionID else { return }
            if stopped == false {
                self.macMonitor.confirmOff(for: target)
            } else {
                self.notice = "이 답의 화면을 닫았지만 서버에서 끄지 못했어요. 관제실 설정을 확인해 주세요."
            }
        }
    }
    /// 값이 바뀌면 입력칸에 커서를 넣는다.
    private(set) var composerFocusRevision = 0
    @ObservationIgnored private var browserNoteTracker = SubmissionTracker()
    private(set) var browserScrollTarget: String?
    private(set) var browserScrollRevision = 0
    private(set) var selectedTopicID: String? {
        didSet {
            guard selectedTopicID != oldValue else { return }
            customerPageGeneration = liveDeliveryEpoch != nil || eventStream == .idle ? 1 : nil
            refreshDeliveryQueue()
            replyBubbles = ReplyBubbles()
            browserScrollTarget = nil
            macMonitor.clear()
            browserHistory.select(topicID: selectedTopicID)
            syncSecureInputs()
            syncTickets()
            if let oldValue, writingNewTopic {
                startTopicIDs.insert(oldValue)
                parkTopicStart()
            }
            startTopicIDs.formIntersection(returnTopicIDs)
        }
    }
    private(set) var topicFilter: TopicFilter = .all
    /// 이륙 관측(TODAY 숫자, 펫이 읽는 알림용 이륙).
    private(set) var takeoff = TakeoffTracker()
    /// 현재 화면에서 입력 가능한 관제실 앞면. 카드가 내려가도 붙잡아 두지 않는다.
    @ObservationIgnored weak var visibleTower: DevFlipModel?
    /// 펫 이륙 알림 하나를 보이는 시간(예전 활주로 이륙 한 번의 길이와 같은 10초). 그 뒤 알림 차례 목록의 다음으로 넘긴다.
    static let takeoffNoticeDuration: Duration = .seconds(10)
    /// 이 모델에서 쓰는 알림 하나의 시간(시험에서 줄인다).
    @ObservationIgnored var takeoffNoticeDuration: Duration = TerminalModel.takeoffNoticeDuration
    @ObservationIgnored private var takeoffNoticeTask: Task<Void, Never>?
    /// 알림 차례 목록이 속한 서버(정규화한 주소). 같은 서버로 세션을 새로 시작하면 이미 받은 알림을 이어서 보이고, 다른 서버로 바꾸면 버린다.
    @ObservationIgnored private var takeoffServer: String?
    /// 활주로 장면(맡은 주제·제외 목록·장면 계산). 화면이 시계로 돌리고 그린다. 관찰하지 않는다(화면은 매 프레임 읽는다).
    @ObservationIgnored var runway = RunwayStage()
    /// 활주로 주제의 단건 조회 차례(다시 연결할 때마다 하나). 새 차례·세션 정리에서 취소한다.
    @ObservationIgnored private var runwayLookupTask: Task<Void, Never>?
    /// 선택한 프로젝트의 오늘 토큰 사용량(무빙워크 사람 수). 기본은 그때그때의 연결로 읽는 `BeltUsageStore`이고, 시험은 바꿔 넣을 수 있다.
    @ObservationIgnored var beltUsage: any BeltUsageProviding = NoBeltUsage()
    /// 직원 사진(지금 연결의 서버에서만 읽고 메모리에만 둔다). 화면은 환경으로 받는다.
    @ObservationIgnored let avatars = AgentAvatarStore()
    /// 말풍선의 보낸 사진(지금 연결의 서버에서만 읽고 줄인 그림을 메모리에만 둔다). 연결이 바뀌면 모두 버린다.
    @ObservationIgnored let attachmentPhotos = AttachmentPhotoStore()
    private(set) var composer = ComposerState() {
        didSet {
            // 새 목록, 주제 설정, 직원 기본값은 서로 다른 시점에 도착할 수 있다.
            // 실패 안내나 문맥 사용량만 바뀌면 같은 구역과 표시 이름을 재사용한다.
            let current = composer.selection.model
            if composer.models != oldValue.models || current != composerModelCatalog?.current {
                composerModelCatalog = composer.models.map { ModelCatalog(list: $0, current: current) }
            }
        }
    }
    /// 입력창 칩·선택 창·단축키가 함께 읽는 현재 목록. 연결과 입력 대상이 초기화되면 함께 비운다.
    private(set) var composerModelCatalog: ModelCatalog?
    /// 작업(전송·응답·생성) 실패 안내. 다음 작업을 시작하면 지운다.
    private(set) var notice: String?
    /// 떠 있는 카드가 화면을 막는가. 연결이 끊긴 동안에는 카드를 그리지 않고 쓰던 글만 남긴다.
    var isOverlayShown: Bool { overlay != nil && phase.isConnected }
    @ObservationIgnored weak var topicStartEditor: ComposerTextView.Coordinator?
    var overlay: TerminalOverlay? {
        didSet {
            guard oldValue != overlay else { return }
            cancelRecallChat()
            if oldValue == .newTopic {
                if let card = topicStart, card.isEditable,
                   let text = topicStartEditor?.commitMarkedText(for: card.clientMessageID) {
                    topicStart?.edit(text)
                }
                topicStartEditor = nil
                // 작성 중인 카드는 Chat으로 전환할 때와 같은 자리에 접는다.
                if let card = topicStart, card.isEditable, card.projectID != nil,
                   card.hasContent || !card.settings.isEmpty { parkTopicStart() }
                else { topicStart = nil }
            } else if topicStart != nil {
                if let selectedTopicID { startTopicIDs.insert(selectedTopicID) }
                parkTopicStart()
            }
            if overlay == .newTopic { openTopicStart() }
            else { uncoverComposer() }
        }
    }
    private var topicBulkState: TopicBulk?
    /// DEPARTURES 선택 모드(C7). 켜지 않았거나 다른 프로젝트로 옮겼으면 `nil`.
    var topicBulk: TopicBulk? {
        guard let state = topicBulkState, state.projectID == selectedProjectID else { return nil }
        return state
    }
    /// 질문창 또는 New topic 입력면 하나만 편집한다. 접어 둔 카드와 첨부도 메모리에만 둔다.
    private(set) var topicStart: TopicStartCard? {
        didSet {
            if oldValue?.clientMessageID != topicStart?.clientMessageID { composerGeneration &+= 1 }
        }
    }
    /// 전송을 예약한 뒤 원래 면으로 돌아와도 그 전의 키 입력은 무효다.
    private(set) var composerGeneration = 0
    private var parkedStarts: [String: TopicStartCard] = [:]
    /// New topic을 고른 채 가려졌거나 앱이 잠깐 떠난 주제. 그 주제가 다시 보이면 New topic으로 돌아간다.
    @ObservationIgnored private var startTopicIDs: Set<String> = []
    /// 앱이 잠깐 다른 대화를 보이는 동안 돌아오려고 적어 둔 주제(아티팩트·예약, 라이트 모드, 금융이나 끊긴 연결).
    private var returnTopicIDs: Set<String> {
        let general = selectedProjectID == nil || isFinanceSelected ? generalReturn : nil
        // 관제실에서 라이트 모드로 갔으면 돌아와도 주제를 되돌리지 않는다.
        let full = presentation.returnSelection.flatMap { $0.projectID == headProject?.id ? nil : $0 }
        return Set([deskReturn?.topicID, full?.topicID, general?.topicID].compactMap { $0 })
    }
    var hasParkedStart: Bool { parkedStarts.values.contains { $0.hasContent } }
    /// 앱의 시계(질문창 `다시 보내기` 기한 판정. 시험에서 바꾼다).
    @ObservationIgnored var now: @Sendable () -> Date = { Date() }
    /// 목록에 없는 주제로 바로 이동했을 때(내 답 필요) 읽어 온 주제.
    private(set) var fallbackTopic: Topic? {
        didSet {
            syncTickets()
            if let fallbackTopic { answerSignRequest(fallbackTopic) }
        }
    }
    /// 내장 금융 공간(`kind: finance`, V7.4). `GET /projects` 목록에 없어 따로 든다. 이 세션에서 금융 공간을 알기 전에는 `nil`.
    private(set) var financeProject: Project?
    /// 헤드 지정과 헤드 기억 상태(`GET /head`, V7.5). 연결한 뒤 읽고 관제실을 열 때·설정을 닫을 때 다시 읽는다. 모르면 `nil`.
    private(set) var head: Head? {
        didSet {
            guard oldValue != head else { return }
            if oldValue?.profile != head?.profile || oldValue?.revision != head?.revision ||
                oldValue?.projectID != head?.projectID {
                browserHistory.clear()
                macMonitor.clear()
            }
            syncSecureInputs()
            syncBrowserHistory()
            syncVoiceCall()
        }
    }
    /// 관제실(`kind: head`, 헤드 전용 내장 프로젝트, V7.6). `GET /projects` 목록에 없어 따로 든다. 아직 없거나 모르면 `nil`.
    private(set) var headProject: Project? { didSet { if oldValue?.id != headProject?.id { syncSecureInputs() } } }
    /// 스킬 장터의 상태. 처음 열 때 만들고, 화면을 떠나도 설치 진행을 이어 간다.
    private(set) var skillMarket: SkillMarketModel?
    /// 관제실 칸 화면 설정(설정 > 펫, `ControlRoomPreferences`). 설정이 바뀐다는 알림마다 다시 읽는다.
    private(set) var controlRoomVisible = true
    private(set) var controlRoomClickTarget: ControlRoomClickTarget = .chat
    /// 입력창 위에 붙인 금융 항목("금융 총괄에게 묻기"). 금융 주제로 보내면 `finance_context.focus`로 실리고 지워진다.
    private(set) var financeFocus: FinanceFocus?
    /// 열려 있는 금융 창이 거는 연결(지금 달·탭 알려 주기, 금융 주제 턴 완료 알림). 금융 창이 걸고 닫을 때 뗀다.
    @ObservationIgnored var financeWindow: FinanceWindow?
    /// 금융 공간으로 넘어가기 직전이나 연결이 끊길 때 보던 일반 채팅 자리(프로젝트·주제·목록 필터). 금융 창을 나가거나 다시 이어지면 여기로 돌아간다.
    @ObservationIgnored private var generalReturn = GeneralSelection()
    private(set) var projectSearch = ProjectSearch()
    /// 고정한 프로젝트 ID(고정한 순서, 최대 3개). 이 Mac의 UserDefaults(`hejo.terminal.pinnedProjects`)에 남는다.
    private(set) var pinnedProjectIDs: [String] = []
    /// 주제별 입력창 상태(초안·첨부 칩·전달 상태). **메모리에만** 둔다: 디스크·UserDefaults·로그에 쓰지 않는다.
    private(set) var hubWork = HubWork()
    private(set) var drafts: [String: TopicDraft] = [:]
    /// 서버가 받았다고 답하기 전의 내 글(주제별 보낸 순서). **메모리에만** 둔다.
    private(set) var outgoing = OutgoingMessages()
    /// 메시지가 바뀔 때 그 행만 다시 그리므로 경계 자체는 목록이 관찰하지 않는다.
    @ObservationIgnored private(set) var replyBubbles = ReplyBubbles()
    /// 채팅 목록이 그리는 줄: 서버 목록에 보내는 중인 내 글을 합친 것.
    var chatRows: [ChatRow] { selectedTopicID.map { outgoing.rows(topicID: $0, items: messages.items) } ?? [] }
    /// 내 글별 전달 상태(읽음 판정). **메모리에만** 둔다. 입력창 위 전달 줄(`drafts`의 `deliveries`)과 따로 든다.
    private(set) var readReceipts = ReadReceiptLedger()
    // 동일한 관제실 주제를 유지한 채 헤드만 바뀔 수 있다. 이전 초안을 새 헤드에게 묵시적으로 보내지 않는다.
    private var draftHeads: [String: String] = [:]
    private(set) var recallChat: RecallChatSession?
    @ObservationIgnored var recallIntentInference: @MainActor (String) async -> String? = RecallChatImport.localPrediction
    /// 응답을 기다리는 내 글이 있다(주제와 상관없이).
    var isSending: Bool { customerCardSends.values.contains(.sending) || outgoing.isSending(topicID: nil) }
    private struct CustomerCardKey: Hashable {
        let topicID: String
        let messageID: String
    }
    private enum CustomerCardSend: Equatable { case sending, sent }
    /// 원본 카드 단위로 전송 중과 접수 완료를 기록한다.
    private var customerCardSends: [CustomerCardKey: CustomerCardSend] = [:]
    /// 주제별로 보내기를 기다리는 글(친 순서). 맨 앞이 지금 보내는 글이다.
    @ObservationIgnored private var sendQueues: [String: [QueuedSend]] = [:]
    /// 응답보다 먼저 온 새 글 이벤트의 전달들(`client_message_id` → 전달).
    @ObservationIgnored private var earlyDeliveries: [String: [Delivery]] = [:]
    /// 보내지 못했다고 보고 입력칸에 되돌린 주제별 마지막 글. 늦은 이벤트로 서버가 받았음을 알면 입력칸에서 뺀다.
    @ObservationIgnored private var returnedSends: [String: ReturnedSend] = [:]
    /// 사용자가 중지를 요청한 직원(작업 줄이 '중지를 요청했어요'로 바뀐다). 그 직원의 답이 끝나면 지운다.
    private(set) var stopRequested: Set<String> = []
    /// 펼친 '도구·스킬 사용' 목록의 메시지 id.
    private(set) var expandedActivities: Set<String> = []
    /// 진행 중에 모델·추론·허용을 바꿨다(다음 턴부터 적용 안내).
    private(set) var settingsChangedWhileRunning = false
    private(set) var agentInfoPanel: AgentInfoPanel?
    /// 직원 입장·퇴장 팝오버(C1). `nil`이면 닫혀 있다.
    private(set) var crewManager: CrewManagerState?
    /// 팝오버 아래 '새 직원 고용은 설정 › 직원에서' 링크가 부른다. 인자는 설정 창 탭 이름(`CrewManagerText.agentsSettingsTab` = "agents").
    /// 설정 창을 여는 일은 앱 진입점이 이어 준다(터미널은 설정 창을 직접 알지 못한다).
    @ObservationIgnored var onOpenSettings: (@MainActor (_ tab: String) -> Void)?
    /// 방금 새 주제를 만들며 보낸 첫 글. 처음 읽은 목록에 이미 들어 있어 펫이 '방금 보낸 글'로 알아보는 데 쓴다.
    private(set) var startedMessageID: String?
    /// 이미 '다시 시도'를 요청한 실패 전달(같은 버튼을 다시 누르지 못하게 한다).
    private(set) var retriedDeliveries: Set<String> = []
    /// 이미 '되돌리기 요청'을 보낸 중지된 답의 메시지 id.
    private(set) var undoRequested: Set<String> = []
    private(set) var isCompressing = false
    /// 펼친 고객 카드의 메시지 id(기본은 접힘. 길지 않은 카드는 접히지 않는다).
    private(set) var expandedCards: Set<String> = []
    /// 응답을 기다리는 설정 카드와 되돌리기의 id. 같은 것을 두 번 보내지 않고 화면의 단추도 끈다.
    private(set) var settingsInFlight: Set<String> = []
    /// 설정 카드에서 뺀 줄의 id. 카드가 화면 밖에 나갔다 와도 남는다.
    private(set) var skippedSettings: Set<String> = []
    /// 되돌리기를 보냈고 맥의 결과를 기다리는 줄의 id. 서버는 그때까지 `applied`로 준다.
    private(set) var undoingSettings: Set<String> = []
    /// 눌러서 결과를 기다리는 문자 카드의 id와 누른 단추. 같은 카드를 두 번 보내지 않고 화면의 단추도 끈다.
    private(set) var answeringSmsCards: [String: SmsCardAction] = [:]
    /// 다른 카드에는 계속 답할 수 있다. 응답을 잃고 조회도 못한 카드는 확인하기 전까지 잠가 둔다.
    private(set) var answeringChoiceCards: Set<String> = []
    private(set) var unconfirmedChoices: Set<String> = []
    /// 상태와 상관없이 다시 읽을 메시지의 id.
    @ObservationIgnored private var staleCardMessages: Set<String> = []
    @ObservationIgnored private var cardRead: Task<Void, Never>?
    /// 헤드가 서버 설정을 바꾼 뒤의 목록 다시 읽기. 읽는 사이 또 바뀌면 한 번 더 읽는다.
    @ObservationIgnored private var listReload: Task<Void, Never>?
    @ObservationIgnored private var needsListReload = false
    @ObservationIgnored private var needsHeadReload = false
    /// 대화 복사(H9)가 전체 기록을 읽는 중이다(버튼 비활성, 중복 누름 방지).
    private(set) var isCopyingConversation = false
    /// 대화 복사가 끝난 뒤 약 2초 보이는 안내('대화 N개를 복사했어요'). 그 주제를 보고 있을 때만 화면에 나온다.
    private(set) var conversationCopyStatus: ConversationCopyStatus?

    // MARK: 내부 상태

    @ObservationIgnored private let dependencies: TerminalDependencies
    @ObservationIgnored private(set) var clients: HejoClients?
    /// 연결하지 못했을 때의 다시 연결.
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// 쓰던 것이 속한 서버의 `dbEpoch`. 쓰던 것을 비우면 `nil`이다.
    @ObservationIgnored private var workEpoch: String?
    @ObservationIgnored private var workUserID: String?
    @ObservationIgnored private var headRestore: (id: String, newDraft: Bool)?
    /// 복원 확인이 일시 실패해 대신 열린 대화. 목록 갱신만으로 저장한 자리를 덮지 않는다.
    @ObservationIgnored private var temporaryHeadTopic: String?
    @ObservationIgnored private var projectsLoader: PageLoader<Project>?
    @ObservationIgnored private var topicsLoader: PageLoader<Topic>?
    // 첫 목록의 자동 선택은 진행 중인 열기 요청을 취소하지 않는다.
    // 사용자가 다시 고르거나 선택·연결이 초기화될 때만 이전 요청을 무효화한다.
    @ObservationIgnored private var topicSelectionID = UUID()
    private let replyClock = ReplyReadClock.live
    @ObservationIgnored private(set) var messagesLoader: PageLoader<Message>? {
        didSet {
            if let oldValue, oldValue !== messagesLoader {
                Task { await oldValue.stopReplyRecovery() }
            }
        }
    }
    @ObservationIgnored private var observers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var composerTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var topicsGeneration = -1
    // 삭제 전 시작한 페이지·이벤트가 늦게 도착해도 이 연결에서는 되살리지 않는다.
    @ObservationIgnored private var deletedTopics: Set<String> = []
    @ObservationIgnored private var changingAddress = false
    @ObservationIgnored private var artifactEditWarned: String?
    @ObservationIgnored private var refreshingProjects: Set<String> = []
    @ObservationIgnored private var refreshAgain: Set<String> = []
    @ObservationIgnored private var composerKey: String?
    @ObservationIgnored private var modelReadGeneration = 0
    /// 고객 카드 버튼 재시도가 같은 `client_message_id`를 쓰게 하는 주제별 추적기(성공하면 지운다).
    @ObservationIgnored private var cardButtonTrackers: [CustomerCardKey: SubmissionTracker] = [:]
    /// 터미널 창 닫기(T2). 창 컨트롤러가 닫기 동작을 건다(없으면 아무 일도 없다).
    @ObservationIgnored var closeHandler: (() -> Void)?
    /// 터미널 전체 화면·가득 채우기(T6)·최소화(T7). 창 컨트롤러가 건다.
    @ObservationIgnored var fullScreenHandler: (() -> Void)?
    @ObservationIgnored var maximizeHandler: (() -> Void)?
    @ObservationIgnored var minimizeHandler: (() -> Void)?
    /// 전송마다 붙는 `client_message_id` 생성기(시험에서 바꾼다).
    @ObservationIgnored var makeClientMessageID: @Sendable () -> String = { UUID().uuidString }
    @ObservationIgnored var makeAttachmentPreview: @MainActor (PendingFile) async -> Data? = {
        await AttachmentPreview.make(for: $0)
    }
    /// 메시지 복사(H6)가 쓰는 클립보드(시험에서 바꾼다).
    @ObservationIgnored var clipboard: any Clipboard = SystemClipboard()
    /// 대화 복사(H9) 글의 시각 시간대(`nil`이면 그때의 기기 시간대. 시험에서 고정한다).
    @ObservationIgnored var conversationTimeZone: TimeZone?
    /// 대화 복사 안내가 보이는 시간(시험에서 줄인다).
    @ObservationIgnored var conversationNoticeDuration: Duration = .seconds(2)
    @ObservationIgnored private var conversationNoticeTask: Task<Void, Never>?
    /// 'Finder에서 보기'(G6)가 쓰는 동작(시험에서 바꾼다).
    @ObservationIgnored var fileRevealer: any FileRevealer = SystemFileRevealer()

    /// 설정 창 값(채팅 탭·동작 줄이기)을 읽는 저장소. 시험은 임시 `UserDefaults`를 넣는다.
    let settingsStore: SettingsStore
    @ObservationIgnored private let settingsDefaults: UserDefaults
    @ObservationIgnored private let settingsCenter: NotificationCenter
    @ObservationIgnored nonisolated(unsafe) private var settingsObserver: (any NSObjectProtocol)?
    @ObservationIgnored nonisolated(unsafe) private var agentConfigObserver: (any NSObjectProtocol)?
    /// 헤드 음성대화. 통화는 화면과 창을 여닫아도 이어지므로 여기서 하나만 든다.
    let voicePreferences: VoicePreferences
    let voiceCall: VoiceCallModel
    @ObservationIgnored private var secureOpenTopicID: String?
    /// 설정이 바뀔 때마다 올라간다. 화면이 `chatPreferences`·`isMotionReduced(system:)`를 읽으면 이 값을 함께 관찰해 다시 그려진다.
    private(set) var settingsRevision = 0

    init(
        dependencies: TerminalDependencies, settingsDefaults: UserDefaults = .standard,
        settingsCenter: NotificationCenter = .default, vault: VaultSession = VaultSession(),
        makeVoiceEngine: @escaping () -> any VoiceEngine = { WebVoiceEngine() }
    ) {
        self.vault = vault
        self.dependencies = dependencies
        settingsStore = SettingsStore(defaults: settingsDefaults, center: settingsCenter)
        self.settingsDefaults = settingsDefaults
        self.settingsCenter = settingsCenter
        let voicePreferences = VoicePreferences(defaults: settingsDefaults)
        self.voicePreferences = voicePreferences
        voiceCall = VoiceCallModel(preferences: voicePreferences, makeEngine: makeVoiceEngine)
        artifacts.host = self
        hostSchedules()
        navigation.leave = { [weak self] go in self?.leaveScreen(then: go) }
        TopicDeletionNotice.observe(self)
        chatWidthPreference = TerminalLayoutPreferences(defaults: settingsDefaults).chatWidth
        pinnedProjectIDs = ProjectPinsStore(defaults: settingsDefaults).load()
        let controlRoom = ControlRoomPreferences(defaults: settingsDefaults)
        controlRoomVisible = controlRoom.visible
        controlRoomClickTarget = controlRoom.clickTarget
        // 큐를 지정하지 않아 올린 스레드에서 바로 온다. 주 스레드가 아니면 주 스레드로 넘긴다.
        settingsObserver = settingsCenter.addObserver(forName: .hejoSettingsDidChange, object: nil, queue: nil) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.settingsDidChange() }
            } else {
                Task { @MainActor [weak self] in self?.settingsDidChange() }
            }
        }
        agentConfigObserver = settingsCenter.addObserver(forName: .hejoAgentConfigDidChange, object: nil, queue: nil) { [weak self] notice in
            guard let profile = notice.userInfo?[AgentConfigChangeNotice.profileKey] as? String else { return }
            Task { @MainActor [weak self] in
                guard let self, self.composer.profile == profile else { return }
                await self.reloadComposerModels()
            }
        }
        // 읽을 때마다 지금의 연결을 쓴다(다시 연결·주소 변경으로 클라이언트가 바뀌어도 그대로 동작). 연결이 없으면 실패 → 조용히 0.
        beltUsage = BeltUsageStore(fetch: { [weak self] projectID, since in
            guard let plugin = await self?.pluginClient else { throw HejoError.unexpected("not connected") }
            return try await plugin.projectUsage(projectID: projectID, since: since).totalTokens
        })
        secureInputs.onScreenActivity = { [weak self] active in
            guard let self else { return }
            self.browserHistory.setScreenActive(active)
            if !active { self.syncBrowserHistory() }
        }
        secureInputs.onOpenChanged = { [weak self] topicID, open in
            guard let self else { return }
            // 멈출 때는 주제가 먼저 비므로, 닫힘은 열 때의 주제로 알린다.
            if open { self.secureOpenTopicID = topicID }
            self.voiceCall.secureInputsChanged(topicID: self.secureOpenTopicID, open: open)
            if !open { self.secureOpenTopicID = nil }
        }
        voiceCall.onOpenTopic = { [weak self] topicID in
            Task { @MainActor [weak self] in await self?.openTopic(id: topicID) }
        }
        vault.protectionChanged = { [weak self] protected in
            guard let self else { return }
            if protected {
                self.resetVaultApproval()
                self.macMonitor.stopReading()
            } else if let plugin = self.pluginClient, let head = self.head {
                self.startVaultPolling(plugin, head)
            }
        }
        dependencies.pushSigning?.onUnseen = { [weak self] in self?.notice = ApprovalSigning.unseenText }
        // 설정 > 금고 탭을 직접 열 때 지금의 연결과 헤드를 쓴다.
        vault.currentClient = { [weak self] in self?.pluginClient }
        vault.currentHead = { [weak self] in self?.head?.profile }
    }

    deinit {
        vaultPolling?.cancel()
        if let settingsObserver { settingsCenter.removeObserver(settingsObserver) }
        if let agentConfigObserver { settingsCenter.removeObserver(agentConfigObserver) }
    }

    // MARK: 설정 창 값(7단계 S13–S16·S5)

    /// 채팅 탭 값(보내기 키·답하는 중 기본 mode·도구 표시·메시지 버튼). 화면이 읽으면 설정이 바뀔 때 다시 그려진다.
    var chatPreferences: ChatPreferences {
        _ = settingsRevision
        // 금융 화면 맥락은 새 전달의 context_block에만 들어간다. 기존의 명시적 선택은 유지한다.
        if selectedTopic?.isCustomer == true || financeContext(projectID: selectedTopic?.projectID) != nil {
            return ChatPreferences(defaults: settingsDefaults)
        }
        return settingsStore.chat
    }

    private func setSplitSupport(_ supported: Bool) {
        guard settingsStore.supportsSplitReplies != supported else { return }
        settingsStore.supportsSplitReplies = supported
        settingsRevision += 1
    }

    /// 동작 줄이기(S5): 설정(시스템 따름·항상 켬)과 시스템의 '동작 줄이기' 값(`system`)을 합친 결과.
    func isMotionReduced(system: Bool) -> Bool {
        _ = settingsRevision
        return MotionPolicy.isReduced(defaults: settingsDefaults, systemReduceMotion: system)
    }

    // MARK: 가운데·채팅 너비(10단계 추가 3, L1·L2)

    /// 사용자가 정한 채팅 너비(`nil` = 기본 448). 저장소(UserDefaults)에도 같은 값을 둔다. 창이 좁아 못 낼 때도 이 값은 그대로 둔다.
    private(set) var chatWidthPreference: CGFloat?
    /// 마지막으로 화면이 알려 준 창 내용 너비(손잡이 한도 계산용). 처음엔 기본 창 너비.
    private(set) var contentWidth: CGFloat = TerminalColumnLayout.referenceWindowWidth

    /// 창 너비 `windowWidth`에서의 두 열 너비(채팅·가운데).
    func columns(windowWidth: CGFloat) -> TerminalColumnLayout.Columns {
        TerminalColumnLayout.columns(windowWidth: windowWidth, chatPreference: chatWidthPreference)
    }

    /// 지금 창 너비에서의 두 열 너비.
    var columns: TerminalColumnLayout.Columns { columns(windowWidth: contentWidth) }

    /// 창 내용 너비가 바뀌었다(L1). 채팅 너비 선호값은 그대로이고 가운데가 늘고 준다. 가운데가 최소에 닿으면 채팅이 최소까지 준다.
    func resizeTerminal(contentWidth width: CGFloat) {
        guard width.isFinite, width > 0, width != contentWidth else { return }
        contentWidth = width
    }

    /// 채팅 너비를 정한다(L2 끌기). 448…이 창에서의 최대로 자르고 저장한다. 끌기 중에도 부른다.
    func setChatWidth(_ width: CGFloat) {
        guard width.isFinite else { return }
        storeChatWidth(TerminalColumnLayout.clampChat(width, windowWidth: contentWidth))
    }

    /// 기본 너비로 되돌린다(L2 두 번 누르기). 저장한 값은 지운다.
    func resetChatWidth() { storeChatWidth(nil) }

    /// 손잡이 증가(+1)·감소(-1): 채팅 너비를 24pt씩 바꾼다(접근성 조절 동작).
    func adjustChatWidth(steps: Int) {
        setChatWidth(TerminalColumnLayout.nudged(chat: columns.chat, steps: steps, windowWidth: contentWidth))
    }

    private func storeChatWidth(_ width: CGFloat?) {
        guard width != chatWidthPreference else { return }
        chatWidthPreference = width
        TerminalLayoutPreferences(defaults: settingsDefaults).chatWidth = width
    }

    // MARK: 계산된 값

    var selectedProject: Project? {
        projects.items.first { $0.id == selectedProjectID }
            ?? (isFinanceSelected ? financeProject : isHeadSelected ? headProject : nil)
    }

    /// 지금 고른 프로젝트가 관제실인가(V7.6).
    var isHeadSelected: Bool { selectedProjectID != nil && selectedProjectID == headProject?.id }
    /// 헤드를 해제해 남은 관제실을 보는 중: 지난 대화는 읽을 수 있고 보내기·새 주제는 막는다(받을 헤드가 없다, 계약 6절 **관제실**).
    var isHeadSpaceReadOnly: Bool { isHeadSelected && head?.isAssigned != true }

    var canUseSubtaskBoard: Bool {
        phase.isConnected && pluginClient != nil && eventStream != .stopped && !isHeadSpaceReadOnly && subtaskBoard.isAttached
            && selectedProjectID.map { !deniedSubtaskProjects.contains($0) } != false
    }

    /// 지금 고른 프로젝트가 내장 금융 공간인가(금융 창이 일반 채팅 화면을 금융 주제로 쓰는 중).
    var isFinanceSelected: Bool { selectedProjectID != nil && selectedProjectID == financeProject?.id }

    private var listedTopics: [Topic] {
        guard !arrivalTopics.isEmpty else { return topics.items }
        let listed = Set(topics.items.map(\.id))
        let extra = arrivalTopics.values.filter {
            !listed.contains($0.id) && $0.projectID == selectedProjectID && topicFilter.includes($0)
        }
        return instagram.ordered(topics.items + extra)
    }

    /// 편명 페이지와 처음 열 대화는 그대로 두고 화면에 놓을 줄만 정렬한다.
    var displayedTopics: [Topic] {
        var rows = listedTopics
        if !priorityRows.isEmpty {
            let listed = Set(rows.map(\.id))
            rows += priorityRows.values.filter { !listed.contains($0.id) && topicFilter.includes($0) }
                .sorted { $0.flightNo > $1.flightNo }
        }
        return TopicOrder.sorted(rows, messageTimes: messageTimes, unread: isTopicUnread)
    }

    /// 묶음 탭·찾기가 고르기 전의 주제: 편명 페이지의 값이 가장 새롭고, 나머지는 묶음이 읽은 것이다.
    private var boardPool: [Topic] {
        guard topicGroups.projectID == selectedProjectID else { return displayedTopics }
        var known = topicGroups.rows
        for topic in priorityRows.values { known[topic.id] = topic }
        for topic in listedTopics { known[topic.id] = topic }
        return Array(known.values)
    }

    private var isBoardNarrowed: Bool { topicGroups.isNarrowed && topicGroups.projectID == selectedProjectID }

    /// 출발 안내판의 줄. 묶음 탭이나 찾기를 쓰지 않으면 `displayedTopics`와 같다. 걸러진 줄의 번호는 편명 페이지의 번호가 아니다.
    var boardTopics: [Topic] {
        guard isBoardNarrowed else { return displayedTopics }
        let rows = topicGroups.matches(boardPool).filter { topicFilter.includes($0) }.sorted { $0.flightNo > $1.flightNo }
        return TopicOrder.sorted(rows, messageTimes: messageTimes, unread: isTopicUnread)
    }

    /// 안내판 머리의 개수. 묶음이나 찾기를 쓰면 그 안에서 센다.
    var boardCounts: TopicCounts? {
        guard isBoardNarrowed else { return topics.counts }
        let rows = topicGroups.matches(boardPool)
        let active = rows.count(where: TopicFilter.active.includes)
        return TopicCounts(all: rows.count, active: active, done: rows.count - active)
    }

    func isTopicUnread(_ id: String) -> Bool { hasUnreadReply(id) || isInstagramUnread(id) }

    /// 안내판이 보이면 그 프로젝트의 묶음을 읽는다. 내장 금융 공간에는 묶음이 없다.
    func openTopicGroups() {
        guard let plugin = pluginClient, let id = selectedProjectID, !isFinanceSelected, selectedProject?.kind != .finance else { return }
        topicGroups.open(projectID: id, plugin: plugin)
    }

    private func makeTopicGroups() -> TopicGroupDesk {
        let desk = TopicGroupDesk()
        desk.loadedIDs = { [weak self] in
            guard let self else { return [] }
            return Set(listedTopics.map(\.id)).union(priorityRows.keys).union(arrivalTopics.keys)
        }
        desk.onChange = { [weak self] moved in
            guard let self, !moved.isEmpty else { return }
            for (id, membership) in moved {
                arrivalTopics[id]?.membership = membership
                if priorityRows[id] != nil {
                    changedDuringPriorityRead?.insert(id)
                    priorityRows[id]?.membership = membership
                }
                if topicDuringReload?.id == id { topicDuringReload?.membership = membership }
                if fallbackTopic?.id == id { fallbackTopic?.membership = membership }
            }
            if let loader = topicsLoader { Task { await loader.updateMemberships(moved) } }
        }
        return desk
    }

    /// 탭을 고르면 찾기·필터·고르기를 처음으로 돌린다. 열린 대화는 그대로다.
    func selectTopicTab(_ tab: TopicTab) {
        endTopicBulk()
        topicGroups.select(tab)
        setFilter(.all)
    }

    /// 고른 주제를 옮긴다. 됐으면 고르기를 끝내고 `nil`, 아니면 이유를 돌려준다.
    func moveTopics(_ ids: [String], to groupID: String?) async -> String? {
        let problem = await topicGroups.move(ids, to: groupID)
        if problem == nil { endTopicBulk() }
        return problem
    }

    /// 줄 메뉴에서 옮긴다. 실패한 이유는 알림 줄에 남긴다.
    func moveTopicsNoting(_ ids: [String], to groupID: String?) async {
        notice = await moveTopics(ids, to: groupID)
    }

    /// 고른 주제가 모두 고정돼 있으면 풀고, 아니면 고정하지 않은 것을 보이는 차례대로 고정한다. 3개를 넘으면 하나도 바꾸지 않는다.
    func pinCheckedTopics() async {
        guard let bulk = topicBulk, !bulk.busy, !bulk.checked.isEmpty else { return }
        let pinned = Set(boardPool.filter { $0.pinOrder != nil }.map(\.id))
        let pinning = !Set(bulk.checked).isSubset(of: pinned)
        let targets = boardTopics.filter { bulk.isChecked($0.id) && (!pinning || $0.pinOrder == nil) }
        if pinning, pinned.count + targets.count > 3 {
            notice = "프로젝트마다 주제를 3개까지 고정할 수 있어요."
            return
        }
        notice = nil
        for topic in targets {
            await setTopicPinned(topic, pinned: pinning)
            if notice != nil { return }
        }
        endTopicBulk()
    }

    private func noteActivity(_ message: Message, at time: String) {
        let id = message.topicID
        if time > (messageTimes[id] ?? "") { messageTimes[id] = time }
        if !message.replyPart, message.authorKind == .agent, message.state == .completed, !SilentReply.isSilent(message) {
            readReporter.arrived(topicID: id, seq: message.seq)
        }
    }

    func isInstagramUnread(_ topicID: String) -> Bool {
        instagram.isUnread(topicID: topicID)
    }

    func hasUnreadReply(_ topicID: String) -> Bool {
        readReporter.unread[topicID] != nil || replyReads.hasUnreadReply(topicID)
    }

    /// GATES 프로젝트 박스 표시: 그 프로젝트의 주제 중 안 읽은 직원 답이나 인스타 메시지가 있는가.
    func hasUnread(projectID: String) -> Bool {
        readReporter.unread.values.contains { $0.projectID == projectID }
            || replyReads.hasUnreadReply(projectID: projectID) || instagram.hasUnread(projectID: projectID)
    }

    /// 그 프로젝트에서 안 읽은 답을 쓴 직원(프로필 이름).
    func unreadAuthors(projectID: String) -> Set<String> {
        replyReads.unreadAuthors(projectID: projectID)
    }

    /// 그 주제에서 끝난 답의 마지막 순번(이 세션에 받은 답이 없으면 0).
    func latestAnswerSeq(topicID: String) -> Int {
        replyReads.latestAnswerSeq(topicID: topicID)
    }

    /// 주제 줄의 비행기·사진·상태 단어가 쓰는 값.
    func waitingEntry(_ topic: Topic) -> WaitingFlightStore.Entry {
        WaitingFlightStore.Entry(
            topic: topic, hasPending: !pending.items(forTopic: topic.id).isEmpty,
            answerSeq: replyReads.latestAnswerSeq(topicID: topic.id), endedWithAnswer: replyReads.endedWithAnswer(topicID: topic.id))
    }

    /// 한 답의 위임 줄마다 맡은 직원의 지금 상태와 단계. 고른 주제가 `headTopicID`일 때만 상태를 낸다.
    func ticketHolders(links: [DelegationLink], headTopicID: String?) -> [TicketHolder] {
        guard let headTopicID, headTopicID == selectedTopicID else { return links.map { TicketHolder(link: $0) } }
        return links.map(tickets.holder)
    }

    /// 탑승권이 그려지는 답의 id. 탑승권이 나타나거나 접히면 높이가 달라지므로 채팅이 맨 아래를 따라가는 신호로 쓴다.
    func ticketMessageIDs(_ messages: [Message]) -> [String] {
        messages.filter { message in
            message.topicID == selectedTopicID && (message.delegations ?? []).contains { !$0.isReport && tickets.isOpen($0.id) }
        }.map(\.id)
    }

    /// 고른 주제나 대기 항목이 바뀔 때마다 부른다. 새로 지켜볼 일이 생기면 맡은 직원의 최근 답을 한 번 읽는다.
    private func syncTickets() {
        readTicketSteps(tickets.sync(topicID: selectedTopicID, waitingOn: selectedTopic?.waitingOn, pending: pending.items))
    }

    /// 읽지 못하면 단계 없이 "일하고 있어요"로 두고 안내하지 않는다.
    private func readTicketSteps(_ entries: [WaitingOn]) {
        guard let plugin = pluginClient else { return }
        for topicID in Set(entries.map(\.topicID)) {
            Task { [weak self] in
                guard let page = try? await plugin.messages(topicID: topicID),
                      let self, self.pluginClient?.connectionID == plugin.connectionID else { return }
                for message in page.items { self.tickets.seed(message) }
            }
        }
    }

    func replyDisplayed(_ message: Message) {
        guard message.topicID == selectedTopicID, overlay == nil,
              !message.replyPart, message.authorKind == .agent, message.state == .completed else { return }
        readReporter.shown(topicID: message.topicID, seq: message.seq)
        // 전달 없는 고객 글과 예약 결과는 기존 직원별 답 기록을 지우지 않는다.
        if message.deliveryID != nil { replyReads.markRead(topicID: message.topicID, through: message.seq) }
    }

    func replyHidden(_ message: Message) {
        readReporter.hidden(topicID: message.topicID, seq: message.seq)
    }

    /// 푸시 안내 글의 커밋과 대상 브랜치가 화면에 보였다. 읽음과 따로 센다(말로 한 푸시의 자동 서명, `ApprovalSigning`).
    func pushTargetDisplayed(_ message: Message, target: PushNoticeTarget) {
        guard message.topicID == selectedTopicID, overlay == nil,
              message.authorKind == .agent, message.state == .completed else { return }
        dependencies.pushSigning?.displayed(messageID: message.id, target: target)
    }

    private func makeReadReporter() -> ReadReporter {
        ReadReporter(
            isOpen: { [weak self] in self?.selectedTopicID == $0 && self?.overlay == nil },
            send: { [weak self] in try await self?.pluginClient?.markTopicRead(id: $0, through: $1) })
    }

    var selectedTopic: Topic? {
        guard let id = selectedTopicID else { return nil }
        return knownTopic(id)
    }

    private func knownTopic(_ id: String) -> Topic? {
        return topics.items.first { $0.id == id } ?? arrivalTopics[id] ?? priorityRows[id] ?? (fallbackTopic?.id == id ? fallbackTopic : nil)
    }

    /// 펫은 현재 선택하지 않은 주제에도 답한다. 그 주제의 상태와 설정만 사용한다.
    func replyMode(topicID: String) -> SendMode? {
        guard let topic = knownTopic(topicID), !topic.isCustomer else { return nil }
        let running = selectedTopicID == topicID && messages.hasLoadedInitialPage ? isRunning : topic.status == .boarding
        return running || settingsStore.supportsSplitReplies ? settingsStore.defaultSendMode : nil
    }

    var connectionText: ConnectionStatusText { ConnectionStatusText.make(phase: phase, stream: eventStream) }

    /// 연결되어 있을 때의 플러그인 클라이언트(펫 말풍선 답하기가 그 말풍선의 주제로 보낼 때 쓴다).
    var pluginClient: PluginClient? { clients?.plugin }

    /// 연결된 서버가 보낸 이벤트를 앱이 따로 받아 쓰게 한다(알림 정책 연결, 7단계). 보관·재생된 이벤트도 포함한다.
    @ObservationIgnored var onEvent: (@MainActor (HejoEvent) -> Void)?

    /// 연결된 서버의 Hermes 상태(버전·인증 방식). 설정 창 연결 탭이 읽는다.
    var connectedStatus: HermesStatus? { clients?.status }

    /// 위쪽 막대 '내 답 필요 N'.
    var attentionCount: Int { pending.needsAnswerCount }

    /// 지금 주제의 대기 항목(허락·질문).
    var pendingForSelectedTopic: [Pending] {
        guard let id = selectedTopicID else { return [] }
        return pending.items(forTopic: id)
    }

    func answers(for item: Pending) -> [String: [String]] {
        answerDrafts[item.id] ?? [:]
    }

    func updateAnswers(_ answers: [String: [String]], for item: Pending) {
        guard item.kind == .question, pendingForSelectedTopic.contains(item),
              presentation.mode == .full || lightReady else { return }
        answerDrafts[item.id] = answers.isEmpty ? nil : answers
    }

    /// 선택한 프로젝트 직원 목록.
    var crew: [Member] { selectedProject?.members ?? [] }

    // MARK: 시작·연결

    /// 처음 한 번 연결한다. 이미 시작했으면 아무것도 하지 않는다.
    func start() {
        guard !started else { return }
        started = true
        Task { await connectAndLoad() }
    }

    /// 연결을 다시 시도한다(연결 안 됨·인증 필요 화면의 버튼).
    func reconnect() {
        Task { await connectAndLoad() }
    }

    /// 앱이 이미 연결해 둔 결과를 넘겨 받는다(펫과 연결을 나눠 쓸 때).
    func adopt(_ result: ConnectionResult) {
        started = true
        apply(result)
    }

    func login(provider: String, username: String, password: String) async -> String? {
        do {
            phase = .connecting
            let result = try await dependencies.login(provider, username, password)
            // 같은 서버의 다른 사용자일 수 있다. 자동 재연결과 달리 앞 사용자의 개발 초안도 넘기지 않는다.
            if case .connected = result.state, let workEpoch {
                navigation.context?.agents.dropStudioWork()
                for studio in TopicDeletionNotice.studios where studio.dbEpoch == workEpoch { studio.dropWork() }
            }
            apply(result)
            return nil
        } catch let error as HejoError {
            if case .unauthorized = error { phase = .authRequired(.credentialRejected) } else { phase = .disconnected(error) }
            return error.description
        } catch {
            return "로그인하지 못했어요"
        }
    }

    /// 서버 주소(스킴 포함). 연결 화면의 입력칸 초기값.
    var currentAddress: String { dependencies.currentAddress() }
    var agentPhotos: AgentPhotoStore? { dependencies.agentPhotos }

    /// 서버 주소를 바꾸고 그 주소로 다시 연결한다. 규칙에 맞지 않으면 연결하지 않고 이유를 돌려준다(성공은 `nil`).
    func changeAddress(_ address: String) async -> String? {
        // 서버가 바뀌면 불러온 결과물과 함께 고치던 글도 비운다. 한 번은 알리고, 다시 누르면 바꾼다.
        if artifacts.editing?.isDirty == true, artifactEditWarned != address {
            artifactEditWarned = address
            return "아티팩트에서 고치던 글이 있어요. 다시 누르면 그 글을 버리고 주소를 바꿔요."
        }
        artifactEditWarned = nil
        changingAddress = true
        defer { changingAddress = false }
        do {
            let result = try await dependencies.changeAddress(address)
            phase = .connecting
            apply(result)
            return nil
        } catch let error as HejoError {
            return error.description
        } catch {
            return "주소를 바꾸지 못했어요"
        }
    }

    func shutdown() {
        retry?.cancel()
        voiceCall.update(context: nil)
        stopSession()
        dropWork()
        started = false
    }

    func connectAndLoad() async {
        retry?.cancel()
        phase = .connecting
        apply(await dependencies.connect())
    }

    private func apply(_ result: ConnectionResult) {
        retry?.cancel()
        phase = TerminalConnectionPhase(result.state)
        if case .authRequired(let requirement) = result.state { authProviders = requirement.providers } else { authProviders = [] }
        guard case .connected = result.state, let clients = result.clients else {
            voiceCall.update(context: nil)
            switch result.state {
            case .authRequired, .disconnected(.unauthorized), .disconnected(.forbidden): subtaskBoard.clear()
            default: break
            }
            stopSession()
            if case .disconnected(let error) = result.state { retryConnection(after: error) }
            return
        }
        beginSession(clients)
    }

    /// 연결하지 못했으면 `EventResubscribePolicy`대로 기다렸다가 다시 연결한다. 그동안 화면 상태는 그대로 둔다.
    /// 다시 시도할 일이 아니면 `false`.
    @discardableResult
    private func retryConnection(after error: HejoError, attempt: Int = 0) -> Bool {
        guard case .retry(let delay) = EventResubscribePolicy.decide(error: error, attempt: attempt) else { return false }
        retry = Task { [weak self, wait = waitBeforePendingRetry] in
            await wait(delay)
            guard !Task.isCancelled, let connect = self?.dependencies.connect else { return }
            let result = await connect()
            guard !Task.isCancelled, let self else { return }
            if case .disconnected(let error) = result.state, retryConnection(after: error, attempt: attempt + 1) { return }
            apply(result)
        }
        return true
    }

    // MARK: 세션(연결된 동안)

    private func beginSession(_ clients: HejoClients) {
        stopSession()
        // 연결에 성공한 /health만 반영한다. 이벤트 재구독이나 조회 실패는 마지막 값을 유지한다.
        setSplitSupport(clients.health.supportsReplySplit == true)
        if workEpoch != clients.health.dbEpoch || workUserID != clients.userID { dropWork() }
        workUserID = clients.userID
        workEpoch = clients.health.dbEpoch
        let subtaskServer = clients.plugin.studioServerID + "/" + clients.health.dbEpoch
        subtaskBoard.attach(server: subtaskServer, user: clients.userID)
        self.clients = clients
        avatars.connect(clients.plugin)
        attachmentPhotos.connect(clients.plugin)
        connectSkillMarket()
        connectSchedules()
        notice = nil
        let loader = PageLoader.projects(client: clients.plugin)
        projectsLoader = loader
        observers["projects"] = Task { @MainActor [weak self] in
            for await state in await loader.states() {
                if Task.isCancelled { break }
                self?.projectsChanged(state)
            }
        }
        eventTask = Task { @MainActor [weak self] in await self?.runEventLoop(plugin: clients.plugin) }
        Task { await loader.loadInitial() }
        Task { await loadPendingAndSummary(plugin: clients.plugin) }
        if presentation.mode == .light { loadLightHead() }
        else { Task { await refreshHead() } }
    }

    // MARK: 헤드 음성대화

    /// 지금의 연결과 헤드를 통화에 알린다. 다시 연결하는 동안 잠깐 비는 헤드는 알리지 않아 통화가 이유 없이 끊기지 않는다.
    private func syncVoiceCall() {
        guard let clients, let head else { return }
        voiceCall.update(context: VoiceCallContext(
            connectionID: clients.plugin.connectionID, serverKey: clients.health.dbEpoch,
            head: head.isAssigned ? head.profile : nil, projectID: head.projectID,
            server: LiveVoiceCallServer(plugin: clients.plugin, hermes: clients.hermes)))
    }

    /// 쓰던 것과 보던 자리를 비운다. 같은 주제 ID라도 다른 서버에서는 다른 대화이므로,
    /// 연결한 서버의 `dbEpoch`가 전과 다를 때와 연결을 해제하거나 끝낼 때만 부른다.
    private func dropWork() {
        navigation.context?.agents.dropStudioWork()
        if let workEpoch {
            for studio in TopicDeletionNotice.studios where studio.dbEpoch == workEpoch { studio.dropWork() }
        }
        presentation.resetSession()
        hubWork = HubWork()
        drafts.removeAll()
        draftHeads.removeAll()
        topicStart = nil
        startTopicIDs.removeAll()
        parkedStarts.removeAll()
        dropSends()
        overlay = nil
        readingPositions.removeAll()
        devRooms.reset()
        subtaskBoard.clear()
        deniedSubtaskProjects.removeAll()
        artifactScreen.create = ArtifactCreateDraft()
        generalReturn = GeneralSelection()
        workEpoch = nil
        workUserID = nil
        headRestore = nil
        temporaryHeadTopic = nil
    }

    /// 연결마다의 상태를 비운다. 쓰던 것은 남기고, 다시 이어지면 돌아갈 자리를 적는다.
    private func stopSession() {
        subtaskBoard.pause()
        if let id = clients?.plugin.connectionID {
            for studio in TopicDeletionNotice.studios { studio.connectionEnded(id) }
        }
        noteGeneralPlace()
        presentation.invalidateLoad()
        readReceipts.reset()
        // 보인 푸시 안내와 보낸 글의 기억은 같은 서버로 다시 이어져도 남기지 않는다(계약 6절 **말로 한 푸시**).
        dependencies.pushSigning?.reset()
        tickets.reset()
        topicDuringReload = nil
        isCopyingConversation = false
        conversationCopyStatus = nil
        conversationNoticeTask?.cancel()
        respondingIDs.removeAll()
        headRequest = UUID()
        pendingLoaded = false
        pendingRetryTask?.cancel()
        pendingRetryTask = nil
        pendingRead = nil
        pendingChanges.removeAll()
        pendingFailureNotice = nil
        resetVaultApproval()
        NotificationCenter.default.post(name: .recallSessionChanged, object: nil)
        cancelRecallChat()
        for task in topicLookups.values { task.cancel() }
        topicLookups.removeAll()
        awaitingTopic.removeAll()
        browserHistory.clear()
        macMonitor.clear()
        deletedTopics.removeAll()
        refreshingProjects.removeAll()
        refreshAgain.removeAll()
        arrivalTopics.removeAll()
        topicGroups.reset()
        priorityRows.removeAll()
        changedDuringPriorityRead = nil
        pinRequests.removeAll()
        instagram = InstagramActivity()
        replyReads = ReplyReadTracker()
        messageTimes.removeAll()
        readReporter.reset()
        eventTask?.cancel()
        eventTask = nil
        composerTask?.cancel()
        for task in observers.values { task.cancel() }
        observers.removeAll()
        vault.close(reason: VaultSession.connectionChanged)
        clients = nil
        // 연결이 바뀌면 이전 연결의 카드·그림·전달 추적을 버린다.
        headDeliveries.reset(profile: nil)
        secureInputs.stop()
        headSecureInputTopicID = nil
        avatars.reset()
        attachmentPhotos.reset()
        projectsLoader = nil
        topicsLoader = nil
        topicSelectionID = UUID()
        messagesLoader = nil
        eventStream = .idle
        projects = ListState()
        topics = ListState()
        messages = ListState()
        pending = PendingBoard()
        if selectedProjectID != nil { beltUsage.selectProject(nil) }
        selectedProjectID = nil
        selectedTopicID = nil
        fallbackTopic = nil
        financeProject = nil
        head = nil
        headProject = nil
        skillMarket?.connect(nil, connectionID: nil)
        schedules.connect(nil, links: nil, serverID: nil)
        financeFocus = nil
        composer = ComposerState()
        composerKey = nil
        topicsGeneration = -1
        // 알림 번호는 이어 간다(펫이 새 세션의 첫 이륙을 이미 본 알림으로 여기지 않게). 같은 서버면 아직 보이지 않은 알림
        // (지금 보이는 맨 앞 다음의 것)을 이어서 차례대로 보이고, 다른 서버로 바꿨으면 그 서버의 알림이 아니므로 버린다.
        // 활주로 장면은 세션이 바뀌어도 이어지고, 다음 연결에서 맡은 주제를 단건 조회로 확인한다.
        let server = (try? ConnectionTarget(parsing: dependencies.currentAddress()))?.baseURL.absoluteString ?? dependencies.currentAddress()
        if server != takeoffServer { waitingFlights.forgetAll() }
        waitingFlightsStale = true
        let unseen = server == takeoffServer ? Array(takeoff.noticeBacklog.dropFirst()) : []
        takeoffServer = server
        takeoff = TakeoffTracker(nextNoticeID: takeoff.nextNoticeID, notices: unseen)
        takeoffNoticeTask?.cancel()
        takeoffNoticeTask = nil
        advanceTakeoffNotices()
        runwayLookupTask?.cancel()
        runwayLookupTask = nil
        projectSearch = ProjectSearch()
        stopRequested = []
        expandedActivities = []
        settingsChangedWhileRunning = false
        customerCardSends = [:]
        startedMessageID = nil
        agentInfoPanel = nil
        retriedDeliveries = []
        undoRequested = []
        isCompressing = false
        expandedCards = []
        settingsInFlight = []
        skippedSettings = []
        undoingSettings = []
        answeringSmsCards = [:]
        answeringChoiceCards = []
        unconfirmedChoices = []
        staleCardMessages = []
        cardRead?.cancel()
        cardRead = nil
        listReload?.cancel()
        listReload = nil
        needsListReload = false
        needsHeadReload = false
        cardButtonTrackers = [:]
        browserNoteTracker.reset()
    }

    /// 대기 목록을 바꾼다. 목록을 읽는 중이면 바꾼 일을 모아 두었다가 새 목록에도 다시 적용한다.
    private func changePending(_ change: @escaping (inout PendingBoard) -> Void) {
        change(&pending)
        if pendingRead != nil { pendingChanges.append(change) }
    }

    /// 대기 목록에 관계된 이벤트를 반영한다. 원래 주제가 보관됐으면 서버의 새 응답처럼 `origin`을 뺀다(계약 5절).
    private func applyToPending(_ event: HejoEvent) {
        switch event {
        case .approvalRequested, .questionRequested, .approvalResolved, .questionResolved, .topicUpdated: break
        default: return
        }
        changePending { [deletedTopics] board in
            board.apply(event)
            board.dropOrigins(deletedTopics)
            if case .topicUpdated(let data) = event, data.topic.archived { board.dropOrigins([data.topic.id]) }
        }
    }

    /// 대기 목록('내 답 필요')을 새로 읽는다. 실패하면 안내를 띄우고 `pendingRetryDelays`마다 뒤에서 다시 읽는다(부른 쪽은 기다리지 않는다).
    private func loadPending(plugin: PluginClient) async {
        pendingRetryTask?.cancel()
        pendingRetryTask = nil
        guard let error = await readPending(plugin: plugin) else { return }
        pendingFailureNotice = "대기 중인 허락·질문을 읽지 못했어요: \(describe(error))"
        notice = pendingFailureNotice
        let wait = waitBeforePendingRetry
        pendingRetryTask = Task { [weak self] in
            for delay in Self.pendingRetryDelays {
                await wait(delay)
                guard !Task.isCancelled, await self?.readPending(plugin: plugin) != nil else { return }
            }
        }
    }

    /// 대기 목록을 한 번 읽는다. 읽지 못했으면 그 오류를 돌려준다. 연결이 바뀌었거나 더 새 읽기가 시작됐으면 결과를 버리고 `nil`이다.
    private func readPending(plugin: PluginClient) async -> HejoError? {
        guard pluginClient?.connectionID == plugin.connectionID else { return nil }
        let read = UUID()
        pendingRead = read
        pendingChanges.removeAll()
        let result = await Self.attempt { try await plugin.pending() }
        guard pendingRead == read else { return nil }
        pendingRead = nil
        defer { pendingChanges.removeAll() }
        switch result {
        case .success(let list):
            var board = PendingBoard(list: list)
            for change in pendingChanges { change(&board) }
            pending = withoutDeletedTopics(board)
            pendingLoaded = true
            if let shown = pendingFailureNotice {
                if notice == shown { notice = nil }
                pendingFailureNotice = nil
            }
            return nil
        case .failure(let error):
            pendingLoaded = false
            return error
        }
    }

    /// 대기 목록과 오늘 이륙 수를 새로 읽는다.
    private func loadPendingAndSummary(plugin: PluginClient) async {
        guard pluginClient?.connectionID == plugin.connectionID else { return }
        let generation = avatars.generation
        await loadPending(plugin: plugin)
        guard generation == avatars.generation else { return }
        let deletionCount = deletedTopics.count
        do {
            let summary = try await plugin.summary(utcOffsetMinutes: TimeZone.current.secondsFromGMT() / 60)
            guard generation == avatars.generation, deletionCount == deletedTopics.count else { return }
            takeoff.setSummary(departedToday: summary.departedToday)
        } catch {
            guard generation == avatars.generation, deletionCount == deletedTopics.count else { return }
            notice = "오늘 이륙 수를 읽지 못했어요: \(describe(error))"
        }
    }

    // MARK: 목록 반영

    private func projectsChanged(_ snapshot: PageLoaderState<Project>) {
        let state = ListState(snapshot)
        projects = state
        prunePinnedProjectsIfComplete(state)
        guard presentation.mode == .full, selectedProjectID == nil, state.hasLoadedInitialPage else { return }
        // 끊기기 전에 보던 자리를 다시 연다. 목록에 없는 관제실도 이 길로 열린다.
        let place = generalReturn
        if let id = place.projectID {
            topicFilter = place.filter
            selectProject(id, topic: place.topicID)
        } else if let first = state.items.first(where: { !$0.kind.isBuiltIn }) {
            // 일반 프로젝트가 없으면 그대로 둔다. 목록이 늦게 와도 먼저 고른 주제를 비우지 않는다.
            selectProject(first.id)
        }
    }

    /// 첫 일반 프로젝트를 고른다. 없으면 선택을 비운다(모드 전환·프로젝트 삭제). 내장 공간(금융·관제실)은 서버가 목록에서 빼지만, 들어와 있더라도 일반 채팅이 스스로 고르지 않는다.
    private func selectFirstProject() {
        if let first = projects.items.first(where: { !$0.kind.isBuiltIn }) { selectProject(first.id) } else { deselectProject() }
    }

    private func observeTopicPage(_ loader: PageLoader<Topic>, projectID: String, plugin: PluginClient) {
        observers["topics"] = Task { @MainActor [weak self] in
            for await state in await loader.states() {
                guard !Task.isCancelled, let self, topicsLoader === loader else { break }
                await reconcileSubtaskPage(state, loader: loader, projectID: projectID, plugin: plugin)
                guard !Task.isCancelled, topicsLoader === loader else { break }
                topicsChanged(state)
            }
        }
        Task { [weak self] in
            if self?.subtaskBoard.recovery(for: projectID) != nil { await loader.captureNextReloadForRecovery() }
            await loader.loadInitial()
        }
    }

    private func reconcileSubtaskPage(_ state: PageLoaderState<Topic>, loader: PageLoader<Topic>,
                                      projectID: String, plugin: PluginClient) async {
        guard !Task.isCancelled, topicsLoader === loader, selectedProjectID == projectID,
              pluginClient?.connectionID == plugin.connectionID, state.phase == .idle else { return }
        if let failure = state.failure {
            switch failure.error {
            case .unauthorized, .forbidden, .notFound(.project, _):
                deniedSubtaskProjects.insert(projectID)
                subtaskBoard.revoke(project: projectID)
                await loader.discardRecoveryPage()
            default:
                if !subtaskBoard.isAwaitingReopen(projectID), let token = subtaskBoard.recovery(for: projectID) {
                    subtaskBoard.pauseRecovery(token)
                }
            }
            return
        }
        guard state.hasLoadedInitialPage else { return }
        if state.generation > topicsGeneration { deniedSubtaskProjects.remove(projectID) }
        guard canUseSubtaskBoard, let token = subtaskBoard.recovery(for: projectID),
              let page = await loader.takeCapturedRecoveryPage(generation: state.generation),
              !Task.isCancelled, topicsLoader === loader, selectedProjectID == projectID,
              pluginClient?.connectionID == plugin.connectionID, canUseSubtaskBoard,
              subtaskBoard.recovery(for: projectID) == token else { return }
        for topic in page.items where topic.projectID == projectID && !deletedTopics.contains(topic.id) {
            subtaskBoard.recover(topic, during: token)
        }
        if !subtaskBoard.isAwaitingReopen(projectID) { subtaskBoard.endRecovery(token) }
    }

    private func topicsChanged(_ snapshot: PageLoaderState<Topic>) {
        let previous = selectedTopic
        var state = ListState(snapshot)
        for topic in state.items where deletedTopics.contains(topic.id) {
            state.counts?.subtract(topic)
        }
        state.items.removeAll { deletedTopics.contains($0.id) }
        if state.generation != topicsGeneration || state.failure != nil {
            // 옛 값을 화면에 한 번도 싣지 않도록 여기서 먼저 바꾸고 로더도 맞춘다.
            if let topic = topicDuringReload, let index = state.items.firstIndex(where: { $0.id == topic.id && $0 != topic }) {
                state.items[index] = topic
                if let loader = topicsLoader { Task { await loader.replace(topic) } }
            }
            topicDuringReload = nil
        }
        topics = state

        // 목록의 주제마다 프로젝트 사본을 갱신한다. 값이 같으면 다시 쓰지 않아 화면을 불필요하게 다시 그리지 않는다.
        var reads = replyReads
        for topic in state.items {
            if canUseSubtaskBoard { subtaskBoard.seed(topic) }
            reads.noteProject(topicID: topic.id, projectID: topic.projectID)
            answerSignRequest(topic)
        }
        if reads != replyReads { replyReads = reads }
        for topic in state.items where arrivalTopics[topic.id] != nil || awaitingTopic[topic.id] != nil {
            reconcileArrival(topic)
        }
        if state.generation != topicsGeneration {
            topicsGeneration = state.generation
            if state.hasLoadedInitialPage { loadPriorityTopics() }
            if let id = fallbackTopic?.id, let listed = state.items.first(where: { $0.id == id }) { fallbackTopic = listed }
            takeoff.record(snapshot: state.items)
            runway.snapshot(state.items)
            if waitingFlightsStale, state.hasLoadedInitialPage {
                waitingFlightsStale = false
                waitingFlights.keep(only: Set(displayedTopics.map(\.id)))
            }
            // 다른 기기에서의 삭제에는 이벤트가 없다. 필터·페이지 이동과 구별하려고 단건으로 확인한다.
            if let previous, !previous.archived, !deletedTopics.contains(previous.id),
               state.hasLoadedInitialPage, !state.items.contains(where: { $0.id == previous.id }),
               let plugin = pluginClient {
                checkMissingTopic(previous, plugin: plugin)
            }
        }
        selectFirstVisibleTopicIfNeeded()
        // 금융에서 돌아오면 선택한 ID보다 목록·단건 응답이 늦게 온다. 주제를 확인해야 새 글 면을 열 수 있다.
        if isHeadSelected, previous == nil, selectedTopic != nil { uncoverComposer() }
        rememberHeadTopic()
        syncSecureInputs()
    }

    private var headTopicKey: String? {
        guard let clients, !clients.userID.isEmpty, let room = headProject?.id else { return nil }
        return ControlRoomPreferences.topicKey(server: clients.plugin.studioServerID, user: clients.userID, project: room)
    }

    private func rememberHeadTopic() {
        guard isHeadSelected, let topic = selectedTopic, topic.projectID == selectedProjectID,
              !topic.secret, !topic.archived, temporaryHeadTopic != topic.id, presentation.lastHeadTopic != topic.id else { return }
        // 임시 대화 위에 열린 아티팩트의 미리보기도 원래 저장한 대화를 바꾸지 않는다.
        if let temporaryHeadTopic, deskReturn?.topicID == temporaryHeadTopic { return }
        presentation.lastHeadTopic = topic.id
        if let key = headTopicKey { settingsDefaults.set(topic.id, forKey: key) }
    }

    private func forgetHeadTopic(_ id: String) {
        if presentation.lastHeadTopic == id { presentation.lastHeadTopic = nil }
        if let key = headTopicKey, settingsDefaults.string(forKey: key) == id {
            temporaryHeadTopic = nil
            settingsDefaults.removeObject(forKey: key)
        }
    }

    private func selectFirstVisibleTopicIfNeeded() {
        guard selectedTopicID == nil, presentation.mode == .full || (isHeadSelected && presentation.validated) else { return }
        if isHeadSelected, let restore = headRestore {
            let id = restore.id
            guard topics.hasLoadedInitialPage, observers["restoreHead"] == nil else { return }
            if let topic = listedTopics.first(where: { $0.id == id }) {
                if !topic.archived && !topic.secret && topic.projectID == selectedProjectID {
                    applyTopic(id, markRead: false)
                    if restore.newDraft { switchComposer(toNew: true) }
                    return
                }
            } else if topics.hasMoreBelow || topics.hasMoreAbove || topicFilter != .all, let plugin = pluginClient {
                // 첫 쪽 밖의 대화는 실제로 열 수 있는지 확인한 뒤에만 선택한다.
                observers["restoreHead"] = Task { [weak self] in
                    let result = await Self.attempt { try await plugin.topic(id: id) }
                    guard !Task.isCancelled, let self else { return }
                    self.observers["restoreHead"] = nil
                    guard self.selectedTopicID == nil, self.isHeadSelected, self.headRestore?.id == id else { return }
                    self.headRestore = nil
                    switch result {
                    case .success(let row) where row.id == id && row.projectID == self.selectedProjectID
                        && !row.archived && !row.secret && !self.deletedTopics.contains(id):
                        self.applyTopic(id, known: row, markRead: false)
                        if restore.newDraft { self.switchComposer(toNew: true) }
                        return
                    case .success, .failure(.notFound(.topic, _)), .failure(.forbidden), .failure(.notAMember):
                        self.forgetHeadTopic(id)
                    case .failure:
                        self.temporaryHeadTopic = self.listedTopics.first?.id
                    }
                    self.selectFirstVisibleTopicIfNeeded()
                }
                return
            }
            headRestore = nil
            forgetHeadTopic(id)
        }
        if isFinanceSelected, let firstVisible = financeWindow?.firstVisibleTopic {
            if let id = firstVisible() { applyTopic(id, markRead: false) }
        } else if let first = listedTopics.first {
            applyTopic(first.id, markRead: false)
        }
    }

    // MARK: 선택

    /// 프로젝트를 고른다. `topicID`가 있으면 그 주제를 열고(`known`은 `selectTopic`과 같다), 없으면 주제 목록이 불러와진 뒤 가장 최신 주제를 연다.
    func selectProject(_ id: String, topic topicID: String? = nil, known: Topic? = nil) {
        guard let clients else { return }
        if selectedProjectID == id, topicID == nil || topicID == selectedTopicID { return }
        let projectChanged = selectedProjectID != id
        let starts = startTopicIDs.intersection(returnTopicIDs)
        if projectChanged { cancelRecallChat() }
        if projectChanged { crossFinanceBoundary(to: id) }
        selectedProjectID = id
        if projectChanged {
            resetPriorityTopics()
            topicGroups.reset()
            beltUsage.selectProject(id)
            crewManager = nil
            topicsGeneration = -1
            topics = ListState()
            observers["topics"]?.cancel()
            let loader = PageLoader.topics(client: clients.plugin, projectID: id, filter: topicFilter)
            topicsLoader = loader
            observeTopicPage(loader, projectID: id, plugin: clients.plugin)
            clearTopicSelection()
            if topicID == nil, isHeadSelected, let key = headTopicKey, let saved = settingsDefaults.string(forKey: key) {
                headRestore = (saved, starts.contains(saved))
            }
            if financeProject?.id != id, headProject?.id != id, !projects.items.contains(where: { $0.id == id }) {
                lookupUnlistedProject(id)
            }
        }
        if let topicID {
            // 돌아올 자리를 다시 여는 동작은 목록에서 주제를 직접 고른 것이 아니다.
            selectTopic(topicID, known: known, direct: false)
            if starts.contains(topicID) { startTopicIDs.insert(topicID) }
            uncoverComposer()
        }
    }

    // MARK: 금융 창(내장 금융 공간, V7.4)

    /// 금융 창에 들어간다: 내장 금융 공간(`chat_state`의 `project_id`)을 읽어 고른다. 금융 창의 대화 칸은 일반 채팅 화면이
    /// 이 프로젝트의 주제를 보여 주는 것이다. 이미 들어와 있으면 구성원(금융 총괄)만 새로 읽는다(지정을 바꾼 뒤).
    /// 들어가기 전에 보던 프로젝트·주제·필터는 `selectProject`가 적어 두고 `leaveFinance`가 되돌린다.
    @discardableResult
    func enterFinance(projectID: String) async -> Bool {
        guard let plugin = clients?.plugin, !projectID.isEmpty else { return false }
        let generation = avatars.generation
        do {
            let project = try await plugin.project(id: projectID)
            guard avatars.generation == generation, clients != nil, project.kind == .finance else { return false }
            let refreshing = isFinanceSelected
            financeProject = project
            selectProject(project.id)
            // 총괄이 바뀌면 주제의 받는 직원도 바뀐다(계약 6절): 이미 보고 있던 목록을 서버 기준으로 다시 맞춘다.
            if refreshing { await topicsLoader?.reload() }
            return true
        } catch {
            if avatars.generation == generation { notice = "금융 대화를 열지 못했어요: \(describe(error))" }
            return false
        }
    }

    /// 금융 창을 나간다: 일반 채팅을 들어가기 전에 보던 프로젝트·주제로 되돌린다(그 프로젝트가 없어졌으면 첫 프로젝트).
    func leaveFinance() {
        financeFocus = nil
        guard isFinanceSelected else { return }
        let target = generalReturn
        if let id = target.projectID, id == headProject?.id || projects.items.contains(where: { $0.id == id }) {  // 관제실은 목록에 없다
            selectProject(id, topic: target.topicID)
        } else {
            topicFilter = target.filter
            selectFirstProject()
        }
    }

    /// "금융 총괄에게 묻기": 금융 항목 하나를 입력창 위에 붙인다(한 번에 하나, 새로 붙이면 바뀐다).
    func attachFinanceFocus(_ focus: FinanceFocus) {
        guard (1...FinanceFocus.idMaxChars).contains(focus.id.count) else { return }
        financeFocus = focus
    }

    func clearFinanceFocus() { financeFocus = nil }

    /// 금융 공간과 일반 프로젝트 사이를 넘을 때: 들어가면 돌아올 자리를 적고 주제 목록을 전체로, 나오면 필터를 되돌린다.
    private func crossFinanceBoundary(to id: String) {
        let wasFinance = isFinanceSelected
        noteGeneralPlace()
        if id == financeProject?.id {
            topicFilter = .all
        } else if wasFinance {
            topicFilter = generalReturn.filter
            financeFocus = nil
        }
    }

    /// 지금 보는 일반 채팅 자리를 적는다. 고른 프로젝트가 없거나 금융 공간이면 적어 둔 자리를 그대로 둔다.
    private func noteGeneralPlace() {
        guard let selectedProjectID, !isFinanceSelected else { return }
        generalReturn = GeneralSelection(projectID: selectedProjectID, topicID: selectedTopicID, filter: topicFilter)
    }

    /// 목록에 없는 프로젝트를 골랐다('내 답 필요'로 금융·관제실 주제에 바로 왔을 때, 다시 이어져 보던 자리를 열 때).
    /// 내장 금융 공간이면 기억해서 금융 창이 열리게 하고, 관제실이면 기억해서 관제실 칸이 고른 것으로 보이게 한다.
    /// 서버에 없는 프로젝트면 첫 프로젝트로 간다.
    private func lookupUnlistedProject(_ id: String) {
        guard let plugin = clients?.plugin else { return }
        Task { @MainActor [weak self] in
            do {
                let project = try await plugin.project(id: id)
                guard let self, self.selectedProjectID == id else { return }
                switch project.kind {
                case .finance where self.financeProject?.id != id:
                    self.financeProject = project
                    if self.topicFilter != .all { self.setFilter(.all) }
                case .head where self.headProject?.id != id:
                    self.headProject = project
                    self.rememberHeadTopic()
                default:
                    break
                }
            } catch HejoError.notFound(.project, _) {
                guard let self, self.selectedProjectID == id, self.pluginClient?.connectionID == plugin.connectionID else { return }
                self.selectFirstProject()
            } catch {}
        }
    }

    // MARK: 관제실(헤드 전용 내장 프로젝트, V7.6)

    /// 헤드 지정·관제실을 다시 읽는다(연결 직후, 관제실을 열 때, 설정을 닫을 때). 실패하면 아는 값을 그대로 둔다.
    func resumeVaultPollingIfNeeded() async {
        guard presentation.mode == .full, isHeadSelected, !vault.protected,
              dependencies.approvalSigner != nil, vaultPolling == nil else { return }
        await refreshHead()
    }

    func refreshHead(attempt: Int = 0) async {
        if presentation.mode == .light {
            loadLightHead(attempt: attempt)
            await presentation.headLoad?.value
            return
        }
        guard let plugin = clients?.plugin else { return }
        let request = UUID()
        headRequest = request
        let generation = avatars.generation
        do {
            let fresh = try await plugin.head()
            guard avatars.generation == generation, headRequest == request, presentation.mode == .full, clients != nil else { return }
            if head?.revision != fresh.revision || head?.profile != fresh.profile || head?.projectID != fresh.projectID {
                cancelRecallChat()
                resetVaultApproval()
                headProject = nil
            }
            head = fresh
            guard let projectID = fresh.projectID else { headProject = nil; return }
            let project = try await plugin.project(id: projectID)
            guard avatars.generation == generation, headRequest == request, presentation.mode == .full, clients != nil else { return }
            guard project.kind == .head, project.id == projectID else {
                resetVaultApproval()
                headProject = nil
                return
            }
            headProject = project
            startVaultPolling(plugin, fresh)
            if isHeadSelected, let topicsLoader { await topicsLoader.reload() }
        } catch {
            guard avatars.generation == generation, headRequest == request, presentation.mode == .full, clients != nil else { return }
            switch error {
            case HejoError.unauthorized, HejoError.forbidden:
                resetVaultApproval()
                cancelRecallChat()
                headProject = nil
                head = nil
            default: break
            }
            retryHead(after: error, attempt: attempt)
        }
    }

    /// 헤드를 읽지 못했으면 `EventResubscribePolicy`대로 기다렸다가 다시 읽는다. 그 사이 다른 읽기가 시작됐거나 연결이 바뀌었으면 그만둔다.
    private func retryHead(after error: Error, attempt: Int) {
        guard case .retry(let delay) = EventResubscribePolicy.decide(error: hejoError(error), attempt: attempt) else { return }
        Task { [weak self, request = headRequest, wait = waitBeforePendingRetry] in
            await wait(delay)
            guard let self, headRequest == request else { return }
            await refreshHead(attempt: attempt + 1)
        }
    }

    /// 헤드 확인과 화면 이동을 분리한다. 전체 화면의 설정 탭이나 기록부는 건드리지 않는다.
    func loadLightHead(attempt: Int = 0) {
        guard presentation.mode == .light, phase.isConnected, let plugin = pluginClient else { return }
        resetVaultApproval()
        headRequest = UUID()
        presentation.invalidateLoad()
        presentation.loading = true
        let token = presentation.generation
        let selected = selectedTopicID
        presentation.headLoad = Task { @MainActor [weak self] in
            do {
                let fresh = try await plugin.head()
                guard let self, self.presentation.generation == token, !Task.isCancelled else { return }
                guard fresh.isAssigned, let id = fresh.projectID else {
                    self.head = fresh
                    if self.headProject?.id != fresh.projectID { self.headProject = nil }
                    self.presentation.loading = false
                    self.presentation.unassigned = !fresh.isAssigned
                    self.presentation.failure = "관제실에서 헤드를 지정해 주세요."
                    return
                }
                let project = try await plugin.project(id: id)
                guard self.presentation.generation == token, !Task.isCancelled else { return }
                self.presentation.loading = false
                guard self.phase.isConnected, self.selectedTopicID == selected, project.kind == .head,
                      project.id == id, project.leadProfile == fresh.profile,
                      project.members.contains(where: { $0.profile == fresh.profile }) else {
                    self.presentation.failure = "관제실을 다시 확인해 주세요."
                    return
                }
                if self.head?.profile != fresh.profile || self.head?.revision != fresh.revision { self.cancelRecallChat() }
                self.head = fresh
                self.headProject = project
                let same = self.selectedProjectID == id
                self.selectProject(id)
                self.setFilter(.all)
                self.presentation.validated = true
                if same { await self.topicsLoader?.reload() }
            } catch {
                guard let self, self.presentation.generation == token, !Task.isCancelled else { return }
                self.presentation.loading = false
                self.presentation.failure = "관제실 정보를 읽지 못했어요."
                self.retryHead(after: error, attempt: attempt)
            }
        }
    }

    func retryLightHead() {
        guard phase.isConnected, let plugin = pluginClient else { reconnect(); return }
        loadLightHead()
        Task { await loadPendingAndSummary(plugin: plugin) }
    }

    /// 스킬·예약에서 쓰던 글이 있으면 먼저 묻는다. 갈 대화를 따로 고르지 않았으면 들어오기 전 대화로 되돌린다.
    private func leaveScreen(restoreConversation: Bool = true, then go: @escaping @MainActor () -> Void) {
        switch navigation.screen {
        // 연결이 끊기면 스킬 화면이 내려가 쓰던 글도 물을 창도 없다.
        case .skills where phase.isConnected: skillMarket?.requestLeave(go)
        case .artifacts:
            if restoreConversation { leaveArtifacts() }
            go()
        case .schedule:
            schedules.requestLeave { [weak self] in
                if restoreConversation { self?.leaveSchedule() }
                go()
            }
        case .chat, .settings, .skills: go()
        }
    }

    /// 고른 대화를 채팅에서 연다. 스킬·예약에서 쓰던 글을 묻는 동안에는 원래 대화로 돌아갈 자리를 유지한다.
    @discardableResult
    func openInChat(_ select: @escaping @MainActor (TerminalModel) -> Void) -> Bool {
        leaveScreen(restoreConversation: false) { [weak self] in
            guard let self else { return }
            let before = deskReturn
            deskReturn = nil
            navigation.showChat()
            select(self)
            // 금융 대화로 갔으면 금융을 나갈 때 돌아갈 곳은 결과물의 대화가 아니라 아티팩트에 들어오기 전 대화다.
            if let before { (generalReturn.projectID, generalReturn.topicID) = before }
        }
        return navigation.screen == .chat
    }

    /// 관제실을 연다(관제실 칸을 눌렀을 때·환승 띠의 원래 대화). 관제실이 아직 없으면(헤드 미지정) 관제실 설정을 연다.
    @discardableResult
    func enterHead(topic topicID: String? = nil, known: Topic? = nil) async -> Bool {
        // 같은 주제로 돌아와도 새로 고른 대화라면 늦게 끝난 갱신으로 덮지 않는다.
        let selection = topicSelectionID
        await refreshHead()
        guard topicSelectionID == selection else { return false }
        // 관제실이 아직 없으면(헤드를 한 번도 지정하지 않음) 관제실 설정으로 간다. 헤드를 해제해 남은 관제실은 읽기 전용으로 연다
        // (`isHeadSpaceReadOnly`, REQ-TWR-03 AC-03).
        guard let project = headProject else {
            navigation.openSettings(.controlRoom)
            return false
        }
        return openInChat {
            $0.selectProject(project.id, topic: topicID, known: known)
            if let topicID { $0.focusPending(topicID: topicID) }
        }
    }

    /// 관제 기록부(헤드 기억 화면)를 연다: 설정의 관제 기록부 탭으로 간다. 설정을 닫으면 보던 채팅으로 돌아온다.
    func openHeadMemory() {
        navigation.openSettings(.headMemory)
        Task { await refreshHead() }
    }

    // MARK: 스킬 장터

    func openSkillMarket() {
        if skillMarket == nil {
            let market = SkillMarketModel(texts: .bundled(), defaults: settingsDefaults)
            market.host = SkillMarketHost(
                openNewTopic: { [weak self] in self?.startTopic(with: $0, text: $1, replacing: $2) ?? .noProject },
                openHire: { [weak self] in self?.navigation.openSettings(.agents) })
            skillMarket = market
            connectSkillMarket()
        }
        guard !navigation.showingSkillMarket else { return }
        navigation.leave { [weak self] in self?.navigation.show(.skills) }
    }

    private func connectSkillMarket() {
        guard let clients else { return }
        skillMarket?.connect(SkillHubClient(hermes: clients.hermes, plugin: clients.plugin),
                             connectionID: clients.plugin.studioServerID)
    }

    /// 그 직원이 있는 프로젝트의 새 대화 카드를 열고 글을 채운다(보내지 않는다). 보던 프로젝트를 먼저 쓰고, 헤드면 관제실을 쓴다.
    private func startTopic(with profile: String, text: String, replacing: Bool) -> SkillMarketHost.TopicResult {
        let general = projects.items.filter { !$0.kind.isBuiltIn && $0.members.contains { $0.profile == profile } }
        let target = general.first { $0.id == selectedProjectID }?.id
            ?? (head?.isAssigned == true && head?.profile == profile ? headProject?.id : nil)
            ?? general.first?.id
        guard let target else { return .noProject }
        if !replacing, topicStart?.hasContent == true || parkedStarts[target]?.hasContent == true { return .hasDraft }
        if replacing {
            parkedStarts[target] = nil
            if topicStart?.projectID == target { topicStart = nil }
        }
        overlay = nil
        navigation.showChat()
        selectProject(target)
        overlay = .newTopic
        setTopicStartText(text)
        return .opened
    }

    /// 관제실 칸을 눌렀을 때: 헤드 미지정이면 관제실 설정, 아니면 설정(펫 탭)의 '누르면 갈 곳'.
    func openControlRoom() async {
        guard head?.isAssigned == true else {
            navigation.openSettings(.controlRoom)
            return
        }
        switch controlRoomClickTarget {
        case .chat: await enterHead()
        case .memory: openHeadMemory()
        }
    }

    /// 관제실 칸의 우클릭 바로가기.
    func perform(_ item: ControlRoomMenuItem) async {
        switch item {
        case .chat: await enterHead()
        case .memory: openHeadMemory()
        case .settings: navigation.openSettings(.controlRoom)
        case .boxSettings: navigation.openSettings(.pet, target: .controlRoomBox)
        }
    }

    private func settingsDidChange() {
        settingsRevision += 1
        let controlRoom = ControlRoomPreferences(defaults: settingsDefaults)
        if controlRoomVisible != controlRoom.visible { controlRoomVisible = controlRoom.visible }
        if controlRoomClickTarget != controlRoom.clickTarget { controlRoomClickTarget = controlRoom.clickTarget }
    }

    /// 환승 띠의 '원래 대화 보기': 헤드가 연결을 시작한 주제로 간다(관제실 주제면 관제실, 아니면 그 주제의 프로젝트).
    func openRouteOrigin(_ route: MessageRoute) async {
        await openTopic(id: route.originTopicID, failure: "원래 대화를 열지 못했어요")
    }

    /// 주제 id 하나로 그 주제를 연다(V7.7: 위임 줄, 관제실에 보이는 대기 카드, 환승 띠, 기록부 출처가 함께 쓴다).
    /// 관제실 주제면 관제실로, 아니면 그 주제의 프로젝트와 주제로 간다. 읽지 못하면 `failure` 안내를 띄우고 지금 선택을 그대로 둔다.
    @discardableResult
    func openTopic(id topicID: String, failure: String = "그 대화를 열지 못했어요") async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        let generation = avatars.generation
        let selection = topicSelectionID
        do {
            let token = presentation.generation
            let target = try await Self.readTopic(topicID, plugin: plugin)
            guard topicSelectionID == selection, avatars.generation == generation,
                  !deletedTopics.contains(topicID), presentation.generation == token else { return false }
            if presentation.mode == .light, target.projectID == headProject?.id, lightReady {
                selectTopic(target.id, known: target)
                focusPending(topicID: target.id)
                return true
            }
            guard ensureFullMode() else { return false }
            if target.projectID == headProject?.id { return await enterHead(topic: target.id, known: target) }
            return openInChat {
                $0.selectProject(target.projectID, topic: target.id, known: target)
                $0.focusPending(topicID: target.id)
            }
        } catch {
            if topicSelectionID == selection, avatars.generation == generation { notice = "\(failure): \(describe(error))" }
            return false
        }
    }

    /// 주제 하나를 읽는다. 읽지 못하면 한 번만 더 읽는다. 서버가 없다고 답한 주제는 다시 읽어도 같다.
    private nonisolated static func readTopic(_ id: String, plugin: PluginClient) async throws -> Topic {
        do {
            return try await plugin.topic(id: id)
        } catch {
            if case HejoError.notFound = error { throw error }
            return try await plugin.topic(id: id)
        }
    }

    /// 금융 창에서 금융 공간으로 보내는 글에 실을 화면 맥락. 금융 창이 닫혀 있거나 금융 공간이 아니면 `nil`이다
    /// (일반 프로젝트에 실으면 서버가 400으로 거절한다).
    private func financeContext(projectID: String?) -> FinanceContext? {
        guard let projectID, projectID == financeProject?.id, let screen = financeWindow?.screen() else { return nil }
        return FinanceContext(
            month: screen.month, page: screen.page,
            focus: financeFocus.map { FinanceContext.Focus(kind: $0.kind, id: $0.id) })
    }

    private func financeContext(topicID: String) -> FinanceContext? {
        guard topicID == selectedTopicID else { return nil }
        return financeContext(projectID: selectedTopic?.projectID ?? selectedProjectID)
    }

    /// 맥락을 실어 보낸 글이 받아들여졌다: 붙였던 항목 표시를 지운다(그 사이 다른 항목을 붙였으면 둔다).
    private func financeContextSent(_ context: FinanceContext?) {
        guard let sent = context?.focus, financeFocus?.kind == sent.kind, financeFocus?.id == sent.id else { return }
        financeFocus = nil
    }

    /// 주제를 고른다. 목록(`topics`)에 아직 없으면 `GET /topics/{id}`로 읽어 채팅 머리에 쓴다.
    /// `known`은 방금 목록에 넣어 그 값을 이미 아는 주제(질문창 성공)다: 목록이 갱신되기 전까지 그 값을 쓰고 다시 읽지 않는다.
    func selectTopic(_ id: String, known: Topic? = nil, markRead: Bool = true, direct: Bool = true) {
        topicSelectionID = UUID()
        applyTopic(id, known: known, markRead: markRead, direct: direct)
    }

    private func applyTopic(_ id: String, known: Topic? = nil, markRead: Bool, direct: Bool = true) {
        guard let clients, !deletedTopics.contains(id) else { return }
        if markRead && instagram.isUnread(topicID: id) { instagram.markRead(topicID: id) }
        if direct, markRead, temporaryHeadTopic == id {
            temporaryHeadTopic = nil
            if selectedTopicID == id { rememberHeadTopic() }
        }
        guard selectedTopicID != id else { return }
        cancelRecallChat()
        // 끝나지 않은 카드 이동이 남아 있으면 나중에 그 주제를 다시 열 때 읽던 자리를 잃는다.
        presentation.pendingFocusTopicID = nil
        headRestore = nil
        selectedTopicID = id
        messages = ListState()
        observers["messages"]?.cancel()
        let loader = PageLoader.messages(client: clients.plugin, topicID: id, replyClock: replyClock)
        messagesLoader = loader
        observers["messages"] = Task { @MainActor [weak self] in
            for await state in await loader.states() {
                if Task.isCancelled { break }
                if case .notFound(.topic, _)? = state.failure?.error {
                    self?.recordDeletion(id, projectID: self?.selectedProjectID, connectionID: clients.plugin.connectionID)
                    break
                }
                guard let self, self.selectedTopicID == id else { break }
                let replacedPage = self.messages.generation != state.generation
                if replacedPage || self.messages.items.first?.id != state.items.first?.id {
                    self.replyBubbles.keepListed(state.items)
                }
                if replacedPage && state.failure == nil {
                    self.reconcileDeliveryResults(topicID: id, messages: state.items)
                }
                self.messages = ListState(state)
                self.pruneOutgoing()
                self.syncBrowserHistory()
            }
        }
        Task { await loader.loadInitial() }
        fallbackTopic = nil
        stopRequested = []
        settingsChangedWhileRunning = false
        if let known, known.id == id {
            if !topics.items.contains(where: { $0.id == id }) { fallbackTopic = known }
        } else if let topic = priorityRows[id] {
            fallbackTopic = topic
        } else if arrivalTopics[id] == nil && !topics.items.contains(where: { $0.id == id }) {
            Task { [weak self] in
                let result = await Self.attempt { try await Self.readTopic(id, plugin: clients.plugin) }
                guard let self, self.selectedTopicID == id,
                      self.pluginClient?.connectionID == clients.plugin.connectionID,
                      // 읽는 동안 이벤트로 받은 값이 더 새롭다.
                      self.fallbackTopic == nil else { return }
                switch result {
                case .success(let topic):
                    let firstLoad = self.selectedTopic == nil
                    self.fallbackTopic = topic
                    if self.isHeadSelected, firstLoad { self.uncoverComposer() }
                    self.rememberHeadTopic()
                case .failure(let error): if self.selectedTopic == nil { self.notice = "그 대화를 열지 못했어요: \(self.describe(error))" }
                }
            }
        }
        rememberHeadTopic()
        composer = ComposerState()
        composerKey = nil
    }

    private func clearTopicSelection() {
        headRestore = nil
        // 금융 등에서 같은 자리로 돌아와도 임시 대화는 직접 고르기 전까지 임시다.
        observers.removeValue(forKey: "restoreHead")?.cancel()
        cancelRecallChat()
        selectedTopicID = nil
        observers["messages"]?.cancel()
        topicSelectionID = UUID()
        messagesLoader = nil
        messages = ListState()
        fallbackTopic = nil
        composer = ComposerState()
        composerKey = nil
    }

    func setFilter(_ filter: TopicFilter) {
        guard filter != topicFilter, let clients, let projectID = selectedProjectID else { return }
        topicFilter = filter
        resetPriorityTopics()
        topicsGeneration = -1
        topics = ListState()
        observers["topics"]?.cancel()
        let loader = PageLoader.topics(client: clients.plugin, projectID: projectID, filter: filter)
        topicsLoader = loader
        observeTopicPage(loader, projectID: projectID, plugin: clients.plugin)
    }

    /// 위쪽 막대 '내 답 필요 N': 답할 주제로 차례로 이동하고(끝에서 처음으로) 그 카드를 보인다.
    func jumpToNextAttention() {
        let targets = AttentionNavigator.targets(from: pending)
        guard let target = AttentionNavigator.next(after: selectedTopicID, in: targets) else { return }
        openInChat {  // 다른 화면이 채팅을 덮고 있으면 닫고 그 주제를 보인다
            $0.selectProject(target.projectID, topic: target.topicID)
            $0.focusPending(topicID: target.topicID)
        }
    }

    /// 지금 보는 주제의 답할 곳으로 목록을 옮긴다: 허락·질문 카드, 카드 대기뿐이면 맨 아래(그 카드가 마지막 글이다).
    /// 주제를 고른 뒤에 부른다. 그 주제를 보고 있지 않거나 답할 것이 없으면 아무 일도 없다.
    func focusPending(topicID: String) {
        guard selectedTopicID == topicID,
              !pending.items(forTopic: topicID).isEmpty || pending.topicIDsNeedingAnswer.contains(topicID) else { return }
        presentation.pendingFocusTopicID = topicID
    }

    // MARK: 스크롤(점진 로딩)

    func projectRowAppeared(_ id: String) {
        guard let loader = projectsLoader else { return }
        Task { await loader.itemAppeared(id) }
    }

    private func resetPriorityTopics() {
        observers.removeValue(forKey: "priority")?.cancel()
        changedDuringPriorityRead = nil
        priorityRows.removeAll()
    }

    /// 편명 쪽을 끝까지 훑지 않고 한 번만 조회한다. 그 사이 보관·삭제된 주제를 되살리지 않는다.
    private func loadPriorityTopics() {
        guard let plugin = pluginClient, let project = selectedProjectID, let loader = topicsLoader,
              topics.hasMoreBelow || topics.hasMoreAbove else { resetPriorityTopics(); return }
        observers["priority"]?.cancel()
        changedDuringPriorityRead = []
        observers["priority"] = Task { [weak self] in
            let rows = try? await plugin.priorityTopics(projectID: project)
            guard !Task.isCancelled, let self else { return }
            let changed = changedDuringPriorityRead ?? []
            changedDuringPriorityRead = nil
            guard let rows else {
                // 확장 조회가 없는 옛 서버는 진행 중 주제가 더 있을 때만 바로 다음 쪽까지 보충한다.
                if topicFilter == .all, topics.hasMoreBelow,
                   (topics.counts?.active ?? 0) > topics.items.filter({ TopicFilter.active.includes($0) }).count {
                    await loader.loadBelow()
                }
                return
            }
            let known = Set(topics.items.map(\.id))
            var extra = priorityRows.filter { changed.contains($0.key) }
            for row in rows where row.projectID == project && !row.archived && !known.contains(row.id)
                && !changed.contains(row.id) && !deletedTopics.contains(row.id) {
                extra[row.id] = row
            }
            priorityRows = extra
        }
    }

    func topicRowAppeared(_ id: String) {
        guard let loader = topicsLoader else { return }
        Task { await loader.itemAppeared(id) }
    }

    func messageRowAppeared(_ id: String) {
        guard let loader = messagesLoader else { return }
        Task { await loader.itemAppeared(id) }
    }

    func retryProjects() { if let loader = projectsLoader { Task { await loader.retry() } } }
    func retryTopics() {
        guard let loader = topicsLoader else { return }
        let denied = selectedProjectID.map(deniedSubtaskProjects.contains) == true
        Task {
            if denied { await loader.reload() }
            else { await loader.retry() }
        }
    }
    func retryMessages() { if let loader = messagesLoader { Task { await loader.retry() } } }

    // MARK: 펫 이륙 알림 차례

    /// 알림 차례 목록의 맨 앞을 `takeoffNoticeDuration` 동안 보인 뒤 다음으로 넘긴다(이미 넘기는 중이면 그대로).
    /// 활주로 장면과 무관하다. 목록이 비면 멈춘다.
    private func advanceTakeoffNotices() {
        guard takeoffNoticeTask == nil, let head = takeoff.currentNotice else { return }
        let duration = takeoffNoticeDuration
        takeoffNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.takeoffNoticeTask = nil
            self.takeoff.noticeShown(id: head.id)
            self.advanceTakeoffNotices()
        }
    }

    // MARK: 활주로

    /// 다시 연결할 때마다 한 번: 맡은 주제와 제외 목록의 주제 가운데 지금 목록에서 확인되지 않은 것을 단건 조회로 확인한다
    /// 404이거나 끝난 상태면 놓고, 진행 중이면 유지하고, 조회가 실패하면 유지한 채 다음 다시 연결 때 다시 확인한다.
    /// 프로젝트·필터 전환이나 쪽 넘김에서는 부르지 않는다. 앞 차례는 취소하고, 늦게 온 결과는 활주로 쪽이 버린다.
    private func verifyRunwayTopics(plugin: PluginClient) {
        runwayLookupTask?.cancel()
        runwayLookupTask = nil
        let targets = runway.topicsToVerify(listed: Set(topics.items.map(\.id)))
        let round = runway.beginVerification(targets)
        guard !targets.isEmpty else { return }
        runwayLookupTask = Task { @MainActor [weak self] in
            for id in targets {
                guard !Task.isCancelled, self?.runway.isCurrentVerification(round) == true else { return }
                let result: RunwayDirector.Lookup
                do {
                    result = .found(try await plugin.topic(id: id))
                } catch HejoError.notFound(.topic, _) {
                    result = .notFound
                } catch {
                    result = .failed
                }
                guard let self, !Task.isCancelled else { return }
                self.runway.verified(topicID: id, round: round, result)
            }
        }
    }

    /// 메뉴를 연 뒤 주제나 서버가 바뀐 경우에도 이전 답을 새 개발실에 넣지 않는다.
    func handOffToStudio(_ message: Message, from name: String, dbEpoch: String) {
        guard let topic = selectedTopic, topic.id == message.topicID, !topic.secret,
              clients?.health.dbEpoch == dbEpoch, let agents = navigation.context?.agents,
              ensureFullMode() else { return }
        agents.studioInbox.put(quote: message.text, from: name, dbEpoch: dbEpoch)
        navigation.openStudioDevelopment()
    }

    // MARK: 전송·응답

    /// 메시지를 보낸다(펫 말풍선·입력창 공용). 성공하면 `true`. 실패하면 `notice`에 이유가 남고 입력은 그대로 둔다.
    /// `topicID`가 없으면 지금 보는 주제로 보낸다. `clientMessageID`는 같은 시도의 재시도에 같은 값을 넘긴다.
    func send(
        text: String, to recipients: [String]?, topicID: String? = nil, mode: SendMode? = nil,
        attachments: [String]? = nil, clientMessageID: String? = nil
    ) async -> Bool {
        await submit(
            text: text, to: recipients, topicID: topicID, mode: mode, attachments: attachments,
            clientMessageID: clientMessageID ?? makeClientMessageID()) != nil
    }

    private func submit(
        text: String, to recipients: [String]?, topicID explicitTopicID: String?, mode: SendMode?,
        attachments: [String]?, clientMessageID: String
    ) async -> SendResult? {
        guard let topicID = explicitTopicID ?? selectedTopicID else { return nil }
        notice = nil
        let context = financeContext(topicID: topicID)
        let result = await post(
            text: text, to: recipients, topicID: topicID, mode: mode, attachments: attachments, clientMessageID: clientMessageID,
            financeContext: context)
        if result != nil { financeContextSent(context) }
        return result
    }

    private func post(
        text: String, to recipients: [String]?, topicID: String, mode: SendMode?, attachments: [String]?, clientMessageID: String,
        financeContext context: FinanceContext?, artifactContext: ArtifactContext? = nil, customerCardID: String? = nil
    ) async -> SendResult? {
        guard let clients else { return nil }
        do {
            let result = try await clients.plugin.sendMessage(
                topicID: topicID, text: text, to: recipients, clientMessageID: clientMessageID,
                attachments: attachments, mode: mode, financeContext: context, artifactContext: artifactContext,
                customerCardID: customerCardID)
            // 보내는 사이 다시 연결돼도 같은 서버면 이 답이 그 글의 결과다. 쓰던 것을 비운 뒤의 늦은 답만 버린다.
            guard clients.health.dbEpoch == workEpoch, !deletedTopics.contains(topicID) else { return nil }
            readReceipts.record(messageID: result.message.id, topicID: topicID, deliveries: result.deliveries)
            outgoing.accept(id: clientMessageID, as: result.message)
            dependencies.pushSigning?.accepted(clientID: clientMessageID, messageID: result.message.id)
            if selectedTopicID == topicID { await messagesLoader?.place(result.message, moved: result.moved ?? []) }
            guard clients.health.dbEpoch == workEpoch, !deletedTopics.contains(topicID) else { return nil }
            refreshDeliveryQueue(changedTopicID: topicID)
            return result
        } catch {
            guard clients.health.dbEpoch == workEpoch, !deletedTopics.contains(topicID) else { return nil }
            // 자기 글 이벤트가 먼저 왔으면 전송은 성공했다. 뒤이어 온 서명 안내 등은 그대로 둔다.
            if earlyDeliveries[clientMessageID] == nil { notice = Self.sendFailureText(error) }
            return nil
        }
    }

    private static func sendFailureText(_ error: Error) -> String {
        switch error as? HejoError {
        case .noRecipient, .notAMember, .attachmentTooLarge, .tooManyAttachments, .notFound(.attachment, _): return TerminalErrorText.text(error)
        default: return "보내지 못했어요: \(TerminalErrorText.text(error))"
        }
    }

    /// `scope: .agent`는 '이 직원은 항상'이다. 직원 단위로 허용할 수 있는 요청(`agentGrant`)의 `.allowAlwaysTopic`에만 보낸다.
    func respond(to item: Pending, choice: ApprovalChoice, scope: ApprovalScope? = nil) async {
        guard item.kind == .approval, pending.items.contains(item) else { return }
        guard case .approval(let approval) = item, approval.availableChoices.contains(choice) else { return }
        guard scope == nil || (choice == .allowAlwaysTopic && approval.agentGrant != nil) else { return }
        await respondRequest(pendingID: item.id) { plugin in
            _ = try await plugin.respond(pendingID: item.id, choice: choice, scope: scope)
        }
    }

    func respond(to item: Pending, answers: [String: String?]) async {
        guard item.kind == .question, pending.items.contains(item) else { return }
        await respondRequest(pendingID: item.id) { plugin in
            _ = try await plugin.respond(pendingID: item.id, answers: answers)
        }
    }

    /// 직접 쓴 글이 진행 중인 답에 들어갔으면 그 직원이 열어 둔 질문 카드를 닫는다. 글이 먼저 저장된 뒤에만 부른다.
    func closeQuestions(_ questions: [QuestionPending], text: String, after deliveries: [Delivery]) async {
        for question in questions where deliveries.contains(where: { $0.recipientProfile == question.profile && $0.state == .running }) {
            let reply = Dictionary(uniqueKeysWithValues: question.questions.map { ($0.qid, Optional(QuestionAnswers.directReply(text))) })
            await respond(to: .question(question), answers: reply)
        }
    }

    private func respondRequest(pendingID: String, _ call: (PluginClient) async throws -> Void) async {
        // 펫은 창이 닫힌 동안에도 자기 말풍선의 요청에 답한다. 라이트 화면의 대상 확인은
        // TerminalAction에서 하고 여기서는 양쪽이 공유하는 요청과 연결을 보호한다.
        guard let plugin = clients?.plugin, respondingIDs.insert(pendingID).inserted else { return }
        let generation = avatars.generation
        defer { if generation == avatars.generation { respondingIDs.remove(pendingID) } }
        notice = nil
        do {
            try await call(plugin)
            guard generation == avatars.generation else { return }
            changePending { $0.remove(pendingID: pendingID) }
        } catch HejoError.conflict(.alreadyResolved, _) {
            guard generation == avatars.generation else { return }
            changePending { $0.remove(pendingID: pendingID) }
            notice = "이미 응답된 요청이에요."
        } catch {
            guard generation == avatars.generation else { return }
            if presentation.mode == .light { await loadPendingAndSummary(plugin: plugin) }
            guard generation == avatars.generation else { return }
            notice = "응답하지 못했어요: \(describe(error))"
        }
    }

    // MARK: 헤드가 바꾼 설정(계약 6절 **헤드가 바꾸는 설정**)

    func toggleSetting(_ id: String) {
        if skippedSettings.remove(id) == nil { skippedSettings.insert(id) }
    }

    /// 확인 카드에 답한다. 바꾸기는 언제나 화면에 보인 줄 중 고른 것만 적어 보낸다. 그 사이 카드에 더해진 줄이 보지 않은 채 바뀌면 안 된다.
    func answerSettingCard(_ card: SettingCard, in message: Message, action: SettingCardAction) async {
        let picked = card.picked(skipping: skippedSettings)
        guard action == .deny || !picked.isEmpty else { return }
        let only = action == .apply ? picked : nil
        let device = RemoteDevice.id(defaults: settingsDefaults)
        await changeSettings(id: card.id, in: message, failure: action == .apply ? "설정을 바꾸지 못했어요" : "취소하지 못했어요") {
            try await $0.answerSettingCard(id: card.id, action: action, only: only, deviceID: device)
        }
    }

    func undoSettingChange(_ change: SettingChange, in message: Message) async {
        await changeSettings(id: change.id, in: message, failure: "되돌리지 못했어요") { try await $0.undoSettingChange(id: change.id) }
    }

    private func changeSettings(
        id: String, in message: Message, failure: String, _ call: (PluginClient) async throws -> SettingChangeResult
    ) async {
        guard let plugin = clients?.plugin, settingsInFlight.insert(id).inserted else { return }
        let generation = avatars.generation
        defer { if generation == avatars.generation { settingsInFlight.remove(id) } }
        notice = nil
        do {
            let result = try await call(plugin)
            guard generation == avatars.generation, !deletedTopics.contains(message.topicID) else { return }
            // 되돌리기를 받았는데 아직 `applied`면 맥이 결과를 보고할 때까지 기다린다.
            undoingSettings.formUnion(result.changes.filter { $0.id == id && $0.state == .applied }.map(\.id))
            let changes = Dictionary(result.changes.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            reloadAfterSettings(result.changes)
            await applyCardAnswer(to: message, topic: result.topic, connectionID: plugin.connectionID) {
                $0.settingChanges = $0.settingChanges?.map { changes[$0.id] ?? $0 }
            }
        } catch {
            guard generation == avatars.generation, !deletedTopics.contains(message.topicID) else { return }
            let error = hejoError(error)
            let isMissing = error.serverMessage?.code == "setting_not_found"
            notice = "\(failure): \(isMissing ? "이 설정 변경을 찾지 못했어요." : describe(error))"
            switch error {
            case .conflict, .notFound, .http(status: 404, _):
                staleCardMessages.insert(message.id)
                refreshCards()
            default: break
            }
        }
    }

    /// 문자 확인 카드에 답한다(계약 6절 **헤드 문자**). 문자는 되돌릴 수 없어, 실패하면 다시 보내지 않고 카드의 실제 상태를 읽는다.
    /// 다 읽을 때까지 단추를 잠가 둔다.
    func answerSmsCard(_ card: SmsCard, in message: Message, action: SmsCardAction) async {
        guard let plugin = clients?.plugin, answeringSmsCards[card.id] == nil else { return }
        answeringSmsCards[card.id] = action
        let generation = avatars.generation
        defer { if generation == avatars.generation { answeringSmsCards[card.id] = nil } }
        notice = nil
        do {
            let result = try await plugin.answerSmsCard(id: card.id, action: action)
            guard generation == avatars.generation, !deletedTopics.contains(message.topicID) else { return }
            let answered = result.card
            await applyCardAnswer(to: message, topic: result.topic, connectionID: plugin.connectionID) {
                $0.smsCards = $0.smsCards?.map { $0.id == answered.id ? answered : $0 }
            }
        } catch {
            guard generation == avatars.generation, !deletedTopics.contains(message.topicID) else { return }
            // 답을 받지 못했을 뿐 문자는 나갔을 수 있다. 보내지 못했다고 말하지 않는다.
            let failure = action == .send ? "문자 보내기 결과를 확인하지 못했어요" : "문자 취소 결과를 확인하지 못했어요"
            let isMissing = hejoError(error).serverMessage?.code == "sms_card_not_found"
            notice = "\(failure): \(isMissing ? "이 문자 카드를 찾지 못했어요." : describe(error))"
            staleCardMessages.insert(message.id)
            refreshCards()
            // 그 사이 이벤트로 새 읽기가 시작되면 그것까지 기다린다.
            while generation == avatars.generation, let read = cardRead { await read.value }
        }
    }

    func canAnswerChoice(in message: Message) -> Bool {
        selectedTopicID == message.topicID && selectedTopic?.archived == false && !isHeadSpaceReadOnly
    }

    /// 말풍선의 예전 값으로 새 답을 보낼 수 없게, 현재 대화와 남아 있는 선택지를 대조한다.
    func answerChoiceCard(_ card: ChoiceCard, in message: Message, optionID: String) async {
        guard let plugin = pluginClient, canAnswerChoice(in: message),
              let current = messages.items.first(where: { $0.id == message.id }),
              current.authorKind == .agent, current.state == .completed, current.choiceCards?.contains(card) == true,
              card.isActionable, let expiry = Timestamp.date(from: card.expiresAt), expiry > now(),
              card.options.contains(where: { $0.id == optionID }), !unconfirmedChoices.contains(card.id),
              answeringChoiceCards.insert(card.id).inserted else { return }
        let generation = avatars.generation
        defer { if generation == avatars.generation { answeringChoiceCards.remove(card.id) } }
        notice = nil
        do {
            let result = try await plugin.answerChoiceCard(topicID: message.topicID, id: card.id, optionID: optionID)
            guard generation == avatars.generation, !deletedTopics.contains(message.topicID) else { return }
            let answered = result.card
            await applyCardAnswer(to: message, topic: result.topic, connectionID: plugin.connectionID) {
                $0.choiceCards = $0.choiceCards?.map { $0.id == answered.id ? answered : $0 }
            }
        } catch {
            guard generation == avatars.generation, !deletedTopics.contains(message.topicID) else { return }
            // 충돌·연결 끊김 모두 이미 접수됐을 수 있다. 조회가 실패해도 선택은 다시 보내지 않는다.
            unconfirmedChoices.insert(card.id)
            await checkChoiceCard(card, in: message)
            // 닫힌 카드는 확정된 선택을 스스로 보인다. 단추가 되살아나거나 확인하지 못했을 때만 까닭을 알린다.
            guard generation == avatars.generation,
                  messages.items.first(where: { $0.id == message.id })?.choiceCards?.first(where: { $0.id == card.id })?.state == .waiting
            else { return }
            let failure = unconfirmedChoices.contains(card.id) ? "선택 결과를 확인하지 못했어요" : "선택이 아직 접수되지 않았어요"
            notice = "\(failure): \(describe(error))"
        }
    }

    func checkChoiceCard(_ card: ChoiceCard, in message: Message) async {
        guard selectedTopicID == message.topicID, unconfirmedChoices.contains(card.id) else { return }
        let generation = avatars.generation
        staleCardMessages.insert(message.id)
        refreshCards()
        while generation == avatars.generation, let read = cardRead { await read.value }
    }

    /// 목록의 발행은 한 박자 늦다. 응답이나 재조회 후 잠금을 풀기 전에 화면의 값도 바로 바꾼다.
    private func modifyCardMessage(id: String, _ update: @Sendable (inout Message) -> Void) async {
        if let index = messages.items.firstIndex(where: { $0.id == id }) { update(&messages.items[index]) }
        await messagesLoader?.modify(id: id, update)
    }

    /// 카드 응답을 그 답과 주제에 반영한다.
    private func applyCardAnswer(
        to message: Message, topic: Topic?, connectionID: UUID, _ update: @Sendable (inout Message) -> Void
    ) async {
        await modifyCardMessage(id: message.id, update)
        guard pluginClient?.connectionID == connectionID, !deletedTopics.contains(message.topicID) else { return }
        // 답하기 전에 시작한 읽기는 옛 상태일 수 있다.
        if cardRead != nil { refreshCards() }
        guard let topic else {
            // 이 주제가 지워졌다(설정 카드가 지우기도 한다). 삭제에는 이벤트가 없다.
            recordDeletion(message.topicID, projectID: nil, connectionID: connectionID)
            return
        }
        // 답을 기다리는 사이 다른 기기가 바꾼 고정·제목·순서를 지키고 카드 대기만 갱신한다.
        let id = topic.id, waiting = topic.settingWaiting
        var current = knownTopic(id) ?? topic
        current.settingWaiting = waiting
        applyToPending(.topicUpdated(TopicUpdatedData(topic: current, previousStatus: current.status, reason: .status, takeoff: false)))
        arrivalTopics[id]?.settingWaiting = waiting
        if priorityRows[id] != nil {
            changedDuringPriorityRead?.insert(id)
            priorityRows[id]?.settingWaiting = waiting
        }
        if fallbackTopic?.id == id { fallbackTopic?.settingWaiting = waiting }
        if topicDuringReload?.id == id { topicDuringReload?.settingWaiting = waiting }
        topicGroups.modify(id) { $0.settingWaiting = waiting }
        await topicsLoader?.modifyLastingly(id: id) { $0.settingWaiting = waiting }
    }

    /// 대기 카드의 상태는 답이 끝난 뒤에도 다른 기기, 만료, 후속 글 등으로 바뀐다.
    /// 위로 올려 읽던 글과 쓰는 중인 글을 보존하기 위해 조회한 메시지에서 카드만 옮겨 적는다.
    /// 이벤트와 사용자 조작만 이 읽기를 시작한다. 앞의 읽기가 남아 있으면 버리고 새로 읽는다.
    private func refreshCards() {
        cardRead?.cancel()
        cardRead = Task { [weak self] in
            await self?.readCards()
            if !Task.isCancelled { self?.cardRead = nil }
        }
    }

    private func readCards() async {
        guard let plugin = pluginClient, let loader = messagesLoader, let topicID = selectedTopicID else { return }
        let isOpen = { (message: Message) in
            message.settingChanges?.contains { [.waiting, .sent].contains($0.state) || self.undoingSettings.contains($0.id) } == true
                || message.smsCards?.contains { [.waiting, .sending].contains($0.state) } == true
                || message.choiceCards?.contains { $0.state == .waiting } == true
        }
        var wanted: [String: Message] = [:]
        for message in await loader.state.items where staleCardMessages.contains(message.id) || isOpen(message) {
            wanted[message.id] = message
        }
        var cursor: String?
        while let oldest = wanted.values.map(\.seq).min(), !Task.isCancelled {
            guard let page = try? await plugin.messages(topicID: topicID, before: cursor), !Task.isCancelled, messagesLoader === loader
            else { return }
            for message in page.items {
                guard message.topicID == topicID, let old = wanted.removeValue(forKey: message.id) else { continue }
                let changes = message.settingChanges, smsCards = message.smsCards, choices = message.choiceCards
                await modifyCardMessage(id: message.id) {
                    $0.settingChanges = changes
                    $0.smsCards = smsCards
                    // 같은 글의 다른 카드를 조회하다 늦게 도착한 대기 상태로 확정된 선택을 되돌리지 않는다.
                    $0.choiceCards = $0.choiceCards?.map { card in
                        guard card.state == .waiting else { return card }
                        return choices?.first { $0.id == card.id } ?? card
                    }
                }
                undoingSettings.subtract((changes ?? []).filter { $0.state != .applied || $0.canUndo }.map(\.id))
                // 웹앱에서 누른 카드도 여기서 처음 안다. 바뀐 줄은 이미 적었으므로, 이 읽기가 새 읽기로 바뀌었어도 여기서 걸어야 한다.
                reloadAfterSettings((changes ?? []).filter { old.settingChanges?.contains($0) != true })
                guard !Task.isCancelled, messagesLoader === loader else { return }
                if let choices { unconfirmedChoices.subtract(choices.map(\.id)) }
                staleCardMessages.remove(message.id)
            }
            guard let next = page.page.before, let first = page.items.first, first.seq > oldest else { return }
            cursor = next
        }
    }

    /// 헤드가 서버 설정을 바꿨으면 목록을 다시 읽는다. 프로젝트 만들기·삭제와 헤드 교체에는 이벤트가 없다. 지난 대화를 불러올 때는 부르지 않는다.
    private func reloadAfterSettings(_ changes: [SettingChange]) {
        let changed = changes.filter { $0.area == "server" && [.applied, .undone].contains($0.state) }
        guard !changed.isEmpty else { return }
        needsListReload = true
        // 간단 창은 헤드를 다시 읽는 동안 대화를 가리므로 헤드가 바뀌었을 때만 읽는다.
        if presentation.mode == .full || changed.contains(where: { $0.key == "head.profile" }) { needsHeadReload = true }
        guard listReload == nil else { return }
        listReload = Task { [weak self] in
            while let self, self.needsListReload, !Task.isCancelled { await self.reloadLists() }
            if !Task.isCancelled { self?.listReload = nil }
        }
    }

    private func reloadLists() async {
        guard let plugin = pluginClient else { return needsListReload = false }
        let readsHead = needsHeadReload
        needsListReload = false
        needsHeadReload = false
        await projectsLoader?.reload()
        guard !Task.isCancelled else { return }
        if readsHead { await refreshHead() }
        // 관제실을 보고 있으면 헤드를 읽을 때 그 주제 목록도 함께 읽는다.
        if !readsHead || !isHeadSelected { await topicsLoader?.reload() }
        guard !Task.isCancelled else { return }
        await loadPendingAndSummary(plugin: plugin)
    }

    // MARK: 만들기

    /// 새 프로젝트. 실패 안내 문구를 돌려준다(성공이면 `nil`).
    /// `workspacePath`가 비면 서버가 기본 폴더(`~/HEJO/<이름>`)를 만든다.
    /// `members`가 있으면(새 프로젝트 창, G3m) 그 직원들과 담당(`lead`)으로 만든다. 비어 있으면 요청을 보내지 않는다.
    func createProject(name: String, workspacePath: String? = nil, members: [String]? = nil, lead: String? = nil) async -> String? {
        guard let plugin = clients?.plugin else { return "연결되어 있지 않아요" }
        guard NameRules.canSubmit(name, limit: ContractConstants.projectNameMaxChars) else { return "프로젝트 이름을 입력해 주세요" }
        if let members, members.isEmpty { return NewProjectText.noMemberHint }
        let folder = workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let project = try await plugin.createProject(
                name: name, members: members, lead: lead, workspacePath: (folder?.isEmpty ?? true) ? nil : folder)
            if await projectsLoader?.insertAtEnd(project) != true { await projectsLoader?.reload() }
            selectProject(project.id)
            return nil
        } catch HejoError.notFound(.profile, _) {
            return NewProjectText.profileNotFound
        } catch HejoError.notAMember(_, _) where members != nil {
            return NewProjectText.leadNotMember
        } catch {
            return describe(error)
        }
    }

    /// 새 프로젝트 창이 보여 줄 직원 목록(`GET /agents`, G3m).
    func loadProjectAgents() async -> Result<[AgentSummary], HejoError> {
        guard let plugin = clients?.plugin else { return .failure(.unexpected("연결되어 있지 않음")) }
        let generation = avatars.generation
        do {
            let agents = try await plugin.agents()
            guard avatars.generation == generation else { return .failure(.unexpected("서버 연결이 변경됨")) }
            avatars.update(agents)
            return .success(agents)
        } catch {
            return .failure(hejoError(error))
        }
    }

    // MARK: 질문창 "무엇을 할까요?"(C4, hejo-v1-2)

    var offersComposerSwitch: Bool {
        guard presentation.mode == .light || navigation.screen == .chat, crewManager == nil,
              let project = selectedProject, let topic = selectedTopic, topic.projectID == project.id,
              !topic.archived, !topic.isCustomer, !isHeadSpaceReadOnly else { return false }
        return project.kind != .head || isHeadSelected
    }

    var writingNewTopic: Bool { overlay == nil && topicStart != nil }

    var hasNewTopicDraft: Bool {
        selectedProjectID.flatMap { parkedStarts[$0] }?.hasContent == true
    }

    private func openTopicStart() {
        if let selectedTopicID { startTopicIDs.remove(selectedTopicID) }
        topicStart = selectedProjectID.flatMap { parkedStarts.removeValue(forKey: $0) }
            ?? TopicStartCard(clientMessageID: makeClientMessageID(), projectID: selectedProjectID,
                              head: isHeadSelected ? head?.profile : nil)
    }

    private func parkTopicStart() {
        guard let card = topicStart, let project = card.projectID else { return }
        if card.hasContent || card.secret || !card.settings.isEmpty { parkedStarts[project] = card }
        topicStart = nil
    }

    func switchComposer(toNew: Bool) {
        guard overlay == nil, recallChat == nil, writingNewTopic != toNew else { return }
        if toNew {
            guard offersComposerSwitch else { return }
            openTopicStart()
        } else {
            parkTopicStart()
        }
    }

    /// 다른 화면이 입력창을 가렸다. 고른 면은 기억하고 접어 두어, 늦은 응답이 그 화면을 가로채지 않게 한다.
    func coverComposer() {
        guard writingNewTopic, recallChat == nil, let selectedTopicID else { return }
        startTopicIDs.insert(selectedTopicID)
        parkTopicStart()
    }

    /// 가린 창이나 화면이 사라졌다. 가려지기 전에 New topic이었으면 그 면으로 돌아간다.
    func uncoverComposer() {
        guard let selectedTopicID, startTopicIDs.contains(selectedTopicID) else { return }
        switchComposer(toNew: true)
    }

    func discardLockedStart() {
        guard writingNewTopic, topicStart?.isLocked == true else { return }
        topicStart = nil
    }

    /// 질문창이 미리 보여 주는 받는 직원(본문의 @멘션 → 프로젝트 담당). 규칙은 채팅 입력창과 같은 `RecipientResolver`다.
    func chooseStartSetting(_ choice: ComposerPickerChoice, profile: String) {
        guard topicStart?.isEditable == true, topicStartRecipient.primaryProfile == profile else { return }
        var values = topicStart?.settings[profile] ?? TopicStartSettings()
        switch choice {
        case .model(let ref): values.model = ref
        case .defaultModel: values.model = nil
        case .defaultReasoning: values.reasoning = nil
        case .defaultPermission: values.permission = nil
        case .reasoning(let level): values.reasoning = level
        case .permission(let mode): values.permission = mode
        }
        topicStart?.settings[profile] = values == TopicStartSettings() ? nil : values
    }

    var topicStartRecipient: RecipientDisplay {
        let lead = selectedProject?.leadProfile.map { DefaultRecipient(profile: $0, reason: .lead) }
        return RecipientResolver.resolve(text: topicStart?.text ?? "", members: crew, defaultRecipient: lead)
    }

    /// `보내기`를 누를 수 있는가: 고칠 수 있는 상태이고, 글이 공백뿐이 아니고 20,000자 이하이며, 받는 직원이 정해졌다(채팅 입력창과 같은 규칙).
    var canSendTopicStart: Bool {
        guard presentation.mode == .full || lightReady, let card = topicStart, card.projectID == selectedProjectID,
              card.isEditable, card.hasSendableText,
              !isHeadSpaceReadOnly, topicStartWarning == nil,
              !writingNewTopic || offersComposerSwitch else { return false }
        return topicStartRecipient.canSend
    }

    func setTopicStartText(_ text: String) {
        if text != topicStart?.text { editRecallChat() }
        topicStart?.edit(text)
    }

    /// 새 주제 카드에 시크릿 모드를 보이는가. 금융 공간에서는 시크릿 대화를 만들 수 없다(계약 6절 **시크릿 대화**).
    var offersSecretTopic: Bool { !isFinanceSelected }

    func setTopicStartSecret(_ on: Bool) {
        guard offersSecretTopic else { return }
        topicStart?.setSecret(on)
    }

    /// 시크릿 대화에 파일을 붙이려 했으면 이유를 보이고 `true`를 돌려준다. 외부 대화 가져오기 안내보다 먼저 부른다.
    private func refuseSecretFiles(start: Bool) -> Bool {
        guard start ? topicStart?.secret == true : selectedTopic?.secret == true else { return false }
        if start { topicStart?.notice = TopicStartText.secretFiles } else { notice = TopicStartText.secretFiles }
        return true
    }

    /// 후보 직원을 골라 질문창 글의 `@조각`을 `@프로필 `로 바꾼다. 새 커서 위치를 돌려준다.
    @discardableResult
    func applyTopicStartMention(_ member: Member, query: MentionQuery) -> Int {
        guard let card = topicStart, card.isEditable else { return query.start + query.length }
        let result = query.applying(member, to: card.text)
        topicStart?.edit(result.text)
        return result.caret
    }

    /// 읽어 둔 파일을 질문창 첨부로 붙인다(올리지 않고 보낼 때까지 메모리에 든다). 한도를 넘는 것은 받지 않고 이유를 카드에 보인다.
    func attachToTopicStart(_ files: [PendingFile]) {
        guard topicStart?.isEditable == true else { return }
        if refuseSecretFiles(start: true) || holdRecall(files, start: true) { return }
        topicStart?.notice = nil
        topicStart?.add(files, makeID: { UUID().uuidString })
    }

    /// 파일 경로로 붙인다(끌어다 놓기·Finder에서 복사한 파일 붙여넣기). 폴더는 받지 않고 채팅 입력창과 같은 안내를 보인다.
    /// 읽기는 화면 밖에서 하고, 읽은 바이트는 디스크에 쓰지 않는다.
    func attachURLsToTopicStart(_ urls: [URL]) async {
        guard topicStart?.isEditable == true else { return }
        if refuseSecretFiles(start: true) || holdRecall(urls, start: true) { return }
        let project = selectedProjectID
        let card = topicStart?.clientMessageID
        let split = ChatDropFiles.split(urls)
        let results = await Task.detached(priority: .userInitiated) { split.files.map { AttachmentRules.read(url: $0) } }.value
        guard project == selectedProjectID, card == topicStart?.clientMessageID,
              topicStart?.isEditable == true, recallChat == nil else { return }
        var files: [PendingFile] = []
        var notice = ChatDropFiles.folderNotice(split.folders)
        for result in results {
            switch result {
            case .success(let file): files.append(file)
            case .failure(let rejection): notice = rejection.text
            }
        }
        topicStart?.notice = nil
        topicStart?.add(files, makeID: { UUID().uuidString })
        if let notice, topicStart?.notice == nil { topicStart?.notice = notice }
    }

    func removeTopicStartAttachment(id: String) {
        topicStart?.removeAttachment(id: id)
    }

    /// 질문창 `보내기`: `POST /projects/{id}/topics/start`를 한 번 부른다(보내는 중에는 다시 불러도 요청이 나가지 않는다).
    /// 성공하면 `nil`, 아니면 카드에 보인 안내 글을 돌려준다.
    func sendTopicStart() async -> String? {
        guard let card = topicStart else { return nil }
        guard let projectID = selectedProjectID, clients != nil else {
            if card.isEditable { topicStart?.notice = TopicStartText.noProject }
            return TopicStartText.noProject
        }
        guard canSendTopicStart else { return topicStartWarning ?? card.notice ?? "보낼 수 없어요" }
        if let session = recallChat {
            await routeRecallChat(session)
            return nil
        }
        let recipient = topicStartRecipient
        guard let request = topicStart?.beginSend(projectID: projectID, to: recipient.explicitRecipients, primary: recipient.primaryProfile, now: now()) else { return "보낼 수 없어요" }
        return await runTopicStart(request, retry: false)
    }

    /// 결과를 모를 때의 `다시 보내기`: 같은 `client_message_id`·같은 내용으로 다시 보낸다. 처음 보낸 때부터 1시간이 지났으면
    /// 보내지 않고 기한 안내로 바꾼 뒤 주제 목록 첫 쪽을 한 번 다시 읽는다(카드에는 `닫기`만 남는다).
    func retryTopicStart() async -> String? {
        guard presentation.mode == .full || lightReady, let card = topicStart, card.phase == .unknownResult,
              card.projectID == selectedProjectID, !writingNewTopic || offersComposerSwitch else { return nil }
        if let topicStartWarning { return topicStartWarning }
        guard let request = topicStart?.beginRetry(now: now()) else {
            if topicStart?.phase == .expired { await topicsLoader?.reload() }
            return topicStart?.notice
        }
        return await runTopicStart(request, retry: true)
    }

    private func runTopicStart(_ request: TopicStartCard.Request, retry: Bool) async -> String? {
        guard let plugin = clients?.plugin else {
            topicStart?.resultUnknown()
            return topicStart?.notice
        }
        let key = request.clientMessageID
        let context = financeContext(projectID: request.projectID)
        let deliveryEpoch = liveDeliveryEpoch
        let outcome: Result<TopicStartResult, TopicStartFailure>
        do {
            outcome = .success(try await plugin.startTopic(
                projectID: request.projectID, text: request.text, to: request.to,
                attachments: request.files.map { TopicStartAttachment(name: $0.name, mime: $0.mime, data: $0.data) },
                clientMessageID: key, financeContext: context, secret: request.secret, settings: request.settings,
                retryAfterUnknown: retry))
            financeContextSent(context)
        } catch let failure as TopicStartFailure {
            outcome = .failure(failure)
        } catch {
            outcome = .failure(.unknown(hejoError(error)))
        }
        // 다른 입력면으로 옮겨도 같은 요청만 정리한다. 다른 대화나 창을 가로채지 않는다.
        let active = topicStart?.sentRequest?.clientMessageID == key && topicStart?.isSending == true
        guard var card = active ? topicStart : parkedStarts[request.projectID],
              card.sentRequest?.clientMessageID == key, card.isSending else { return nil }
        switch outcome {
        case .success(let result):
            guard active else {
                parkedStarts[request.projectID] = nil
                return nil
            }
            await finishTopicStart(result, retry: retry, key: key, deliveryEpoch: deliveryEpoch)
            return nil
        case .failure(.rejected(let error)):
            if case .conflict(.topicDeleted, _) = error {
                // 이미 지운 주제의 글과 첨부를 새 요청으로 바꾸지 않는다.
                if active { topicStart = nil; overlay = nil }
                else { parkedStarts[request.projectID] = nil }
                let message = "이 요청으로 만든 주제가 이미 삭제되어 목록을 다시 불러왔어요."
                notice = message
                await topicsLoader?.reload()
                return message
            }
            card.rejected(reason: TerminalErrorText.text(error), newClientMessageID: makeClientMessageID())
        case .failure(.unknown):
            card.resultUnknown()
        }
        if active { topicStart = card } else { parkedStarts[request.projectID] = card }
        return card.notice
    }

    /// 성공: 카드를 닫고(글·첨부를 버린다) 새 주제를 안내판 맨 위에 넣어 고르고, 내 글을 첫 글로 보인다.
    /// 응답의 `topic`으로 더 새로운 상태를 덮지 않는다: 이미 안내판에 있으면 그대로 두고, 없고 `다시 보내기`의 응답이면
    /// `GET /topics/{id}`로 지금 상태를 읽어 넣으며(읽기가 실패하면 응답의 topic), 없고 첫 시도면 응답의 topic을 넣는다.
    private func finishTopicStart(_ result: TopicStartResult, retry: Bool, key: String, deliveryEpoch: UUID?) async {
        let topic = result.topic
        var inserted: Topic?
        if selectedProjectID == topic.projectID, let loader = topicsLoader,
           !deletedTopics.contains(topic.id), await !loader.contains(id: topic.id) {
            var fresh = topic
            if retry, let plugin = clients?.plugin, let current = try? await plugin.topic(id: topic.id) { fresh = current }
            if await loader.insertAtStartIfAbsent(fresh), !deletedTopics.contains(topic.id) {
                inserted = fresh
            }
        }
        // 목록을 기다리는 동안에도 다른 주제나 Chat으로 옮길 수 있다.
        guard topicStart?.sentRequest?.clientMessageID == key else {
            if parkedStarts[topic.projectID]?.sentRequest?.clientMessageID == key { parkedStarts[topic.projectID] = nil }
            return
        }
        topicStart = nil
        overlay = nil
        guard !deletedTopics.contains(topic.id) else {
            notice = "다른 창에서 이미 삭제한 주제예요."
            return
        }
        startedMessageID = result.message.id
        if let inserted { takeoff.record(snapshot: [inserted]) }
        if selectedProjectID == topic.projectID, topicsLoader != nil {
            selectTopic(topic.id, known: inserted)
        } else {
            selectProject(topic.projectID, topic: topic.id)
        }
        readReceipts.record(messageID: result.message.id, topicID: topic.id, deliveries: result.deliveries)
        if selectedTopicID == topic.id { await messagesLoader?.place(result.message, moved: []) }
        storeDeliveries(result.deliveries, mode: nil, topicID: topic.id, receiptEpoch: deliveryEpoch)
        refreshDeliveryQueue(changedTopicID: topic.id)
    }

    /// 전송 중이거나 결과가 불확실한 요청은 바깥을 눌러 취소하지 않는다.
    func tapOverlayBackground() {
        if overlay == .newTopic {
            guard topicStart?.isEditable != false else { return }
            switch recallChat?.phase {
            case nil, .result, .failure: break
            default: return
            }
        }
        overlay = nil
    }

    // MARK: 입력창 설정

    /// 입력창 설정을 다시 읽는다(설정을 읽지 못했을 때의 [다시 읽기]).
    func retryComposerSettings() {
        guard let profile = composer.profile else { return }
        composerKey = nil
        composerTargetChanged(profile: profile)
    }

    /// 입력창이 가리키는 직원(받는 직원)이 바뀌었거나 주제가 바뀌었다. 모델·추론·허용·컨텍스트를 다시 읽는다.
    func composerTargetChanged(profile: String?) {
        guard let clients, let topicID = selectedTopicID, let profile else {
            composerTask?.cancel()
            composerKey = nil
            composer = ComposerState()
            return
        }
        let key = topicID + "|" + profile
        guard key != composerKey else { return }
        composerKey = key
        composerTask?.cancel()
        modelReadGeneration += 1
        composer = ComposerState(profile: profile)
        composerTask = Task { @MainActor [weak self] in
            let plugin = clients.plugin
            var failure: String?
            async let settings = Self.attempt { try await plugin.settings(topicID: topicID, profile: profile) }
            async let models = Self.fetchModels(plugin, profile: profile)
            async let context = Self.attempt { try await plugin.context(topicID: topicID, profile: profile) }
            async let config = try? await plugin.agentConfig(profile: profile)
            let (s, m, c, defaults) = await (settings, models, context, config)
            guard let self, !Task.isCancelled, self.composerKey == key, self.composer.profile == profile else { return }
            if case .failure(let error) = s { failure = error.description }
            // 초기 요청보다 먼저 완료된 재조회 결과를 보존한다.
            if case .failure(let error) = m, failure == nil, self.composer.models == nil { failure = error.description }
            self.composer = ComposerState(
                profile: profile, settings: try? s.get(), profileConfig: self.composer.profileConfig ?? defaults,
                models: self.composer.models ?? (try? m.get()), context: try? c.get(), failure: failure)
        }
    }

    /// 선택 창을 열거나 직원 설정이 바뀌면 목록과 기본값을 함께 읽는다. 각 요청이 실패하면 해당 사본을 보존한다.
    /// 성공하면 `composer.models`를 바꿔 `composerModelCatalog`(분류·⌘/ 대상)가 새 목록으로 다시 계산되고 `true`.
    /// 실패하거나, 읽는 사이 입력창 대상(주제·직원)이 바뀌었거나, 읽을 대상이 없으면 앞 목록을 그대로 두고 `false`.
    @discardableResult
    func reloadComposerModels() async -> Bool {
        guard let plugin = clients?.plugin, let profile = composer.profile, let key = composerKey else { return false }
        modelReadGeneration += 1
        let generation = modelReadGeneration
        async let models = Self.fetchModels(plugin, profile: profile)
        async let config = try? await plugin.agentConfig(profile: profile)
        let (result, defaults) = await (models, config)
        guard composerKey == key, composer.profile == profile, generation == modelReadGeneration else { return false }
        if let defaults { composer.profileConfig = defaults }
        guard case .success(let list) = result else { return false }
        composer.models = list
        return true
    }

    /// 입력창 직원의 모델 목록 읽기(`GET /models?agent=`). 처음 읽기와 다시 읽기가 같이 쓴다.
    private nonisolated static func fetchModels(_ plugin: PluginClient, profile: String) async -> Result<ModelList, HejoError> {
        await attempt { try await plugin.models(agent: profile) }
    }

    func updateSettings(_ update: SettingsUpdate) async {
        guard let plugin = clients?.plugin, let topicID = selectedTopicID, let profile = composer.profile else { return }
        do {
            let settings = try await plugin.updateSettings(topicID: topicID, profile: profile, update: update)
            if composer.profile == profile, selectedTopicID == topicID, pluginClient?.connectionID == plugin.connectionID {
                composer.settings = settings
                composer.failure = nil
                if isRunning { settingsChangedWhileRunning = true }
            }
        } catch {
            guard composer.profile == profile, selectedTopicID == topicID, pluginClient?.connectionID == plugin.connectionID else { return }
            composer.failure = "설정을 저장하지 못했어요: \(describe(error))"
        }
    }

    private nonisolated static func attempt<T: Sendable>(_ call: @Sendable () async throws -> T) async -> Result<T, HejoError> {
        do { return .success(try await call()) } catch let error as HejoError { return .failure(error) } catch {
            return .failure(.unexpected(String(describing: type(of: error))))
        }
    }

    private func syncBrowserHistory() {
        guard case .connected = phase, let topicID = selectedTopicID else { return }
        if let error = messages.failure?.error {
            switch error {
            case .unauthorized, .pluginNotEnabled: browserHistory.clear()
            case .forbidden, .notAMember, .notFound: browserHistory.remove(topicID: topicID)
            default: break
            }
            return
        }
        guard messages.hasLoadedInitialPage else { return }
        let profile = head?.isAssigned == true ? head?.profile : nil
        browserHistory.sync(topicID: topicID, messages: messages.items, headProfile: profile)
    }

    // MARK: 입력창(I1–I10)

    /// 지금 주제의 입력창 상태.
    var draft: TopicDraft { selectedTopicID.flatMap { drafts[$0] } ?? TopicDraft() }

    /// 입력창이 미리 보여 주는 받는 직원(본문의 @멘션 → 마지막으로 답한 직원 → 프로젝트 담당).
    var composerRecipient: RecipientDisplay {
        RecipientResolver.resolve(text: draft.text, members: crew, defaultRecipient: selectedTopic?.defaultRecipient)
    }

    var draftHeadWarning: String? {
        guard let id = selectedTopicID, let owner = draftHeads[id] else { return nil }
        return changedHeadWarning(previous: owner, recipient: composerRecipient)
    }

    /// 질문창에 쓰던 글을 지금 보낼 수 없는 까닭. 한 번 보낸 요청은 프로젝트가 정해져 있어 헤드만 본다.
    var topicStartWarning: String? {
        guard let card = topicStart else { return nil }
        // 시크릿 모드를 켜기 전에 붙인 파일은 뺄 때까지 막는다. 가져오기를 고르던 파일도 같다.
        if card.isEditable, card.secret, !card.attachments.isEmpty || recallChat != nil { return TopicStartText.secretFiles }
        guard card.hasContent else { return nil }
        if card.isEditable, let opened = card.projectID, let selectedProjectID, opened != selectedProjectID { return TopicStartText.otherProject }
        guard let owner = card.head, let warning = changedHeadWarning(previous: owner, recipient: topicStartRecipient) else { return nil }
        return card.phase == .unknownResult ? "헤드가 바뀌어 재전송할 수 없어요. 이전 요청 결과를 확인하세요." : warning
    }

    private func changedHeadWarning(previous: String, recipient: RecipientDisplay) -> String? {
        guard isHeadSelected, let current = head?.profile, !current.isEmpty,
              current != previous, recipient.explicitRecipients != [current] else { return nil }
        return "헤드가 바뀌었어요. 이 초안을 보내려면 @\(current)로 받는 직원을 지정하세요."
    }

    /// 지금 주제에서 답하고 있는 직원들(스트리밍 중인 직원 답의 작성자).
    var runningProfiles: [String] {
        var seen: [String] = []
        for message in messages.items where message.authorKind == .agent && message.state == .streaming {
            if let profile = message.authorProfile, !seen.contains(profile) { seen.append(profile) }
        }
        return seen
    }

    /// 진행 중인 전달이 있다(보내기 자리가 정지 버튼이 된다).
    var isRunning: Bool { messages.items.contains { $0.authorKind == .agent && $0.state == .streaming } }

    /// 보낼 수 있는가: 받는 직원이 정해졌고, 본문이 있고, 업로드가 끝났고(실패한 첨부도 없고), 보관된 주제가 아니다.
    var canSendDraft: Bool {
        guard !writingNewTopic, presentation.mode == .full || lightReady, let topic = selectedTopic, !topic.archived, !isHeadSpaceReadOnly else { return false }
        let draft = draft
        return draftHeadWarning == nil && composerRecipient.canSend && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.hasUploading && !draft.hasFailedAttachment
    }

    /// 입력창 글을 고친다(글자 입력). 지난 메시지 보기에서 벗어나면 그 상태를 끝낸다.
    func setDraftText(_ text: String) {
        guard presentation.mode == .full || lightReady, let topicID = selectedTopicID else { return }
        if text != draft.text { editRecallChat() }
        mutateDraft(topicID) { $0.edit(text, history: sentHistory) }
    }

    /// 후보 직원을 골라 본문의 `@조각`을 `@프로필 `로 바꾼다. 새 커서 위치를 돌려준다.
    @discardableResult
    func applyMention(_ member: Member, query: MentionQuery) -> Int {
        let result = query.applying(member, to: draft.text)
        setDraftText(result.text)
        return result.caret
    }

    /// 입력창 글로 보낸다(I1·I3·I5). 분할을 지원하면 답이 진행 중인지 서버에서 판단한다.
    /// 응답을 기다리지 않고 말풍선을 붙이고 입력칸을 비운다. 한 주제의 글은 친 순서대로 하나씩 보내고, 응답을 받으면 `true`를 돌려준다.
    /// 실패하면 말풍선을 빼고 글·첨부·`client_message_id`를 입력칸에 되돌린다(재시도가 같은 값을 쓴다).
    @discardableResult
    func sendDraft(mode explicit: SendMode? = nil) async -> Bool {
        guard presentation.mode == .full || lightReady, canSendDraft, let topicID = selectedTopicID else { return false }
        // 아티팩트를 열어 둔 채 다른 대화가 골라져 있으면 글이 엉뚱한 직원에게 간다.
        // 라이트 모드에서는 아티팩트 화면이 보이지 않으므로 상관없다.
        let inArtifacts = navigation.showingArtifacts && presentation.mode == .full
        guard !inArtifacts || artifacts.opened == nil || showsArtifactTopic else { return false }
        if navigation.showingSchedule, presentation.mode == .full {
            guard let talk = schedules.state.talk, showsScheduleTalk(talk) else { return false }
        }
        if let session = recallChat {
            await routeRecallChat(session)
            return true
        }
        let requested = explicit ?? chatPreferences.defaultSendMode   // S14: 방식을 정하지 않으면 설정의 기본(대기·끼워 넣기)
        var snapshot = draft
        let body = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 아티팩트 화면에서 보내는 글은 그 결과물을 만든 직원에게 고치기 맥락과 함께 간다. 앱 안의 명령으로 해석하지 않는다.
        let artifact = inArtifacts ? artifacts.outgoing(topicID: topicID) : nil
        let recipients = artifact.map { [$0.profile] } ?? composerRecipient.explicitRecipients
        let ids = snapshot.uploadedAttachmentIDs
        // 멘션 없이 보내는 글을 지금의 헤드가 받는가.
        let toHead = recipients == nil && head?.isAssigned == true && selectedTopic?.defaultRecipient?.profile == head?.profile
        if artifact == nil, presentation.mode == .full, ids.isEmpty, toHead, let request = BrowserPreviewRequest(body) {
            if let id = browserHistory.reopen(topicID: topicID, past: request.past) {
                browserScrollTarget = id
                browserScrollRevision += 1
                notice = nil
            } else {
                notice = "이 대화에서 다시 볼 브라우저 화면이 없어요."
            }
            mutateDraft(topicID) { $0.didSend(snapshot) }
            return true
        }
        // 헤드는 설정을 스스로 다룬다. 조회와 변경 모두 앱이 가로채지 않고 헤드에게 보낸다(계약 1.12절 **헤드에게 보낸 글**).
        if artifact == nil, ids.isEmpty, recipients?.isEmpty != false, !toHead, let context = navigation.context,
           let response = NaturalControl.handle(body, context: context) {
            notice = response
            mutateDraft(topicID) { $0.didSend(snapshot) }
            return true
        }
        let attachments = ids.isEmpty ? nil : ids
        let fingerprint = SubmissionTracker.fingerprint(text: body, to: recipients, attachments: attachments, artifact: artifact?.context)
        let make = makeClientMessageID
        var clientID = ""
        mutateDraft(topicID) { clientID = $0.tracker.id(for: fingerprint, make: make) }
        let isResend = snapshot.tracker.clientMessageID == clientID
        snapshot = draft
        let defaultProfile = selectedTopic?.defaultRecipient?.profile
        let targets = recipients ?? [defaultProfile].compactMap { $0 }
        let finance = financeContext(topicID: topicID)
        let focus = finance?.focus == nil ? nil : financeFocus
        // 일반 대화는 서버 순번으로만 답을 옮긴다(계약 6절 **끼워 넣은 글의 순서**).
        let steers = artifact == nil && (requested == .steer || !openQuestions(topicID: topicID, recipients: targets).isEmpty)
        let now = Date.now.formatted(.iso8601)
        let message = Message(
            id: clientID, topicID: topicID, seq: (messages.items.last?.seq ?? 0) + 1, authorKind: .user, text: body, state: .completed,
            recipients: targets, createdAt: now, completedAt: now,
            attachments: ids.isEmpty ? nil : snapshot.attachments.compactMap(\.uploaded))
        let owner = draftHeads[topicID]
        notice = nil
        if returnedSends[topicID]?.id == clientID { returnedSends[topicID] = nil }
        // 읽음 장부에 먼저 적어야 아직 보내지 않은 글이 '읽음'으로 보이지 않는다.
        readReceipts.record(messageID: clientID, topicID: topicID, deliveries: [])
        let local = OutgoingMessage(
            id: clientID, topicID: topicID, snapshot: snapshot, message: message, before: steers ? streamingReplies(of: targets) : [])
        outgoing.add(local)
        // 다시 이어지면 쓰던 글은 남아도 처음 보낼 때의 사본은 없다. 다시 보내는 글에 지금 보이는 승인을 붙이지 않는다.
        dependencies.pushSigning?.sending(
            clientID: clientID, offers: isResend ? [] : selectedTopic?.offers ?? [], notices: selectedTopic?.offerMessages ?? [:])
        mutateDraft(topicID) { $0.didSend(snapshot) }
        financeContextSent(finance)
        let quote = artifact == nil ? nil : artifacts.takeQuote()
        return await withCheckedContinuation { finish in
            let first = sendQueues[topicID] == nil
            sendQueues[topicID, default: []].append(QueuedSend(
                local: local, text: body, recipients: recipients, targets: targets, attachments: attachments, artifact: artifact?.context,
                quote: quote, finance: finance, financeFocus: focus, requested: requested, wasRunning: isRunning, draftHead: owner, finish: finish))
            if first { Task { await sendQueued(topicID: topicID) } }
        }
    }

    /// 입력칸에 되돌린 글과, 함께 되돌린 표시들.
    private struct ReturnedSend {
        let message: OutgoingMessage
        let isArtifact: Bool
        var quote: String?
        var focus: FinanceFocus?
        var id: String { message.id }
    }

    /// 보내기를 기다리는 글 하나.
    private struct QueuedSend {
        let local: OutgoingMessage
        let text: String
        let recipients: [String]?
        /// 받는 직원을 정하지 않았으면 그때의 기본 수신자.
        let targets: [String]
        let attachments: [String]?
        let artifact: ArtifactContext?
        /// 붙여 보낸 결과물의 고른 부분. 실패하면 되돌린다.
        let quote: String?
        let finance: FinanceContext?
        /// 붙여 보낸 금융 항목 표시. 실패하면 되돌린다.
        let financeFocus: FinanceFocus?
        let requested: SendMode
        /// 글을 친 때 진행 중인 답이 있었는가. 다른 주제로 옮겨 가 지금 상태를 모를 때 쓴다.
        let wasRunning: Bool
        let draftHead: String?
        let finish: CheckedContinuation<Bool, Never>
        /// `client_message_id`.
        var id: String { local.id }
    }

    /// 주제 하나의 글을 친 순서대로 보낸다. 하나가 실패하면 뒤에 기다리던 글도 보내지 않고 모두 입력칸에 되돌린다.
    private func sendQueued(topicID: String) async {
        while let next = sendQueues[topicID]?.first {
            let sent = await deliver(next, topicID: topicID)
            // 그 사이 쓰던 것을 비웠거나 주제를 지웠으면 `dropSends`가 이미 정리했다.
            guard sendQueues[topicID]?.first?.id == next.id else { return }
            if sent {
                sendQueues[topicID]?.removeFirst()
                if sendQueues[topicID]?.isEmpty == true { sendQueues[topicID] = nil }
                next.finish.resume(returning: true)
            } else {
                let unsent = sendQueues.removeValue(forKey: topicID) ?? []
                for item in unsent.reversed() { giveBack(item, topicID: topicID) }
                for item in unsent { item.finish.resume(returning: false) }
            }
        }
    }

    private func deliver(_ item: QueuedSend, topicID: String) async -> Bool {
        // 질문 카드가 열려 있으면 직원의 턴이 답을 기다리며 멈춰 있다. 대기열에 두지 않고 끼워 넣은 뒤 카드를 닫는다.
        // 아티팩트 고치기는 늘 새 전달이라(서버가 끼워 넣기를 거절한다) 카드의 답으로 보지 않고 방식도 보내지 않는다.
        let questions = item.artifact == nil ? openQuestions(topicID: topicID, recipients: item.targets) : []
        // 다른 주제에 갔다가 막 돌아왔으면 목록이 아직 비어 있어 지금 상태를 모른다.
        let isKnown = selectedTopicID == topicID && messages.hasLoadedInitialPage
        let running = isKnown ? isRunning : item.wasRunning
        let canSplit = settingsStore.supportsSplitReplies && knownTopic(topicID)?.isCustomer != true && item.finance == nil
        let mode: SendMode? = !questions.isEmpty ? .steer : item.artifact == nil && (running || canSplit) ? item.requested : nil
        // 앞 글을 보내는 사이 답이 시작됐거나 끝났으면 말풍선도 서버가 놓을 자리로 맞춘다.
        if isKnown {
            let before = mode == .steer ? streamingReplies(of: item.targets) : []
            if before != item.local.before {
                let local = item.local
                outgoing.add(OutgoingMessage(id: local.id, topicID: topicID, snapshot: local.snapshot, message: local.message, before: before))
            }
        }
        let deliveryEpoch = liveDeliveryEpoch
        let result = await post(
            text: item.text, to: item.recipients, topicID: topicID, mode: mode, attachments: item.attachments, clientMessageID: item.id,
            financeContext: item.finance, artifactContext: item.artifact)
        let early = earlyDeliveries.removeValue(forKey: item.id)
        guard sendQueues[topicID]?.first?.id == item.id,
              let deliveries = early ?? result?.deliveries else { return false }
        // 이벤트로 받은 전달은 그 뒤의 소식까지 담고 있어 응답보다 새것이다.
        if item.artifact != nil { artifacts.sent() }
        storeDeliveries(deliveries, mode: mode, topicID: topicID, receiptEpoch: deliveryEpoch)
        await closeQuestions(questions, text: item.text, after: result?.deliveries ?? deliveries)
        return true
    }

    /// 고객 대화만 기존 방식으로 답의 이동을 미리 그린다.
    private func streamingReplies(of profiles: [String]) -> [String] {
        guard selectedTopic?.isCustomer == true else { return [] }
        return messages.items.filter { $0.authorKind == .agent && $0.state == .streaming && profiles.contains($0.authorProfile ?? "") }.map(\.id)
    }

    private func openQuestions(topicID: String, recipients: [String]) -> [QuestionPending] {
        QuestionAnswers.answeredByReply(pending.items, topicID: topicID, recipients: recipients)
    }

    /// 보내지 못한 글의 말풍선을 빼고 입력칸에 되돌린다.
    private func giveBack(_ item: QueuedSend, topicID: String) {
        guard let message = outgoing.fail(id: item.id) else { return }
        var returned = ReturnedSend(message: message, isArtifact: item.artifact != nil)
        mutateDraft(topicID) { $0.restore(message.snapshot) }
        if let head = item.draftHead { draftHeads[topicID] = head }
        // 항목 표시는 주제가 아니라 금융 공간에 붙어 있다.
        if let focus = item.financeFocus, financeFocus == nil, isFinanceSelected {
            financeFocus = focus
            returned.focus = focus
        }
        if artifacts.returnQuote(item.quote, of: item.artifact) { returned.quote = item.quote }
        returnedSends[topicID] = returned
    }

    /// 새 글 이벤트에 내가 붙인 번호가 있다: 응답을 기다리지 않고 서버가 받은 것으로 본다.
    private func receivedOwnMessage(_ data: MessageCreatedData) {
        guard let id = data.clientMessageID else { return }
        if sendQueues[data.topicID]?.first?.id == id { earlyDeliveries[id] = data.deliveries }
        outgoing.accept(id: id, as: data.message)
        dependencies.pushSigning?.accepted(clientID: id, messageID: data.message.id)
        // 시간 초과로 되돌린 글이 사실은 저장됐다. 고치지 않고 남아 있으면 입력칸에서 뺀다. 함께 되돌린 뒤의 글은 둔다.
        guard let returned = returnedSends[data.topicID], returned.id == id else { return }
        returnedSends[data.topicID] = nil
        guard drafts[data.topicID] != nil else { return }
        var isRemoved = false
        var isCleared = false
        mutateDraft(data.topicID) { draft in
            guard draft.removeStored(returned.message.snapshot) else { return }
            draft.deliveries = data.deliveries
            isRemoved = true
            isCleared = draft.text.isEmpty
        }
        guard isRemoved else { return }
        if isCleared { notice = nil }
        // 그 글에 붙어 이미 간 표시가 다음 글에 또 붙지 않게 한다.
        if let quote = returned.quote, artifacts.quote == quote { artifacts.quote = nil }
        if let focus = returned.focus, financeFocus == focus { financeFocus = nil }
        if returned.isArtifact { artifacts.sent() }
    }

    /// 말로 지시한 푸시의 서명 요청. 이벤트와 주제 읽기가 같은 요청을 여러 번 실어 온다.
    private func answerSignRequest(_ topic: Topic) {
        dependencies.pushSigning?.handle(topic.signRequest, server: pluginClient)
    }

    /// 목록에 들어온 내 글의 로컬 사본을 치운다. 바뀐 것이 없으면 대입하지 않아 화면을 다시 그리지 않는다.
    private func pruneOutgoing() {
        guard let topicID = selectedTopicID else { return }
        var next = outgoing
        next.prune(topicID: topicID, items: messages.items, isLoaded: messages.hasLoadedInitialPage)
        if next != outgoing { outgoing = next }
    }

    /// 보내기를 기다리던 글을 버린다. 쓰던 것을 비우면 전부, 주제를 지우면 그 주제만.
    private func dropSends(topicID: String? = nil) {
        let dropped = topicID.map { [sendQueues.removeValue(forKey: $0) ?? []] } ?? Array(sendQueues.values)
        if let topicID {
            outgoing.forget(topicID: topicID)
            returnedSends[topicID] = nil
        } else {
            sendQueues.removeAll()
            earlyDeliveries.removeAll()
            returnedSends.removeAll()
            outgoing.reset()
        }
        for item in dropped.joined() { item.finish.resume(returning: false) }
    }

    /// 이 주제에서 보낸 지난 글(보내는 중인 글 포함).
    private var sentHistory: [String] { TopicDraft.history(from: chatRows.map(\.message)) }

    /// 지난 메시지를 한 칸 불러온다(빈 입력에서 ↑, I8).
    @discardableResult
    func historyOlder() -> Bool {
        guard let topicID = selectedTopicID else { return false }
        let history = sentHistory
        var moved = false
        mutateDraft(topicID) { moved = $0.historyOlder(history) }
        return moved
    }

    @discardableResult
    func historyNewer() -> Bool {
        guard let topicID = selectedTopicID else { return false }
        let history = sentHistory
        var moved = false
        mutateDraft(topicID) { moved = $0.historyNewer(history) }
        return moved
    }

    /// 지금 주제의 진행 중인 전달 전부를 멈춘다(정지 버튼·Esc, I4). 글은 그대로 둔다.
    func stopAll() async { await requestInterrupt(profiles: nil) }

    private func requestInterrupt(profiles: [String]?) async {
        guard let plugin = clients?.plugin, let topicID = selectedTopicID else { return }
        let targets = profiles ?? runningProfiles
        notice = nil
        do {
            _ = try await plugin.interrupt(topicID: topicID, profiles: profiles)
            if selectedTopicID == topicID { stopRequested.formUnion(targets) }
            if plugin.connectionID == pluginClient?.connectionID { refreshDeliveryQueue(changedTopicID: topicID) }
        } catch {
            notice = "중지하지 못했어요: \(describe(error))"
        }
    }

    func isStopRequested(_ profile: String) -> Bool { stopRequested.contains(profile) }

    func toggleActivityList(messageID: String) {
        if expandedActivities.contains(messageID) { expandedActivities.remove(messageID) } else { expandedActivities.insert(messageID) }
    }

    // MARK: 첨부(I7)

    /// 읽어 둔 파일을 올린다. 한도(개당 16MB·이미지 10개·전체 20개)를 넘는 것은 올리지 않고 `notice`로 알린다.
    /// 칩은 올리는 동안 `uploading`이고 보내기는 막힌다.
    func attach(_ files: [PendingFile]) async {
        if refuseSecretFiles(start: false) || holdRecall(files, start: false) { return }
        await uploadOrdinary(files)
    }

    /// 앱이 만든 파일(아티팩트)을 붙인다. 사용자가 고른 파일이 아니므로 기억 가져오기로 해석하지 않는다.
    func attachGenerated(_ file: PendingFile) async {
        if refuseSecretFiles(start: false) { return }
        await uploadOrdinary([file])
    }

    /// 브라우저 큰 화면의 사진을 그 주제의 초안에 붙인다. 보내지는 않는다. 성공하면 `nil`, 못 붙이면 이유를 돌려주고 실패한 칩은 남기지 않는다.
    func attachBrowserPhoto(_ file: PendingFile, topicID: String) async -> String? {
        guard clients != nil, selectedTopicID == topicID, let topic = selectedTopic, !topic.archived, !isHeadSpaceReadOnly else {
            return "지금은 이 대화에 사진을 붙일 수 없어요."
        }
        if topic.secret { return TopicStartText.secretFiles }
        if let rejection = AttachmentRules.check(name: file.name, mime: file.mime, size: file.data.count, existing: draft.attachments) {
            return rejection.text
        }
        // 올리는 사이 보내지 못한 글의 같은 이름 사진이 입력칸으로 되돌아올 수 있어, 이번에 붙인 칩을 id로 찾는다.
        let added = await uploadOrdinary([file], target: topicID)
        guard let chip = drafts[topicID]?.attachments.first(where: { added.contains($0.id) }) else {
            return "사진을 붙이지 못했어요."
        }
        if case .failed(let reason) = chip.state {
            mutateDraft(topicID) { $0.attachments.removeAll { $0.id == chip.id } }
            return reason
        }
        if selectedTopicID == topicID { composerFocusRevision += 1 }
        return nil
    }

    /// 브라우저 권한을 돌려준 뒤 헤드에게 한마디를 보낸다. 입력칸 초안은 건드리지 않는다. 성공하면 `nil`, 실패하면 이유.
    func sendBrowserNote(_ text: String, topicID: String) async -> String? {
        guard selectedTopicID == topicID, let topic = selectedTopic, !topic.archived, !isHeadSpaceReadOnly,
              let profile = head?.isAssigned == true ? head?.profile : nil else { return "지금은 이 대화에 보낼 수 없어요." }
        let mode: SendMode? = runningProfiles.contains(profile) ? .steer : nil
        // 답을 받지 못해 다시 보내도 같은 글이 두 번 남지 않게 같은 번호를 쓴다.
        // 그 사이 헤드가 답을 시작하거나 끝내 보내는 방식(`mode`)이 바뀌어도 같은 시도다.
        let attempt = [topicID, SubmissionTracker.fingerprint(text: text, to: [profile], attachments: nil)].joined(separator: "\u{1F}")
        let id = browserNoteTracker.id(for: attempt, make: makeClientMessageID)
        guard await send(text: text, to: [profile], topicID: topicID, mode: mode, clientMessageID: id) else {
            return notice ?? "보내지 못했어요."
        }
        // 보내는 사이 창을 닫고 새 한마디를 보냈으면 지금 번호는 그 말의 것이라 두어야 한다.
        if browserNoteTracker.clientMessageID == id { browserNoteTracker.reset() }
        return nil
    }

    /// 쓰던 한마디가 사라졌다. 다음에 같은 문구를 보내도 새 말이므로 재시도 번호를 버린다.
    func forgetBrowserNote() { browserNoteTracker.reset() }

    func attachGeneratedToTopicStart(_ file: PendingFile) {
        guard topicStart?.isEditable == true else { return }
        topicStart?.add([file], makeID: { UUID().uuidString })
    }

    /// 이번에 붙인 칩의 id를 돌려준다(한도를 넘어 붙이지 않은 파일은 빠진다).
    @discardableResult
    private func uploadOrdinary(_ files: [PendingFile], target: String? = nil) async -> [String] {
        guard let plugin = clients?.plugin, let topicID = target ?? selectedTopicID,
              !deletedTopics.contains(topicID), topicID != selectedTopicID || selectedTopic?.archived != true else { return [] }
        if topicID == selectedTopicID { notice = nil }
        var accepted: [(chip: AttachmentChip, file: PendingFile)] = []
        for file in files {
            let existing = (drafts[topicID]?.attachments ?? [])
            if let rejection = AttachmentRules.check(name: file.name, mime: file.mime, size: file.data.count, existing: existing) {
                if topicID == selectedTopicID { notice = rejection.text }
                continue
            }
            let chip = AttachmentChip(
                id: UUID().uuidString, name: file.name, mime: file.mime, size: file.data.count,
                kind: AttachmentRules.kind(forMime: file.mime), state: .uploading)
            mutateDraft(topicID) { $0.attachments.append(chip) }
            accepted.append((chip, file))
            // 업로드·전송은 미리보기를 기다리지 않는다. 완료 시 원래 초안에 남아 있는 칩만 갱신한다.
            Task { [weak self, makeAttachmentPreview, chipID = chip.id] in
                guard let png = await makeAttachmentPreview(file), let self,
                      let index = self.drafts[topicID]?.attachments.firstIndex(where: { $0.id == chipID }) else { return }
                self.drafts[topicID]?.attachments[index].previewPNG = png
            }
        }
        let added = accepted.map(\.chip.id)
        // 칩을 뺐거나, 주제를 지웠거나, 쓰던 것을 비웠으면 그 파일은 더 올리거나 알리지 않는다.
        func isKept(_ chip: AttachmentChip) -> Bool { drafts[topicID]?.attachments.contains { $0.id == chip.id } == true }
        for (chip, file) in accepted where isKept(chip) {
            do {
                let uploaded = try await plugin.uploadAttachment(topicID: topicID, name: file.name, mime: file.mime, data: file.data)
                setChipState(topicID: topicID, chipID: chip.id, .uploaded(uploaded))
            } catch {
                guard isKept(chip) else { continue }
                setChipState(topicID: topicID, chipID: chip.id, .failed(TerminalErrorText.text(error)))
                if topicID == selectedTopicID { notice = "\(file.name): \(TerminalErrorText.text(error))" }
            }
        }
        return added
    }

    /// 파일 경로로 첨부한다(＋ 파일 선택·끌어 놓기·Finder에서 복사한 파일 붙여넣기). 읽기는 화면 밖에서 한다.
    func attach(urls: [URL]) async {
        if refuseSecretFiles(start: false) || holdRecall(urls, start: false) { return }
        await readOrdinary(urls)
    }

    private func readOrdinary(_ urls: [URL]) async {
        guard let target = selectedTopicID, selectedTopic?.archived != true else { return }
        let generation = avatars.generation
        let results = await Task.detached(priority: .userInitiated) { urls.map { AttachmentRules.read(url: $0) } }.value
        // 읽는 동안 창이 바뀌어도 선택 당시 주제의 초안에만 붙인다.
        guard generation == avatars.generation, !deletedTopics.contains(target),
              target != selectedTopicID || recallChat == nil else { return }
        var files: [PendingFile] = []
        for result in results {
            switch result {
            case .success(let file): files.append(file)
            case .failure(let rejection): if target == selectedTopicID { notice = rejection.text }
            }
        }
        if !files.isEmpty { await uploadOrdinary(files, target: target) }
    }

    func removeAttachment(chipID: String) {
        guard let topicID = selectedTopicID else { return }
        mutateDraft(topicID) { $0.attachments.removeAll { $0.id == chipID } }
    }

    private func setChipState(topicID: String, chipID: String, _ state: AttachmentChip.State) {
        mutateDraft(topicID) { draft in
            if let index = draft.attachments.firstIndex(where: { $0.id == chipID }) { draft.attachments[index].state = state }
        }
    }

    // MARK: 칩 단축키(I6)

    /// ⌘/: 다음 최신 모델. 보이는 최신 모델이 둘 미만이면 아무것도 하지 않는다(`PUT` 없음).
    func cycleModel() async {
        guard let catalog = composerModelCatalog, let next = SettingsCycle.nextModel(in: catalog) else { return }
        await updateSettings(SettingsUpdate(model: next))
    }

    /// ⌘⇧/: 다음 추론 능력.
    func cycleReasoning() async {
        guard composer.profile != nil else { return }
        await updateSettings(SettingsUpdate(reasoning: SettingsCycle.nextReasoning(current: composer.settings?.reasoning.value)))
    }

    /// ⇧Tab: 다음 허용 정도. 지금 값을 모르면 아무것도 보내지 않는다.
    func cyclePermission() async {
        guard let current = composer.settings?.permission.value else { return }
        await updateSettings(SettingsUpdate(permission: SettingsCycle.nextPermission(current: current)))
    }

    // MARK: 입력창 상태 보관(메모리)

    private func mutateDraft(_ topicID: String, _ body: (inout TopicDraft) -> Void) {
        guard !deletedTopics.contains(topicID) else { return }
        var draft = drafts[topicID] ?? TopicDraft()
        body(&draft)
        if draft.text.isEmpty && draft.attachments.isEmpty {
            draftHeads[topicID] = nil
        } else if draftHeads[topicID] == nil, selectedTopicID == topicID, isHeadSelected {
            draftHeads[topicID] = head?.profile
        }
        drafts[topicID] = draft.isEmpty ? nil : draft
    }

    /// 응답을 기다리는 동안 온 전달 소식을 `earlyDeliveries`에도 반영한다. 응답을 잃으면 이 값이 전달 줄이 된다.
    private func updateEarly(_ deliveryID: String, _ change: (inout [Delivery], Int) -> Void) {
        for (id, deliveries) in earlyDeliveries {
            guard let index = deliveries.firstIndex(where: { $0.id == deliveryID }) else { continue }
            var next = deliveries
            change(&next, index)
            earlyDeliveries[id] = next
        }
    }

    private func updateDelivery(topicID: String, _ delivery: Delivery) {
        updateEarly(delivery.id) { list, index in
            if delivery.state == .done { list.remove(at: index) } else { list[index] = delivery }
        }
        guard var draft = drafts[topicID], let index = draft.deliveries.firstIndex(where: { $0.id == delivery.id }) else { return }
        if delivery.state == .done { draft.deliveries.remove(at: index) } else { draft.deliveries[index] = delivery }
        drafts[topicID] = draft.isEmpty ? nil : draft
    }

    private func invalidateDeliveryEvidence() {
        liveDeliveryEpoch = nil
        refreshDeliveryQueue()
        customerPageGeneration = nil
        for (topicID, var draft) in drafts {
            let previous = draft.unconfirmedDeliveryIDs
            draft.markDeliveriesUnconfirmed(draft.deliveries)
            if previous != draft.unconfirmedDeliveryIDs { drafts[topicID] = draft }
        }
    }

    private func refreshDeliveryQueue(changedTopicID: String? = nil) {
        if let changedTopicID, changedTopicID != selectedTopicID { return }
        deliveryQueueRead?.cancel()
        deliveryQueueRead = nil
        if deliveryQueue != nil { deliveryQueue = nil }
        guard let epoch = liveDeliveryEpoch, let topicID = selectedTopicID, let plugin = pluginClient else { return }
        deliveryQueueRead = Task { @MainActor [weak self] in
            let queue = try? await plugin.deliveryQueue(topicID: topicID)
            guard !Task.isCancelled, let self, self.selectedTopicID == topicID, self.liveDeliveryEpoch == epoch else { return }
            if let queue { self.deliveryQueue = queue }
            self.deliveryQueueRead = nil
        }
    }

    private func storeDeliveries(
        _ deliveries: [Delivery], mode: SendMode?, topicID: String, receiptEpoch: UUID?, replacing deliveryID: String? = nil
    ) {
        let confirmed = receiptEpoch != nil && receiptEpoch == liveDeliveryEpoch
        mutateDraft(topicID) { draft in
            if let deliveryID {
                draft.deliveries = draft.deliveries.filter { $0.id != deliveryID } + deliveries
            } else {
                draft.deliveries = deliveries
            }
            draft.deliveryMode = mode
            if !confirmed { draft.markDeliveriesUnconfirmed(deliveries) }
        }
        if selectedTopicID == topicID { reconcileDeliveryResults(topicID: topicID, messages: messages.items) }
    }

    /// 목록에 최종 답이 들어 있으면 같은 전달의 종료를 확인한다. 앞말이나 빠진 답으로는 상태를 확정할 수 없다.
    private func reconcileDeliveryResults(topicID: String, messages: [Message]) {
        guard let draft = drafts[topicID], !draft.unconfirmedDeliveryIDs.isEmpty else { return }
        for var delivery in draft.deliveries where draft.unconfirmedDeliveryIDs.contains(delivery.id) {
            guard let answer = messages.last(where: {
                $0.topicID == topicID && $0.deliveryID == delivery.id && $0.authorKind == .agent &&
                    $0.authorProfile == delivery.recipientProfile && !$0.replyPart && $0.state != .streaming
            }) else { continue }
            delivery.replyMessageID = answer.id
            delivery.state = answer.state == .completed ? .done : .failed
            delivery.error = answer.error
            readReceipts.update(delivery, topicID: topicID)
            updateDelivery(topicID: topicID, delivery)
        }
    }

    private func confirmDeliveryStarted(topicID: String, deliveryID: String, recipient: String) {
        if let sendID = sendQueues[topicID]?.first?.id, var early = earlyDeliveries[sendID],
           let index = early.firstIndex(where: { $0.id == deliveryID && $0.recipientProfile == recipient }),
           early[index].state == .queued {
            early[index].state = .running
            earlyDeliveries[sendID] = early
        }
        guard var draft = drafts[topicID], draft.confirmDeliveryStarted(deliveryID, recipient: recipient) else { return }
        drafts[topicID] = draft
    }

    // MARK: 프로젝트·직원·주제 관리(C5–C7)와 GATES 검색(G4)

    /// 불러온 프로젝트 중 검색어에 맞는 것(요청 없음). 고정한 프로젝트가 고정한 순서대로 맨 위, 나머지는 서버 순서다.
    /// 게이트 번호는 이 순서가 아니라 서버 목록 순번(`projects.items`)에서 나온다.
    var visibleProjects: [Project] {
        // 내장 공간은 일반 채팅의 프로젝트 목록에 보이지 않는다(금융은 금융 창, 관제실은 관제실 칸에서 쓴다).
        let items = ProjectPins.sorted(projects.items.filter { !$0.kind.isBuiltIn }, pinned: pinnedProjectIDs, id: \.id)
        guard projectSearch.isActive, !projectSearch.query.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(projectSearch.query) }
    }

    // MARK: 프로젝트 고정과 순서

    func isProjectPinned(_ id: String) -> Bool { pinnedProjectIDs.contains(id) }

    /// 게이트 번호(G1…의 숫자). 고정·순서 바꾸기·검색과 무관하게 서버 목록 순번이다(목록에 없으면 1).
    func gatePosition(of id: String) -> Int { (projects.items.firstIndex { $0.id == id } ?? 0) + 1 }

    /// 게이트 표시 글자: 관제실이면 `TWR`, 아니면 `G1`… (위쪽 경로·가운데 카드·탑승권이 같은 글자를 쓴다).
    func gateLabel(of id: String) -> String {
        id == headProject?.id ? Self.controlRoomGateLabel : TerminalFormat.gateCode(position: gatePosition(of: id))
    }

    /// 관제실의 게이트 글자.
    static let controlRoomGateLabel = "TWR"

    /// 이 프로젝트의 `고정`을 누를 수 있는가(3개가 차 있으면 아니다).
    func canPinProject(_ id: String) -> Bool { ProjectPins.canPin(id, in: pinnedProjectIDs) }

    /// 고정한 프로젝트를 `offset`(-1 위로, +1 아래로)만큼 옮길 수 있는가.
    func canMovePinnedProject(_ id: String, by offset: Int) -> Bool { ProjectPins.canMove(id, by: offset, in: pinnedProjectIDs) }

    /// 고정. 3개가 차 있으면 바꾸지 않고 안내 문구를 돌려준다.
    func pinProject(_ id: String) -> String? {
        guard !pinnedProjectIDs.contains(id) else { return nil }
        guard ProjectPins.canPin(id, in: pinnedProjectIDs) else { return ProjectPins.limitNotice }
        storePinnedProjects(ProjectPins.pinning(id, in: pinnedProjectIDs))
        return nil
    }

    func unpinProject(_ id: String) {
        storePinnedProjects(ProjectPins.unpinning(id, in: pinnedProjectIDs))
    }

    /// 문맥 메뉴 `위로 이동`·`아래로 이동`. 고정되지 않은 프로젝트는 그대로다.
    func movePinnedProject(_ id: String, by offset: Int) {
        storePinnedProjects(ProjectPins.moving(id, by: offset, in: pinnedProjectIDs))
    }

    /// 끌어다 놓기: 고정한 프로젝트끼리만 자리를 옮긴다.
    func movePinnedProject(_ id: String, onto target: String) {
        storePinnedProjects(ProjectPins.moving(id, onto: target, in: pinnedProjectIDs))
    }

    private func storePinnedProjects(_ pinned: [String]) {
        guard pinned != pinnedProjectIDs else { return }
        pinnedProjectIDs = pinned
        ProjectPinsStore(defaults: settingsDefaults).save(pinned)
    }

    /// 목록을 끝까지 다 읽었을 때만(실패·불러오는 중이 아니고 다음 페이지가 없을 때) 지워진 프로젝트의 고정을 뺀다.
    private func prunePinnedProjectsIfComplete(_ state: ListState<Project>) {
        guard !pinnedProjectIDs.isEmpty, state.hasLoadedInitialPage, !state.hasMoreBelow, state.failure == nil,
              state.phase == .idle else { return }
        storePinnedProjects(ProjectPins.pruned(pinnedProjectIDs, existing: Set(state.items.map(\.id))))
    }

    /// 검색을 열고 닫는다. 닫으면 검색어를 지운다.
    func setProjectSearch(active: Bool, query: String) {
        projectSearch = ProjectSearch(isActive: active, query: active ? query : "")
    }

    /// 지금 프로젝트의 담당을 지정한다(C5).
    func assignLead(profile: String) async -> Bool {
        guard let id = selectedProjectID else { return false }
        return await changeProject(id) { try await $0.setLead(projectID: id, profile: profile) }
    }

    /// 담당 해제(C5). 다른 직원으로 대체하지 않는다.
    func clearLead() async -> Bool {
        guard let id = selectedProjectID else { return false }
        return await changeProject(id) { try await $0.clearLead(projectID: id) }
    }

    /// 직원을 프로젝트에서 뺀다(C5). 진행 중인 일이 있으면 409로 거절되고 문구가 `notice`에 남는다.
    func removeMember(profile: String) async -> Bool {
        guard let id = selectedProjectID else { return false }
        crewManager?.busy.insert(profile)
        let ok = await changeProject(id) { try await $0.removeMember(projectID: id, profile: profile) }
        finishCrewRequest(profile: profile, ok: ok)
        return ok
    }

    // MARK: 직원 입장·퇴장(10단계 추가 4, C1)

    /// ＋를 눌렀다: 팝오버를 열고 Hermes의 모든 직원(`GET /agents`)을 읽는다.
    func showCrewManager() async {
        guard selectedProjectID != nil, let plugin = clients?.plugin else { return }
        let generation = avatars.generation
        crewManager = CrewManagerState()
        do {
            let agents = try await plugin.agents()
            guard avatars.generation == generation else { return }
            avatars.update(agents)
            if crewManager != nil { crewManager?.phase = .loaded(agents) }
        } catch {
            guard avatars.generation == generation else { return }
            if crewManager != nil { crewManager?.phase = .failed(describe(error)) }
        }
    }

    func dismissCrewManager() { crewManager = nil }

    /// 입장: `POST /projects/{id}/members {profiles:[p]}`. 응답의 프로젝트로 직원 줄이 바로 바뀐다.
    func addMember(profile: String) async -> Bool {
        guard let id = selectedProjectID else { return false }
        crewManager?.busy.insert(profile)
        crewManager?.message = nil
        let ok = await changeProject(id) { try await $0.addMembers(projectID: id, profiles: [profile]) }
        finishCrewRequest(profile: profile, ok: ok)
        return ok
    }

    /// 퇴장 단추: 요청은 보내지 않고 확인 단계로 간다(`removeMember`가 확인 뒤에 보낸다).
    func askRemoveMember(profile: String) {
        crewManager?.pendingRemoval = profile
        crewManager?.message = nil
    }

    func cancelRemoveMember() { crewManager?.pendingRemoval = nil }

    /// 팝오버 맨 아래 링크: 설정 창 직원 탭을 열어 달라고 요청한다(팝오버는 닫는다).
    func openAgentSettings() {
        crewManager = nil
        onOpenSettings?(CrewManagerText.agentsSettingsTab)
    }

    private func finishCrewRequest(profile: String, ok: Bool) {
        guard crewManager != nil else { return }
        crewManager?.busy.remove(profile)
        crewManager?.pendingRemoval = nil
        crewManager?.message = ok ? nil : (notice ?? "실행하지 못했어요")
    }

    /// 프로젝트 이름 바꾸기(C6).
    func renameProject(id: String, name: String) async -> Bool {
        await changeProject(id) { try await $0.updateProject(id: id, name: name) }
    }

    /// 작업 폴더 바꾸기(G8). 진행 중인 일이 있으면 409(`project_busy`) 문구, 경로가 틀리면 `invalid_workspace` 문구가 `notice`에 남는다.
    func changeWorkspace(id: String, path: String) async -> Bool {
        let folder = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else {
            notice = "작업 폴더 경로를 입력해 주세요"
            return false
        }
        return await changeProject(id, busyText: "이 프로젝트에 진행 중이거나 대기 중인 일이 있어 지금은 작업 폴더를 바꿀 수 없어요.") {
            try await $0.updateProject(id: id, workspacePath: folder)
        }
    }

    /// 작업 폴더 경로 자동완성(G3+). 서버가 홈 안의 폴더 이름만 돌려준다.
    func completeFolder(_ prefix: String) async -> Result<FSCompletion, HejoError> {
        guard let plugin = clients?.plugin else { return .failure(.unexpected("연결되어 있지 않음")) }
        do { return .success(try await plugin.fsComplete(path: prefix)) } catch { return .failure(hejoError(error)) }
    }

    /// 연결한 서버가 이 Mac 자신(루프백 주소)인가. 아니면 서버의 폴더를 Finder로 열 수 없다.
    var isServerLocal: Bool {
        (try? ConnectionTarget(parsing: dependencies.currentAddress()))?.isLoopback ?? false
    }

    private func workspacePath(ofProject id: String) -> String? {
        projects.items.first { $0.id == id }.map(\.workspacePath).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Finder에서 그 프로젝트의 작업 폴더를 보여 준다(G6). 같은 Mac 서버일 때만 한다(요청 없음).
    @discardableResult
    func revealWorkspace(projectID: String) -> Bool {
        guard isServerLocal, let path = workspacePath(ofProject: projectID) else { return false }
        fileRevealer.reveal(path: path)
        return true
    }

    /// 작업 폴더 경로를 클립보드에 복사한다(G7, 요청 없음).
    @discardableResult
    func copyWorkspacePath(projectID: String) -> Bool {
        guard let path = workspacePath(ofProject: projectID) else { return false }
        clipboard.copy(path)
        return true
    }

    private func changeProject(_ id: String, busyText: String? = nil, _ call: (PluginClient) async throws -> Project) async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        notice = nil
        do {
            let project = try await call(plugin)
            await projectsLoader?.replace(project)
            return true
        } catch HejoError.conflict(.projectBusy, _) where busyText != nil {
            notice = busyText
            return false
        } catch {
            notice = describe(error)
            return false
        }
    }

    /// 프로젝트 삭제(C6). 진행 중인 일이 있으면 409로 거절되고 목록은 그대로다.
    func deleteProject(id: String) async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        notice = nil
        do {
            _ = try await plugin.deleteProject(id: id)
            guard pluginClient?.connectionID == plugin.connectionID else { return false }
            deniedSubtaskProjects.insert(id)
            subtaskBoard.revoke(project: id)
            browserHistory.clear()
            runway.projectDeleted(id)
            if selectedProjectID == id { deselectProject() }
            _ = await projectsLoader?.remove(id: id)
            if pinnedProjectIDs.contains(id) { storePinnedProjects(ProjectPins.unpinning(id, in: pinnedProjectIDs)) }
            Task { await artifacts.refresh() }
            return true
        } catch {
            notice = describe(error)
            return false
        }
    }

    /// 메뉴를 연 행에만 적용한다. 응답보다 먼저 도착한 이벤트나 다른 기기의 후속 변경을 덮지 않는다.
    func setTopicPinned(_ topic: Topic, pinned: Bool) async {
        let id = topic.id
        guard let plugin = pluginClient, !topic.archived, !deletedTopics.contains(id), pinRequests[id] == nil,
              selectedProjectID == topic.projectID, (topic.pinOrder != nil) != pinned else { return }
        pinRequests[id] = (pinned, false)
        defer { if pluginClient?.connectionID == plugin.connectionID { pinRequests[id] = nil } }
        do {
            let result = try await plugin.setTopicPinned(id: id, pinned: pinned)
            guard pluginClient?.connectionID == plugin.connectionID, pinRequests[id]?.received == false, result.id == id,
                  !deletedTopics.contains(id) else { return }
            arrivalTopics[id]?.pinOrder = result.pinOrder
            guard selectedProjectID == topic.projectID else { return }
            changedDuringPriorityRead?.insert(id)
            priorityRows[id]?.pinOrder = result.pinOrder
            topicGroups.modify(id) { $0.pinOrder = result.pinOrder }
            if fallbackTopic?.id == id { fallbackTopic?.pinOrder = result.pinOrder }
            await topicsLoader?.modify(id: id) { $0.pinOrder = result.pinOrder }
        } catch {
            if pluginClient?.connectionID == plugin.connectionID { notice = describe(error) }
        }
    }

    /// 주제 보관(C7). 보관한 주제는 목록에서 빠지고, 보고 있던 주제면 선택을 푼다. 진행 중인 일이 있으면 409로 거절된다.
    func archiveTopic(id: String) async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        notice = nil
        do {
            _ = try await plugin.archiveTopic(id: id)
            priorityRows[id] = nil
            topicGroups.remove(id)
            changedDuringPriorityRead?.insert(id)
            discardArrivalTopic(id)
            // 보관한 주제를 먼저 목록에서 빼고(보고 있었다면 선택도 풀고) 서버 기준으로 다시 맞춘다(카운트 포함).
            _ = await topicsLoader?.remove(id: id)
            if selectedTopicID == id { clearTopicSelection() }
            await topicsLoader?.reload()
            return true
        } catch {
            notice = describe(error)
            return false
        }
    }

    // MARK: 선택 모드(C7): 여러 주제를 골라 한 번에 보관

    /// 선택 모드를 켠다. `id`가 지금 목록에 있으면 그 주제를 고른 채로 켠다.
    func startTopicBulk(checking id: String? = nil) {
        guard let project = selectedProjectID, topicBulk?.busy != true else { return }
        var state = TopicBulk(projectID: project)
        if let id, boardTopics.contains(where: { $0.id == id }) { state.checked = [id] }
        topicBulkState = state
        notice = nil
    }

    /// 선택 모드를 끈다(요청이 오가는 중에는 끄지 않는다).
    func endTopicBulk() {
        guard topicBulkState?.busy != true else { return }
        topicBulkState = nil
    }

    func toggleTopicChecked(_ id: String) {
        guard var state = topicBulk, !state.busy else { return }
        if let i = state.checked.firstIndex(of: id) { state.checked.remove(at: i) } else { state.checked.append(id) }
        topicBulkState = state
    }

    /// 지금 필터에 보이는 주제를 모두 고른다. 이미 모두 골랐으면 모두 푼다.
    func toggleAllTopicsChecked() {
        guard var state = topicBulk, !state.busy else { return }
        let visible = boardTopics.map(\.id)
        state.checked = !visible.isEmpty && Set(visible).isSubset(of: state.checked) ? [] : visible
        topicBulkState = state
    }

    /// 고른 주제를 차례로 보관한다(주제마다 `POST /topics/{id}/archive`). 진행 중이라 거절된(409) 주제는 고른 채로 남기고
    /// `notice`에 개수를 적는다. 모두 보관되면 선택 모드를 끈다.
    func archiveCheckedTopics() async -> Bool {
        await runTopicBulk(verb: "보관") { plugin, id in _ = try await plugin.archiveTopic(id: id) }
    }

    /// 고른 주제를 차례로 영구 삭제한다(주제마다 `DELETE /topics/{id}`). 거절 처리는 보관과 같다.
    /// 한 주제 삭제와 같은 경로(`deleteTopic(id:)`: 삭제 가능 판정, 결과 불명일 때 재확인, 지운 주제의 로컬 기록 정리)를 주제마다 차례로 쓴다.
    func deleteCheckedTopics() async -> Bool {
        guard clients?.plugin != nil, var state = topicBulk, !state.busy, !state.checked.isEmpty else { return false }
        state.busy = true
        topicBulkState = state
        var done: [String] = []
        var busy = 0
        var failure: String?
        for id in state.checked {
            if await deleteTopic(id: id) {
                done.append(id)
            } else if notice == Self.topicBusyDeletionNotice {
                busy += 1
            } else {
                failure = failure ?? notice ?? "삭제할 수 없는 주제예요."
            }
        }
        return await finishTopicBulk(state, verb: "삭제", done: done, busy: busy, failure: failure)
    }

    private func runTopicBulk(verb: String, _ call: (PluginClient, String) async throws -> Void) async -> Bool {
        guard let plugin = clients?.plugin, var state = topicBulk, !state.busy, !state.checked.isEmpty else { return false }
        notice = nil
        state.busy = true
        topicBulkState = state
        var done: [String] = []
        var busy = 0
        var failure: String?
        for id in state.checked {
            do {
                try await call(plugin, id)
                done.append(id)
            } catch {
                if case .conflict(.topicBusy, _) = hejoError(error) { busy += 1 } else { failure = failure ?? describe(error) }
            }
        }
        for id in done {
            discardArrivalTopic(id)
            topicGroups.remove(id)
            _ = await topicsLoader?.remove(id: id)
            if selectedTopicID == id { clearTopicSelection() }
        }
        return await finishTopicBulk(state, verb: verb, done: done, busy: busy, failure: failure)
    }

    /// 선택 모드 일괄 작업의 끝: 목록을 다시 읽고, 남은 주제만 고른 채로 두고, 결과를 안내한다.
    private func finishTopicBulk(_ state: TopicBulk, verb: String, done: [String], busy: Int, failure: String?) async -> Bool {
        var state = state
        if !done.isEmpty { await topicsLoader?.reload() }
        let left = state.checked.filter { !done.contains($0) }
        if left.isEmpty {
            topicBulkState = nil
        } else {
            state.checked = left
            state.busy = false
            topicBulkState = state
        }
        notice = TopicBulkText.result(verb: verb, done: done.count, busy: busy, failed: left.count - busy, failure: failure)
        return left.isEmpty
    }

    /// 주제 제목 바꾸기(C7). 보관된 주제는 409로 거절되고 문구가 `notice`에 남는다.
    func renameTopic(id: String, title: String) async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        guard NameRules.canSubmit(title, limit: ContractConstants.topicTitleMaxChars) else {
            notice = "주제 제목을 입력해 주세요"
            return false
        }
        notice = nil
        do {
            let topic = try await plugin.renameTopic(id: id, title: NameRules.trimmed(title))
            reconcileArrival(topic)
            await topicsLoader?.replace(topic)
            topicGroups.apply(topic)
            if fallbackTopic?.id == id { fallbackTopic = topic }
            return true
        } catch {
            notice = describe(error)
            return false
        }
    }

    // MARK: 직원 정보(C8)

    /// 직원 카드를 눌렀다: 정보 팝오버를 열고 `GET /agents/{profile}`와 이 주제의 설정을 읽는다.
    func showAgentInfo(profile: String) async {
        guard let plugin = clients?.plugin else { return }
        let panel = AgentInfoPanel(profile: profile)
        agentInfoPanel = panel
        async let config = plugin.agentConfig(profile: profile)
        let topicID = selectedTopicID
        let info = await Self.attempt { try await plugin.agentInfo(profile: profile) }
        var settings: Result<AgentSettings, HejoError>?
        if let topicID { settings = await Self.attempt { try await plugin.settings(topicID: topicID, profile: profile) } }
        let defaults = try? await config
        guard agentInfoPanel?.requestID == panel.requestID else { return }
        agentInfoPanel?.profileConfig = defaults
        agentInfoPanel?.settings = try? settings?.get()
        switch info {
        case .success(let value):
            agentInfoPanel?.info = value
            agentInfoPanel?.phase = .loaded
        case .failure(let error):
            agentInfoPanel?.phase = .failed(TerminalErrorText.text(error))
        }
    }

    func dismissAgentInfo() { agentInfoPanel = nil }

    /// 열려 있는 직원 정보 팝오버의 글.
    var agentInfoSummary: AgentInfoSummary? {
        guard let panel = agentInfoPanel else { return nil }
        return AgentInfoSummary.make(
            member: crew.first { $0.profile == panel.profile }, info: panel.info, settings: panel.settings,
            profileConfig: panel.profileConfig, models: composer.profile == panel.profile ? composer.models : nil,
            workspacePath: selectedProject?.workspacePath ?? "")
    }

    // MARK: 메시지 동작(H6·H7·H8)

    /// 메시지 본문을 클립보드에 복사한다(요청 없음).
    @discardableResult
    func copyMessage(id: String, bubbleIndex: Int? = nil) -> Bool {
        guard let message = chatRows.lazy.map(\.message).first(where: { $0.id == id && $0.topicID == selectedTopicID }) else {
            notice = "복사할 메시지를 찾지 못했어요."
            return false
        }
        let text: String
        if let bubbleIndex {
            let texts = replyBubbles.texts(for: message)
            guard texts.indices.contains(bubbleIndex) else {
                notice = "복사할 말풍선을 찾지 못했어요."
                return false
            }
            text = texts[bubbleIndex]
        } else {
            text = message.text
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        clipboard.copy(text)
        return true
    }

    /// 지금 주제의 **전체 기록**(화면에 올라온 페이지만이 아니라 `before` 커서로 맨 앞 페이지까지)을 읽어 시간순 일반 글로 클립보드에 넣는다(H9).
    /// 끝나면 '대화 N개를 복사했어요'를 잠깐 보여 준다. 읽기가 하나라도 실패하면 `notice`에 오류를 남기고 클립보드를 바꾸지 않는다.
    /// 이미 복사 중이면 아무 일도 하지 않고 `false`다.
    func copyConversation() async -> Bool {
        guard !isCopyingConversation, let plugin = clients?.plugin, let topic = selectedTopic else { return false }
        isCopyingConversation = true
        defer { if plugin.connectionID == pluginClient?.connectionID { isCopyingConversation = false } }
        notice = nil
        conversationNoticeTask?.cancel()
        conversationCopyStatus = nil
        let projectName = projects.items.first { $0.id == topic.projectID }?.name ?? selectedProject?.name
        let members = crew
        do {
            let all = try await Self.fetchAllMessages(plugin: plugin, topicID: topic.id)
            guard plugin.connectionID == pluginClient?.connectionID, !deletedTopics.contains(topic.id) else { return false }
            let output = ConversationExport.make(
                topic: topic, projectName: projectName, messages: all, members: members,
                timeZone: conversationTimeZone ?? .current)
            clipboard.copy(output.text)
            showConversationCopied(topicID: topic.id, count: output.count)
            return true
        } catch {
            guard plugin.connectionID == pluginClient?.connectionID else { return false }
            notice = "대화를 복사하지 못했어요: \(describe(error))"
            return false
        }
    }

    /// 가장 최신 페이지부터 `page.before` 커서를 따라 맨 앞까지 모두 읽어 오래된 것부터 늘어놓는다.
    private static func fetchAllMessages(plugin: PluginClient, topicID: String) async throws -> [Message] {
        var pages: [[Message]] = []
        var cursor: String?
        var seen = Set<String>()
        while true {
            let page = try await plugin.messages(topicID: topicID, limit: ContractConstants.messagesLimitMax, before: cursor)
            pages.append(page.items)
            guard let next = page.page.before else { break }
            // 서버가 같은 커서를 되풀이하면 무한히 돌지 않고 실패로 끝낸다.
            guard seen.insert(next).inserted else { throw HejoError.unexpected("messages cursor repeated") }
            cursor = next
        }
        return pages.reversed().flatMap { $0 }
    }

    private func showConversationCopied(topicID: String, count: Int) {
        conversationCopyStatus = ConversationCopyStatus(topicID: topicID, text: ConversationExport.doneText(count: count))
        conversationNoticeTask?.cancel()
        let duration = conversationNoticeDuration
        conversationNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { self?.conversationCopyStatus = nil }
        }
    }

    /// 실패한 직원 답을 다시 시도한다: 같은 사용자 메시지로 그 직원에게 새 전달을 만든다. 이전 실패 답은 그대로 남는다.
    func retryDelivery(deliveryID: String) async -> Bool {
        guard let plugin = clients?.plugin, let topicID = selectedTopicID, !retriedDeliveries.contains(deliveryID),
              !messages.items.contains(where: { $0.deliveryID == deliveryID && $0.choiceReply }) else { return false }
        notice = nil
        let deliveryEpoch = liveDeliveryEpoch
        do {
            let result = try await plugin.retryDelivery(id: deliveryID)
            guard pluginClient?.connectionID == plugin.connectionID, !deletedTopics.contains(topicID) else { return false }
            retriedDeliveries.insert(deliveryID)
            readReceipts.recordRetry(result.deliveries)
            storeDeliveries(result.deliveries, mode: .queue, topicID: topicID, receiptEpoch: deliveryEpoch, replacing: deliveryID)
            refreshDeliveryQueue(changedTopicID: topicID)
            return true
        } catch {
            guard pluginClient?.connectionID == plugin.connectionID, !deletedTopics.contains(topicID) else { return false }
            notice = describe(error)
            return false
        }
    }

    /// 중지된 답을 되돌려 달라고 그 직원에게 요청한다(고정 문구를 `to:[직원]`으로 보낸다).
    func requestUndo(messageID: String) async -> Bool {
        guard let message = messages.items.first(where: { $0.id == messageID }), message.state == .cancelled, !message.choiceReply,
              let profile = message.authorProfile, !undoRequested.contains(messageID) else { return false }
        // 답을 받지 못해 다시 눌러도 같은 요청이 두 번 남지 않게 같은 번호를 쓴다.
        let sent = await send(
            text: UndoRequest.text, to: [profile], topicID: message.topicID, mode: isRunning ? .queue : nil, clientMessageID: "undo-" + messageID)
        if sent { undoRequested.insert(messageID) }
        return sent
    }

    // MARK: 대화 압축(I9+)

    /// 이 (주제, 직원) 세션의 대화를 압축한다. 진행 중이면 하지 않는다. 끝나면 컨텍스트 사용량을 갱신한다.
    func compressContext() async -> Bool {
        guard let plugin = clients?.plugin, let topicID = selectedTopicID, let profile = composer.profile, !isCompressing else { return false }
        guard !isRunning else {
            notice = "답하는 중에는 대화를 압축할 수 없어요."
            return false
        }
        notice = nil
        isCompressing = true
        defer { isCompressing = false }
        do {
            let result = try await plugin.compress(topicID: topicID, profile: profile)
            if composer.profile == profile, selectedTopicID == topicID { composer.context = result.context }
            if !result.compressed { notice = "압축할 대화가 아직 없어요." }
            return result.compressed
        } catch {
            notice = describe(error)
            return false
        }
    }

    private func deselectProject() {
        resetPriorityTopics()
        if selectedProjectID != nil { beltUsage.selectProject(nil) }
        selectedProjectID = nil
        generalReturn = GeneralSelection()
        observers["topics"]?.cancel()
        topicsLoader = nil
        topicsGeneration = -1
        topics = ListState()
        clearTopicSelection()
    }

    // MARK: 이벤트 스트림

    /// 이벤트를 받아 목록·대기·이륙에 반영한다. 끊기면 `EventResubscribePolicy`대로 마지막 `id`로 다시 구독한다
    /// (HejoCore는 자동으로 다시 연결하지 않는다).
    private func runEventLoop(plugin: PluginClient) async {
        var since: String?
        var attempt = 0
        var needsReloadOnOpen = false
        var nextHealthCheck = ContinuousClock.now
        while !Task.isCancelled {
            var failure: HejoError?
            let openedAt = ContinuousClock.now
            do {
                let stream = try await plugin.events(since: since)
                guard !Task.isCancelled else { return }
                let reconnecting = eventStream != .idle
                if reconnecting {
                    // 구독만 다시 열려도 서버가 달라질 수 있다. 실패한 조회는 마지막 판단을 바꾸지 않는다.
                    try await Task.sleep(until: nextHealthCheck, clock: .continuous)
                    nextHealthCheck = .now + .seconds(2)
                    let health = try? await plugin.health()
                    guard !Task.isCancelled else { return }
                    if let health {
                        setSplitSupport(health.supportsReplySplit == true)
                        if let clients, clients.plugin.connectionID == plugin.connectionID {
                            subtaskBoard.attach(server: plugin.studioServerID + "/" + health.dbEpoch, user: clients.userID)
                        }
                    }
                }
                eventStream = .live
                // 읽음에는 이벤트가 없으므로 연결 중에도 다른 기기의 읽은 자리를 주기적으로 확인한다.
                observers["unread"]?.cancel()
                observers["unread"] = Task { [weak self] in
                    while !Task.isCancelled, let delay = self?.unreadRefreshInterval {
                        await self?.refreshUnreadTopics(plugin: plugin)
                        try? await Task.sleep(for: delay)
                    }
                }
                defer {
                    if !Task.isCancelled { observers.removeValue(forKey: "unread")?.cancel() }
                }
                if reconnecting {
                    subtaskBoard.streamDidReopen()
                    replyBubbles.reconnected()
                    voiceCall.eventsRestarted()
                    // 헤드 읽기가 늦거나 실패해도 이벤트는 바로 읽는다.
                    Task { [weak self] in await self?.refreshHead() }
                }
                let recovery: (UUID, Task<Void, Never>)?
                if let projectID = selectedProjectID, canUseSubtaskBoard, subtaskBoard.recovery(for: projectID) != nil {
                    needsReloadOnOpen = false
                    let token = subtaskBoard.beginRecovery(project: projectID)
                    await topicsLoader?.captureNextReloadForRecovery()
                    recovery = (token, Task { [weak self] in
                        guard let self else { return }
                        await reloadAll(plugin: plugin, waitForRecoveryPage: true)
                    })
                } else {
                    recovery = nil
                    if needsReloadOnOpen || (attempt > 0 && !pendingLoaded) {
                        needsReloadOnOpen = false
                        await reloadAll(plugin: plugin)
                    } else if reconnecting {
                        if selectedTopic?.isCustomer != false || !draft.unconfirmedDeliveryIDs.isEmpty {
                            await reloadSelectedMessages()
                        }
                    } else {
                        // 첫 목록은 구독보다 먼저 읽기 시작했다. 그 사이의 요청은 이벤트로 오지 않으므로 구독한 뒤 한 번 더 읽는다.
                        Task { [weak self] in await self?.loadPending(plugin: plugin) }
                    }
                }
                defer {
                    if let (token, read) = recovery {
                        read.cancel()
                        subtaskBoard.pauseRecovery(token)
                    }
                }
                verifyRunwayTopics(plugin: plugin)
                for id in awaitingTopic.keys { lookupArrivalTopic(id) }
                do {
                    for try await streamed in stream {
                        guard !Task.isCancelled, pluginClient?.connectionID == plugin.connectionID else { return }
                        if let id = streamed.id { since = id }
                        await handle(streamed)
                    }
                } catch let error as HejoError {
                    if case .stop = EventResubscribePolicy.decide(error: error, attempt: 0) { subtaskBoard.clear() }
                    throw error
                }
            } catch is CancellationError {
                return
            } catch {
                failure = hejoError(error)
            }
            if Task.isCancelled { return }
            invalidateDeliveryEvidence()
            await messagesLoader?.stopReplyRecovery()
            guard !Task.isCancelled else { return }
            // 연결이 바뀌면 이전 서명과 선택을 버리고 재구독 후 헤드부터 확인한다.
            headRequest = UUID()
            resetVaultApproval()
            if eventStream == .live { vault.close(reason: VaultSession.connectionChanged) }
            if ContinuousClock.now - openedAt > .seconds(20) { attempt = 0 }
            switch EventResubscribePolicy.decide(error: failure, attempt: attempt) {
            case .retry(let delay):
                if since == nil { needsReloadOnOpen = true }
                attempt += 1
                pendingLoaded = false
                eventStream = .reconnecting(attempt: attempt)
                try? await Task.sleep(for: .seconds(delay))
            case .resetAndRetry(let delay):
                since = nil
                attempt = 0
                pendingLoaded = false
                eventStream = .reconnecting(attempt: 1)
                needsReloadOnOpen = true  // 지금 읽은 뒤 구독이 열리기 전에 온 일은 이벤트로 오지 않는다
                if case .cursorExpired(reason: .epoch, _)? = failure {
                    subtaskBoard.clear()
                } else if let projectID = selectedProjectID, canUseSubtaskBoard {
                    _ = subtaskBoard.beginRecovery(project: projectID, awaitingReopen: true)
                    await topicsLoader?.captureNextReloadForRecovery()
                }
                await reloadAll(plugin: plugin)
                try? await Task.sleep(for: .seconds(delay))
            case .stop(let reason):
                pendingLoaded = false
                subtaskBoard.clear()
                if eventStream != .live { vault.close(reason: VaultSession.connectionChanged) }
                eventStream = .stopped
                voiceCall.update(context: nil)
                switch reason {
                case .unauthorized: phase = .authRequired(.credentialRejected)
                case .forbidden: phase = .disconnected(failure ?? .unexpected("403"))
                case .pluginNotEnabled: phase = .disconnected(.pluginNotEnabled)
                }
                return
            }
        }
    }

    /// 금융 창을 열기 전에는 금융 공간의 id를 모른다. 그동안은 목록에 없는 프로젝트의 주제를 금융으로 본다.
    private func mayBeFinance(topicID: String) -> Bool {
        let project = takeoff.knownProject[topicID]
        if let finance = financeProject?.id { return project == finance }
        guard let project else { return true }
        return project != headProject?.id && !projects.items.contains { $0.id == project }
    }

    private func refreshUnreadTopics(plugin: PluginClient) async {
        let known = readReporter.unread
        guard let snapshot = try? await plugin.unreadTopics(), !Task.isCancelled,
              pluginClient?.connectionID == plugin.connectionID else { return }
        // 서버 목록에는 금융 공간이 없다(계약 6절). 빠졌다고 읽은 것이 아니므로 이 Mac에서 읽을 때까지 남긴다.
        // 프로젝트를 아는 항목은 서버 목록에 실린 적이 있으므로 금융이 아니다.
        let previous = known.filter { $0.value.projectID != nil || !mayBeFinance(topicID: $0.key) }
        for (id, old) in previous where snapshot[id] == nil && readReporter.unread[id]?.seq == old.seq {
            replyReads.markRead(topicID: id, through: old.seq)
            instagram.markRead(topicID: id)
        }
        readReporter.refresh(snapshot.filter { !deletedTopics.contains($0.key) }, replacing: previous)
    }

    /// 목록과 대기 항목을 서버 기준으로 다시 맞춘다(이벤트를 놓쳤을 수 있을 때). 보이는 내용은 지우지 않는다.
    private func reloadAll(plugin: PluginClient, waitForRecoveryPage: Bool = false) async {
        waitingFlightsStale = true
        topicGroups.refresh()
        await projectsLoader?.reload()
        guard !Task.isCancelled else { return }
        if let loader = topicsLoader, let projectID = selectedProjectID {
            if waitForRecoveryPage {
                for await state in await loader.states() {
                    guard !Task.isCancelled, topicsLoader === loader, selectedProjectID == projectID,
                          pluginClient?.connectionID == plugin.connectionID else { break }
                    guard state.phase == .idle else { continue }
                    guard subtaskBoard.recovery(for: projectID) != nil else { break }
                    await loader.reload()
                    let refreshed = await loader.state
                    await reconcileSubtaskPage(refreshed, loader: loader, projectID: projectID, plugin: plugin)
                    if refreshed.phase == .idle { break }
                }
            } else {
                await loader.reload()
                await reconcileSubtaskPage(await loader.state, loader: loader, projectID: projectID, plugin: plugin)
            }
        }
        guard !Task.isCancelled else { return }
        await reloadSelectedMessages()
        await loadPendingAndSummary(plugin: plugin)
        guard pluginClient?.connectionID == plugin.connectionID else { return }
        readTicketSteps(tickets.watched)
    }

    private func reloadSelectedMessages() async {
        guard let loader = messagesLoader else { return }
        if let epoch = liveDeliveryEpoch, customerPageGeneration == nil, selectedTopic?.isCustomer != false {
            // 이미 진행 중인 조회가 끝난 뒤 새 요청의 세대를 정한다. 끊기기 전에 시작한 응답으로 카드를 열지 않는다.
            for await state in await loader.states() {
                guard !Task.isCancelled, loader === messagesLoader, liveDeliveryEpoch == epoch else { return }
                guard state.phase == .idle else { continue }
                customerPageGeneration = state.generation + 1
                break
            }
        }
        await loader.reload()
    }

    // message.created에는 프로젝트·출처가 없다. 조회 중에도 이벤트 스트림은 계속 소비한다.
    private func receiveCustomerMessage(_ message: Message) {
        let id = message.topicID
        guard InstagramActivity.isCandidate(message), message.seq > (awaitingTopic[id]?.message.seq ?? 0) else { return }
        arrivalOrder += 1
        awaitingTopic[id] = (message, arrivalOrder)
        if let topic = topics.items.first(where: { $0.id == id }) ?? arrivalTopics[id] {
            reconcileArrival(topic)
        } else {
            lookupArrivalTopic(id)
        }
    }

    private func lookupArrivalTopic(_ id: String) {
        guard topicLookups[id] == nil, let plugin = clients?.plugin else { return }
        topicLookups[id] = Task { @MainActor [weak self] in
            for attempt in 0...1 {
                do {
                    let topic = try await plugin.topic(id: id)
                    guard !Task.isCancelled else { return }
                    guard topic.id == id else { break }
                    self?.reconcileArrival(topic)
                    return
                } catch HejoError.notFound(.topic, _) {
                    if !Task.isCancelled { self?.discardArrivalTopic(id) }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if attempt == 0 {
                        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    }
                }
            }
            // 다음 목록 갱신이나 재연결에서도 출처를 확인할 수 있다.
            self?.topicLookups[id] = nil
        }
    }

    private func discardArrivalTopic(_ id: String) {
        topicLookups.removeValue(forKey: id)?.cancel()
        awaitingTopic[id] = nil
        arrivalTopics[id] = nil
    }

    private func reconcileArrival(_ topic: Topic) {
        let id = topic.id
        guard !deletedTopics.contains(id) else { return }
        guard !topic.archived else { discardArrivalTopic(id); return }
        if let previous = arrivalTopics[id], previous != topic {
            arrivalTopics[id] = topic
            if topic.projectID == selectedProjectID, instagram.isUnread(topicID: id),
               !topicFilter.includes(previous), topicFilter.includes(topic) {
                instagramArrivalRevision += 1
            }
        }
        guard let pending = awaitingTopic.removeValue(forKey: id) else { return }
        topicLookups.removeValue(forKey: id)?.cancel()
        guard instagram.observe(topic: topic, message: pending.message, arrival: pending.order) else { return }
        arrivalTopics[id] = topic
        if topic.projectID == selectedProjectID && topicFilter.includes(topic) {
            instagramArrivalRevision += 1
        }
    }

    /// 목록 조회나 재접속으로는 이동하지 않는다. 메시지 목록을 읽는 동안 선택이 바뀌지 않게 첫 await 전에 처리한다.
    private func followContinuation(_ data: TopicUpdatedData) {
        let next = data.topic
        guard let source = next.continuedFrom, !source.isEmpty, source != next.id,
              data.reason == .created, data.previousStatus == nil, !data.takeoff,
              !next.archived, !next.secret, next.origin == nil,
              isHeadSelected, next.projectID == selectedProjectID,
              let current = selectedTopic, current.id == source, current.projectID == next.projectID,
              !current.secret, !current.archived, navigation.screen == .chat,
              let card = visibleTower, card.state.side == .tower, !card.state.blocksInput,
              !card.composingInCard(), !card.typingElsewhere(),
              overlay == nil, !writingNewTopic, topicBulk == nil, !vaultApproval.busy,
              draft.text.isEmpty, draft.attachments.isEmpty, !draft.isBrowsingHistory else { return }
        selectTopic(next.id, known: next)
    }

    private func handle(_ streamed: StreamedEvent) async {
        let event = topicGroups.corrected(streamed.event)
        if let id = event.affectedTopicID, deletedTopics.contains(id) { return }
        if canUseSubtaskBoard, case .topicUpdated(let data) = event, let eventID = streamed.id,
           !deniedSubtaskProjects.contains(data.topic.projectID) {
            subtaskBoard.accept(data.topic, eventID: eventID)
        }
        applyToPending(event)
        // 통화 중인 음성대화 주제의 일은 소리로 전해지므로 이륙·완료 알림과 안 읽음에서 뺀다.
        let quiet = voiceCall.quiets(event)
        voiceCall.handle(event)
        if !quiet { onEvent?(event) }
        observeSecureInputs(event)
        artifacts.handle(event)
        switch event {
        case .topicUpdated(let data):
            let id = data.topic.id
            if pinRequests[id]?.pinned == (data.topic.pinOrder != nil) || data.topic.archived { pinRequests[id]?.received = true }
            if data.topic.projectID == selectedProjectID {
                changedDuringPriorityRead?.insert(id)
                if priorityRows[id] != nil { priorityRows[id] = data.topic.archived ? nil : data.topic }
                topicGroups.apply(data.topic)
            }
            answerSignRequest(data.topic)
            replyReads.noteProject(topicID: data.topic.id, projectID: data.topic.projectID)
            waitingFlights.refresh(waitingEntry(data.topic))
            reconcileArrival(data.topic)
            // 같은 이벤트 id의 재생은 이륙·활주로에 다시 반영하지 않는다.
            if let observed = takeoff.observe(data, eventID: streamed.id, quiet: quiet) {
                if streamed.id != nil { followContinuation(data) }
                runway.topicUpdated(data.topic, takeoff: observed.takeoff != nil)
                if observed.takeoff != nil { advanceTakeoffNotices() }
            }
            // 그 사이 다른 주제를 골랐거나 읽기가 막 끝났어도, 기억한 값이 이보다 옛것으로 남지 않게 한다.
            if topicDuringReload?.id == data.topic.id { topicDuringReload = data.topic }
            if data.topic.projectID == selectedProjectID {
                await topicsLoader?.apply(event, projectID: data.topic.projectID, filter: topicFilter)
            }
            if selectedTopicID == data.topic.id {
                refreshDeliveryQueue(changedTopicID: data.topic.id)
                fallbackTopic = data.topic
                if let loader = topicsLoader {
                    let state = await loader.state
                    switch state.phase {
                    case .loadingInitial, .reloading: topicDuringReload = data.topic
                    // 방금 넣은 값을 그 사이 끝난 읽기가 옛 값으로 바꿨을 수 있다.
                    default: if state.items.contains(where: { $0.id == data.topic.id && $0 != data.topic }) { await loader.replace(data.topic) }
                    }
                }
                refreshCards()
            }
            refreshProject(data.topic.projectID)
            // 보관할 때 뺀 `origin`은 서버만 안다.
            if data.reason == .unarchived, !pending.items.isEmpty, let plugin = pluginClient {
                Task { [weak self] in await self?.loadPending(plugin: plugin) }
            }
        case .agentStatus:
            await projectsLoader?.apply(event)
        case .topicGroupsUpdated(let data): topicGroups.noted(data)
        case .messageCreated(let data):
            let receiptEpoch = liveDeliveryEpoch
            if data.topicID == data.message.topicID {
                noteActivity(data.message, at: data.message.createdAt)
                receiveCustomerMessage(data.message)
            }
            // 내 글은 목록에 붙기 전에 읽음 장부에 적는다(펫 답장·다른 기기의 글은 이 이벤트로만 온다).
            if data.message.authorKind == .user {
                readReceipts.record(messageID: data.message.id, topicID: data.message.topicID, deliveries: data.deliveries)
                receivedOwnMessage(data)
            }
            if data.message.schedule != nil { schedules.resultsChanged() }
            if let topicID = selectedTopicID { await messagesLoader?.apply(event, topicID: topicID) }
            if !data.message.replyPart, data.message.authorKind == .agent, let deliveryID = data.message.deliveryID {
                if let receiptEpoch, liveDeliveryEpoch == receiptEpoch, data.topicID == data.message.topicID,
                   data.message.state == .streaming, let recipient = data.message.authorProfile {
                    readReceipts.advance(deliveryID: deliveryID, to: .running)
                    confirmDeliveryStarted(topicID: data.topicID, deliveryID: deliveryID, recipient: recipient)
                }
                tickets.seed(data.message)
            }
            if !data.deliveries.isEmpty || (data.message.authorKind == .agent && data.message.state == .streaming && !data.message.replyPart) {
                refreshDeliveryQueue(changedTopicID: data.topicID)
            }
        case .messageDelta(let data):
            guard data.topicID == selectedTopicID, let loader = messagesLoader else { break }
            replyBubbles.received(data)
            await loader.apply(event, topicID: data.topicID)
        case .messageActivity(let data):
            tickets.apply(data)
            guard data.topicID == selectedTopicID, let loader = messagesLoader else { break }
            if replyBubbles.needsText(data), selectedTopic?.isCustomer == false,
               // 화면은 여러 이벤트를 모아 그릴 수 있다. 바로 앞 조각까지 반영한 로더에서 읽는다.
               let before = await loader.state.items.first(where: { $0.id == data.messageID }),
               loader === messagesLoader {
                replyBubbles.record(data, before: before)
            }
            await loader.apply(event, topicID: data.topicID)
        case .messageCompleted(let data):
            if data.topicID == selectedTopicID { replyBubbles.completed(data.message) }
            // 첫 공개·분할 스냅숏은 목록만 바꾼다. 멈춤 상태와 진행 중인 전달을 유지한다.
            if data.message.state == .streaming || data.message.replyPart {
                if let topicID = selectedTopicID { await messagesLoader?.apply(event, topicID: topicID) }
                return
            }
            tickets.seed(data.message)
            // 카드 없이 바로 바꾼 서버 설정은 이 이벤트로만 알 수 있다.
            reloadAfterSettings(data.message.settingChanges ?? [])
            if data.topicID == data.message.topicID {
                noteActivity(data.message, at: data.message.completedAt ?? data.message.createdAt)
                // 프로젝트를 모르면 nil로 넘겨 안 읽음은 주제 기준으로만 남긴다(틀린 프로젝트에 표시하지 않는다).
                let project = takeoff.knownProject[data.topicID]
                    ?? topics.items.first { $0.id == data.topicID }?.projectID
                    ?? arrivalTopics[data.topicID]?.projectID
                    ?? pending.projectID(forTopic: data.topicID)
                replyReads.observe(data.message, projectID: project, quiet: quiet)
                if quiet, data.message.authorKind == .agent, data.message.state == .completed {
                    readReporter.heard(topicID: data.topicID, seq: data.message.seq)
                }
            }
            if let topicID = selectedTopicID { await messagesLoader?.apply(event, topicID: topicID) }
            if data.topicID == selectedTopicID {
                if let profile = data.message.authorProfile { stopRequested.remove(profile) }
                settingsChangedWhileRunning = false
            }
            readReceipts.update(data.delivery, topicID: data.topicID)
            updateDelivery(topicID: data.topicID, data.delivery)
            refreshDeliveryQueue(changedTopicID: data.topicID)
            // 무빙워크 사람 수: 고른 프로젝트의 전달이 끝났으면 오늘 토큰 값을 다시 읽게 한다(읽는 시점·모으기는 저장소가 정한다).
            let completedProject = takeoff.knownProject[data.topicID] ?? topics.items.first { $0.id == data.topicID }?.projectID
            if let projectID = completedProject, projectID == selectedProjectID {
                beltUsage.deliveryFinished(projectID: projectID)
            }
            // 금융 주제의 턴이 끝났다: 직원이 장부를 바꿨을 수 있으니 금융 창이 자료를 다시 읽게 한다(AC-3.5).
            if let financeID = financeProject?.id,
               (completedProject ?? (data.topicID == selectedTopicID ? selectedProjectID : nil)) == financeID {
                financeWindow?.turnCompleted()
            }
            if let usage = data.context, data.topicID == selectedTopicID, composer.profile == data.message.authorProfile {
                var context = composer.context ?? AgentContext(topicID: data.topicID, profile: data.message.authorProfile ?? "")
                context.used = usage.used
                context.limit = usage.limit
                context.percent = nil
                composer.context = context
            }
        default:
            break
        }
    }

    /// 프로젝트 요약 상태에는 이벤트가 없으므로(계약 8절) `topic.updated` 뒤에 그 프로젝트를 다시 읽는다.
    private func refreshProject(_ id: String) {
        guard let plugin = clients?.plugin, let loader = projectsLoader else { return }
        guard !refreshingProjects.contains(id) else { refreshAgain.insert(id); return }
        refreshingProjects.insert(id)
        Task { [weak self] in
            var again = true
            while again {
                do {
                    let project = try await plugin.project(id: id)
                    await loader.replace(project)
                    // 내장 금융 공간은 목록에 없으므로 따로 든 값을 바꾼다(구성원 상태 표시).
                    guard self?.pluginClient?.connectionID == plugin.connectionID else { return }
                    if self?.financeProject?.id == id { self?.financeProject = project }
                    if self?.headProject?.id == id { self?.headProject = project }
                } catch {
                    guard self?.pluginClient?.connectionID == plugin.connectionID else { return }
                    await MainActor.run { self?.notice = "프로젝트 상태를 새로 읽지 못했어요: \(self?.describe(error) ?? "")" }
                }
                again = await MainActor.run {
                    guard let self else { return false }
                    let flag = self.refreshAgain.remove(id) != nil
                    if !flag { self.refreshingProjects.remove(id) }
                    return flag
                }
            }
        }
    }

    // MARK: 고객 채널(10단계)

    /// 고객 카드 접기·펼치기(요청 없음). 길지 않은 카드는 화면이 버튼을 보이지 않는다.
    func toggleCardExpansion(messageID: String) {
        if expandedCards.contains(messageID) { expandedCards.remove(messageID) } else { expandedCards.insert(messageID) }
    }

    private var pressableCustomerCard: (key: CustomerCardKey, labels: [String])? {
        guard eventStream == .live, let generation = customerPageGeneration, messages.generation >= generation,
              messages.failure?.direction != .initial, let topic = selectedTopic, !topic.archived,
              !outgoing.isSending(topicID: topic.id),
              let active = CustomerCardRules.activeButtons(in: messages.items, hasMoreBelow: messages.hasMoreBelow)
        else { return nil }
        let key = CustomerCardKey(topicID: topic.id, messageID: active.messageID)
        guard customerCardSends[key] == nil else { return nil }
        return (key, active.labels)
    }

    var canPressCardButton: Bool { pressableCustomerCard != nil }

    /// 마지막 고객 카드의 정확한 단추 문구와 원본 카드 번호를 대기 모드로 보낸다.
    @discardableResult
    func sendCardButton(messageID: String, label: String) async -> Bool {
        guard let (key, labels) = pressableCustomerCard, key.messageID == messageID, labels.contains(label)
        else { return false }
        notice = nil
        var tracker = cardButtonTrackers[key] ?? SubmissionTracker()
        let clientID = tracker.id(for: label, make: makeClientMessageID)
        cardButtonTrackers[key] = tracker
        let generation = avatars.generation
        let deliveryEpoch = liveDeliveryEpoch
        customerCardSends[key] = .sending
        defer {
            if generation == avatars.generation, customerCardSends[key] == .sending { customerCardSends[key] = nil }
        }
        guard let result = await post(
            text: label, to: nil, topicID: key.topicID, mode: .queue, attachments: nil, clientMessageID: clientID,
            financeContext: nil, customerCardID: key.messageID)
        else { return false }
        if generation == avatars.generation {
            customerCardSends[key] = .sent
            cardButtonTrackers[key] = nil
        }
        storeDeliveries(result.deliveries, mode: .queue, topicID: key.topicID, receiptEpoch: deliveryEpoch)
        return true
    }

    /// 프로젝트의 고객 채널을 켠다(통째로 바꿈, 멱등). 성공하면 응답의 프로젝트로 목록을 갱신한다.
    /// 직원·출처가 비면 요청 없이 안내하고, 409·422·400은 `CustomerChannelText.errorText`의 문구를 `notice`에 남긴다.
    func connectCustomerChannel(projectID: String, profile: String?, sources: [String]) async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        let form = CustomerChannelForm(profile: profile, sources: Set(sources))
        if let problem = form.validationText {
            notice = problem
            return false
        }
        notice = nil
        do {
            let project = try await plugin.connectCustomerChannel(
                projectID: projectID, profile: form.profile ?? "", sources: form.orderedSources)
            await projectsLoader?.replace(project)
            return true
        } catch {
            notice = CustomerChannelText.errorText(error)
            return false
        }
    }

    /// 프로젝트의 고객 채널을 끈다(멱등). 이미 만든 고객 주제·대화는 그대로 남는다.
    func disconnectCustomerChannel(projectID: String) async -> Bool {
        guard let plugin = clients?.plugin else { return false }
        notice = nil
        do {
            let project = try await plugin.disconnectCustomerChannel(projectID: projectID)
            await projectsLoader?.replace(project)
            return true
        } catch {
            notice = CustomerChannelText.errorText(error)
            return false
        }
    }

    // MARK: 오류 문구

    private func hejoError(_ error: Error) -> HejoError {
        (error as? HejoError) ?? .unexpected(String(describing: type(of: error)))
    }

    private func describe(_ error: Error) -> String {
        TerminalErrorText.text(hejoError(error))
    }
}

/// 펫이 연결 클라이언트를 얻는 접점(`TerminalModelPetActions`).
extension TerminalModel: PetPluginSource {}

extension TerminalModel: TopicDeletionObserver {
    private func deletionCandidate(_ id: String) -> Topic? {
        guard case .connected = phase, !changingAddress, !deletedTopics.contains(id),
              let topic = listedTopics.first(where: { $0.id == id }) ?? priorityRows[id] ?? topicGroups.rows[id] ?? (selectedTopicID == id ? selectedTopic : nil),
              topic.projectID == selectedProjectID else { return nil }
        return topic
    }

    func deletionTarget(for topic: Topic) -> TopicDeletionTarget? {
        guard deletionCandidate(topic.id) == topic, let connectionID = pluginClient?.connectionID,
              !TopicDeletionNotice(connectionID: connectionID, topicID: topic.id, jobID: nil).isDeleting else { return nil }
        let generation = avatars.generation
        let address = currentAddress
        var confirming = false
        return TopicDeletionTarget(
            id: topic.id, title: topic.title, detail: topic.flightCode, secret: topic.secret,
            note: { [weak self] in await self?.keptArtifactsText(topicIDs: [topic.id]) }
        ) { [weak self] in
            guard !confirming else { return }
            confirming = true
            Task { @MainActor [weak self] in
                defer { confirming = false }
                guard let self else { return }
                guard self.avatars.generation == generation, self.pluginClient?.connectionID == connectionID,
                      self.currentAddress == address, self.deletionCandidate(topic.id) == topic else {
                    self.notice = "연결이나 주제가 바뀌었어요. 삭제할 주제를 다시 확인하세요."
                    return
                }
                await self.perform(.deleteTopic(id: topic.id))
            }
        }
    }

    static let topicBusyDeletionNotice = "진행 중이거나 응답을 기다리는 주제는 삭제할 수 없어요."

    func deleteTopic(id: String) async -> Bool {
        guard let plugin = pluginClient, let topic = deletionCandidate(id) else { return false }
        let request = TopicDeletionNotice(connectionID: plugin.connectionID, topicID: id, jobID: nil)
        guard request.begin() else { return false }
        let generation = avatars.generation
        defer { request.finish() }
        notice = nil
        do {
            _ = try await plugin.deleteTopic(id: id)
        } catch {
            guard avatars.generation == generation else { return false }
            let failure = hejoError(error)
            switch failure {
            case .conflict(.topicBusy, _):
                notice = Self.topicBusyDeletionNotice
                return false
            case .http(status: 405, _), .http(status: 404, _):
                notice = "이 서버에서는 주제 삭제를 지원하지 않아요. 서버의 HEJO 플러그인을 확인하세요."
                return false
            case .connectionFailed, .decoding, .unexpected, .notFound(.topic, _), .internalError, .http(status: 500..., _):
                // DELETE는 재전송하지 않는다. 목록에 보이지 않는 것만으로 삭제로 판단할 수 없다.
                do {
                    _ = try await plugin.topic(id: id)
                    if avatars.generation == generation { notice = "삭제되지 않았어요. \(describe(failure))" }
                    return false
                } catch HejoError.notFound(.topic, _) {
                    if avatars.generation == generation { notice = "주제가 이미 삭제되어 목록을 갱신했어요." }
                } catch {
                    if avatars.generation == generation {
                        notice = "삭제 결과를 확인하지 못했어요. 연결을 확인하고 다시 불러오세요."
                    }
                    return false
                }
            default:
                notice = describe(failure)
                return false
            }
        }
        recordDeletion(id, projectID: topic.projectID, connectionID: plugin.connectionID)
        return true
    }

    private func checkMissingTopic(_ topic: Topic, plugin: PluginClient) {
        Task { [weak self] in
            do {
                let current = try await plugin.topic(id: topic.id)
                guard let self, self.pluginClient?.connectionID == plugin.connectionID,
                      current.id == topic.id, self.selectedTopicID == topic.id else { return }
                self.fallbackTopic = current
            } catch HejoError.notFound(.topic, _) {
                self?.recordDeletion(topic.id, projectID: topic.projectID, connectionID: plugin.connectionID)
            } catch {
                // 조회 실패만으로 선택이나 작성 중인 글을 없애지 않는다.
                guard let self, self.pluginClient?.connectionID == plugin.connectionID,
                      self.selectedTopicID == topic.id, self.selectedTopic == nil else { return }
                self.fallbackTopic = topic
            }
        }
    }

    private func recordDeletion(_ id: String, projectID: String?, connectionID: UUID) {
        TopicDeletionNotice(connectionID: connectionID, topicID: id, jobID: nil).post(from: self)
        if pluginClient?.connectionID == connectionID {
            applyTopicDeletion(id, projectID: projectID)
        }
    }

    func topicWasDeleted(_ notice: TopicDeletionNotice) {
        guard notice.connectionID == pluginClient?.connectionID, let id = notice.topicID else { return }
        applyTopicDeletion(id, projectID: nil)
    }

    /// 지운 주제의 대기를 뺀다. 원래 주제만 지워졌으면 대기는 남고 직원 주제로 답한다.
    private func withoutDeletedTopics(_ board: PendingBoard) -> PendingBoard {
        guard !deletedTopics.isEmpty else { return board }
        var left = PendingBoard(items: board.items.filter { !deletedTopics.contains($0.topicID) },
                                truncated: board.truncated,
                                cardTopics: board.cardTopics.filter { !deletedTopics.contains($0.topicID) })
        left.dropOrigins(deletedTopics)
        return left
    }

    private func applyTopicDeletion(_ id: String, projectID: String?) {
        guard let plugin = pluginClient, deletedTopics.insert(id).inserted else { return }
        subtaskBoard.forgetTopic(id)
        Task { await artifacts.refresh() }
        browserHistory.remove(topicID: id)
        readReceipts.forget(topicID: id)
        let topic = displayedTopics.first { $0.id == id } ?? arrivalTopics[id] ?? (selectedTopicID == id ? selectedTopic : nil)
        let project = projectID ?? topic?.projectID ?? takeoff.knownProject[id] ?? pending.projectID(forTopic: id)
        forgetHeadTopic(id)
        if presentation.returnSelection?.topicID == id { presentation.returnSelection?.topicID = nil }
        if generalReturn.topicID == id { generalReturn.topicID = nil }
        if overlay == .renameTopic(id) { overlay = nil }
        if conversationCopyStatus?.topicID == id { conversationCopyStatus = nil }
        if takeoff.currentNotice?.topicID == id {
            takeoffNoticeTask?.cancel()
            takeoffNoticeTask = nil
        }
        takeoff.remove(topicID: id)
        advanceTakeoffNotices()
        runway.topicDeleted(id)
        discardArrivalTopic(id)
        instagram.remove(topicID: id)
        replyReads.remove(topicID: id)
        messageTimes[id] = nil
        readReporter.remove(topicID: id)
        priorityRows[id] = nil
        topicGroups.remove(id)
        waitingFlights.forget(id)
        pending = withoutDeletedTopics(pending)
        readingPositions.remove(topicID: id)
        devRooms.drop(topicID: id)
        attachmentPhotos.remove(topicID: id)
        drafts[id] = nil
        draftHeads[id] = nil
        dropSends(topicID: id)
        cardButtonTrackers = cardButtonTrackers.filter { $0.key.topicID != id }
        customerCardSends = customerCardSends.filter { $0.key.topicID != id }
        topics.items.removeAll { $0.id == id }
        if let topic, topic.projectID == selectedProjectID { topics.counts?.subtract(topic) }
        if selectedTopicID == id {
            if isFinanceSelected { financeFocus = nil }
            expandedCards.subtract(messages.items.map(\.id))
            expandedActivities.subtract(messages.items.map(\.id))
            undoRequested.subtract(messages.items.map(\.id))
            retriedDeliveries.subtract(messages.items.compactMap(\.deliveryID))
            stopRequested = []
            settingsChangedWhileRunning = false
            clearTopicSelection()
            selectFirstVisibleTopicIfNeeded()
        } else if let selectedTopic {
            // 다른 쪽을 보고 있었다면 새 첫 페이지에 없어도 머리와 입력창을 유지한다.
            fallbackTopic = selectedTopic
        }
        if let project {
            refreshProject(project)
        } else if let projectsLoader {
            Task { await projectsLoader.reload() }
        }
        let loader = topicsLoader
        let refreshList = project == nil || project == selectedProjectID
        if let loader, refreshList {
            // 여러 쪽을 이미 읽었다면 첫 쪽으로 돌아가 검색 결과와 스크롤 위치를 잃지 않는다.
            let retainPages = !topics.items.isEmpty && (topics.hasMoreAbove || topics.hasMoreBelow
                || topics.items.count >= ContractConstants.topicsLimitDefault)
            Task {
                await loader.remove(id: id) { counts, removed in counts.subtract(removed) }
                if !retainPages { await loader.reload() }
            }
        }
        Task { [weak self] in await self?.loadPendingAndSummary(plugin: plugin) }
    }
}

private extension TopicCounts {
    mutating func subtract(_ topic: Topic) {
        guard !topic.archived else { return }
        // 서버의 개수와 같은 규칙으로 뺀다(반영 전인 짝이 있으면 ACTIVE에 세어져 있다).
        if TopicFilter.active.includes(topic) { active = max(0, active - 1) }
        else { done = max(0, done - 1) }
        all = active + done
    }
}

private extension PendingBoard {
    /// 원래 주제가 `topicIDs`에 있는 대기에서 `origin`을 뺀다. 답할 주제가 그 대기의 직원 주제가 된다.
    mutating func dropOrigins(_ topicIDs: Set<String>) {
        guard items.contains(where: { $0.origin.map { topicIDs.contains($0.topicID) } ?? false }) else { return }
        let kept = items.map { item -> Pending in
            guard let origin = item.origin, topicIDs.contains(origin.topicID) else { return item }
            switch item {
            case .approval(var approval): approval.origin = nil; return .approval(approval)
            case .question(var question): question.origin = nil; return .question(question)
            }
        }
        self = PendingBoard(items: kept, truncated: truncated, cardTopics: cardTopics)
    }
}

private extension HejoEvent {
    var affectedTopicID: String? {
        switch self {
        case .messageCreated(let data): data.topicID
        case .messageCompleted(let data): data.topicID
        case .messageDelta(let data): data.topicID
        case .messageActivity(let data): data.topicID
        case .topicUpdated(let data): data.topic.id
        case .approvalRequested(let data): data.pending.topicID
        case .questionRequested(let data): data.pending.topicID
        case .approvalResolved(let data): data.topicID
        case .questionResolved(let data): data.topicID
        case .agentStatus(let data): data.topicID
        case .topicGroupsUpdated, .unknown: nil
        }
    }
}

// 채팅 파일은 전송 경로를 고를 때까지 URL과 판본만 메모리에 둔다.
@MainActor @Observable
final class RecallChatSession {
    let file: RecallChatImport
    let start: Bool
    let topicID: String?
    let owner: Head
    var phase: RecallChatPhase
    var revision: Int?
    var reviewedText: String?
    var mayRegister = false

    init(file: RecallChatImport, start: Bool, topicID: String?, owner: Head) {
        self.file = file
        self.start = start
        self.topicID = topicID
        self.owner = owner
        phase = .pending(file.url.lastPathComponent)
    }

    func edited() {
        guard phase != .busy else { return }
        if case .result = phase { return }
        if case .failure = phase { return }
        phase = .pending(file.url.lastPathComponent)
        revision = nil
        mayRegister = false
    }
}

extension TerminalModel {
    private var headChatSpace: Bool {
        isHeadSelected || selectedProject?.kind == .head || (selectedProjectID != nil && head?.projectID == selectedProjectID)
    }

    private func holdRecall(_ files: [PendingFile], start: Bool) -> Bool {
        if case .result = recallChat?.phase { cancelRecallChat() }
        if case .failure = recallChat?.phase { cancelRecallChat() }
        guard headChatSpace, files.contains(where: {
            ["json", "zip"].contains(($0.name as NSString).pathExtension.lowercased())
                || ["application/json", "application/zip"].contains($0.mime.lowercased())
        }) else { return recallChat != nil }
        guard files.count == 1, let url = files.first?.sourceURL,
              ["json", "zip"].contains(url.pathExtension.lowercased()) else {
            recallWarning(start)
            return true
        }
        return holdRecall([url], start: start)
    }

    private func recallWarning(_ start: Bool) {
        let message = "다른 첨부를 지우고 원본 JSON 또는 ZIP 하나만 선택하세요. 최대 32 MiB입니다."
        if start { topicStart?.notice = message } else { notice = message }
    }

    private func holdRecall(_ urls: [URL], start: Bool) -> Bool {
        if let session = recallChat {
            switch session.phase {
            case .result, .failure: cancelRecallChat()
            default: recallWarning(start); return true
            }
        }
        guard headChatSpace, urls.contains(where: { ["json", "zip"].contains($0.pathExtension.lowercased()) })
        else { return false }
        guard let head, head.isAssigned, isHeadSelected, head.projectID == selectedProjectID,
              start ? topicStart?.attachments.isEmpty == true : selectedTopic?.archived == false && draft.attachments.isEmpty,
              urls.count == 1, let file = try? RecallChatImport(url: urls[0]) else {
            recallWarning(start)
            return true
        }
        notice = nil
        topicStart?.notice = nil
        recallChat = RecallChatSession(file: file, start: start, topicID: selectedTopicID, owner: head)
        return true
    }

    func cancelRecallChat() { recallChat = nil }

    private func editRecallChat() {
        if case .result = recallChat?.phase { cancelRecallChat() }
        else { recallChat?.edited() }
    }

    private func input(_ session: RecallChatSession) -> String {
        session.start ? (topicStart?.text ?? "") : draft.text
    }

    private func valid(_ session: RecallChatSession) -> Bool {
        let recipient = session.start ? topicStartRecipient : composerRecipient
        guard recallChat === session, isHeadSelected, head?.profile == session.owner.profile,
              head?.revision == session.owner.revision, selectedProjectID == session.owner.projectID,
              recipient.primaryProfile == session.owner.profile,
              recipient.explicitRecipients.map({ $0 == [session.owner.profile] }) ?? true,
              session.start == (topicStart != nil) else { return false }
        if session.start {
            return topicStart?.isEditable == true && topicStart?.attachments.isEmpty == true && topicStart?.secret == false
        }
        return session.topicID == selectedTopicID && selectedTopic?.archived == false
            && selectedTopic?.projectID == selectedProjectID && draft.attachments.isEmpty
    }

    private func recentRecallTurns(_ session: RecallChatSession) -> [String] {
        session.start ? [] : TopicDraft.history(from: chatRows.map(\.message).filter { $0.topicID == session.topicID })
    }

    private func routeRecallChat(_ session: RecallChatSession) async {
        guard session.phase != .busy else { return }
        if case .result = session.phase { cancelRecallChat(); return }
        if case .failure = session.phase { return }
        let text = input(session)
        session.phase = .busy
        let intent = await RecallChatIntent.interpret(text, recent: recentRecallTurns(session), infer: recallIntentInference)
        guard valid(session), !Task.isCancelled, input(session) == text else {
            session.phase = .pending(session.file.url.lastPathComponent)
            return
        }
        session.phase = .clarify
        switch intent {
        case .remember: await reviewRecallChat(session)
        case .analyze: session.phase = .analyze
        case .clarify: session.phase = .clarify
        case .reject: session.phase = .failure("저장 요청이 명확하지 않아 파일을 올리지 않았어요.")
        }
    }

    private func recallCall(_ session: RecallChatSession) -> RecallCall {
        { [weak self] request in
            guard let self, self.valid(session), let plugin = self.pluginClient,
                  self.input(session) == session.reviewedText else { throw CancellationError() }
            let owner = try await plugin.head()
            try Task.checkCancellation()
            guard self.valid(session), self.input(session) == session.reviewedText,
                  owner.profile == session.owner.profile, owner.revision == session.owner.revision,
                  owner.projectID == session.owner.projectID else { throw CancellationError() }
            let response = try await plugin.recall(request)
            guard self.valid(session), self.input(session) == session.reviewedText else { throw CancellationError() }
            return response
        }
    }

    func reviewRecallChat(_ session: RecallChatSession, register: Bool = false, allowModel: Bool = false) async {
        guard valid(session), !register ? session.phase.uploadWarning != nil : session.mayRegister else { return }
        let intent = RecallChatIntent.classify(input(session), recent: recentRecallTurns(session))
        guard intent != .reject, intent != .analyze else {
            session.phase = .failure("기억에 저장하지 않았어요.")
            return
        }
        session.reviewedText = input(session)
        session.phase = .busy
        session.mayRegister = false
        do {
            let call = recallCall(session)
            let state: RecallResponse
            if register, let revision = session.revision {
                state = try await call(RecallRequest(op: "configure", revision: revision, source: "claude-app",
                    kind: "claude_app", device: "hejo-chat", consent: true, model: allowModel, backup: false))
            } else {
                state = try await call(RecallRequest(op: "status"))
            }
            guard state.storage == "ready" else {
                session.phase = .failure("서버의 기억 저장용 SSD를 먼저 연결하세요.")
                return
            }
            let sources = state.sources.filter { $0.kind == "claude_app" && ["waiting","ready","pending"].contains($0.state) }
            session.revision = state.revision
            session.mayRegister = !register && !state.sources.contains { $0.kind == "claude_app" || $0.id == "claude-app" }
            session.phase = .review(sources)
        } catch {
            session.phase = .failure("기억 설정과 연결 상태를 확인한 뒤 다시 첨부하세요.")
        }
    }

    func approveRecallChat(_ session: RecallChatSession, source: RecallSource) async {
        guard valid(session), case .review(let sources) = session.phase, sources.contains(source),
              let revision = session.revision, session.reviewedText == input(session) else { return }
        session.phase = .busy
        do {
            let state = try await session.file.submit(source: source, revision: revision,
                                                        confirmed: true, call: recallCall(session))
            guard valid(session) else { throw CancellationError() }
            let updated = try state.importedSource(matching: source)
            if session.start { topicStart?.edit("") }
            else if let id = session.topicID { mutateDraft(id) { $0.edit("", history: []) } }
            session.phase = .result(updated, summary: state.importSummary)
        } catch {
            session.phase = .failure(RecallImportNotice.failure)
        }
    }

    func useOrdinaryAttachment(_ session: RecallChatSession) async {
        guard valid(session), session.phase.uploadWarning != nil else { return }
        session.phase = .busy
        do {
            try session.file.verifyVersion()
            let url = session.file.url
            let file = try await Task.detached { try AttachmentRules.read(url: url).get() }.value
            try session.file.verifyVersion()
            guard valid(session) else { throw CancellationError() }
            cancelRecallChat()
            if session.start { topicStart?.add([file], makeID: { UUID().uuidString }) }
            else { await uploadOrdinary([file]) }
        } catch {
            session.phase = .failure("일반 첨부는 최대 \(AttachmentRules.limitText)입니다. 파일 상태를 확인하세요.")
        }
    }
}

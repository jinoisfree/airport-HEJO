// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import Observation
import HejoCore

/// 입력창 메뉴(모델·추론·허용·컨텍스트)가 보여 주는 (주제, 직원) 설정 상태.
struct ComposerState: Equatable {
    /// 설정을 읽어 온 직원. 받는 직원이 바뀌면 다시 읽는다.
    var profile: String?
    var settings: AgentSettings?
    var models: ModelList?
    var context: AgentContext?
    /// 설정·모델·컨텍스트를 읽지 못했을 때의 안내(값은 이전 것을 그대로 둔다).
    var failure: String?
}

/// 화면 전체에 겹쳐 뜨는 입력 카드.
enum TerminalOverlay: Equatable {
    case newProject
    case newTopic
    case hire
}

/// 터미널 주 화면의 상태 모델. HejoCore의 연결·페이지 로더·`PendingBoard`·이벤트 스트림을 소비한다.
/// 순수 판단(편명 글자판, 받는 직원, 이륙 중복, 재구독)은 `Logic/`의 값 타입이 맡고 이 모델은 그것들을 이어 붙인다.
@MainActor
@Observable
final class TerminalModel {
    // MARK: 화면이 읽는 상태

    private(set) var phase: TerminalConnectionPhase = .connecting
    private(set) var authProviders: [AuthProvider] = []
    private(set) var eventStream: EventStreamStatus = .idle
    private(set) var projects = ListState<Project>()
    private(set) var topics = ListState<Topic>()
    private(set) var messages = ListState<Message>()
    private(set) var pending = PendingBoard()
    private(set) var selectedProjectID: String?
    private(set) var selectedTopicID: String?
    private(set) var topicFilter: TopicFilter = .all
    private(set) var takeoff = TakeoffTracker()
    private(set) var composer = ComposerState()
    /// 작업(전송·응답·생성) 실패 안내. 다음 작업을 시작하면 지운다.
    private(set) var notice: String?
    var overlay: TerminalOverlay?
    /// 목록에 없는 주제로 바로 이동했을 때(내 답 필요) 읽어 온 주제.
    private(set) var fallbackTopic: Topic?

    // MARK: 내부 상태

    @ObservationIgnored private let dependencies: TerminalDependencies
    @ObservationIgnored private var clients: HejoClients?
    @ObservationIgnored private var projectsLoader: PageLoader<Project>?
    @ObservationIgnored private var topicsLoader: PageLoader<Topic>?
    @ObservationIgnored private var messagesLoader: PageLoader<Message>?
    @ObservationIgnored private var observers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var composerTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var topicsGeneration = -1
    @ObservationIgnored private var refreshingProjects: Set<String> = []
    @ObservationIgnored private var refreshAgain: Set<String> = []
    @ObservationIgnored private var composerKey: String?

    init(dependencies: TerminalDependencies) {
        self.dependencies = dependencies
    }

    // MARK: 계산된 값

    var selectedProject: Project? { projects.items.first { $0.id == selectedProjectID } }

    var selectedTopic: Topic? {
        guard let id = selectedTopicID else { return nil }
        return topics.items.first { $0.id == id } ?? (fallbackTopic?.id == id ? fallbackTopic : nil)
    }

    var connectionText: ConnectionStatusText { ConnectionStatusText.make(phase: phase, stream: eventStream) }

    /// 위쪽 막대 '내 답 필요 N'.
    var attentionCount: Int { pending.needsAnswerCount }

    /// 지금 주제의 대기 항목(허락·질문).
    var pendingForSelectedTopic: [Pending] {
        guard let id = selectedTopicID else { return [] }
        return pending.items(forTopic: id)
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
            apply(try await dependencies.login(provider, username, password))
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

    /// 서버 주소를 바꾸고 그 주소로 다시 연결한다. 규칙에 맞지 않으면 연결하지 않고 이유를 돌려준다(성공은 `nil`).
    func changeAddress(_ address: String) async -> String? {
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
        stopSession()
        started = false
    }

    private func connectAndLoad() async {
        phase = .connecting
        apply(await dependencies.connect())
    }

    private func apply(_ result: ConnectionResult) {
        phase = TerminalConnectionPhase(result.state)
        if case .authRequired(let requirement) = result.state { authProviders = requirement.providers } else { authProviders = [] }
        guard case .connected = result.state, let clients = result.clients else {
            stopSession()
            return
        }
        beginSession(clients)
    }

    // MARK: 세션(연결된 동안)

    private func beginSession(_ clients: HejoClients) {
        stopSession()
        self.clients = clients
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
    }

    private func stopSession() {
        eventTask?.cancel()
        eventTask = nil
        composerTask?.cancel()
        for task in observers.values { task.cancel() }
        observers.removeAll()
        clients = nil
        projectsLoader = nil
        topicsLoader = nil
        messagesLoader = nil
        eventStream = .idle
        projects = ListState()
        topics = ListState()
        messages = ListState()
        pending = PendingBoard()
        selectedProjectID = nil
        selectedTopicID = nil
        fallbackTopic = nil
        composer = ComposerState()
        composerKey = nil
        topicsGeneration = -1
        takeoff = TakeoffTracker()
    }

    /// 대기 목록('내 답 필요')과 오늘 이륙 수를 새로 읽는다. 실패하면 안내를 띄우고 이전 값을 지키지 않고 그대로 둔다.
    private func loadPendingAndSummary(plugin: PluginClient) async {
        do {
            pending = PendingBoard(list: try await plugin.pending())
        } catch {
            notice = "대기 중인 허락·질문을 읽지 못했어요: \(describe(error))"
        }
        do {
            let summary = try await plugin.summary(utcOffsetMinutes: TimeZone.current.secondsFromGMT() / 60)
            takeoff.setSummary(departedToday: summary.departedToday)
        } catch {
            notice = "오늘 이륙 수를 읽지 못했어요: \(describe(error))"
        }
    }

    // MARK: 목록 반영

    private func projectsChanged(_ snapshot: PageLoaderState<Project>) {
        let state = ListState(snapshot)
        projects = state
        if selectedProjectID == nil, let first = state.items.first {
            selectProject(first.id)
        }
    }

    private func topicsChanged(_ snapshot: PageLoaderState<Topic>) {
        let state = ListState(snapshot)
        topics = state
        if state.generation != topicsGeneration {
            topicsGeneration = state.generation
            takeoff.record(snapshot: state.items)
        }
        if selectedTopicID == nil, let first = state.items.first {
            selectTopic(first.id)
        }
    }

    // MARK: 선택

    /// 프로젝트를 고른다. `topicID`가 있으면 그 주제를 열고, 없으면 주제 목록이 불러와진 뒤 가장 최신 주제를 연다.
    func selectProject(_ id: String, topic topicID: String? = nil) {
        guard let clients else { return }
        if selectedProjectID == id, topicID == nil || topicID == selectedTopicID { return }
        let projectChanged = selectedProjectID != id
        selectedProjectID = id
        if projectChanged {
            topicsGeneration = -1
            topics = ListState()
            observers["topics"]?.cancel()
            let loader = PageLoader.topics(client: clients.plugin, projectID: id, filter: topicFilter)
            topicsLoader = loader
            observers["topics"] = Task { @MainActor [weak self] in
                for await state in await loader.states() {
                    if Task.isCancelled { break }
                    self?.topicsChanged(state)
                }
            }
            Task { await loader.loadInitial() }
            clearTopicSelection()
        }
        if let topicID { selectTopic(topicID) }
    }

    func selectTopic(_ id: String) {
        guard let clients, selectedTopicID != id else { return }
        selectedTopicID = id
        messages = ListState()
        observers["messages"]?.cancel()
        let loader = PageLoader.messages(client: clients.plugin, topicID: id)
        messagesLoader = loader
        observers["messages"] = Task { @MainActor [weak self] in
            for await state in await loader.states() {
                if Task.isCancelled { break }
                self?.messages = ListState(state)
            }
        }
        Task { await loader.loadInitial() }
        fallbackTopic = nil
        if !topics.items.contains(where: { $0.id == id }) {
            Task { [weak self] in
                guard let topic = try? await clients.plugin.topic(id: id) else { return }
                await MainActor.run { if self?.selectedTopicID == id { self?.fallbackTopic = topic } }
            }
        }
        composerKey = nil
    }

    private func clearTopicSelection() {
        selectedTopicID = nil
        observers["messages"]?.cancel()
        messagesLoader = nil
        messages = ListState()
        fallbackTopic = nil
        composer = ComposerState()
        composerKey = nil
    }

    func setFilter(_ filter: TopicFilter) {
        guard filter != topicFilter, let clients, let projectID = selectedProjectID else { return }
        topicFilter = filter
        topicsGeneration = -1
        topics = ListState()
        observers["topics"]?.cancel()
        let loader = PageLoader.topics(client: clients.plugin, projectID: projectID, filter: filter)
        topicsLoader = loader
        observers["topics"] = Task { @MainActor [weak self] in
            for await state in await loader.states() {
                if Task.isCancelled { break }
                self?.topicsChanged(state)
            }
        }
        Task { await loader.loadInitial() }
    }

    /// 위쪽 막대 '내 답 필요 N': HOLDING·PAGING 주제로 차례로 이동한다(끝에서 처음으로).
    func jumpToNextAttention() {
        let targets = AttentionNavigator.targets(from: pending)
        guard let target = AttentionNavigator.next(after: selectedTopicID, in: targets) else { return }
        selectProject(target.projectID, topic: target.topicID)
    }

    // MARK: 스크롤(점진 로딩)

    func projectRowAppeared(_ id: String) {
        guard let loader = projectsLoader else { return }
        Task { await loader.itemAppeared(id) }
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
    func retryTopics() { if let loader = topicsLoader { Task { await loader.retry() } } }
    func retryMessages() { if let loader = messagesLoader { Task { await loader.retry() } } }

    // MARK: 이륙

    /// 활주로 뷰가 이륙 한 번을 끝까지 보여 줬다(또는 동작 줄이기로 건너뛰었다).
    func takeoffFinished(id: Int) {
        takeoff.finish(id: id)
    }

    // MARK: 전송·응답

    /// 메시지를 보낸다. 성공하면 `true`. 실패하면 `notice`에 이유가 남고 입력은 그대로 둔다.
    func send(text: String, to recipients: [String]?) async -> Bool {
        guard let clients, let topicID = selectedTopicID else { return false }
        notice = nil
        do {
            let result = try await clients.plugin.sendMessage(topicID: topicID, text: text, to: recipients)
            if selectedTopicID == topicID { await messagesLoader?.insertAtEnd(result.message) }
            return true
        } catch HejoError.noRecipient {
            notice = "받을 직원이 없어요. @직원으로 지정하거나 프로젝트 담당을 정해 주세요."
        } catch HejoError.notAMember(let profiles, _) {
            notice = "프로젝트 멤버가 아니에요: " + profiles.joined(separator: ", ")
        } catch {
            notice = "보내지 못했어요: \(describe(error))"
        }
        return false
    }

    func respond(to item: Pending, choice: ApprovalChoice) async {
        await respondRequest(pendingID: item.id) { plugin in
            _ = try await plugin.respond(pendingID: item.id, choice: choice)
        }
    }

    func respond(to item: Pending, answers: [String: String?]) async {
        await respondRequest(pendingID: item.id) { plugin in
            _ = try await plugin.respond(pendingID: item.id, answers: answers)
        }
    }

    private func respondRequest(pendingID: String, _ call: (PluginClient) async throws -> Void) async {
        guard let plugin = clients?.plugin else { return }
        notice = nil
        do {
            try await call(plugin)
            pending.remove(pendingID: pendingID)
        } catch HejoError.conflict(.alreadyResolved, _) {
            pending.remove(pendingID: pendingID)
            notice = "이미 응답된 요청이에요."
        } catch {
            notice = "응답하지 못했어요: \(describe(error))"
        }
    }

    // MARK: 만들기

    /// 새 프로젝트. 실패 안내 문구를 돌려준다(성공이면 `nil`).
    func createProject(name: String) async -> String? {
        guard let plugin = clients?.plugin else { return "연결되어 있지 않아요" }
        do {
            let project = try await plugin.createProject(name: name)
            if await projectsLoader?.insertAtEnd(project) != true { await projectsLoader?.reload() }
            selectProject(project.id)
            return nil
        } catch {
            return describe(error)
        }
    }

    func createTopic(title: String) async -> String? {
        guard let plugin = clients?.plugin, let projectID = selectedProjectID else { return "프로젝트를 먼저 골라 주세요" }
        do {
            let topic = try await plugin.createTopic(projectID: projectID, title: title)
            await topicsLoader?.insertAtStart(topic)
            takeoff.record(snapshot: [topic])
            selectTopic(topic.id)
            return nil
        } catch {
            return describe(error)
        }
    }

    func loadHireTemplates() async -> Result<[HireTemplate], HejoError> {
        guard let plugin = clients?.plugin else { return .failure(.unexpected("연결되어 있지 않음")) }
        do { return .success(try await plugin.hireTemplates().templates) } catch { return .failure(hejoError(error)) }
    }

    func hire(template: String, name: String, displayName: String?) async -> Result<HireResult, HejoError> {
        guard let plugin = clients?.plugin else { return .failure(.unexpected("연결되어 있지 않음")) }
        do {
            let result = try await plugin.hire(template: template, name: name, displayName: displayName, projectID: selectedProjectID)
            if let id = selectedProjectID { refreshProject(id) }
            return .success(result)
        } catch {
            return .failure(hejoError(error))
        }
    }

    // MARK: 입력창 설정

    /// 입력창이 가리키는 직원(받는 직원)이 바뀌었거나 주제가 바뀌었다. 모델·추론·허용·컨텍스트를 다시 읽는다.
    func composerTargetChanged(profile: String?) {
        guard let clients, let topicID = selectedTopicID, let profile else { return }
        let key = topicID + "|" + profile
        guard key != composerKey else { return }
        composerKey = key
        composerTask?.cancel()
        composer = ComposerState(profile: profile)
        composerTask = Task { @MainActor [weak self] in
            let plugin = clients.plugin
            var failure: String?
            async let settings = Self.attempt { try await plugin.settings(topicID: topicID, profile: profile) }
            async let models = Self.attempt { try await plugin.models(agent: profile) }
            async let context = Self.attempt { try await plugin.context(topicID: topicID, profile: profile) }
            let (s, m, c) = await (settings, models, context)
            guard let self, !Task.isCancelled, self.composerKey == key else { return }
            if case .failure(let error) = s { failure = error.description }
            if case .failure(let error) = m, failure == nil { failure = error.description }
            self.composer = ComposerState(
                profile: profile, settings: try? s.get(), models: try? m.get(), context: try? c.get(), failure: failure)
        }
    }

    func updateSettings(_ update: SettingsUpdate) async {
        guard let plugin = clients?.plugin, let topicID = selectedTopicID, let profile = composer.profile else { return }
        do {
            let settings = try await plugin.updateSettings(topicID: topicID, profile: profile, update: update)
            if composer.profile == profile { composer.settings = settings; composer.failure = nil }
        } catch {
            composer.failure = "설정을 저장하지 못했어요: \(describe(error))"
        }
    }

    private nonisolated static func attempt<T: Sendable>(_ call: @Sendable () async throws -> T) async -> Result<T, HejoError> {
        do { return .success(try await call()) } catch let error as HejoError { return .failure(error) } catch {
            return .failure(.unexpected(String(describing: type(of: error))))
        }
    }

    // MARK: 이벤트 스트림

    /// 이벤트를 받아 목록·대기·이륙에 반영한다. 끊기면 `EventResubscribePolicy`대로 마지막 `id`로 다시 구독한다
    /// (HejoCore는 자동으로 다시 연결하지 않는다).
    private func runEventLoop(plugin: PluginClient) async {
        var since: String?
        var attempt = 0
        var needsReloadOnOpen = false
        while !Task.isCancelled {
            var failure: HejoError?
            let openedAt = ContinuousClock.now
            do {
                let stream = try await plugin.events(since: since)
                eventStream = .live
                if needsReloadOnOpen {
                    needsReloadOnOpen = false
                    await reloadAll(plugin: plugin)
                }
                for try await streamed in stream {
                    if Task.isCancelled { return }
                    if let id = streamed.id { since = id }
                    await handle(streamed)
                }
            } catch is CancellationError {
                return
            } catch {
                failure = hejoError(error)
            }
            if Task.isCancelled { return }
            if ContinuousClock.now - openedAt > .seconds(20) { attempt = 0 }
            switch EventResubscribePolicy.decide(error: failure, attempt: attempt) {
            case .retry(let delay):
                if since == nil { needsReloadOnOpen = true }
                attempt += 1
                eventStream = .reconnecting(attempt: attempt)
                try? await Task.sleep(for: .seconds(delay))
            case .resetAndRetry(let delay):
                since = nil
                attempt = 0
                eventStream = .reconnecting(attempt: 1)
                await reloadAll(plugin: plugin)
                try? await Task.sleep(for: .seconds(delay))
            case .stop(let reason):
                eventStream = .stopped
                switch reason {
                case .unauthorized: phase = .authRequired(.credentialRejected)
                case .forbidden: phase = .disconnected(failure ?? .unexpected("403"))
                case .pluginNotEnabled: phase = .disconnected(.pluginNotEnabled)
                }
                return
            }
        }
    }

    /// 목록과 대기 항목을 서버 기준으로 다시 맞춘다(이벤트를 놓쳤을 수 있을 때). 보이는 내용은 지우지 않는다.
    private func reloadAll(plugin: PluginClient) async {
        await projectsLoader?.reload()
        await topicsLoader?.reload()
        await messagesLoader?.reload()
        await loadPendingAndSummary(plugin: plugin)
    }

    private func handle(_ streamed: StreamedEvent) async {
        let event = streamed.event
        pending.apply(event)
        switch event {
        case .topicUpdated(let data):
            takeoff.observe(data, eventID: streamed.id)
            if data.topic.projectID == selectedProjectID {
                await topicsLoader?.apply(event, projectID: data.topic.projectID, filter: topicFilter)
            }
            if fallbackTopic?.id == data.topic.id { fallbackTopic = data.topic }
            refreshProject(data.topic.projectID)
        case .agentStatus:
            await projectsLoader?.apply(event)
        case .messageCreated, .messageDelta:
            if let topicID = selectedTopicID { await messagesLoader?.apply(event, topicID: topicID) }
        case .messageCompleted(let data):
            if let topicID = selectedTopicID { await messagesLoader?.apply(event, topicID: topicID) }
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
                } catch {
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

    // MARK: 오류 문구

    private func hejoError(_ error: Error) -> HejoError {
        (error as? HejoError) ?? .unexpected(String(describing: type(of: error)))
    }

    private func describe(_ error: Error) -> String {
        hejoError(error).description
    }
}

// 스킬 장터의 유일한 상태(핸드오프 6절). 연결마다 하나이고 화면을 떠나도 살아 있다.
// 이 파일: 연결, 직원, 목록 읽기, 쓰던 글 확인, 화면 값 만들기.
// 검색 흐름은 `SkillMarketModel+Browse.swift`, 전체 목록 이어 불러오기는 `+Catalog.swift`,
// 설치·제거·업데이트 판정은 `+Install.swift`, 상세와 키는 `+Detail.swift`, 설치됨 탭과 창은 `+Library.swift`.
import Foundation
import HejoCore
import Observation

/// 서버에서 읽은 그대로의 자료. 화면 값은 `render()`가 여기서 다시 만든다.
struct SkillMarketRaw {
    /// 공식 목록과 그 검색 글(같은 순서).
    var official = SkillLines()
    var officialHays: [SkillHay] = []
    /// 공식을 뺀 전체 목록과, 검색과 관계없는 출처별 수.
    var catalog = SkillCatalogListing()
    var catalogSources: [SkillCatalogSource] = []
    /// `Hermes에서 직접 찾기`와 주소로 찾은 결과.
    var hermes = SkillLines()

    var hubSources: [HubSource] = [] { didSet { if hubSources != oldValue { labelRevision += 1 } } }
    /// 고른 직원의 설치 장부(식별자 → 설치된 이름).
    var ledger: [String: HubInstalledEntry] = [:] { didSet { revision += 1 } }
    var installed: [InstalledSkill] = [] {
        didSet {
            installedNames = Set(installed.map { $0.name.lowercased() })
            revision += 1
        }
    }
    /// 고른 직원의 장부와 목록을 읽었는가. 읽기 전에는 설치 버튼을 열지 않는다.
    var listsLoaded = false { didSet { revision += 1 } }
    var updates: [HubUpdate] = [] {
        didSet {
            updatedIdentifiers = Set(updates.map(\.identifier))
            revision += 1
        }
    }
    /// 이번 실행에서 받은 AI 설명(식별자별). 저장하지 않는다.
    var notes: [String: SkillExplanation] = [:] { didSet { revision += 1 } }
    var toggling: Set<String> = [] { didSet { revision += 1 } }
    var locking: Set<String> = []

    /// 직원이 가진 스킬 이름(소문자). 줄마다 전체를 훑지 않으려고 목록이 바뀔 때 한 번 만든다.
    private(set) var installedNames: Set<String> = []
    private(set) var updatedIdentifiers: Set<String> = []
    /// 목록 줄의 표시에 쓰는 자료가 바뀔 때마다 오른다.
    var revision = 0
    private(set) var labelRevision = 0
    /// 지금 줄을 만들 때의 값. 같으면 줄을 다시 보지 않는다.
    var linesBasis: SkillLineBasis?
}

@MainActor
@Observable
final class SkillMarketModel {
    /// 화면은 읽기만 한다. 쓰는 곳은 이 모델(여러 파일로 나눈 확장)뿐이다.
    var state = SkillMarketState()

    @ObservationIgnored var host = SkillMarketHost()
    @ObservationIgnored var service: (any SkillHubService)?
    @ObservationIgnored let texts: SkillTextLibrary
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void

    @ObservationIgnored var connectionID: String?
    @ObservationIgnored var raw = SkillMarketRaw()
    /// 연결이나 고른 직원이 바뀌면 올린다. 요청을 시작할 때의 값과 다르면 늦게 온 응답을 화면에 쓰지 않는다.
    @ObservationIgnored var scope = 0
    @ObservationIgnored var loadEpoch = 0
    @ObservationIgnored var detailEpoch = 0
    /// 원문을 (다시) 읽을 때마다 올린다. 같은 상세에서 앞서 보낸 원문·준비물의 늦은 답을 버린다.
    @ObservationIgnored var documentEpoch = 0
    @ObservationIgnored var sheetEpoch = 0
    /// 검색어·칸·연결이 바뀌면 올린다. 직원을 바꿀 때는 그대로라 `catalog`·`terms`의 답을 계속 쓴다.
    @ObservationIgnored var searchEpoch = 0
    /// 검색칸의 글이 바뀔 때마다 올린다. 앞서 걸어 둔 기다리기를 무르는 데만 쓴다.
    @ObservationIgnored var typing = 0
    /// 전체 목록을 처음부터 읽을 때마다 올린다. 같은 검색 안에서 묶음이 바뀌어도 앞 목록의 쪽이 섞이지 않는다.
    @ObservationIgnored var listingID = 0
    @ObservationIgnored var search = SkillBrowseSearch()
    @ObservationIgnored var hermes = SkillHermesSearch()
    /// `설치됨` 탭의 검색어를 푼 묶음.
    @ObservationIgnored var libraryGroups: [[String]] = []
    @ObservationIgnored var librarySearch = 0
    /// 둘러보기에서 마지막으로 고른 스킬. 목록에 없어도 직원이나 탭을 바꿨다 돌아오면 이것으로 다시 연다.
    @ObservationIgnored var selectedSkill: HubSkill?
    /// 장터 화면을 떠나 있다.
    @ObservationIgnored var away = false
    /// 지금까지 만든 목록 줄 수(시험용).
    @ObservationIgnored var madeLines = 0
    @ObservationIgnored var draftCounter = 0
    /// 쓰던 것이 있는 칸의 이름(`key:<이름>`, `sheet`). 내용은 모델이 들지 않는다.
    @ObservationIgnored var dirty: Set<String> = []
    @ObservationIgnored var pendingMove: Move?
    @ObservationIgnored var pendingTopic: PendingTopic?
    @ObservationIgnored var detailContext: DetailContext?
    @ObservationIgnored var runs: [InstallKey: InstallRun] = [:] { didSet { raw.revision += 1 } }
    @ObservationIgnored var removing: Set<InstallKey> = []
    @ObservationIgnored var updating: Set<String> = []
    @ObservationIgnored var keysEpoch = 0
    /// 고른 직원의 `skills` 도구 묶음이 꺼져 있다.
    @ObservationIgnored var skillToolOff = false
    @ObservationIgnored var toolChanging = false
    @ObservationIgnored var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var tasks: [UUID: Task<Void, Never>] = [:]

    static let languageKey = "hejo.skills.language"

    enum Move {
        case staff(String), item(String), tab(SkillMarketTab), closeSheet
        case leave(@MainActor () -> Void)
    }

    struct PendingTopic { let profile: String; let text: String; let fromSheet: Bool }

    init(texts: SkillTextLibrary, defaults: UserDefaults = .standard,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.texts = texts
        self.defaults = defaults
        self.sleep = sleep
        if let saved = defaults.string(forKey: Self.languageKey).flatMap(SkillLanguage.init(rawValue:)) {
            state.language = saved
        }
        state.browse.language = state.language
        state.library.language = state.language
    }

    // MARK: 연결

    /// 연결이 되거나(값) 끊기면(`nil`) 부른다. `connectionID`는 서버와 로그인이 같으면 같은 값이다.
    func connect(_ service: (any SkillHubService)?, connectionID: String?) {
        guard let service, let connectionID else {
            self.service = nil
            state.phase = .offline
            // 떠 있던 목록 요청은 버린다. 다시 연결되면 `load()`가 모자란 것을 다시 읽는다.
            if raw.catalog.loadingMore { raw.catalog.moreFailure = "연결이 끊겨 다음 스킬을 불러오지 못했어요" }
            dropCatalogRequests()
            // 끊긴 동안의 설치는 결과를 모른다. 다시 연결되면 장부와 목록으로만 판정한다(4.1절).
            for key in runs.keys where runs[key]?.stage == .running { setStage(key, .checking) }
            return
        }
        if self.connectionID != connectionID {
            resetForNewConnection()
            self.connectionID = connectionID
        }
        let wasConnected = self.service != nil
        self.service = service
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
        if !wasConnected || state.phase == .offline { load() }
    }

    /// 다른 연결의 기록은 새 연결의 결과로 쓰지 않는다. 쓰던 글도 묻지 않고 비운다.
    private func resetForNewConnection() {
        scope += 1; loadEpoch += 1; detailEpoch += 1; documentEpoch += 1; sheetEpoch += 1; searchEpoch += 1
        typing += 1; listingID += 1; librarySearch += 1
        search = SkillBrowseSearch(); hermes = SkillHermesSearch(); libraryGroups = []; selectedSkill = nil
        runs = [:]; removing = []; updating = []
        raw = SkillMarketRaw()
        dirty = []; pendingMove = nil; pendingTopic = nil; detailContext = nil
        draftCounter += 1
        var fresh = SkillMarketState()
        fresh.language = state.language
        fresh.browse.language = state.language
        fresh.library.language = state.language
        state = fresh
    }

    /// 같은 연결이 다시 쓸 수 있게 될 때까지 기다린다. 연결이 바뀌었으면 `nil`.
    func liveService(for connectionID: String) async -> (any SkillHubService)? {
        while true {
            guard self.connectionID == connectionID else { return nil }
            if let service { return service }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// 장터 화면이 보일 때마다 부른다. 목록을 새로 읽는다(REQ-SM-06).
    func appear() {
        away = false
        load()
    }

    /// 장터 화면을 떠날 때(다른 메뉴로 이동) 부른다. 쓰던 칸이 있으면 먼저 묻는다. 설치 진행은 건드리지 않는다.
    /// 떠나 있는 동안은 준비 중인 전체 목록을 다시 묻지 않는다.
    func requestLeave(_ proceed: @escaping @MainActor () -> Void) { attempt(.leave(proceed)) }

    // MARK: 뒤에서 도는 일

    @discardableResult
    func spawn(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            await work()
            self?.tasks[id] = nil
        }
        tasks[id] = task
        return task
    }

    /// 시작한 일이 모두 끝날 때까지 기다린다(시험용).
    func settled() async {
        while let task = tasks.values.first { await task.value }
    }

    // MARK: 누른 일

    func send(_ action: SkillMarketAction) {
        switch action {
        case .reload:
            // 끝난 설치 기록의 안내를 지우고 서버에서 다시 판정한다.
            clearFinishedRuns()
            load()
        case .selectTab(let tab):
            guard tab != state.tab else { return }
            attempt(.tab(tab))
        case .setLanguage(let language): setLanguage(language)
        case .selectStaff(let profile):
            guard profile != state.selectedStaff?.profile, state.staff.contains(where: { $0.profile == profile }) else { return }
            attempt(.staff(profile))
        case .openHire: host.openHire()

        case .selectSection(let section): selectSection(section)
        case .setBrowseQuery(let query):
            guard query != state.browse.query else { return }
            state.browse.query = query
            browseQueryChanged()
        case .submitQuery: submitQuery()
        case .listScrolled: listScrolled()
        case .loadMore: loadMore()
        case .retryCatalog: retryCatalog()
        case .retryTerms: retryTerms()
        case .applyBetterResults: applyBetterResults()
        case .searchHermes: searchHermes()
        case .select(let itemID):
            guard itemID != detailContext?.itemID else { return }
            attempt(.item(itemID))
        case .install(let itemID): startInstall(itemID: itemID)
        case .dismissJob(let id):
            // 진행 중인 기록은 남긴다.
            state.jobs.removeAll { $0.id == id && $0.phase.finished }

        case .scan: scanDetail()
        case .retryExplanation: loadExplanation(force: true)
        case .retryDocument: loadDocument()
        case .recheckInstall: recheckInstall()
        case .tryInNewTopic: tryInNewTopic()
        case .remove: remove()
        case .saveKey(let name, let value): saveKey(name: name, value: value)
        case .enableSkillTool: enableSkillTool()

        case .selectFilter(let id):
            state.library.filter = id
            render()
        case .setLibraryQuery(let query):
            guard query != state.library.query else { return }
            state.library.query = query
            libraryQueryChanged()
        case .setEnabled(let itemID, let on): setEnabled(itemID: itemID, on)
        case .setLocked(let itemID, let on): setLocked(itemID: itemID, on)
        case .checkUpdates: checkUpdates()
        case .updateAll: updateAll()

        case .openCreate: openSheet(.create)
        case .openEdit: openEdit()
        case .openTeach: openSheet(.teach)
        case .closeSheet:
            guard state.sheet != nil else { return }
            attempt(.closeSheet)
        case .create(let draft): create(draft)
        case .saveEdit(let text): saveEdit(text)
        case .teach(let draft): teach(draft)
        case .draftChanged(let id, let isDirty):
            if isDirty { dirty.insert(id) } else { dirty.remove(id) }

        case .confirmPrompt: confirmPrompt()
        case .cancelPrompt:
            state.prompt = nil
            pendingMove = nil
            pendingTopic = nil
        }
    }

    // MARK: 쓰던 글 확인

    private func attempt(_ move: Move) {
        let needsConfirm: Bool
        switch move {
        case .closeSheet: needsConfirm = dirty.contains("sheet")
        default: needsConfirm = !dirty.isEmpty
        }
        guard needsConfirm else { return perform(move) }
        pendingMove = move
        pendingTopic = nil
        state.prompt = .discardDraft
    }

    private func confirmPrompt() {
        let prompt = state.prompt
        state.prompt = nil
        switch prompt {
        case .discardDraft:
            guard let move = pendingMove else { return }
            pendingMove = nil
            switch move {
            case .closeSheet: dirty.remove("sheet")
            case .item, .tab: dirty = dirty.filter { $0 == "sheet" }
            case .staff: dirty = []
            case .leave:
                // 쓰던 것을 비우고 창도 닫은 뒤 떠난다.
                dirty = []
                if state.sheet != nil { dropSheet() }
            }
            bumpDraft()
            perform(move)
        case .replaceTopicText:
            guard let topic = pendingTopic else { return }
            pendingTopic = nil
            finishTopic(host.openNewTopic(topic.profile, topic.text, true), topic)
        case nil: break
        }
    }

    private func perform(_ move: Move) {
        switch move {
        case .staff(let profile): switchStaff(profile)
        case .item(let id):
            // 이 검색의 결과에서 고른 줄이 있으면 늦게 온 풀이로 목록을 저절로 바꾸지 않는다.
            if id.hasPrefix("hub:") { search.touched = true }
            openDetail(itemID: id)
        case .tab(let tab):
            state.tab = tab
            // 탭마다 고른 줄이 따로 있다. 그 탭에서 보던 스킬을 다시 연다.
            closeDetail()
            if let id = tab == .browse ? state.browse.selectedID : state.library.selectedID { openDetail(itemID: id) }
            if tab == .browse { openCatalogIfNeeded() }
        case .closeSheet: dropSheet()
        case .leave(let proceed):
            away = true
            proceed()
        }
    }

    /// 입력칸을 새로 만들게 해 쓰던 값을 메모리에서 지운다.
    func bumpDraft() {
        draftCounter += 1
        state.detail?.draftEpoch = draftCounter
    }

    func dropSheet() {
        state.sheet = nil
        sheetEpoch += 1
        dirty.remove("sheet")
    }

    // MARK: 읽기

    func load() {
        guard let service else { return }
        loadEpoch += 1
        let epoch = loadEpoch
        let startScope = scope
        if state.phase != .ready { state.phase = .loading }
        spawn {
            do {
                let agents = try await service.agents()
                guard epoch == self.loadEpoch, startScope == self.scope else { return }
                self.applyStaff(agents)
                guard let staff = self.state.selectedStaff else {
                    self.state.phase = .noStaff
                    return
                }
                await self.loadLists(service, profile: staff.profile, scope: self.scope, reopened: true)
            } catch {
                guard epoch == self.loadEpoch, startScope == self.scope else { return }
                self.state.phase = Self.phase(for: error)
            }
        }
    }

    /// 직원 목록 갱신. 고른 직원이 그대로 있으면 쓰던 글과 열린 창을 건드리지 않는다.
    private func applyStaff(_ agents: [AgentSummary]) {
        let staff = agents.map { SkillStaff(profile: $0.profile, name: $0.displayName) }
        state.staff = staff
        if let current = state.selectedStaff, let same = staff.first(where: { $0.profile == current.profile }) {
            state.selectedStaff = same
            return
        }
        if let first = staff.first {
            selectStaffValue(first)
        } else {
            scope += 1
            state.selectedStaff = nil
            closeDetail()
            if state.sheet != nil { dropSheet() }
            dirty = []
        }
    }

    private func selectStaffValue(_ staff: SkillStaff) {
        scope += 1
        closeDetail()
        skillToolOff = false
        state.selectedStaff = staff
        raw.ledger = [:]; raw.installed = []; raw.updates = []
        raw.toggling = []; raw.locking = []; raw.listsLoaded = false
        state.library.updates = .unknown
        state.library.error = nil
        state.library.selectedID = nil
        dirty = []
        pendingMove = nil; pendingTopic = nil; state.prompt = nil
        if state.sheet != nil { dropSheet() }
        // 직원별 요청인 Hermes 검색만 새 직원으로 다시 보낸다.
        repeatHermesSearch()
    }

    private func switchStaff(_ profile: String) {
        guard let staff = state.staff.first(where: { $0.profile == profile }) else { return }
        // 장터 스킬을 보고 있었으면 새 직원 기준으로 다시 연다. 직원의 스킬이었으면 닫는다.
        let reopen = detailContext.flatMap { $0.ownName == nil ? $0.itemID : nil }
        selectStaffValue(staff)
        bumpDraft()
        render()
        if let reopen { openDetail(itemID: reopen) }
        guard let service else { return }
        let scope = self.scope
        spawn { await self.loadLists(service, profile: staff.profile, scope: scope) }
    }

    /// `reopened`는 화면을 열었거나 새로고침한 경우다. 그때만 전체 목록의 실패를 다시 시도하고 판을 확인한다.
    func loadLists(_ service: any SkillHubService, profile: String, scope: Int, reopened: Bool = false) async {
        if !raw.listsLoaded {
            if state.browse.phase != .ready { state.browse.phase = .loading }
            state.library.phase = .loading
        }
        do {
            async let official = service.officialSkills(profile: profile)
            async let sources = service.sources(profile: profile)
            async let installed = service.installedSkills(profile: profile)
            let (o, s, i) = try await (official, sources, installed)
            guard scope == self.scope else { return }
            raw.hubSources = s.sources
            raw.ledger = s.installed
            raw.installed = i
            raw.listsLoaded = true
            setOfficial(o)
            state.phase = .ready
            state.browse.phase = .ready
            state.library.phase = .ready
            render()
            refreshKeys()
            loadSkillTool()
            guard catalogVisible else { return }
            if reopened, raw.catalog.phase == .unsupported { raw.catalog.phase = .idle }
            // 이미 보이는 목록이면 판만 확인하고, 없거나 준비 중이거나 실패했으면 읽는다.
            if reopened { checkCatalogVersion() }
            if reopened || raw.catalog.phase == .idle { openCatalogIfNeeded() }
        } catch {
            guard scope == self.scope else { return }
            state.phase = Self.phase(for: error)
        }
    }

    /// 고른 직원의 장부와 목록만 다시 읽는다. 실패하면 이유를 돌려준다.
    @discardableResult
    func reloadStaffLists() async -> String? {
        guard let service, let profile = state.selectedStaff?.profile else { return "Hermes에 연결하지 못했어요. 연결을 확인해 주세요" }
        let scope = self.scope
        do {
            async let sources = service.sources(profile: profile)
            async let installed = service.installedSkills(profile: profile)
            let (s, i) = try await (sources, installed)
            guard scope == self.scope else { return nil }
            applyLists(sources: s, installed: i)
            return nil
        } catch {
            return SkillServerText.korean(error)
        }
    }

    func applyLists(sources: HubSourcesState, installed: [InstalledSkill]) {
        raw.hubSources = sources.sources
        raw.ledger = sources.installed
        raw.installed = installed
        raw.listsLoaded = true
        render()
        refreshKeys()
    }

    static func phase(for error: any Error) -> SkillMarketPhase {
        if let hub = error as? SkillHubError, hub == .marketUnavailable { return .unavailable }
        return .failed(SkillServerText.korean(error))
    }

    private func setLanguage(_ language: SkillLanguage) {
        guard language != state.language else { return }
        state.language = language
        // 설명 언어만 기억한다. 검색어·직원·키는 저장하지 않는다.
        defaults.set(language.rawValue, forKey: Self.languageKey)
        render()
        if language == .korean { loadExplanation(force: false) }
    }

    // MARK: 화면 값 만들기

    func officialText(_ identifier: String) -> SkillExplanation? {
        identifier.hasPrefix("official/") ? texts.official(identifier) : nil
    }

    func render() {
        state.browse.language = state.language
        state.library.language = state.language
        state.library.staffName = state.selectedStaff?.name ?? ""
        if let connectionID, let profile = state.selectedStaff?.profile, updating.contains(updateKey(connectionID, profile)) {
            state.library.updates = .updating
        }
        renderBrowse()
        renderLibrary()
        renderDetail()
    }

    /// 공식 목록이 그대로면 줄과 검색 글을 다시 만들지 않는다.
    private func setOfficial(_ skills: [HubSkill]) {
        guard skills != raw.official.skills else { return }
        var lines = SkillLines()
        lines.append(skills, by: self)
        raw.official = lines
        raw.officialHays = lines.skills.map { SkillHay(SkillSearch.fields($0, text: officialText($0.identifier))) }
    }

    /// 표시에 쓰는 자료가 바뀌었을 때만 줄을 훑고, 달라진 줄만 다시 만든다.
    private func refreshLines() {
        // 장부에 이름이 없는 설치 기록만 열린 상세의 미리보기 이름을 쓴다(`installedEntry`).
        var previewName: String?
        if let ctx = detailContext, let hub = ctx.hub,
           let entry = raw.ledger[SkillLedger.key(identifier: hub.identifier, source: hub.source)], entry.name?.isEmpty != false {
            previewName = hub.identifier + "\n" + (ctx.previewName ?? "")
        }
        let basis = SkillLineBasis(revision: raw.revision, labelRevision: raw.labelRevision, language: state.language, previewName: previewName)
        guard basis != raw.linesBasis else { return }
        let all = raw.linesBasis.map { $0.language != basis.language || $0.labelRevision != basis.labelRevision } ?? false
        raw.linesBasis = basis
        for path in [\SkillMarketRaw.official, \.catalog.lines, \.hermes] {
            // 꺼내 두고 고친다(줄을 만드는 동안 모델이 `raw`를 읽는다).
            var lines = raw[keyPath: path]
            raw[keyPath: path] = SkillLines()
            lines.refresh(all: all, by: self)
            raw[keyPath: path] = lines
        }
    }

    func renderBrowse() {
        refreshLines()
        var browse = state.browse
        let official = raw.official
        func categoryID(_ skill: HubSkill) -> String { skill.category.flatMap { $0.isEmpty ? nil : $0 } ?? "etc" }
        func categoryLabel(_ id: String) -> String { id == "etc" ? "기타" : SkillCategoryName.label(id) }
        var counts: [String: Int] = [:]
        for skill in official.skills { counts[categoryID(skill), default: 0] += 1 }
        let known = SkillCategoryName.labels.map(\.id).filter { counts[$0] != nil }
        let order = known + counts.keys.filter { !known.contains($0) }.sorted()
        browse.categories = order.map { SkillFacet(id: $0, label: categoryLabel($0), count: counts[$0] ?? 0) }
        browse.officialCount = official.count
        browse.sources = raw.catalogSources.map { SkillFacet(id: $0.id, label: sourceLabel($0.id), count: $0.count) }
        browse.totalCount = official.count + raw.catalogSources.reduce(0) { $0 + $1.count }
        if case .category(let id) = browse.section, counts[id] == nil {
            browse.section = .all
            state.browse.section = .all
        }

        var matched: [String: [SkillItem]] = [:]
        var shown = Set<String>()
        for (position, skill) in official.skills.enumerated() where !search.isAddress {
            let category = categoryID(skill)
            switch browse.section {
            case .all: break
            case .category(let id): if category != id { continue }
            case .source: continue
            }
            guard SkillSearch.matches(search.groups, raw.officialHays[position]) else { continue }
            matched[category, default: []].append(official.items[position])
            shown.insert(skill.identifier)
        }
        var groups = order.compactMap { id in matched[id].map { SkillGroup(id: id, title: categoryLabel(id), items: $0) } }

        // 분류 칸과 주소 찾기에서는 전체 목록을 보이지 않는다. 줄 배열은 복사하지 않고 그대로 넘긴다.
        let wanted = wantedCatalog
        let listing = raw.catalog
        let showsCatalog = wanted != nil && listing.lines.count > 0
        if showsCatalog {
            let title = wanted?.source.map(sourceLabel) ?? "전체 목록"
            groups.append(SkillGroup(id: "catalog", title: title, items: listing.lines.items, count: listing.total))
        }
        // 위에 이미 보이는 스킬은 되풀이하지 않는다.
        let found = raw.hermes.items.filter { item in
            guard let identifier = item.identifier else { return false }
            return !shown.contains(identifier) && !(showsCatalog && listing.lines.contains(identifier))
        }
        if !found.isEmpty { groups.append(SkillGroup(id: "hermes", title: "Hermes에서 찾음", items: found)) }
        browse.groups = groups

        let searched = !search.text.isEmpty && !search.isAddress
        // 첫 쪽을 기다리는 중. 검색하지 않은 `전체`는 공식 목록이 이미 보이므로 목록 꼬리로만 알린다.
        let opening = wanted != nil && listing.opening != nil && listing.phase != .preparing
        browse.searching = search.pending || !search.answered || hermes.running || (opening && (searched || browse.section != .all))
        browse.tail = catalogTail(searching: browse.searching)
        browse.wording = wording
        browse.manyResults = searched && listing.phase == .ready && listing.key == wanted && listing.total >= Self.manyResultsLimit
        let unusable: Bool = switch browse.tail {
        case .preparing, .failed, .unsupported: listing.phase != .ready
        default: false
        }
        let settled = searched && !browse.searching
        browse.offersEverywhere = settled && groups.isEmpty && browse.section != .all && !unusable
        browse.offersHermes = settled && browse.section == .all && hermes.ask == nil && (groups.isEmpty || unusable)
        state.browse = browse
    }

    private func renderLibrary() {
        let labels: [(id: String, label: String)] = [
            ("hub", "장터에서 받음"), ("agent", "직원이 만들거나 익힘"), ("bundled", "기본 제공"), ("external", "다른 폴더"),
        ]
        func origin(_ skill: InstalledSkill) -> String { labels.contains { $0.id == skill.provenance } ? skill.provenance : "agent" }
        let all = raw.installed
        var facets = [SkillFacet(id: "", label: "전체", count: all.count)]
        for entry in labels {
            let count = all.filter { origin($0) == entry.id }.count
            if count > 0 { facets.append(SkillFacet(id: entry.id, label: entry.label, count: count)) }
        }
        state.library.filters = facets
        if !facets.contains(where: { $0.id == state.library.filter }) { state.library.filter = "" }
        let filter = state.library.filter
        let items = all.filter { filter.isEmpty || origin($0) == filter }.map { (origin($0), ownItem($0), $0) }
            .filter { SkillSearch.matches(libraryGroups, SkillHay([$0.1.name, $0.1.title, $0.1.summary, $0.2.description, $0.2.category ?? ""])) }
        state.library.groups = labels.compactMap { entry in
            let group = items.filter { $0.0 == entry.id }.map(\.1)
            return group.isEmpty ? nil : SkillGroup(id: entry.id, title: entry.label, items: group)
        }
    }

    func trust(_ level: String) -> SkillTrust {
        switch level {
        case "builtin": .builtin
        case "trusted": .trusted
        default: .community
        }
    }

    /// 이 직원의 목록에서 이 장터 스킬에 해당하는 줄. 장부에 있을 때만 찾는다.
    func installedEntry(for skill: HubSkill) -> InstalledSkill? {
        guard let entry = raw.ledger[SkillLedger.key(identifier: skill.identifier, source: skill.source)] else { return nil }
        let preview = runKey(skill).flatMap { runs[$0]?.previewName }
            ?? (detailContext?.hub?.identifier == skill.identifier ? detailContext?.previewName : nil)
        return Self.ledgerMatch(entry, previewName: preview, identifier: skill.identifier, in: raw.installed)
    }

    func inLedger(_ skill: HubSkill) -> Bool {
        raw.ledger[SkillLedger.key(identifier: skill.identifier, source: skill.source)] != nil
    }

    /// 장부에 없는데 같은 이름의 스킬이 직원에게 이미 있다(직원이 익힌 것, 기본 제공, 다른 출처).
    func nameTaken(_ skill: HubSkill) -> Bool { nameTaken(SkillLineKey(skill)) }

    private func nameTaken(_ key: SkillLineKey) -> Bool {
        raw.ledger[key.ledger] == nil && key.names.contains(where: raw.installedNames.contains)
    }

    func runKey(_ skill: HubSkill) -> InstallKey? {
        guard let connectionID, let profile = state.selectedStaff?.profile else { return nil }
        return InstallKey(connectionID: connectionID, profile: profile, identifier: skill.identifier)
    }

    func hubItem(_ skill: HubSkill) -> SkillItem { makeItem(skill, lineStatus(skill, SkillLineKey(skill))) }

    /// 한 줄의 표시. 만 줄을 훑어도 되게 이름·식별자 묶음만 찾아본다(직원의 스킬 전체를 훑지 않는다).
    func lineStatus(_ skill: HubSkill, _ key: SkillLineKey) -> SkillLineStatus {
        var status = SkillLineStatus()
        let stage = runs.isEmpty ? nil : runKey(skill).flatMap { runs[$0]?.stage }
        let listed = raw.ledger[key.ledger] != nil
        if listed, let entry = installedEntry(for: skill) {
            status.enabled = entry.enabled
            status.locked = entry.locked
            status.toggling = raw.toggling.contains(entry.name)
        }
        if stage == .running {
            status.mark = .installing
        } else if stage == .checking {
            status.mark = .checking
        } else if listed {
            status.mark = status.enabled.map { $0 ? .installed : .disabled } ?? .checking
        } else if case .done(let outcome) = stage, case .blocked = outcome {
            status.mark = .blocked
        } else if case .done(let outcome) = stage, outcome == .conflict || outcome == .otherSource {
            status.mark = .conflict
        } else if raw.listsLoaded, nameTaken(key) {
            status.mark = .conflict
        }
        status.hasUpdate = raw.updatedIdentifiers.contains(skill.identifier) || raw.updatedIdentifiers.contains(key.ledger)
        status.note = raw.notes[skill.identifier]
        return status
    }

    func makeItem(_ skill: HubSkill, _ status: SkillLineStatus) -> SkillItem {
        let text = officialText(skill.identifier) ?? status.note
        let korean = state.language == .korean
        let translates = korean && text == nil
        return SkillItem(
            id: SkillItem.hubID(skill.identifier), identifier: skill.identifier, name: skill.name,
            title: korean ? (text?.title ?? skill.name) : skill.name,
            summary: korean ? (text?.does ?? skill.description) : skill.description,
            needsTranslation: translates && !skill.description.isEmpty,
            translatesName: translates && SkillNameTranslation.source(skill.name) != nil, origin: .hub, trust: trust(skill.trustLevel),
            sourceLabel: skill.source == "official" ? nil : sourceLabel(skill.source), repo: skill.repo, mark: status.mark,
            enabled: status.enabled, locked: status.locked, hasUpdate: status.hasUpdate, toggling: status.toggling)
    }

    func ownItem(_ skill: InstalledSkill) -> SkillItem {
        let origin = SkillOrigin(rawValue: skill.provenance) ?? .agent
        let identifier = origin == .hub ? SkillLedger.identifier(forName: skill.name, in: raw.ledger) : nil
        // 묶음 설명은 공식 식별자와 기본 제공 이름에만 쓴다.
        let text: SkillExplanation? = switch origin {
        case .bundled: texts.bundledSkill(skill.name)
        case .hub: identifier.flatMap { officialText($0) ?? raw.notes[$0] }
        default: nil
        }
        let korean = state.language == .korean
        let trust: SkillTrust = switch origin {
        case .bundled: .builtin
        case .hub: identifier?.hasPrefix("official/") == true ? .builtin : .community
        default: .own
        }
        return SkillItem(
            id: SkillItem.ownID(skill.name), identifier: identifier, name: skill.name,
            title: korean ? (text?.title ?? skill.name) : skill.name,
            summary: korean ? (text?.does ?? skill.description) : skill.description,
            needsTranslation: korean && text == nil && !skill.description.isEmpty, origin: origin, trust: trust,
            sourceLabel: nil, mark: skill.enabled ? .installed : .disabled, enabled: skill.enabled, locked: skill.locked,
            hasUpdate: raw.updates.contains { $0.name == skill.name || ($0.identifier == identifier && identifier != nil) },
            toggling: raw.toggling.contains(skill.name))
    }
}

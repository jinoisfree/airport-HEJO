// 스킬 장터의 유일한 상태(핸드오프 6절). 연결마다 하나이고 화면을 떠나도 살아 있다.
// 이 파일: 연결, 직원, 목록 읽기, 쓰던 글 확인, 화면 값 만들기.
// 설치·제거·업데이트 판정은 `SkillMarketModel+Install.swift`, 상세와 키는 `+Detail.swift`, 설치됨 탭과 창은 `+Library.swift`.
import Foundation
import HejoCore
import Observation

/// 서버에서 읽은 그대로의 자료. 화면 값은 `render()`가 여기서 다시 만든다.
struct SkillMarketRaw {
    var official: [HubSkill] = []
    var hubSources: [HubSource] = []
    /// 고른 직원의 설치 장부(식별자 → 설치된 이름).
    var ledger: [String: HubInstalledEntry] = [:]
    var installed: [InstalledSkill] = []
    /// 고른 직원의 장부와 목록을 읽었는가. 읽기 전에는 설치 버튼을 열지 않는다.
    var listsLoaded = false
    var search: [HubSkill] = []
    var updates: [HubUpdate] = []
    /// 이번 실행에서 받은 AI 설명(식별자별). 저장하지 않는다.
    var notes: [String: SkillExplanation] = [:]
    var toggling: Set<String> = []
    var locking: Set<String> = []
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
    @ObservationIgnored var sheetEpoch = 0
    @ObservationIgnored var searchEpoch = 0
    @ObservationIgnored var draftCounter = 0
    /// 쓰던 것이 있는 칸의 이름(`key:<이름>`, `sheet`). 내용은 모델이 들지 않는다.
    @ObservationIgnored var dirty: Set<String> = []
    @ObservationIgnored var pendingMove: Move?
    @ObservationIgnored var pendingTopic: PendingTopic?
    @ObservationIgnored var detailContext: DetailContext?
    @ObservationIgnored var runs: [InstallKey: InstallRun] = [:]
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
        scope += 1; loadEpoch += 1; detailEpoch += 1; sheetEpoch += 1; searchEpoch += 1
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
    func appear() { load() }

    /// 장터 화면을 떠날 때(다른 메뉴로 이동) 부른다. 쓰던 칸이 있으면 먼저 묻는다. 설치 진행은 건드리지 않는다.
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

        case .selectCategory(let id):
            state.browse.category = id
            render()
        case .setBrowseQuery(let query):
            guard query != state.browse.query else { return }
            state.browse.query = query
            browseQueryChanged()
        case .selectSource(let id): selectSource(id)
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
            state.library.query = query
            render()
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
        case .item(let id): openDetail(itemID: id)
        case .tab(let tab):
            state.tab = tab
            // 탭마다 고른 줄이 따로 있다. 그 탭에서 보던 스킬을 다시 연다.
            closeDetail()
            if let id = tab == .browse ? state.browse.selectedID : state.library.selectedID { openDetail(itemID: id) }
        case .closeSheet: dropSheet()
        case .leave(let proceed): proceed()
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
                await self.loadLists(service, profile: staff.profile, scope: self.scope)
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

    func loadLists(_ service: any SkillHubService, profile: String, scope: Int) async {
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
            raw.official = o
            raw.hubSources = s.sources
            raw.ledger = s.installed
            raw.installed = i
            raw.listsLoaded = true
            state.phase = .ready
            state.browse.phase = .ready
            state.library.phase = .ready
            render()
            refreshKeys()
            loadSkillTool()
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

    // MARK: 검색

    private func selectSource(_ id: String) {
        guard id != state.browse.source,
              let option = sourceOptions().first(where: { $0.id == id }), option.blockedReason == nil else { return }
        state.browse.source = id
        browseQueryChanged()
    }

    /// 공식은 화면에서 거른다. 다른 출처는 입력이 멈춘 뒤 0.4초에 묻고, 늦게 온 옛 결과는 버린다.
    private func browseQueryChanged() {
        searchEpoch += 1
        let epoch = searchEpoch
        raw.search = []
        state.browse.notice = nil
        let source = state.browse.source
        let query = state.browse.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source != "official", !query.isEmpty, let service, let profile = state.selectedStaff?.profile else {
            state.browse.searching = false
            render()
            return
        }
        state.browse.searching = true
        render()
        let scope = self.scope
        spawn {
            do { try await self.sleep(.milliseconds(400)) } catch { return }
            guard epoch == self.searchEpoch, scope == self.scope else { return }
            do {
                let found = try await service.search(query: query, source: source, profile: profile)
                guard epoch == self.searchEpoch, scope == self.scope else { return }
                self.raw.search = found.results
                if !found.timedOut.isEmpty {
                    let names = found.timedOut.map(self.sourceLabel).joined(separator: ", ")
                    self.state.browse.notice = "시간이 넘어 결과가 빠진 출처가 있어요: \(names)"
                }
            } catch {
                guard epoch == self.searchEpoch, scope == self.scope else { return }
                self.state.browse.notice = "찾지 못했어요. " + SkillServerText.korean(error)
            }
            self.state.browse.searching = false
            self.render()
        }
    }

    func sourceLabel(_ id: String) -> String {
        switch id {
        case "official": "공식 장터"
        case "all": "모든 출처"
        default: raw.hubSources.first { $0.id == id }?.label ?? id
        }
    }

    private func sourceOptions() -> [SkillSourceOption] {
        var options = [SkillSourceOption(id: "official", label: "공식 장터"), SkillSourceOption(id: "all", label: "모든 출처")]
        for source in raw.hubSources where source.id != "official" && source.id != "all" && source.searchable {
            options.append(SkillSourceOption(
                id: source.id, label: source.label,
                blockedReason: source.rateLimited ? "요청 제한에 걸려 지금은 고를 수 없어요. 잠시 뒤에 다시 해 주세요" : nil))
        }
        return options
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

    private func renderBrowse() {
        let all = raw.official
        func categoryID(_ skill: HubSkill) -> String { skill.category.flatMap { $0.isEmpty ? nil : $0 } ?? "etc" }
        func categoryLabel(_ id: String) -> String { id == "etc" ? "기타" : SkillCategoryName.label(id) }
        var counts: [String: Int] = [:]
        for skill in all { counts[categoryID(skill), default: 0] += 1 }
        let known = SkillCategoryName.labels.map(\.id).filter { counts[$0] != nil }
        let order = known + counts.keys.filter { !known.contains($0) }.sorted()
        state.browse.categories = [SkillFacet(id: "", label: "전체", count: all.count)]
            + order.map { SkillFacet(id: $0, label: categoryLabel($0), count: counts[$0] ?? 0) }
        if !state.browse.category.isEmpty, counts[state.browse.category] == nil { state.browse.category = "" }
        state.browse.sources = sourceOptions()

        if state.browse.source == "official" {
            let query = state.browse.query
            let picked = state.browse.category
            let shown = all.filter { skill in
                (picked.isEmpty || categoryID(skill) == picked)
                    && SkillSearch.matches(query: query, fields: SkillSearch.fields(skill, text: officialText(skill.identifier)))
            }
            state.browse.groups = order.compactMap { id in
                let items = shown.filter { categoryID($0) == id }.map(hubItem)
                return items.isEmpty ? nil : SkillGroup(id: id, title: categoryLabel(id), items: items)
            }
            state.browse.searching = false
        } else {
            let source = state.browse.source
            state.browse.groups = raw.search.isEmpty ? [] : [SkillGroup(id: source, title: sourceLabel(source), items: raw.search.map(hubItem))]
            if state.browse.notice == nil, raw.hubSources.contains(where: \.rateLimited) {
                state.browse.notice = "요청 제한에 걸린 출처가 있어 일부 결과가 빠질 수 있어요"
            }
        }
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
        let query = state.library.query
        let items = all.filter { filter.isEmpty || origin($0) == filter }.map { (origin($0), ownItem($0), $0) }
            .filter { SkillSearch.matches(query: query, fields: [$0.1.name, $0.1.title, $0.1.summary, $0.2.description, $0.2.category ?? ""]) }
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
    func nameTaken(_ skill: HubSkill) -> Bool {
        guard !inLedger(skill) else { return false }
        let names = [SkillLedger.tail(skill.identifier), skill.name]
        return raw.installed.contains { own in names.contains { SkillLedger.sameName($0, own.name) } }
    }

    func runKey(_ skill: HubSkill) -> InstallKey? {
        guard let connectionID, let profile = state.selectedStaff?.profile else { return nil }
        return InstallKey(connectionID: connectionID, profile: profile, identifier: skill.identifier)
    }

    func hubItem(_ skill: HubSkill) -> SkillItem {
        let text = officialText(skill.identifier) ?? raw.notes[skill.identifier]
        let korean = state.language == .korean
        let entry = installedEntry(for: skill)
        var mark = SkillInstallMark.none
        let run = runKey(skill).flatMap { runs[$0] }
        if run?.stage == .running {
            mark = .installing
        } else if run?.stage == .checking {
            mark = .checking
        } else if inLedger(skill) {
            mark = entry.map { $0.enabled ? .installed : .disabled } ?? .checking
        } else if case .done(let outcome) = run?.stage, case .blocked = outcome {
            mark = .blocked
        } else if case .done(let outcome) = run?.stage, outcome == .conflict || outcome == .otherSource {
            mark = .conflict
        } else if raw.listsLoaded, nameTaken(skill) {
            mark = .conflict
        }
        return SkillItem(
            id: SkillItem.hubID(skill.identifier), identifier: skill.identifier, name: skill.name,
            title: korean ? (text?.title ?? skill.name) : skill.name,
            summary: korean ? (text?.does ?? skill.description) : skill.description,
            needsTranslation: korean && text == nil, origin: .hub, trust: trust(skill.trustLevel),
            sourceLabel: skill.source == "official" ? nil : sourceLabel(skill.source), mark: mark,
            enabled: entry?.enabled, locked: entry?.locked ?? false,
            hasUpdate: raw.updates.contains { $0.identifier == skill.identifier },
            toggling: entry.map { raw.toggling.contains($0.name) } ?? false)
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

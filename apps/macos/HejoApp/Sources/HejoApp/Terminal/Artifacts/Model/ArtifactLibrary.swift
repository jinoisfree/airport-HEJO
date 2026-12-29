import Foundation
import HejoCore
import Observation

/// 아티팩트 화면의 상태 하나. 메모리에만 두고 연결이 바뀌면 비운다.
/// 처리(지우기·묶음)와 만들기·다시 쓰기는 `ArtifactLibrary+Actions.swift`에 있다.
@MainActor @Observable
final class ArtifactLibrary: ArtifactScreenModel {
    nonisolated static let pageSize = 40
    /// 다시 읽을 때 이미 펼친 만큼 이어 읽는 최대 개수.
    static let refreshDepth = 200
    /// 메모리에 두는 판 내용의 수.
    static let contentLimit = 30
    /// 검색 입력이 멎었다고 보는 시간.
    static let searchDelay = Duration.milliseconds(250)
    /// 이벤트를 하나로 모으는 시간.
    static let eventDelay = Duration.milliseconds(300)

    @ObservationIgnored weak var host: (any ArtifactHost)?
    /// 기다리기. 시험은 바로 끝나거나 붙잡아 두는 것으로 바꾼다.
    @ObservationIgnored private let pause: @Sendable (Duration) async -> Void

    init(host: (any ArtifactHost)?, pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.host = host
        self.pause = pause
    }

    private(set) var phase: ArtifactPhase = .loading
    var query = ArtifactQuery() {
        didSet { if !settingQuery { queryChanged(from: oldValue) } }
    }
    private(set) var items: [Artifact] = []
    private(set) var total = 0
    private(set) var belt = ArtifactBelt()
    private(set) var counts = ArtifactCounts()
    private(set) var collections: [ArtifactCollection] = []
    private(set) var hasMore = false
    var selection: Set<String>? {
        didSet { if (selection == nil) != (oldValue == nil) { arrange() } }
    }
    var notice: ArtifactNotice?
    var gates: [ArtifactGate] { host?.artifactGates ?? [] }
    private(set) var opened: ArtifactDetail?
    private(set) var shownVersion: ArtifactContent?
    private(set) var openingID: String?
    private(set) var openError: String?
    var quote: String?
    /// 상세와 목록 가운데 하나라도 고치는 중이라고 하면 그렇게 본다.
    var working: ArtifactRequest? {
        guard let opened else { return nil }
        return opened.working ?? requests.first { $0.artifactID == opened.artifact.id && $0.state == .working }
    }
    var reviseLock: String? {
        guard let opened else { return nil }
        if let block = opened.reviseBlock { return ArtifactLibraryText.reviseLock(block) }
        return working == nil ? nil : ArtifactLibraryText.revising
    }
    var editing: ArtifactEditDraft?
    private(set) var leavePending = false

    // MARK: 안쪽 상태

    /// 서버가 준 순서 그대로의 목록. `items`는 여기서 벨트에 있는 것을 뺀 것이다.
    private(set) var pageItems: [Artifact] = []
    private(set) var unread: [Artifact] = []
    private(set) var requests: [ArtifactRequest] = []
    /// 지금 목록이 어떤 조건으로 읽은 것인가. 읽은 적이 없으면 `nil`.
    private var loadedQuery: ArtifactQuery?
    /// 연 순간의 화면 순서. 열면 벨트에서 빠지므로 이전·다음은 이것으로 움직인다.
    private var stepOrder: [String] = []

    /// 이어 읽을 때도 첫 쪽과 같은 조건을 보낸다(직원 이름이 그 사이 바뀔 수 있다).
    @ObservationIgnored private var sentQuery = ArtifactQuery()
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var settingQuery = false
    @ObservationIgnored private var serverKey: String?
    /// 서버가 바뀔 때마다 는다. 앞 서버의 응답을 버린다.
    @ObservationIgnored private(set) var epoch = 0
    // 세대 번호: 늦게 온 응답이 새 상태를 덮지 않게 한다.
    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var openGeneration = 0
    @ObservationIgnored private var showGeneration = 0
    @ObservationIgnored private var detailGeneration = 0
    /// 상세를 바꾼 저장의 수. 읽는 사이 늘었으면 다시 읽는다.
    @ObservationIgnored private var writes = 0
    /// 개수를 담은 읽기의 번호와, 화면에 반영한 마지막 번호.
    @ObservationIgnored private var readNumber = 0
    @ObservationIgnored private var countsApplied = 0
    /// 읽는 중인 목록의 세대.
    @ObservationIgnored private var readingList: Int?
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var moreTask: (generation: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var queryTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var eventTopics: Set<String> = []
    @ObservationIgnored private var eventArtifacts: Set<String> = []
    @ObservationIgnored private var contents: [ArtifactContent] = []
    @ObservationIgnored private var seeing: Set<String> = []
    /// 목록에서 본 직원. 프로젝트를 떠난 직원도 이름으로 찾게 한다.
    @ObservationIgnored private var seenProfiles: Set<String> = []
    @ObservationIgnored private var pendingLeave: (@MainActor (ArtifactLibrary) async -> Void)?
    @ObservationIgnored private var saving = false

    /// 부를 수 있는 서버. 끊겼으면 `nil`.
    var connectedServer: (any ArtifactServing)? { host?.isArtifactOnline == true ? host?.artifactServer : nil }
    private var isReading: Bool { readingList == listGeneration }

    // MARK: 이름

    func people(in projectID: String) -> [ArtifactPerson] { host?.artifactPeople(in: projectID) ?? [] }
    func personName(_ profile: String) -> String { host?.artifactPersonName(profile) ?? profile }
    func topicChoices() async -> [ArtifactTopicChoice] { await host?.artifactTopicChoices() ?? [] }

    // MARK: 목록

    func refresh() async {
        adoptServer()
        queryTask?.cancel()
        listGeneration += 1
        let generation = listGeneration
        readingList = generation
        // 부른 화면이 사라져도 읽기는 끝까지 한다.
        let task = Task {
            await self.readList(generation)
            if self.readingList == generation { self.readingList = nil }
        }
        listTask = task
        await task.value
    }

    func reconnect() async {
        guard connectedServer == nil else { return await refresh() }
        host?.reconnectArtifacts()
    }

    func artifacts(_ ids: [String]) async -> [Artifact] {
        let epoch = epoch
        var found = Dictionary(loadedArtifacts(ids).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in ids where found[id] == nil {
            guard let server = connectedServer else { break }
            let artifact = try? await server.artifact(id: id).artifact
            guard epoch == self.epoch else { return [] }
            found[id] = artifact
        }
        return ids.compactMap { found[$0] }
    }

    func loadMore() async {
        guard let wanted = loadedQuery, wanted == Self.plain(query) else { return }
        // 이어 읽는 사이 목록을 새로 읽었으면 새 목록에서 한 번 더 한다.
        for _ in 0..<2 {
            if isReading { await listTask?.value }
            guard hasMore, loadedQuery == wanted else { return }
            let generation = listGeneration
            if moreTask?.generation != generation {
                moreTask = (generation, Task { await self.readMore(generation) })
            }
            await moreTask?.task.value
            if generation == listGeneration { return }
        }
    }

    /// 비교와 요청에 쓰는 모양: 검색어의 앞뒤 공백을 떼고, 직원은 보낼 때 채운다.
    private static func plain(_ query: ArtifactQuery) -> ArtifactQuery {
        var plain = query
        plain.search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        plain.profiles = []
        return plain
    }

    private func queryChanged(from old: ArtifactQuery) {
        let new = Self.plain(query)
        var typed = Self.plain(old)
        guard new != typed else { return }
        typed.search = new.search
        let isTyping = typed == new
        listGeneration += 1
        // 다른 목록에서는 앞에서 고른 것이 보이지 않는다. 순서만 바꾸면 그대로 둔다.
        var sorted = Self.plain(old)
        sorted.sort = new.sort
        if selection != nil, sorted != new { selection = [] }
        if !isTyping, connectedServer != nil { phase = .loading }
        arrange()
        queryTask?.cancel()
        queryTask = Task { [weak self, pause] in
            if isTyping { await pause(Self.searchDelay) }
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    /// 다시 읽지 않고 조건만 바꾼다.
    private func setQuery(_ new: ArtifactQuery) {
        settingQuery = true
        query = new
        settingQuery = false
    }

    /// 거르기와 검색을 지우고 처음부터 읽는다(정렬은 남긴다).
    func clearFilters() async {
        setQuery(ArtifactQuery(sort: query.sort))
        await refresh()
    }

    /// 이름이 검색어에 걸린 직원.
    private func profiles(matching search: String) -> [String] {
        guard !search.isEmpty else { return [] }
        var names: [String: String] = [:]
        for profile in seenProfiles { names[profile] = personName(profile) }
        for gate in gates { for person in people(in: gate.id) { names[person.profile] = person.name } }
        return names.filter { $0.value.range(of: search, options: .caseInsensitive) != nil }.keys.sorted()
    }

    private func readList(_ generation: Int) async {
        guard generation == listGeneration else { return }
        let plain = Self.plain(query)
        guard let server = connectedServer else {
            phase = .offline
            dropOtherList(for: plain)
            return
        }
        if loadedQuery != plain { phase = .loading }
        guard ArtifactLimits.count(plain.search) <= ArtifactLimits.search else {
            phase = .failed("검색어는 \(ArtifactLimits.search)자까지 쓸 수 있어요")
            return
        }
        var sent = plain
        sent.profiles = profiles(matching: plain.search)
        readNumber += 1
        let number = readNumber
        let depth = loadedQuery == plain ? min(pageItems.count, Self.refreshDepth) : 0
        do {
            async let claimed = Self.readUnread(server, wanted: plain.isUnfiltered)
            let first = try await server.artifacts(sent, limit: Self.pageSize, after: nil)
            let unread = try await claimed
            let onBelt = Set(unread.map(\.id))
            var found = first.items
            var after = first.page.after
            // 펼쳐 둔 목록이 줄어들거나 모두 벨트에 가려 비지 않게 이어 읽는다. 중간에 실패하면 읽은 데까지 보인다.
            while let next = after, found.count < depth || found.allSatisfy({ onBelt.contains($0.id) }), generation == listGeneration,
                  let page = try? await server.artifacts(sent, limit: Self.pageSize, after: next) {
                found += page.items
                after = page.page.after
            }
            guard generation == listGeneration else { return }
            loadedQuery = plain
            sentQuery = sent
            pageItems = Self.unique(found)
            self.unread = Self.unique(unread)
            total = first.total
            setCursor(after)
            apply(first, number: number)
            arrange()
            phase = connectedServer == nil ? .offline : .ready
        } catch {
            guard generation == listGeneration else { return }
            phase = ArtifactLibraryText.phase(for: error)
            dropOtherList(for: plain)
        }
    }

    /// 새 조건으로 읽지 못했으면 앞 조건의 목록을 그 조건의 것처럼 두지 않는다. 순서만 바꿨으면 같은 것들이므로 둔다.
    private func dropOtherList(for wanted: ArtifactQuery) {
        guard var sorted = loadedQuery else { return }
        sorted.sort = wanted.sort
        guard sorted != wanted else { return }
        loadedQuery = nil
        pageItems = []
        total = 0
        setCursor(nil)
        arrange()
    }

    private nonisolated static func readUnread(_ server: any ArtifactServing, wanted: Bool) async throws -> [Artifact] {
        guard wanted else { return [] }
        return try await server.artifacts(ArtifactQuery(scope: .unread), limit: pageSize, after: nil).items
    }

    private func readMore(_ generation: Int) async {
        defer { if moreTask?.generation == generation { moreTask = nil } }
        guard generation == listGeneration, let after = cursor else { return }
        guard let server = connectedServer else { phase = .offline; return }
        readNumber += 1
        let number = readNumber
        do {
            let page = try await server.artifacts(sentQuery, limit: Self.pageSize, after: after)
            guard generation == listGeneration else { return }
            pageItems = Self.unique(pageItems + page.items)
            total = page.total
            setCursor(page.page.after)
            apply(page, number: number)
            arrange()
        } catch {
            guard generation == listGeneration else { return }
            if case .cursorExpired? = error as? HejoError {
                await refresh()
            } else if ArtifactLibraryText.phase(for: error) == .offline {
                phase = .offline
            } else {
                notice = ArtifactNotice(ArtifactLibraryText.failure(error, "더 불러오지 못했어요"))
            }
        }
    }

    /// 배지와 벨트 수에 필요한 만큼만 읽는다(화면이 안 보일 때).
    private func readBadge() async {
        adoptServer()
        guard let server = connectedServer else { return }
        readNumber += 1
        let number = readNumber
        let epoch = epoch
        guard let page = try? await server.artifacts(ArtifactQuery(), limit: 1, after: nil), epoch == self.epoch else { return }
        apply(page, number: number)
        arrange()
        if phase == .offline { phase = loadedQuery == nil ? .loading : .ready }
    }

    private func reload() async {
        if isVisible { await refresh() } else { await readBadge() }
    }

    /// 거르기와 무관한 값. 먼저 시작한 읽기가 늦게 와도 덮지 않는다.
    private func apply(_ page: ArtifactPage, number: Int) {
        seenProfiles.formUnion(page.items.map(\.profile))
        guard number > countsApplied else { return }
        countsApplied = number
        counts = page.counts
        collections = page.collections
        requests = page.requests
    }

    private func setCursor(_ after: String?) {
        cursor = after
        hasMore = after != nil
    }

    /// 읽은 것을 벨트와 목록으로 나눈다.
    private func arrange() {
        let claims = selection == nil && Self.plain(query).isUnfiltered && loadedQuery?.isUnfiltered == true
        let nextBelt = claims ? ArtifactBelt(unread: unread, requests: requests) : ArtifactBelt()
        let onBelt = Set(nextBelt.unread.map(\.id))
        let nextItems = pageItems.filter { !onBelt.contains($0.id) }
        if belt != nextBelt { belt = nextBelt }
        if items != nextItems { items = nextItems }
    }

    static func unique(_ artifacts: [Artifact]) -> [Artifact] {
        var seen: Set<String> = []
        return artifacts.filter { seen.insert($0.id).inserted }
    }

    // MARK: 열어 보기

    func open(_ id: String, version: Int?) async {
        if postponed({ await $0.performOpen(id, version: version) }) { return }
        await performOpen(id, version: version)
    }

    func close() {
        if postponed({ $0.clearOpened() }) { return }
        clearOpened()
    }

    func canStep(_ offset: Int) -> Bool {
        guard let id = openingID ?? opened?.artifact.id else { return false }
        let order = knownOrder()
        guard let index = order.firstIndex(of: id) else { return false }
        return order.indices.contains(index + offset) || (offset > 0 && hasMore)
    }

    func step(_ offset: Int) async {
        if postponed({ await $0.performStep(offset) }) { return }
        await performStep(offset)
    }

    func show(version: Int) async {
        if postponed({ await $0.performShow(version) }) { return }
        await performShow(version)
    }

    func content(_ id: String, version: Int) async throws -> ArtifactContent {
        if let index = contents.firstIndex(where: { $0.artifactID == id && $0.version == version }) {
            let content = contents.remove(at: index)
            contents.append(content)
            return content
        }
        guard let server = connectedServer else { throw HejoError.connectionFailed(.refused) }
        let epoch = epoch
        let content = try await server.artifactContent(id: id, version: version)
        guard epoch == self.epoch else { throw CancellationError() }
        remember(content)
        return content
    }

    func file(_ id: String, version: Int) async throws -> (file: ArtifactFile, data: Data) {
        guard let server = connectedServer else { throw HejoError.connectionFailed(.refused) }
        let epoch = epoch
        let reply = try await server.artifactFile(id: id, version: version)
        guard epoch == self.epoch else { throw CancellationError() }
        return reply
    }

    private func remember(_ content: ArtifactContent) {
        contents.removeAll { $0.artifactID == content.artifactID && $0.version == content.version }
        contents.append(content)
        if contents.count > Self.contentLimit { contents.removeFirst(contents.count - Self.contentLimit) }
    }

    private func performOpen(_ id: String, version: Int?) async {
        adoptServer()
        openGeneration += 1
        let generation = openGeneration
        selection = nil
        if opened == nil || !stepOrder.contains(id) { stepOrder = belt.unread.map(\.id) + items.map(\.id) }
        openError = nil
        guard let server = connectedServer else {
            openingID = nil
            openError = ArtifactLibraryText.offline
            return
        }
        openingID = id
        do {
            let detail = try await server.artifact(id: id)
            guard generation == openGeneration else { return }
            remember(detail.latest)
            var shown = detail.latest
            if let version, version != shown.version {
                do {
                    shown = try await content(id, version: version)
                } catch where ArtifactLibraryText.code(error) == .versionNotFound {
                    notice = ArtifactNotice("그 판을 찾지 못해 최신 판을 보여요")
                }
                guard generation == openGeneration else { return }
            }
            detailGeneration += 1
            showGeneration += 1
            opened = detail
            setShown(shown)
            openingID = nil
            let seen = Task { await self.noteSeen(detail.artifact) }
            if let topicID = detail.artifact.topicID, detail.reviseBlock != .topicDeleted {
                _ = await host?.showArtifactTopic(topicID)
            }
            await seen.value
        } catch {
            guard generation == openGeneration else { return }
            openingID = nil
            openError = ArtifactLibraryText.failure(error, "열지 못했어요. 다시 시도해 주세요")
            if ArtifactLibraryText.code(error) == .notFound {
                stepOrder.removeAll { $0 == id }
                await refresh()
            }
        }
    }

    func clearOpened() {
        openGeneration += 1
        showGeneration += 1
        detailGeneration += 1
        opened = nil
        shownVersion = nil
        openingID = nil
        openError = nil
        quote = nil
        stepOrder = []
    }

    /// 붙잡아 둔 순서에, 그 뒤로 목록에 이어진 것을 붙인다.
    private func knownOrder() -> [String] {
        let ids = pageItems.map(\.id)
        let start = stepOrder.last.flatMap { ids.lastIndex(of: $0) }.map { $0 + 1 } ?? 0
        let known = Set(stepOrder)
        return stepOrder + ids[start...].filter { !known.contains($0) }
    }

    private func performStep(_ offset: Int) async {
        guard let id = openingID ?? opened?.artifact.id else { return }
        let generation = openGeneration
        while true {
            stepOrder = knownOrder()
            guard let index = stepOrder.firstIndex(of: id), index + offset >= 0 else { return }
            if index + offset < stepOrder.count {
                await performOpen(stepOrder[index + offset], version: nil)
                return
            }
            guard hasMore else { return }
            let known = pageItems.count
            await loadMore()
            guard generation == openGeneration, pageItems.count > known else { return }
        }
    }

    private func performShow(_ version: Int) async {
        guard let detail = opened else { return }
        showGeneration += 1
        let generation = showGeneration
        if version == detail.latest.version {
            setShown(detail.latest)
            await noteSeen(detail.artifact)
            return
        }
        do {
            let shown = try await content(detail.artifact.id, version: version)
            guard generation == showGeneration else { return }
            setShown(shown)
        } catch {
            guard generation == showGeneration else { return }
            notice = ArtifactNotice(ArtifactLibraryText.failure(error, "그 판을 불러오지 못했어요"))
        }
    }

    /// 고른 부분은 그 판의 것이므로 판이 바뀌면 비운다.
    private func setShown(_ content: ArtifactContent) {
        if shownVersion?.artifactID != content.artifactID || shownVersion?.version != content.version { quote = nil }
        if shownVersion != content { shownVersion = content }
    }

    /// 열린 것의 상세를 다시 읽는다. 최신 판을 보던 중이면 새 판을 보인다.
    func reloadOpened() async {
        guard let id = opened?.artifact.id, let server = connectedServer else { return }
        detailGeneration += 1
        let number = detailGeneration
        do {
            var detail: ArtifactDetail
            var before: Int
            repeat {
                before = writes
                detail = try await server.artifact(id: id)
                guard number == detailGeneration else { return }
            } while before != writes
            let follows = showsLatest && editing == nil
            adopt(detail)
            if follows { await noteSeen(detail.artifact) }
        } catch {
            guard number == detailGeneration, ArtifactLibraryText.code(error) == .notFound, editing == nil else { return }
            clearOpened()
            notice = ArtifactNotice(ArtifactLibraryText.missing)
        }
    }

    /// 새 상세를 열린 것에 넣는다. 예전 판을 보고 있거나 고치는 중이면 보던 판을 그대로 둔다.
    private func adopt(_ detail: ArtifactDetail, showingLatest: Bool = false) {
        remember(detail.latest)
        guard opened?.artifact.id == detail.artifact.id else { return }
        let follows = showsLatest && editing == nil
        opened = detail
        if showingLatest { showGeneration += 1 }
        if showingLatest || follows { setShown(detail.latest) }
    }

    /// 이름·매일 갱신처럼 서버가 돌려준 상세를 넣는다.
    func adoptWritten(_ detail: ArtifactDetail, showingLatest: Bool = false) {
        writes += 1
        adopt(detail, showingLatest: showingLatest)
    }

    // MARK: 열어 본 표시

    /// 열어 봄을 알리고 벨트와 배지에서 뺀다.
    private func noteSeen(_ artifact: Artifact) async {
        guard artifact.isUnread, artifact.trashedAt == nil, let server = connectedServer,
              seeing.insert(artifact.id).inserted else { return }
        defer { seeing.remove(artifact.id) }
        let epoch = epoch
        let reads = readNumber
        let overlapped = isReading
        guard let done = try? await server.batchArtifacts(.open, ids: [artifact.id], collectionID: nil),
              epoch == self.epoch, done.contains(artifact.id) else { return }
        dropUnread([artifact.id])
        if overlapped || reads != readNumber {
            // 그 사이의 읽기가 열기 전의 것인지 알 수 없다.
            await reload()
        } else {
            counts.unread = max(0, counts.unread - 1)
            countsApplied = readNumber
        }
    }

    func dropUnread(_ ids: Set<String>) {
        unread.removeAll { ids.contains($0.id) }
        for index in pageItems.indices where ids.contains(pageItems[index].id) {
            pageItems[index].openedVersion = pageItems[index].version
        }
        if let artifact = opened?.artifact, ids.contains(artifact.id) { opened?.artifact.openedVersion = artifact.version }
        arrange()
    }

    // MARK: 직접 고치기

    /// 쓰던 글이 있으면 떠나는 동작을 미루고 `true`를 준다. 고치지 않은 글은 그냥 닫는다.
    func postponed(_ action: @escaping @MainActor (ArtifactLibrary) async -> Void) -> Bool {
        guard editing?.isDirty == true else {
            editing = nil
            return false
        }
        pendingLeave = action
        leavePending = true
        return true
    }

    func resolveLeave(discard: Bool) async {
        let action = pendingLeave
        pendingLeave = nil
        leavePending = false
        guard discard else { return }
        editing = nil
        await action?(self)
    }

    func beginEditing() {
        if postponed({ $0.startEditing() }) { return }
        startEditing()
    }

    private func startEditing() {
        guard let opened, let shownVersion, showsLatest, [.document, .table].contains(shownVersion.kind) else { return }
        guard opened.artifact.trashedAt == nil else {
            notice = ArtifactNotice(ArtifactLibraryText.trashed)
            return
        }
        editing = ArtifactEditDraft(
            artifactID: shownVersion.artifactID, kind: shownVersion.kind, baseVersion: shownVersion.version,
            original: shownVersion.content, text: shownVersion.content)
    }

    func cancelEditing() {
        _ = postponed { _ in }
    }

    func saveEdit() async -> ArtifactSaveResult {
        guard !saving else { return .failed("저장하고 있어요") }
        guard let draft = editing else { return .failed("저장할 글이 없어요") }
        guard draft.isDirty else {
            editing = nil
            return .saved
        }
        guard draft.overLimit == 0 else { return failedSave("\(draft.overLimit)자를 줄여야 저장할 수 있어요") }
        guard !draft.text.allSatisfy(\.isWhitespace) else { return failedSave("내용을 비워 둘 수 없어요") }
        guard let server = connectedServer else { return failedSave(ArtifactLibraryText.offline) }
        saving = true
        defer { saving = false }
        let epoch = epoch
        do {
            let detail = try await server.addArtifactVersion(
                id: draft.artifactID, baseVersion: draft.baseVersion, edit: .content(draft.text))
            guard epoch == self.epoch else { return .failed(ArtifactLibraryText.offline) }
            if var rest = editing, rest.artifactID == draft.artifactID, rest.text != draft.text {
                // 저장하는 사이 더 쓴 글은 새 판을 바탕으로 이어 쓴다.
                rest.original = draft.text
                rest.baseVersion = detail.artifact.version
                editing = rest
            } else if editing?.artifactID == draft.artifactID {
                editing = nil
            }
            adoptWritten(detail, showingLatest: true)
            let isNew = detail.artifact.version != draft.baseVersion
            notice = ArtifactNotice(isNew ? "\(detail.artifact.version)판으로 저장했어요" : "바뀐 내용이 없어요")
            refreshLater()
            return .saved
        } catch {
            guard epoch == self.epoch else { return .failed(ArtifactLibraryText.offline) }
            switch ArtifactLibraryText.code(error) {
            case .versionConflict:
                await reloadOpened()
                notice = ArtifactNotice(ArtifactLibraryText.conflict)
                return .conflict(latest: ArtifactLibraryText.latestVersion(error) ?? opened?.artifact.version ?? draft.baseVersion + 1)
            case .busy:
                await reloadOpened()
                notice = ArtifactNotice(ArtifactLibraryText.failure(error, ""))
                return .busy
            default:
                return failedSave(ArtifactLibraryText.failure(error, "저장하지 못했어요. 쓰던 글은 그대로 있어요"))
            }
        }
    }

    private func failedSave(_ text: String) -> ArtifactSaveResult {
        notice = ArtifactNotice(text)
        return .failed(text)
    }

    func revert(to version: Int) async {
        if postponed({ await $0.performRevert(version) }) { return }
        await performRevert(version)
    }

    private func performRevert(_ version: Int) async {
        guard !saving, let artifact = opened?.artifact else { return }
        guard let server = connectedServer else {
            notice = ArtifactNotice(ArtifactLibraryText.offline)
            return
        }
        saving = true
        defer { saving = false }
        let epoch = epoch
        do {
            let detail = try await server.addArtifactVersion(id: artifact.id, baseVersion: artifact.version, edit: .revert(to: version))
            guard epoch == self.epoch else { return }
            adoptWritten(detail, showingLatest: true)
            let isNew = detail.artifact.version != artifact.version
            notice = ArtifactNotice(isNew ? "\(version)판 내용으로 \(detail.artifact.version)판을 만들었어요" : "지금 판과 내용이 같아요")
            refreshLater()
        } catch {
            guard epoch == self.epoch else { return }
            notice = ArtifactNotice(ArtifactLibraryText.failure(error, "되돌리지 못했어요"))
            if ArtifactLibraryText.code(error) != nil { await reloadOpened() }
        }
    }

    /// 결과를 먼저 돌려주고 목록은 뒤에서 다시 읽는다.
    func refreshLater() {
        Task { await self.refresh() }
    }

    // MARK: 연결

    /// 서버가 달라졌으면 앞 서버의 것을 비운다.
    private func adoptServer() {
        let key = host?.artifactServerKey
        guard key != serverKey else { return }
        let hadServer = serverKey != nil
        serverKey = key
        if hadServer { wipe() }
    }

    private func wipe() {
        epoch += 1
        listGeneration += 1
        queryTask?.cancel()
        eventTask?.cancel()
        eventTask = nil
        eventTopics = []
        eventArtifacts = []
        setQuery(ArtifactQuery())
        loadedQuery = nil
        pageItems = []
        unread = []
        requests = []
        seenProfiles = []
        contents = []
        total = 0
        counts = ArtifactCounts()
        countsApplied = readNumber
        collections = []
        setCursor(nil)
        selection = nil
        arrange()
        notice = nil
        editing = nil
        pendingLeave = nil
        leavePending = false
        clearOpened()
        phase = .loading
        ArtifactWebSnapshot.clear()
    }

    // MARK: 터미널이 부르는 것

    /// 연결 상태나 서버가 바뀌었다. `artifactServerKey`가 달라졌으면 비우고 다시 읽는다.
    func connectionChanged() async {
        adoptServer()
        guard connectedServer != nil else {
            phase = .offline
            return
        }
        await reload()
        if isVisible { await reloadOpened() }
    }

    /// 서버 이벤트. 직원 답이 끝나면 목록을, 열린 것의 답이면 상세도 다시 읽는다.
    func handle(_ event: HejoEvent) {
        guard case .messageCompleted(let data) = event else { return }
        let made = data.message.artifacts ?? []
        // 읽는 중이면 그 응답이 이 답보다 앞선 것일 수 있어 다시 읽는다.
        guard !made.isEmpty || isReading || working?.topicID == data.topicID
                || requests.contains(where: { $0.topicID == data.topicID }) else { return }
        eventTopics.insert(data.topicID)
        eventArtifacts.formUnion(made.map(\.artifactID))
        guard eventTask == nil else { return }
        eventTask = Task { [weak self, pause] in
            await pause(Self.eventDelay)
            guard !Task.isCancelled else { return }
            await self?.readAfterEvents()
        }
    }

    private func readAfterEvents() async {
        let topics = eventTopics
        let artifacts = eventArtifacts
        eventTask = nil
        eventTopics = []
        eventArtifacts = []
        // 상세를 먼저 읽는다. 새 판을 바로 보았으면 벨트에 올라왔다 빠지지 않는다.
        if isVisible, let artifact = opened?.artifact,
           artifacts.contains(artifact.id) || artifact.topicID.map(topics.contains) == true {
            await reloadOpened()
        }
        await reload()
    }

    /// 아티팩트 화면에서 보내는 글에 붙일 맥락과 받는 직원. 붙일 것이 없으면 `nil`.
    func outgoing(topicID: String) -> (context: ArtifactContext, profile: String)? {
        guard isVisible, let artifact = opened?.artifact, artifact.topicID == topicID, reviseLock == nil else {
            return nil
        }
        let picked = quote.map { String(String.UnicodeScalarView($0.unicodeScalars.prefix(ArtifactLimits.quote))) }
        let isBlank = picked?.allSatisfy(\.isWhitespace) ?? true
        // 예전 판을 보고 있어도 직원은 최신 판을 고친다. 옛 판을 보내면 그 뒤에 고친 내용이 새 판에서 빠진다.
        return (.revise(artifactID: artifact.id, version: artifact.version, quote: isBlank ? nil : picked), artifact.profile)
    }

    /// `outgoing`의 맥락을 글에 실었다: 다음 글에 또 붙지 않게 고른 부분을 비운다. 보내지 못하면 `returnQuote`로 되돌린다.
    func takeQuote() -> String? {
        defer { quote = nil }
        return quote
    }

    /// 보내지 못한 글이 가져간 고른 부분을 되돌린다. 그 사이 다른 곳을 골랐거나 다른 결과물·판을 열었으면 두지 않는다.
    /// 되돌렸으면 `true`.
    func returnQuote(_ taken: String?, of context: ArtifactContext?) -> Bool {
        guard quote == nil, let taken, case .revise(let id, let version, _)? = context,
              let artifact = opened?.artifact, artifact.id == id, artifact.version == version else { return false }
        quote = taken
        return true
    }

    /// `outgoing`을 붙인 글이 서버에 닿았다: '고치는 중'을 읽는다.
    func sent() {
        Task {
            await self.refresh()
            await self.reloadOpened()
        }
    }

    /// 화면이 나타나 있는가. 보이지 않을 때도 배지 수는 맞게 둔다.
    var isVisible = false {
        didSet {
            guard isVisible, !oldValue else { return }
            // 안 보이는 동안에는 배지만 맞춰 두었다.
            Task {
                await self.refresh()
                await self.reloadOpened()
            }
        }
    }
}

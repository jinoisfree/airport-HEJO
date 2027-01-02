import Foundation
import HejoCore
import Observation

/// 출발 안내판에서 고르는 탭. 묶지 않는 주제(시크릿·고객)는 '전체'에만 보인다.
enum TopicTab: Hashable {
    case all, ungrouped, group(String)

    var membership: TopicMembership? {
        switch self {
        case .all: nil
        case .ungrouped: .ungrouped
        case .group(let id): .group(id)
        }
    }
}

/// 주제 묶음(계약 6절): 묶음과 프로젝트의 주제 전부를 읽고, 찾고, 옮기고, 편집한다. 소속의 원본은 서버이고 여기는 메모리의 사본이다.
/// 묶음 탭이나 찾기를 쓰지 않는 동안에는 주제를 더 읽지 않아 안내판의 편명 페이지가 그대로 쓰인다.
@MainActor @Observable final class TopicGroupDesk {
    static let pageSize = 100
    /// 이보다 많으면 줄을 고르고 찾는 데 필요한 값만 남긴다.
    static let fullRowLimit = 300
    static let moveLimit = 200
    static let batchSize = 20

    private(set) var projectID: String?
    /// 서버가 묶음을 아는가. 아직 모르면 `nil`이다. 인증·통신 오류로는 정하지 않는다.
    private(set) var isSupported: Bool?
    private(set) var overview: TopicGroupOverview?
    private(set) var failure: String?
    private(set) var tab = TopicTab.all
    private(set) var search = ""
    var isSearching = false
    private(set) var searchFocusRequest = 0

    func requestSearchFocus() {
        isSearching = true
        searchFocusRequest += 1
    }
    /// 다 읽었거나 읽는 중인 주제. 보관한 것은 없다.
    private(set) var rows: [String: Topic] = [:]
    private(set) var isComplete = false
    private(set) var isReading = false
    private(set) var readFailure: String?
    /// 옮기기·편집·분류 요청이 오가는 중이다.
    private(set) var isBusy = false

    /// 묶음 이벤트에는 바뀐 주제 번호가 없다. 일반 목록에서는 읽어 둔 주제까지의 소속만 확인한다.
    @ObservationIgnored var loadedIDs: @MainActor () -> Set<String> = { [] }
    @ObservationIgnored var onChange: (@MainActor ([String: TopicMembership]) -> Void)?
    @ObservationIgnored var gathering: Duration = .milliseconds(300)
    @ObservationIgnored private var plugin: PluginClient?
    /// 프로젝트나 연결이 바뀌면 앞의 응답을 버린다.
    @ObservationIgnored private var generation = 0
    /// 처음부터 다시 읽으면 읽던 것을 버린다.
    @ObservationIgnored private var readRun = 0
    @ObservationIgnored private var after: String?
    /// 읽는 동안 이벤트로 바뀐 주제. `nil`이면 빠진 것이다.
    @ObservationIgnored private var changed: [String: Topic?] = [:]
    /// 옮기기 전에 떠난 `topic.updated`가 소속을 되돌리지 못하게 한다. 그 판의 묶음 이벤트가 오면 지난 일이다.
    @ObservationIgnored private var moved: [String: (revision: Int, membership: TopicMembership)] = [:]
    @ObservationIgnored private var dueRevision = 0
    @ObservationIgnored private var due: Task<Void, Never>?
    /// 결과를 모르는 분류 요청의 번호. 다시 누르면 같은 번호로 보내 두 번 시작하지 않는다.
    @ObservationIgnored private var pendingRequest: (project: String, id: String)?
    @ObservationIgnored private var keys: [String: (title: String, key: String)] = [:]

    var groups: [TopicGroup] { overview?.groups ?? [] }
    var hasSearch: Bool { !Self.key(search).isEmpty }
    /// 탭이나 찾기로 줄을 골라 보이는 중이다.
    var isNarrowed: Bool { tab != .all || hasSearch }

    // MARK: 읽기

    func open(projectID id: String, plugin client: PluginClient) {
        guard projectID != id || plugin?.connectionID != client.connectionID else { return }
        reset()
        projectID = id
        plugin = client
        readGroups()
    }

    func reset() {
        generation += 1
        due?.cancel()
        due = nil
        (projectID, plugin, isSupported, overview, failure) = (nil, nil, nil, nil, nil)
        (tab, search, isSearching) = (.all, "", false)
        (rows, isComplete, isReading, readFailure, after) = ([:], false, false, nil, nil)
        (isBusy, dueRevision, changed, moved, keys) = (false, 0, [:], [:], [:])
    }

    /// 이벤트를 놓쳤을 수 있을 때(다시 연결, 판이 어긋남) 서버 기준으로 맞춘다. 보이던 것은 새 값이 올 때까지 둔다.
    func refresh() {
        guard projectID != nil else { return }
        moved = [:]
        readGroups()
        if isComplete || !rows.isEmpty { readRows(again: true) } else if isNarrowed { readRows() }
    }

    private func readGroups() {
        guard let plugin, let projectID else { return }
        let run = generation
        failure = nil
        Task {
            do {
                let value = try await plugin.topicGroups(projectID: projectID)
                guard run == generation else { return }
                take(value)
            } catch {
                guard run == generation, !(error is CancellationError) else { return }
                if (error as? HejoError)?.isUnsupportedByServer == true || Self.isInvalid(error) {
                    isSupported = false
                    if tab != .all { tab = .all }
                } else {
                    failure = Self.text(error)
                }
            }
        }
    }

    /// 늦게 온 옛 응답은 버린다. 없어진 묶음을 보고 있었으면 전체로 돌아간다.
    private func take(_ value: TopicGroupOverview) {
        guard value.revision >= overview?.revision ?? 0 else { return }
        isSupported = true
        failure = nil
        if overview != value { overview = value }
        if case .group(let id) = tab, !value.groups.contains(where: { $0.id == id }) { tab = .all }
    }

    /// 프로젝트의 주제를 끝까지 읽는다. 처음이면 읽는 대로 보이고, 실패한 쪽부터 잇는다. `again`이면 끝까지 읽은 뒤 한 번에 바꾼다.
    private func readRows(again: Bool = false) {
        guard let plugin, let projectID, again || (!isReading && !isComplete) else { return }
        readRun += 1
        let (run, mine) = (generation, readRun)
        let replaces = again && isComplete
        isReading = true
        readFailure = nil
        changed = [:]
        if again { after = nil }
        Task {
            var fresh: [String: Topic] = [:]
            var cursor = after
            do {
                repeat {
                    let page = try await plugin.topics(projectID: projectID, limit: Self.pageSize, after: cursor, filter: .all)
                    guard run == generation, mine == readRun else { return }
                    cursor = page.page.after
                    for topic in page.items where !topic.archived { fresh[topic.id] = topic }
                    for (id, topic) in changed { fresh[id] = topic }
                    for (id, note) in moved { fresh[id]?.membership = note.membership }
                    if !replaces {
                        put(rows.merging(fresh) { _, new in new }.filter { changed[$0.key] != .some(nil) })
                        after = cursor
                    }
                } while cursor != nil
                if replaces { put(fresh) }
                isComplete = true
                sendMemberships(rows)
            } catch {
                guard run == generation, mine == readRun else { return }
                readFailure = Self.text(error)
            }
            isReading = false
            after = isComplete ? nil : after
        }
    }

    private func sendMemberships(_ topics: [String: Topic]) {
        let ids = loadedIDs()
        onChange?(topics.filter { ids.contains($0.key) }.compactMapValues(\.membership))
    }

    /// 탭·찾기의 전체 목록을 따로 쌓지 않는다. 읽는 도중 탭을 열면 그 읽기의 결과를 쓴다.
    private func refreshMemberships() {
        if isComplete || isReading || !rows.isEmpty || isNarrowed {
            readRows(again: true)
            return
        }
        guard let plugin, let projectID else { return }
        readRun += 1
        let (run, mine) = (generation, readRun)
        var remaining = loadedIDs()
        guard !remaining.isEmpty else { return }
        Task {
            var cursor: String?
            repeat {
                do {
                    let page = try await plugin.topics(projectID: projectID, limit: Self.pageSize, after: cursor, filter: .all)
                    guard run == generation, mine == readRun else { return }
                    var updates: [String: TopicMembership] = [:]
                    for topic in page.items where remaining.remove(topic.id) != nil {
                        updates[topic.id] = moved[topic.id]?.membership ?? topic.membership
                    }
                    onChange?(updates)
                    cursor = page.page.after
                } catch {
                    if run == generation, mine == readRun { readFailure = Self.text(error) }
                    return
                }
            } while cursor != nil && !remaining.isEmpty
        }
    }

    func retry() {
        if overview == nil || failure != nil { readGroups() }
        if isNarrowed { readRows() }
    }

    private func put(_ new: [String: Topic]) {
        rows = new.count > Self.fullRowLimit ? new.mapValues(Self.slim) : new
    }

    /// 열면 서버에서 다시 읽는 값(받는 직원, 푸시 승인 기록)을 버린다.
    private static func slim(_ topic: Topic) -> Topic {
        var row = topic
        (row.agents, row.defaultRecipient, row.offers, row.offerMessages, row.signRequest) = ([], nil, [], [:], nil)
        return row
    }

    // MARK: 고르기

    func select(_ new: TopicTab) {
        tab = new
        if isNarrowed { readRows() }
    }

    func find(_ text: String) {
        search = text
        // 읽지 못했으면 글자마다 다시 부르지 않는다. 사용자가 다시 시도한다.
        if hasSearch, readFailure == nil { readRows() }
    }

    func endSearch() { (search, isSearching) = ("", false) }

    /// 찾기와 이름 비교에 쓰는 글: NFC, 소문자, 공백 없음.
    static func key(_ text: String) -> String {
        String(text.precomposedStringWithCanonicalMapping.lowercased().filter { !$0.isWhitespace })
    }

    /// 탭과 찾기에 모두 맞는 주제. 이름이 맞는 묶음의 주제는 제목이 맞지 않아도 나온다.
    func matches(_ topics: [Topic]) -> [Topic] {
        let query = Self.key(search)
        var named: Set<TopicMembership> = []
        if !query.isEmpty, isSupported == true {
            named = Set(groups.filter { Self.key($0.name).contains(query) }.map { .group($0.id) })
            if Self.key(TopicGroupText.ungrouped).contains(query) { named.insert(.ungrouped) }
        }
        return topics.filter { topic in
            guard tab == .all || topic.membership == tab.membership else { return false }
            return query.isEmpty || topic.membership.map(named.contains) == true || searchKey(topic).contains(query)
        }
    }

    /// 찾는 말에는 줄바꿈이 없어 두 값을 이어도 섞이지 않는다.
    private func searchKey(_ topic: Topic) -> String {
        if let known = keys[topic.id], known.title == topic.title { return known.key }
        let key = Self.key(topic.title) + "\n" + Self.key(topic.flightCode)
        keys[topic.id] = (topic.title, key)
        return key
    }

    /// 묶음의 이름과 색. 묶음을 읽기 전이거나 묶지 않는 주제이면 없다.
    func label(of topic: Topic) -> TopicGroupLabel? {
        guard isSupported == true, let membership = topic.membership else { return nil }
        guard let group = groups.first(where: { $0.id == membership.groupID }) else { return .ungrouped }
        return TopicGroupLabel(name: group.name, colorKey: group.colorKey)
    }

    // MARK: 이벤트

    /// 옮기기 전에 떠난 이벤트의 옛 소속을 고친다.
    func corrected(_ event: HejoEvent) -> HejoEvent {
        guard case .topicUpdated(var data) = event, let note = moved[data.topic.id], data.topic.membership != nil else { return event }
        data.topic.membership = note.membership
        return .topicUpdated(data)
    }

    func apply(_ topic: Topic) {
        guard topic.projectID == projectID else { return }
        if isReading { changed[topic.id] = .some(topic.archived ? nil : topic) }
        if topic.archived { rows[topic.id] = nil } else if isComplete || rows[topic.id] != nil {
            rows[topic.id] = rows.count > Self.fullRowLimit ? Self.slim(topic) : topic
        }
    }

    func remove(_ id: String) {
        if isReading { changed[id] = .some(nil) }
        rows[id] = nil
    }

    func modify(_ id: String, _ body: (inout Topic) -> Void) {
        if var topic = rows[id] {
            body(&topic)
            rows[id] = topic
            if isReading { changed[id] = topic }
        }
    }

    /// 아는 판보다 클 때만, 연달아 온 것은 모아 한 번 다시 읽는다.
    func noted(_ data: TopicGroupsUpdatedData) {
        guard data.projectID == projectID, isSupported != false else { return }
        moved = moved.filter { $0.value.revision > data.revision }
        guard data.revision > max(overview?.revision ?? -1, dueRevision) else { return }
        dueRevision = data.revision
        guard due == nil else { return }
        let run = generation
        due = Task {
            try? await Task.sleep(for: gathering)
            guard run == generation, !Task.isCancelled else { return }
            due = nil
            guard dueRevision > overview?.revision ?? -1 else { return }
            readGroups()
            refreshMemberships()
        }
    }

    // MARK: 바꾸기

    /// 옮긴다. 응답이 오면 바로 보이고, 실패하면 아무것도 바꾸지 않고 이유를 돌려준다.
    func move(_ ids: [String], to groupID: String?) async -> String? {
        guard !ids.isEmpty else { return nil }
        guard ids.count <= Self.moveLimit else { return "한 번에 \(Self.moveLimit)개까지 옮길 수 있어요." }
        let run = generation
        if let problem = await change(.move(topicIDs: ids, groupID: groupID)) { return problem }
        guard run == generation else { return nil }
        let membership = TopicMembership(groupID: groupID)
        for id in ids {
            moved[id] = (overview?.revision ?? 0, membership)
            modify(id) { $0.membership = membership }
        }
        onChange?(Dictionary(uniqueKeysWithValues: ids.map { ($0, membership) }))
        return nil
    }

    func change(_ change: TopicGroupChange) async -> String? {
        await send { plugin, projectID, revision in
            try await plugin.changeTopicGroups(projectID: projectID, revision: revision, change)
        } done: { self.take($0) }
    }

    /// 사용자가 '분류 시작'을 눌렀을 때만 부른다.
    func classify() async -> String? {
        guard let projectID else { return nil }
        let id = pendingRequest?.project == projectID ? pendingRequest!.id : UUID().uuidString
        pendingRequest = (projectID, id)
        let problem = await send(conflict: "지금은 분류할 수 없어요. 이미 분류하고 있거나 헤드가 정리를 쉬고 있어요.") { plugin, projectID, revision in
            do { return try await plugin.classifyTopics(projectID: projectID, revision: revision, requestID: id) } catch {
                // 서버가 거절한 것은 시작되지 않았다. 답을 받지 못했을 때만 같은 번호로 다시 보낸다.
                if (error as? HejoError)?.serverMessage?.code != nil { self.pendingRequest = nil }
                throw error
            }
        } done: { job in
            self.pendingRequest = nil
            self.overview?.job = job
        }
        return problem
    }

    private func send<Value: Sendable>(
        conflict: String? = nil, _ call: (PluginClient, String, Int) async throws -> Value, done: (Value) -> Void
    ) async -> String? {
        guard let plugin, let projectID, let revision = overview?.revision, !isBusy else { return "묶음을 읽고 있어요. 잠시 뒤 다시 해 주세요." }
        let run = generation
        isBusy = true
        defer { if run == generation { isBusy = false } }
        do {
            let value = try await call(plugin, projectID, revision)
            if run == generation { done(value) }
            return nil
        } catch {
            guard run == generation else { return nil }
            switch (error as? HejoError)?.serverMessage?.code {
            case "revision_conflict":
                refresh()
                return "그사이 묶음이 바뀌었어요. 다시 읽었으니 한 번 더 골라 주세요."
            case "head_not_assigned": return "헤드를 지정한 뒤 분류할 수 있어요."
            case "conflict": return conflict ?? Self.text(error)
            case "invalid_request" where conflict == nil: return "쓸 수 없는 이름이거나 옮길 수 없는 주제예요."
            default: return Self.text(error)
            }
        }
    }

    private static func isInvalid(_ error: Error) -> Bool {
        if case .invalidRequest? = error as? HejoError { return true }  // 내장 금융 공간
        return false
    }

    private static func text(_ error: Error) -> String { TerminalErrorText.text(error) }
}

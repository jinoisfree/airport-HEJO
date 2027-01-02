import Foundation

extension Message {
    func isPart(of live: Message) -> Bool {
        replyPart && voice == nil && live.voice == nil && live.state == .streaming
            && deliveryID != nil && deliveryID == live.deliveryID && seq == live.seq
    }

    fileprivate func clearingPart(_ part: Message) -> Message {
        var next = self
        next.text = ""
        next.preludes = nil
        next.activities.removeAll { activity in part.activities.contains { $0.id == activity.id } }
        return next
    }
}

/// 페이지 요청. 커서는 불투명하므로 서버가 준 값을 그대로 돌려보낸다.
/// `before`는 표시 순서상 위쪽, `after`는 아래쪽 방향이다(계약 7절. 세 목록 모두 같은 뜻).
public struct PageRequest: Sendable, Equatable {
    public var limit: Int?
    public var before: String?
    public var after: String?

    public init(limit: Int? = nil, before: String? = nil, after: String? = nil) {
        self.limit = limit
        self.before = before
        self.after = after
    }
}

public struct PageLoaderConfiguration: Sendable, Equatable {
    /// 기본: 끝에서 이 항목 수 안으로 들어오면 다음 페이지를 미리 요청한다.
    public static let defaultPrefetchDistance = 8
    /// 기본: 메모리에 들고 있을 항목 수 상한. 넘으면 화면에서 먼 페이지부터 내린다.
    public static let defaultMaxRetainedItems = 300

    /// 요청 `limit`(`nil`이면 서버 기본).
    public var pageSize: Int?
    public var prefetchDistance: Int
    public var maxRetainedItems: Int
    /// 다 읽지 않은 주제 목록의 개수를 이벤트로 옮긴 뒤 서버의 개수를 다시 읽기까지 기다리는 시간. `nil`이면 읽지 않는다.
    public var countSyncDelay: Duration?

    public init(
        pageSize: Int? = nil,
        prefetchDistance: Int = PageLoaderConfiguration.defaultPrefetchDistance,
        maxRetainedItems: Int = PageLoaderConfiguration.defaultMaxRetainedItems,
        countSyncDelay: Duration? = nil
    ) {
        self.pageSize = pageSize
        self.prefetchDistance = max(0, prefetchDistance)
        self.maxRetainedItems = max(1, maxRetainedItems)
        self.countSyncDelay = countSyncDelay
    }
}

public enum PageLoadPhase: Sendable, Equatable {
    case idle
    /// 처음 불러오는 중(보이는 항목이 아직 없음).
    case loadingInitial
    /// 이미 보이는 내용을 둔 채 처음(최신)부터 다시 불러오는 중(새로 고침·커서 만료 복구).
    case reloading
    case loadingAbove
    case loadingBelow
}

public enum PageLoadDirection: Sendable, Equatable {
    /// 처음(최신)부터 불러오기.
    case initial
    case above
    case below
}

/// 마지막 페이지 요청 실패. 이미 보인 내용은 그대로이고, 사용자가 `retry()`를 부를 때까지 자동으로 다시 시도하지 않는다.
public struct PageLoadFailure: Sendable, Equatable {
    public let direction: PageLoadDirection
    public let error: HejoError
}

/// 화면이 읽는 로더 상태 스냅샷.
public struct PageLoaderState<Item: Sendable>: Sendable {
    /// 표시 순서로 이어 붙인 항목들.
    public var items: [Item] = []
    /// 위쪽(표시 순서상 앞)에 더 불러올 것이 있는가.
    public var hasMoreAbove = false
    /// 아래쪽에 더 불러올 것이 있는가.
    public var hasMoreBelow = false
    public var phase: PageLoadPhase = .idle
    public var failure: PageLoadFailure?
    /// 내용 전체가 교체될 때마다 늘어난다(처음 불러오기·새로 고침·커서 만료 복구). 스크롤 위치를 다시 잡는 신호.
    public var generation = 0
    /// 마지막으로 받은 `counts`(주제 목록의 `ALL/ACTIVE/DONE`).
    public var counts: TopicCounts?
    public var hasLoadedInitialPage = false
}

extension PageLoaderState: Equatable where Item: Equatable {}

/// 같은 대화창에서 로더가 교체돼도 서버·주제별 복구 조회 간격은 유지한다.
public struct ReplyReadClock: Sendable {
    public static var live: Self { Self() }
    typealias Interval = (next: ContinuousClock.Instant, delay: Duration)
    var intervals = LockedBox<[String: Interval]>([:])
    var topic = ""

    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void = {
        // 시스템의 타이머 묶음 지연이 3초 간격에 매번 누적되지 않게 한다.
        try await Task.sleep(until: $0, tolerance: .zero, clock: .continuous)
    }
}

/// 목록 하나(프로젝트·프로젝트별 주제·주제별 메시지)를 점진적으로 불러오는 제네릭 로더.
///
/// - 처음 한 페이지를 불러오고, 보이는 범위가 끝에서 `prefetchDistance` 안으로 들어오면 다음 페이지를 미리 요청한다.
/// - 같은 커서의 페이지는 중복 요청하지 않는다(요청은 한 번에 하나, 진행 중 호출은 무시).
/// - 보관 항목이 `maxRetainedItems`를 넘으면 화면에서 먼 쪽 페이지부터 통째로 내린다(내린 쪽은 다시 `hasMore`가 된다).
/// - `cursor_expired`를 받으면 이미 보이는 내용을 지우지 않고 처음(최신)부터 다시 불러와 교체한다.
/// - 페이지 요청이 실패하면 이미 보인 내용을 지키고 `failure`를 노출한다. 자동 재시도는 없다(`retry()`).
/// - 메모리 전용이다. 디스크에 아무것도 쓰지 않는다.
public actor PageLoader<Item: Identifiable & Sendable> where Item.ID: Sendable {
    public typealias Fetch = @Sendable (PageRequest) async throws -> Page<Item>

    private struct Segment {
        var items: [Item]
        /// 이 페이지 응답의 `page.before`/`page.after`.
        var before: String?
        var after: String?
    }

    /// 번호로 자리를 정하는 목록의 규칙. 메시지 목록에만 있고, 다른 목록은 `nil`이라 서버가 준 순서를 그대로 쓴다.
    private struct SeqRule {
        let seq: WritableKeyPath<Item, Int>
        let state: KeyPath<Item, MessageState>
        let cards: WritableKeyPath<Item, [ChoiceCard]?>
        let reply: WritableKeyPath<Item, Bool>

        init?() {
            guard let seq = \Message.seq as Any as? WritableKeyPath<Item, Int>,
                  let state = \Message.state as Any as? KeyPath<Item, MessageState>,
                  let cards = \Message.choiceCards as Any as? WritableKeyPath<Item, [ChoiceCard]?>,
                  let reply = \Message.choiceReply as Any as? WritableKeyPath<Item, Bool> else { return nil }
            self.seq = seq
            self.state = state
            self.cards = cards
            self.reply = reply
        }

        /// 늦은 페이지나 이벤트가 이미 끝난 선택을 다시 열거나 선택 답의 재시도 금지를 지우지 않게 한다.
        func retainChoices(in target: inout Item, from source: Item) {
            if source[keyPath: reply] { target[keyPath: reply] = true }
            guard let previous = source[keyPath: cards], let current = target[keyPath: cards] else { return }
            target[keyPath: cards] = current.map { card in
                guard card.state == .waiting,
                      let closed = previous.first(where: { $0.id == card.id && $0.state != .waiting }) else { return card }
                return closed
            }
        }

        /// 같은 글 둘을 합친다: 번호는 큰 쪽, 진행 중인 답은 더 큰 번호의 새 본문을 따른다.
        func joined(_ kept: Item, _ other: Item) -> Item {
            let useOther = kept[keyPath: state] == .streaming
                && (other[keyPath: state] != .streaming || other[keyPath: seq] > kept[keyPath: seq])
            var result = useOther ? other : kept
            retainChoices(in: &result, from: useOther ? kept : other)
            result[keyPath: seq] = max(kept[keyPath: seq], other[keyPath: seq])
            return result
        }
    }

    private let fetch: Fetch
    private let configuration: PageLoaderConfiguration
    private let rule = SeqRule()
    private var segments: [Segment] = []
    private var snapshot = PageLoaderState<Item>()
    private var viewport: (first: Item.ID, last: Item.ID)?
    private var requestInFlight = false
    private var recoveryCaptureID: UUID?
    private var capturedRecoveryPage: (generation: Int, page: Page<Item>)?
    private var removedDuringRequest: [Item.ID: @Sendable (inout TopicCounts, Item) -> Void] = [:]
    /// 요청 중에 알게 된 번호와 넣거나 옮긴 글(메시지 목록만). 늦은 응답 위에 다시 반영한다.
    private var seqDuringRequest: [Item.ID: Int] = [:]
    private var placedDuringRequest: [Item] = []
    /// 요청 중에 온 주제 이벤트. 늦은 응답 위에 다시 적용한다.
    private var changesDuringRequest: [@Sendable (isolated PageLoader<Item>) -> Void] = []
    // 정상 경로는 0부터 연속된 번호와 누적 길이만 추적한다. -1은 시작점을 모르는 답이다.
    var replyCursor: [Item.ID: (next: Int, bytes: Int)] = [:]
    var readingReplies = false
    private enum ReplyRead { case clean, awaitingPart, needed }
    private var replyRead = ReplyRead.clean
    private let replyClock: ReplyReadClock
    private var replyBefore: String?
    private(set) var replyRefresh: (deadline: ContinuousClock.Instant, task: Task<Void, Never>)?
    private var countSync: Task<Void, Never>?
    /// 개수를 고칠 때마다 오른다. 읽는 사이에 바뀐 개수를 옛 응답으로 덮지 않게 한다.
    private var countRevision = 0
    private var observers: [UUID: AsyncStream<PageLoaderState<Item>>.Continuation] = [:]

    public init(configuration: PageLoaderConfiguration = PageLoaderConfiguration(), fetch: @escaping Fetch) {
        self.init(configuration: configuration, replyClock: ReplyReadClock(), fetch: fetch)
    }

    init(configuration: PageLoaderConfiguration = PageLoaderConfiguration(), replyClock: ReplyReadClock,
         fetch: @escaping Fetch) {
        self.replyClock = replyClock
        self.configuration = configuration
        self.fetch = fetch
    }

    /// 지금 상태.
    public var state: PageLoaderState<Item> { snapshot }

    /// 상태가 바뀔 때마다 최신 스냅샷을 내는 스트림(구독 즉시 현재 상태를 한 번 낸다).
    public func states() -> AsyncStream<PageLoaderState<Item>> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PageLoaderState<Item>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.yield(snapshot)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    // MARK: 불러오기

    /// 처음 한 페이지를 불러온다. 이미 불러왔으면 아무것도 하지 않는다.
    public func loadInitial() async {
        guard !snapshot.hasLoadedInitialPage else { return }
        await reload()
    }

    /// 보이는 내용을 지우지 않고 처음(최신)부터 다시 불러와 성공하면 교체한다.
    public func reload() async {
        _ = await reloadForRecovery()
    }

    /// 같은 다시 읽기의 성공한 원본 페이지를 돌려준다. 목록에는 평소처럼 요청 중 받은 이벤트를 다시 적용한다.
    public func reloadForRecovery() async -> Page<Item>? {
        guard !Task.isCancelled, !requestInFlight else { return nil }
        if readingReplies {
            replyRead = .needed
            return nil
        }
        return await performReload(previousFailure: snapshot.failure)
    }

    /// 실패·취소 뒤에도 다음 성공한 최신 페이지 원본을 기다린다.
    public func captureNextReloadForRecovery() {
        recoveryCaptureID = UUID()
        capturedRecoveryPage = nil
    }

    public func takeCapturedRecoveryPage(generation: Int) -> Page<Item>? {
        guard snapshot.phase == .idle, snapshot.failure == nil, snapshot.generation == generation,
              let captured = capturedRecoveryPage, captured.generation == generation else { return nil }
        capturedRecoveryPage = nil
        recoveryCaptureID = nil
        return captured.page
    }

    public func discardRecoveryPage() {
        capturedRecoveryPage = nil
        recoveryCaptureID = nil
    }

    /// 위쪽(표시 순서상 앞) 다음 페이지를 불러온다.
    public func loadAbove() async {
        guard !Task.isCancelled, !requestInFlight, let cursor = segments.first?.before else { return }
        await load(direction: .above, request: PageRequest(limit: configuration.pageSize, before: cursor))
    }

    /// 아래쪽 다음 페이지를 불러온다.
    public func loadBelow() async {
        guard !Task.isCancelled, !requestInFlight, let cursor = segments.last?.after else { return }
        await load(direction: .below, request: PageRequest(limit: configuration.pageSize, after: cursor))
    }

    /// 실패한 요청을 사용자가 다시 시도한다.
    public func retry() async {
        guard let failure = snapshot.failure else { return }
        switch failure.direction {
        case .initial: await reload()
        case .above: await loadAbove()
        case .below: await loadBelow()
        }
    }

    /// 보이는 범위가 바뀌었음을 알린다(첫·마지막으로 보이는 항목의 id).
    /// 끝에서 `prefetchDistance` 안이면 다음 페이지를 미리 요청한다. 실패 상태에서는 자동으로 요청하지 않는다.
    public func viewportChanged(firstVisible: Item.ID, lastVisible: Item.ID) async {
        guard !Task.isCancelled else { return }
        viewport = (firstVisible, lastVisible)
        // 반대쪽을 읽다가 내린 페이지의 커서가 돌아와도 이 콜백에서 다시 읽지 않는다.
        var requestedBelow = Set<String>()
        var requestedAbove = Set<String>()
        while !Task.isCancelled {
            let before = progressSignature
            if shouldPrefetchBelow, let cursor = segments.last?.after, requestedBelow.insert(cursor).inserted {
                await loadBelow()
            } else if shouldPrefetchAbove, let cursor = segments.first?.before, requestedAbove.insert(cursor).inserted {
                await loadAbove()
            } else {
                break
            }
            // 항목이 모두 겹쳐도 커서가 바뀌면 다음 페이지로 진행한다.
            if snapshot.failure != nil || before == progressSignature { break }
        }
    }

    private struct Progress: Equatable {
        var count: Int
        var firstID: Item.ID?
        var lastID: Item.ID?
        var generation: Int
        var before: String?
        var after: String?
    }

    private var progressSignature: Progress {
        Progress(
            count: snapshot.items.count, firstID: snapshot.items.first?.id, lastID: snapshot.items.last?.id,
            generation: snapshot.generation, before: segments.first?.before, after: segments.last?.after)
    }

    /// 한 항목만 보이는 경우의 편의 호출.
    public func itemAppeared(_ id: Item.ID) async {
        await viewportChanged(firstVisible: id, lastVisible: id)
    }

    private var shouldPrefetchBelow: Bool {
        guard snapshot.failure == nil, !requestInFlight, snapshot.hasMoreBelow, let viewport,
              let last = index(of: viewport.last) else { return false }
        return snapshot.items.count - 1 - last <= configuration.prefetchDistance
    }

    private var shouldPrefetchAbove: Bool {
        guard snapshot.failure == nil, !requestInFlight, snapshot.hasMoreAbove, let viewport,
              let first = index(of: viewport.first) else { return false }
        return first <= configuration.prefetchDistance
    }

    private func index(of id: Item.ID) -> Int? {
        snapshot.items.firstIndex { $0.id == id }
    }

    // MARK: 실제 요청

    /// 전송이 취소를 따르지 않아도 늦은 성공이나 오류를 페이지 상태에 반영하지 않는다.
    private func fetchPage(_ request: PageRequest) async throws -> Page<Item> {
        try Task.checkCancellation()
        let page: Page<Item>
        do {
            page = try await fetch(request)
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        return page
    }

    /// 요청 뒤에 지운 항목을 늦은 응답으로 되살리지 않는다. 다음 요청은 서버 상태를 다시 따른다.
    private func reconcile(_ page: inout Page<Item>, previousCounts: TopicCounts?) {
        if !removedDuringRequest.isEmpty {
            var counts = page.counts
            var adjusted = Set<Item.ID>()
            page.items.removeAll { item in
                guard let adjust = removedDuringRequest[item.id] else { return false }
                if var current = counts, adjusted.insert(item.id).inserted {
                    adjust(&current, item)
                    counts = current
                }
                return true
            }
            page.counts = snapshot.counts != previousCounts ? snapshot.counts : counts
        }
    }

    private func forgetRequestChanges() {
        removedDuringRequest.removeAll()
        seqDuringRequest.removeAll()
        placedDuringRequest.removeAll()
        changesDuringRequest.removeAll()
    }

    /// 응답을 반영한 뒤 발행까지 마치고, 요청 중에 온 이벤트를 받은 순서로 다시 적용한다.
    private func replayChanges() {
        let changes = changesDuringRequest
        changesDuringRequest.removeAll()
        for change in changes { change(self) }
    }

    private func load(direction: PageLoadDirection, request: PageRequest) async {
        requestInFlight = true
        let previousCounts = snapshot.counts
        let previousFailure = snapshot.failure
        defer { forgetRequestChanges() }
        snapshot.failure = nil
        snapshot.phase = direction == .above ? .loadingAbove : .loadingBelow
        publish()
        do {
            var page = try await fetchPage(request)
            reconcile(&page, previousCounts: previousCounts)
            requestInFlight = false
            merge(page, direction: direction)
            replayChanges()
        } catch is CancellationError {
            requestInFlight = false
            snapshot.phase = .idle
            snapshot.failure = previousFailure
            publish()
        } catch HejoError.cursorExpired {
            // 이미 보이는 내용을 지우지 않고 처음(최신)부터 다시 불러와 교체한다.
            forgetRequestChanges()
            _ = await performReload(previousFailure: previousFailure)
        } catch {
            requestInFlight = false
            snapshot.phase = .idle
            snapshot.failure = PageLoadFailure(direction: direction, error: Self.hejoError(error))
            publish()
        }
    }

    deinit { replyRefresh?.task.cancel() }

    /// 주제나 연결을 떠나면 대기 중인 조회와 진행 중인 복구 응답을 모두 폐기한다.
    public func stopReplyRecovery() {
        replyRefresh?.task.cancel()
        replyRefresh = nil
        if !requestInFlight { readingReplies = false }
        replyRead = .clean
        replyBefore = nil
    }

    private func performReload(previousFailure: PageLoadFailure?) async -> Page<Item>? {
        stopReplyRecovery()
        requestInFlight = true
        readingReplies = rule != nil
        replyCursor.removeAll()
        defer { readingReplies = false }
        let previousCounts = snapshot.counts
        defer { forgetRequestChanges() }
        snapshot.failure = nil
        snapshot.phase = snapshot.items.isEmpty ? .loadingInitial : .reloading
        let capture = recoveryCaptureID
        publish()
        do {
            let fetched = try await fetchPage(PageRequest(limit: configuration.pageSize))
            var page = fetched
            reconcile(&page, previousCounts: previousCounts)
            // 분할 전에 읽은 목록이면 그 자리는 앞 글에 주고, 진행 행은 현재 순번으로 다시 놓는다.
            if rule != nil {
                let known = segments.flatMap(\.items) + placedDuringRequest
                for i in page.items.indices {
                    guard let row = page.items[i] as? Message, row.state == .streaming,
                          let part = known.first(where: { ($0 as? Message)?.isPart(of: row) == true }),
                          let saved = part as? Message else { continue }
                    var live = known.first { $0.id == page.items[i].id } as? Message ?? row
                    if saved.isPart(of: live) {
                        live = live.clearingPart(saved)
                        replyCursor[page.items[i].id] = (-1, 0)
                    }
                    if let kept = live as? Item { remember(kept) }
                    page.items[i] = part
                }
            }
            requestInFlight = false
            // 보이던 글의 번호도 늦은 응답으로 작아지지 않는다.
            if let rule {
                var choices: [Item.ID: Item] = [:]
                for item in segments.flatMap(\.items) {
                    note(item.id, seq: item[keyPath: rule.seq])
                    if item[keyPath: rule.cards] != nil || item[keyPath: rule.reply] { choices[item.id] = item }
                }
                // 첫 목록에도 분할 뒤의 답이 먼저 올 수 있다. 새 시작 사건까지 옛 조각을 붙이지 않는다.
                let parts = (page.items as? [Message] ?? []).filter(\.replyPart)
                for i in page.items.indices {
                    let row = page.items[i]
                    if let known = choices[row.id] { rule.retainChoices(in: &page.items[i], from: known) }
                    guard let message = row as? Message, message.state == .streaming else { continue }
                    if (seqDuringRequest[row.id] ?? message.seq) != message.seq ||
                        parts.contains(where: { $0.deliveryID == message.deliveryID }) {
                        replyCursor[row.id] = (-1, 0)
                    }
                }
            }
            segments = [Segment(items: Self.unique(page.items), before: page.page.before, after: page.page.after)]
            reapplyRequestChanges()
            viewport = nil
            snapshot.generation += 1
            snapshot.hasLoadedInitialPage = true
            if let capture, recoveryCaptureID == capture { capturedRecoveryPage = (snapshot.generation, fetched) }
            if let counts = page.counts { setCounts(counts) }
            finishMerge()
            replayChanges()
            return fetched
        } catch is CancellationError {
            requestInFlight = false
            snapshot.phase = .idle
            snapshot.failure = previousFailure
            publish()
            return nil
        } catch {
            requestInFlight = false
            snapshot.phase = .idle
            snapshot.failure = PageLoadFailure(direction: .initial, error: Self.hejoError(error))
            publish()
            return nil
        }
    }

    private func merge(_ page: Page<Item>, direction: PageLoadDirection) {
        let known = Set(segments.flatMap { $0.items.map(\.id) })
        let fresh = Self.unique(page.items).compactMap { known.contains($0.id) ? joinHeld($0) : $0 }
        let segment = Segment(items: fresh, before: page.page.before, after: page.page.after)
        if direction == .above {
            segments.insert(segment, at: 0)
        } else {
            segments.append(segment)
        }
        if let counts = page.counts { setCounts(counts) }
        reapplyRequestChanges()
        evictIfNeeded(protecting: direction)
        finishMerge()
    }

    /// 이미 있는 항목이 새 페이지에 또 왔다. 있던 자리에 두면 `nil`이고, 페이지 쪽 번호가 더 크면(옮겨진 답)
    /// 있던 것을 빼고 새 페이지에 둘 값을 돌려준다.
    private func joinHeld(_ item: Item) -> Item? {
        guard let rule, let at = locate(item.id) else { return nil }
        let held = segments[at.segment].items[at.index]
        let joined = rule.joined(held, item)
        guard item[keyPath: rule.seq] > held[keyPath: rule.seq] else {
            segments[at.segment].items[at.index] = joined
            return nil
        }
        segments[at.segment].items.remove(at: at.index)
        return joined
    }

    private static func unique(_ items: [Item]) -> [Item] {
        var seen = Set<Item.ID>()
        return items.filter { seen.insert($0.id).inserted }
    }

    /// 보관 상한을 넘으면 화면에서 먼 쪽 끝 페이지부터 내린다. 보이는 범위가 든 페이지는 내리지 않는다.
    private func evictIfNeeded(protecting direction: PageLoadDirection) {
        func total() -> Int { segments.reduce(0) { $0 + $1.items.count } }
        while total() > configuration.maxRetainedItems, segments.count > 1 {
            let justLoaded = direction == .above ? 0 : segments.count - 1
            var protectedFirst = justLoaded
            var protectedLast = justLoaded
            if let viewport {
                let firstSegment = segments.firstIndex { $0.items.contains { $0.id == viewport.first } }
                let lastSegment = segments.firstIndex { $0.items.contains { $0.id == viewport.last } }
                if let firstSegment, let lastSegment {
                    // 보이는 범위와 방금 불러온 페이지를 모두 지킨다(방금 불러온 것을 곧바로 내리면 스크롤이 제자리걸음을 한다).
                    protectedFirst = min(firstSegment, lastSegment, justLoaded)
                    protectedLast = max(firstSegment, lastSegment, justLoaded)
                }
            }
            let distanceAbove = protectedFirst
            let distanceBelow = segments.count - 1 - protectedLast
            if distanceAbove == 0 && distanceBelow == 0 { break }
            if distanceAbove >= distanceBelow {
                segments.removeFirst()
            } else {
                segments.removeLast()
            }
        }
    }

    private func finishMerge() {
        snapshot.phase = .idle
        if !replyCursor.isEmpty { replyCursor = replyCursor.filter { locate($0.key) != nil } }
        refreshSnapshot()
    }

    private func refreshSnapshot() {
        var rows = segments.flatMap(\.items)
        // 교체 신호 전까지 같은 순번에 표시할 활동도 없는 빈 진행 행은 내부에만 둔다.
        if let rule {
            for i in rows.indices.reversed() where i > 0 && rows[i][keyPath: rule.seq] == rows[i - 1][keyPath: rule.seq] {
                guard let left = rows[i - 1] as? Message, let right = rows[i] as? Message else { continue }
                if right.isPart(of: left), left.activities.isEmpty { rows.remove(at: i - 1) }
                else if left.isPart(of: right), right.activities.isEmpty { rows.remove(at: i) }
            }
        }
        // 분할 이벤트 사이에는 화면에 이미 보인 행을 유지한다. 과거 순번에 실제 앞부분이 오면 교체한다.
        if replyRead != .clean || (readingReplies && !requestInFlight), let rule {
            for old in snapshot.items where old[keyPath: rule.state] == .streaming {
                let seq = old[keyPath: rule.seq]
                guard let index = rows.firstIndex(where: { $0.id == old.id && $0[keyPath: rule.seq] > seq }),
                      !rows.contains(where: { $0[keyPath: rule.seq] == seq }) else { continue }
                rows[index] = old
                rows.sort { $0[keyPath: rule.seq] < $1[keyPath: rule.seq] }
            }
        }
        snapshot.items = rows
        snapshot.hasMoreAbove = segments.first?.before != nil
        snapshot.hasMoreBelow = segments.last?.after != nil
        publish()
    }

    private func publish() {
        for continuation in observers.values { continuation.yield(snapshot) }
    }

    private static func hejoError(_ error: Error) -> HejoError {
        (error as? HejoError) ?? .unexpected(String(describing: type(of: error)))
    }

    // MARK: 실시간 갱신(이벤트 반영용)

    /// 이미 불러온 항목이면 그 자리에서 바꾼다. 불러온 항목이 아니면 `false`.
    @discardableResult
    public func replace(_ item: Item) -> Bool {
        modify(id: item.id) { $0 = item }
    }

    /// 이미 불러온 항목을 그 자리에서 고친다. 불러온 항목이 아니면 `false`.
    @discardableResult
    public func modify(id: Item.ID, _ body: @Sendable (inout Item) -> Void) -> Bool {
        // 늦은 응답 뒤에 다시 넣을 글도 같이 고친다.
        if let i = placedDuringRequest.firstIndex(where: { $0.id == id }) { body(&placedDuringRequest[i]) }
        for s in segments.indices {
            if let i = segments[s].items.firstIndex(where: { $0.id == id }) {
                body(&segments[s].items[i])
                refreshSnapshot()
                return true
            }
        }
        return false
    }

    /// `modify`와 같다. 요청 중이면 고치기 전에 떠난 그 응답 위에도 다시 고친다.
    public func modifyLastingly(id: Item.ID, _ body: @escaping @Sendable (inout Item) -> Void) {
        modify(id: id, body)
        afterRequest { $0.modify(id: id, body) }
    }

    /// 목록의 맨 앞(표시 순서)에 넣는다. 위쪽에 아직 안 불러온 항목이 있으면 넣지 않고 `false`
    /// (스크롤해서 올라오면 서버에서 받는다). 이미 있으면 그 자리에서 바꾼다.
    @discardableResult
    public func insertAtStart(_ item: Item) -> Bool {
        removedDuringRequest.removeValue(forKey: item.id)
        if replace(item) { return true }
        guard !snapshot.hasMoreAbove, !segments.isEmpty else {
            if segments.isEmpty && snapshot.hasLoadedInitialPage {
                segments = [Segment(items: [item], before: nil, after: nil)]
                refreshSnapshot()
                return true
            }
            return false
        }
        segments[0].items.insert(item, at: 0)
        refreshSnapshot()
        return true
    }

    /// 없을 때만 맨 앞에 넣는다. 이미 있으면 **바꾸지 않고**(이벤트로 먼저 들어온 더 새로운 값을 지킨다) `false`.
    /// 넣었으면 `true`, 넣을 수 없으면(`insertAtStart`와 같은 조건) `false`.
    @discardableResult
    public func insertAtStartIfAbsent(_ item: Item) -> Bool {
        guard !contains(id: item.id) else { return false }
        return insertAtStart(item)
    }

    /// 목록의 맨 끝(표시 순서)에 넣는다. 아래쪽에 아직 안 불러온 항목이 있으면 넣지 않고 `false`.
    @discardableResult
    public func insertAtEnd(_ item: Item) -> Bool {
        removedDuringRequest.removeValue(forKey: item.id)
        if replace(item) { return true }
        guard !snapshot.hasMoreBelow, !segments.isEmpty else {
            if segments.isEmpty && snapshot.hasLoadedInitialPage {
                segments = [Segment(items: [item], before: nil, after: nil)]
                refreshSnapshot()
                return true
            }
            return false
        }
        segments[segments.count - 1].items.append(item)
        refreshSnapshot()
        return true
    }

    /// 불러온 항목인가.
    public func contains(id: Item.ID) -> Bool {
        segments.contains { $0.items.contains { $0.id == id } }
    }

    /// 마지막으로 받은 `counts`를 고친다(주제 목록이 이벤트로 개수를 맞출 때). `counts`가 없으면 아무것도 하지 않는다.
    public func updateCounts(_ body: @Sendable (inout TopicCounts) -> Void) {
        guard var counts = snapshot.counts else { return }
        body(&counts)
        setCounts(counts)
        publish()
    }

    private func setCounts(_ counts: TopicCounts) {
        countRevision += 1
        snapshot.counts = counts
    }

    /// 요청 중이면 그 응답을 반영한 뒤 `change`를 부른다. 요청 중이 아니면 아무것도 하지 않는다.
    func afterRequest(_ change: @escaping @Sendable (isolated PageLoader<Item>) -> Void) {
        if requestInFlight { changesDuringRequest.append(change) }
    }

    /// 조금 뒤 서버의 개수만 다시 읽는다. 이어지는 변경은 한 번으로 모은다. 실패하면 지금 개수를 둔다.
    func syncCountsSoon() {
        guard let delay = configuration.countSyncDelay, countSync == nil else { return }
        countSync = Task { [weak self] in
            var isCurrent = false
            while !isCurrent, !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard let self else { return }
                isCurrent = await self.syncCounts()
            }
        }
    }

    /// 읽는 사이에 개수가 또 바뀌었으면 거짓이다.
    private func syncCounts() async -> Bool {
        let revision = countRevision
        let counts = try? await fetch(PageRequest(limit: 1)).counts
        guard revision == countRevision, !requestInFlight else { return false }
        countSync = nil
        if let counts, counts != snapshot.counts {
            snapshot.counts = counts
            publish()
        }
        return true
    }

    /// 불러온 항목을 지운다. 불러온 항목이 아니면 `false`.
    @discardableResult
    public func remove(id: Item.ID, adjustCounts: @escaping @Sendable (inout TopicCounts, Item) -> Void = { _, _ in }) -> Bool {
        if requestInFlight { removedDuringRequest[id] = adjustCounts }
        placedDuringRequest.removeAll { $0.id == id }
        for s in segments.indices {
            if let i = segments[s].items.firstIndex(where: { $0.id == id }) {
                let item = segments[s].items.remove(at: i)
                if var counts = snapshot.counts {
                    adjustCounts(&counts, item)
                    setCounts(counts)
                }
                refreshSnapshot()
                return true
            }
        }
        return false
    }

    // MARK: 번호로 정하는 자리(메시지 목록만). 아래 함수들은 상태를 발행하지 않는다.

    private func locate(_ id: Item.ID) -> (segment: Int, index: Int)? {
        for s in segments.indices {
            if let i = segments[s].items.firstIndex(where: { $0.id == id }) { return (s, i) }
        }
        return nil
    }

    private func note(_ id: Item.ID, seq: Int) {
        seqDuringRequest[id] = max(seq, seqDuringRequest[id] ?? seq)
    }

    /// 요청 중이면 응답 뒤에 다시 반영할 글로 기억한다.
    private func remember(_ item: Item) {
        guard requestInFlight else { return }
        if let i = placedDuringRequest.firstIndex(where: { $0.id == item.id }) {
            placedDuringRequest[i] = item
        } else {
            placedDuringRequest.append(item)
        }
    }

    /// 번호가 지금보다 클 때만 올리고 그 자리로 옮긴다. 목록이 바뀌었으면 `true`.
    /// 새 자리가 아직 안 불러온 아래쪽이면 목록에서 뺀다(다음 페이지가 그 번호로 다시 준다).
    @discardableResult
    private func raise(_ id: Item.ID, to seq: Int) -> Bool {
        guard let rule else { return false }
        if requestInFlight { note(id, seq: seq) }
        if let i = placedDuringRequest.firstIndex(where: { $0.id == id }), placedDuringRequest[i][keyPath: rule.seq] < seq {
            placedDuringRequest[i][keyPath: rule.seq] = seq
        }
        guard let at = locate(id), segments[at.segment].items[at.index][keyPath: rule.seq] < seq else { return false }
        var item = segments[at.segment].items.remove(at: at.index)
        item[keyPath: rule.seq] = seq
        remember(item)
        let isBelowLoaded = segments.last?.after != nil
            && !segments.contains { $0.items.contains { $0[keyPath: rule.seq] > seq } }
        if !isBelowLoaded { insertInOrder(item, rule) }
        return true
    }

    /// 목록에 없던 글을 번호 자리에 넣는다. 아직 안 불러온 쪽에 놓일 글이면 넣지 않고 `false`.
    @discardableResult
    private func insertNew(_ item: Item) -> Bool {
        guard let rule, let last = segments.last, last.after == nil else { return false }
        if segments[0].before != nil, let first = segments.lazy.compactMap(\.items.first).first,
           item[keyPath: rule.seq] < first[keyPath: rule.seq] { return false }
        insertInOrder(item, rule)
        return true
    }

    /// 끝에서부터 보아 번호가 더 큰 항목들의 바로 앞에 넣는다. 없으면 맨 끝이다.
    private func insertInOrder(_ item: Item, _ rule: SeqRule) {
        var spot = (segment: segments.count - 1, index: segments[segments.count - 1].items.count)
        scan: for s in segments.indices.reversed() {
            for i in segments[s].items.indices.reversed() {
                if segments[s].items[i][keyPath: rule.seq] <= item[keyPath: rule.seq] { break scan }
                spot = (s, i)
            }
        }
        segments[spot.segment].items.insert(item, at: spot.index)
    }

    /// 요청 중에 온 이동과 글을 방금 받은(이동 전에 읽혔을 수 있는) 페이지 위에 다시 반영한다.
    private func reapplyRequestChanges() {
        guard let rule else { return }
        // 번호부터 올리면 분할 전 페이지와 새 본문이 같은 순번처럼 보인다.
        // 원래 순번으로 본문을 고르고, 실제 위치와 번호는 raise가 함께 바꾼다.
        for item in placedDuringRequest {
            if let at = locate(item.id) {
                let previous = segments[at.segment].items[at.index]
                var joined = rule.joined(previous, item)
                joined[keyPath: rule.seq] = previous[keyPath: rule.seq]
                segments[at.segment].items[at.index] = joined
                raise(item.id, to: item[keyPath: rule.seq])
            } else {
                insertNew(item)
            }
        }
        for (id, seq) in seqDuringRequest.sorted(by: { $0.value < $1.value }) { raise(id, to: seq) }
    }
}

extension PageLoader where Item == Message {
    func placePart(_ part: Message) {
        guard let rule, locate(part.id) == nil else { return }
        guard !segments.isEmpty else { remember(part); return }
        if let old = segments.lazy.flatMap(\.items).first(where: { part.isPart(of: $0) }),
           let at = locate(old.id) {
            let next = old.clearingPart(part)
            segments[at.segment].items[at.index] = next
            remember(next)
            replyCursor[old.id] = (-1, 0)
        }
        // 정상 순서에서는 분할 직후의 앞부분이 오면 조회하지 않는다. 이미 생긴 다른 빈틈은 지우지 않는다.
        if replyRead == .awaitingPart, snapshot.items.contains(where: {
            $0.seq == part.seq && $0.deliveryID == part.deliveryID && $0.state == .streaming
        }) { replyRead = .clean }
        remember(part)
        insertInOrder(part, rule)
        refreshSnapshot()
    }

    // 중간 완료가 빠졌으면 이 순번에 남아 있는 진행 행을 앞부분으로 교체한다.
    @discardableResult
    private func removeSplitPlaceholder(_ part: Message) -> Bool {
        guard let old = segments.lazy.flatMap(\.items).first(where: {
            $0.seq == part.seq && $0.state == .streaming && $0.deliveryID == part.deliveryID
        }), let at = locate(old.id) else { return false }
        segments[at.segment].items.remove(at: at.index)
        replyCursor[old.id] = (-1, 0)
        return true
    }

    // 빠진 앞부분이 있으면 완료 본문을 받은 뒤에도 한 번 확인한다.
    func finishReply(_ completed: Message) {
        // 완료 글은 즉시 보인다. 누락된 앞 글 때문에 최종 본문이 가려지는 경우만 기다리지 않는다.
        let hidden = snapshot.items.contains {
            $0.id == completed.id && $0.seq < completed.seq && (!$0.text.isEmpty || $0.preludes?.isEmpty == false)
        }
        if hidden { replyRead = .needed }
        guard replyRead != .clean, !readingReplies else { return }
        if hidden {
            replyRefresh?.task.cancel()
            replyRefresh = nil
        }
        scheduleReplyRead(retry: false, final: hidden)
    }

    func refreshRepliesSoon(awaitingPart: Bool = false) {
        replyRead = awaitingPart && replyRead == .clean && !readingReplies ? .awaitingPart : .needed
        scheduleReplyRead()
    }

    // 주제당 타이머 하나. 조각이 끊기면 마지막 예약을 처리하고 다음 사건까지 쉰다.
    private func scheduleReplyRead(retry: Bool = true, final: Bool = false) {
        guard replyRefresh == nil else { return }
        // 옛 서버의 교체 신호 다음에 오는 앞 글만 기다린다. 확실한 누락은 바로 읽는다.
        let soon = replyClock.now() + ((!final && replyRead == .awaitingPart) || requestInFlight ? .milliseconds(200) : .zero)
        let deadline = final ? soon : replyClock.intervals.withLock { max(soon, $0[replyClock.topic]?.next ?? soon) }
        let task = Task { [weak self, replyClock] in
            do { try await replyClock.sleepUntil(deadline) } catch { return }
            await self?.readRepliesIfNeeded(retry: retry, final: final)
        }
        replyRefresh = (deadline, task)
    }

    private func readRepliesIfNeeded(retry: Bool, final: Bool) async {
        guard !Task.isCancelled else { return }
        guard replyRead != .clean else { replyRefresh = nil; return }
        guard !requestInFlight else {
            replyRefresh = nil
            scheduleReplyRead(retry: retry, final: final)
            return
        }
        let started = replyClock.now()
        // 다른 창이나 다시 연 주제가 먼저 읽었을 수 있다. 취소돼도 시작 간격은 남긴다.
        let delay = replyClock.intervals.withLock { intervals -> Duration? in
            let last = intervals[replyClock.topic]
            if !final, let last, last.next > started { return nil }
            intervals = intervals.filter { $0.value.next + .seconds(12) > started }
            let delay = last?.delay ?? .seconds(3)
            intervals[replyClock.topic] = (started + .seconds(3), delay)
            return delay
        }
        guard let delay else {
            replyRefresh = nil
            scheduleReplyRead(retry: retry)
            return
        }
        replyRead = .clean
        readingReplies = true
        let page = try? await fetch(PageRequest(limit: configuration.pageSize, before: replyBefore))
        guard !Task.isCancelled else { return }
        readingReplies = false
        replyRefresh = nil
        replyClock.intervals.withLock { intervals in
            guard intervals[replyClock.topic]?.next == started + .seconds(3) else { return }
            intervals[replyClock.topic] = page == nil
                ? (started + delay, min(delay * 2, .seconds(12)))
                : (started + .seconds(3), .seconds(3))
        }
        if let page { mergeReplies(page) }
        if replyRead != .clean {
            // 조회 도중 완료된 답도 같다. 앞 글을 아직 못 찾은 경우 한 번만 즉시 확인한다.
            let hidden = !final && snapshot.items.contains { visible in
                guard visible.state == .streaming, let latest = held(id: visible.id) else { return false }
                return latest.state != .streaming && latest.seq > visible.seq
            }
            scheduleReplyRead(retry: !hidden, final: hidden)
        } else if page == nil {
            // 새 사건 없이 실패만 이어지면 같은 간격으로 한 번만 재시도한다.
            replyRead = .needed
            if retry { scheduleReplyRead(retry: false) }
        }
    }

    /// 조각 위치는 추측하지 않는다. 완료된 행과 화면 위의 과거 페이지·커서를 유지한다.
    private func mergeReplies(_ page: Page<Message>) {
        guard let rule, !segments.isEmpty else { return }
        let old = segments.flatMap(\.items)
        if let first = page.items.first, let last = old.last, first.seq > last.seq,
           let before = page.page.before {
            guard before != replyBefore else { return }
            replyBefore = before
            replyRead = .needed
            return
        }
        replyBefore = nil
        for var row in page.items {
            if row.state == .streaming, old.contains(where: { $0.isPart(of: row) }) { continue }
            if let at = locate(row.id) {
                let current = segments[at.segment].items[at.index]
                guard current.state == .streaming, row.seq >= current.seq else { continue }
                if row.seq == current.seq, row.state == .streaming {
                    guard row.text.utf8.starts(with: current.text.utf8) else { continue }
                    row.activities = current.activities
                }
                if row.seq != current.seq { replyCursor[row.id] = (-1, 0) }
                rule.retainChoices(in: &row, from: current)
                segments[at.segment].items.remove(at: at.index)
            } else if row.replyPart {
                removeSplitPlaceholder(row)
            } else {
                if row.state == .streaming { replyCursor[row.id] = (-1, 0) }
                insertNew(row)
                continue
            }
            insertInOrder(row, rule)
        }
        if segments.last?.after == nil, page.items.last?.id == segments.last?.items.last?.id {
            segments[segments.count - 1].after = page.page.after
        }
        refreshSnapshot()
    }

    /// 이동을 먼저 반영하고 글을 `seq` 자리에 넣거나 바꾼다. 발행은 한 번. 작은 `seq`는 무시한다.
    /// 페이지 요청 중이면 기억했다가 응답 뒤 다시 반영한다. 아래쪽을 덜 불러왔으면 넣지 않고 `false`.
    /// 위쪽을 덜 불러왔고 그쪽에 놓일 글이어도 넣지 않는다. 요청 중에 지운 글은 되살리지 않는다.
    @discardableResult
    public func place(_ message: Message, moved: [MessageMove]) -> Bool {
        var changed = false
        for move in moved {
            if raise(move.messageID, to: move.seq) { changed = true }
        }
        if removedDuringRequest[message.id] == nil {
            var next = message
            if let known = held(id: message.id) { rule?.retainChoices(in: &next, from: known) }
            if let at = locate(message.id) {
                // 내용은 그 자리에서 바꾸고, 자리는 번호가 커졌을 때만 옮긴다.
                let held = segments[at.segment].items[at.index]
                next.seq = held.seq
                if held != next {
                    segments[at.segment].items[at.index] = next
                    changed = true
                }
                remember(next)
                if raise(message.id, to: message.seq) { changed = true }
            } else {
                next.seq = max(message.seq, seqDuringRequest[message.id] ?? message.seq)
                remember(next)
                if requestInFlight { note(next.id, seq: next.seq) }
                if insertNew(next) { changed = true }
            }
        }
        if changed { refreshSnapshot() }
        return locate(message.id) != nil
    }

    /// 지금 가진 글(목록에 있거나, 요청이 끝나면 넣으려고 기억한 것).
    func held(id: String) -> Message? {
        if let at = locate(id) { return segments[at.segment].items[at.index] }
        return placedDuringRequest.first { $0.id == id }
    }
}

extension PageLoader where Item == Topic {
    /// 이미 읽은 쪽과 순서를 유지하고, 응답을 기다리는 동안 바뀐 제목·고정·대기 상태는 건드리지 않는다.
    public func updateMemberships(_ values: [String: TopicMembership]) {
        applyMemberships(values)
        afterRequest { $0.applyMemberships(values) }
    }

    private func applyMemberships(_ values: [String: TopicMembership]) {
        var changed = false
        for section in segments.indices {
            for index in segments[section].items.indices {
                let topic = segments[section].items[index]
                guard let membership = values[topic.id], membership != topic.membership else { continue }
                segments[section].items[index].membership = membership
                changed = true
            }
        }
        if changed { refreshSnapshot() }
    }
}

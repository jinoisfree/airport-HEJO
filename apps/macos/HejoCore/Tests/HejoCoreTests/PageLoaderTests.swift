import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: AC10 페이지 로더 + 계약 7절 페이지 계약.
// 타이머·실제 시간·네트워크 없이 가짜 페이지 소스와 결정적 제어(게이트)로 검증한다.

struct TestItem: Identifiable, Sendable, Equatable {
    let id: Int
}

/// 표시 순서의 정수 목록 1…count를 페이지로 돌려주는 가짜 소스.
/// 커서는 `b<번호>`(그 번호보다 위)·`a<번호>`(그 번호보다 아래) 문자열이다.
final class FakeList: @unchecked Sendable {
    enum Behavior {
        case fail(HejoError)
        case expire
    }

    private let lock = NSLock()
    private var all: [Int]
    private let pageSize: Int
    private let startAtBottom: Bool
    private var recorded: [PageRequest] = []
    private var behaviors: [Int: Behavior] = [:]
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    private var gatedOrdinals: Set<Int> = []
    private var requestWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var releasedBeforeArrival: Set<Int> = []

    init(count: Int, pageSize: Int, startAtBottom: Bool = false) {
        all = Array(1...count)
        self.pageSize = pageSize
        self.startAtBottom = startAtBottom
    }

    var requests: [PageRequest] { lock.withLock { recorded } }

    func behave(_ behavior: Behavior, onRequest ordinal: Int) { lock.withLock { behaviors[ordinal] = behavior } }
    func gate(onRequest ordinal: Int) { lock.withLock { _ = gatedOrdinals.insert(ordinal) } }
    func replaceAll(_ items: [Int]) { lock.withLock { all = items } }

    /// `count`번째 요청이 소스에 도착할 때까지 기다린다(시간 의존 없음).
    func waitForRequestCount(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready: Bool = lock.withLock {
                if recorded.count >= count { return true }
                requestWaiters.append((count, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    /// 게이트가 걸린 요청을 풀어 준다.
    func release(request ordinal: Int) {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            if let c = gates.removeValue(forKey: ordinal) { return c }
            releasedBeforeArrival.insert(ordinal)
            return nil
        }
        continuation?.resume()
    }

    @Sendable func fetch(_ request: PageRequest) async throws -> Page<TestItem> {
        let (ordinal, waiters): (Int, [CheckedContinuation<Void, Never>]) = lock.withLock {
            recorded.append(request)
            let ready = requestWaiters.filter { recorded.count >= $0.count }
            requestWaiters.removeAll { recorded.count >= $0.count }
            return (recorded.count - 1, ready.map(\.continuation))
        }
        waiters.forEach { $0.resume() }

        if lock.withLock({ gatedOrdinals.contains(ordinal) }) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let released = lock.withLock {
                    if releasedBeforeArrival.contains(ordinal) { return true }
                    gates[ordinal] = continuation
                    return false
                }
                if released { continuation.resume() }
            }
        }
        switch lock.withLock({ behaviors[ordinal] }) {
        case .fail(let error)?: throw error
        case .expire?: throw HejoError.cursorExpired(reason: .ttl, ServerMessage(code: "cursor_expired"))
        case nil: break
        }
        return lock.withLock { page(for: request) }
    }

    private func page(for request: PageRequest) -> Page<TestItem> {
        let size = request.limit ?? pageSize
        var slice: ArraySlice<Int>
        if let before = request.before, before.hasPrefix("b"), let boundary = Int(before.dropFirst()) {
            let upper = all.firstIndex(of: boundary) ?? 0
            slice = all[max(0, upper - size)..<upper]
        } else if let after = request.after, after.hasPrefix("a"), let boundary = Int(after.dropFirst()) {
            let lower = (all.firstIndex(of: boundary) ?? (all.count - 1)) + 1
            slice = all[lower..<min(all.count, lower + size)]
        } else if startAtBottom {
            slice = all[max(0, all.count - size)...]
        } else {
            slice = all[0..<min(all.count, size)]
        }
        guard let first = slice.first, let last = slice.last else {
            return Page(items: [], page: PageInfo(limit: size))
        }
        let hasAbove = all.first != first
        let hasBelow = all.last != last
        return Page(
            items: slice.map(TestItem.init),
            page: PageInfo(limit: size, before: hasAbove ? "b\(first)" : nil, after: hasBelow ? "a\(last)" : nil))
    }
}

private func ids(_ state: PageLoaderState<TestItem>) -> [Int] { state.items.map(\.id) }

@Suite("PageLoader(AC10)")
struct PageLoaderTests {
    @Test func recoveryReturnsRawPageAndStillReappliesLiveTopicEvents() async {
        let gate = FakeList(count: 1, pageSize: 1)
        let time = "2026-01-01T00:00:00Z"
        let source = Topic(id: "topic_example", projectID: "proj_example", title: "페이지",
                           flightNo: 1, flightCode: "HJ001", status: .departed, createdAt: time, updatedAt: time)
        let loader = PageLoader<Topic> { request in
            let page = try await gate.fetch(request)
            return Page(items: [source], page: page.page)
        }
        await loader.loadInitial()
        await loader.captureNextReloadForRecovery()
        gate.gate(onRequest: 1)
        let reload = Task { await loader.reload() }
        await gate.waitForRequestCount(2)
        var current = source
        current.title = "실시간"
        let data = TopicUpdatedData(topic: current, previousStatus: .departed, reason: .status, takeoff: false)
        await loader.apply(.topicUpdated(data), projectID: source.projectID, filter: .all)
        gate.release(request: 1)
        await reload.value
        let state = await loader.state
        #expect(state.items == [current])
        #expect(await loader.takeCapturedRecoveryPage(generation: state.generation)?.items == [source])
        #expect(await loader.takeCapturedRecoveryPage(generation: state.generation) == nil)
        #expect(gate.requests.count == 2)
    }

    @Test(arguments: [true, false])
    func cancelledOrFailedRecoveryLeavesCaptureArmed(cancel: Bool) async {
        let source = FakeList(count: 1, pageSize: 1)
        let loader = makeLoader(source)
        await loader.loadInitial()
        let initial = await loader.state
        await loader.captureNextReloadForRecovery()
        source.gate(onRequest: 1)
        if !cancel { source.behave(.fail(.connectionFailed(.refused)), onRequest: 1) }
        let reload = Task { await loader.reloadForRecovery() }
        await source.waitForRequestCount(2)
        if cancel { reload.cancel() }
        source.release(request: 1)
        #expect(await reload.value == nil)
        let current = await loader.state
        #expect(current.items == initial.items && current.generation == initial.generation)
        #expect(await loader.takeCapturedRecoveryPage(generation: current.generation) == nil)
        await loader.reload()
        let recovered = await loader.state
        #expect(await loader.takeCapturedRecoveryPage(generation: recovered.generation)?.items == initial.items)
    }

    @Test(arguments: [true, false])
    func requestStartedBeforeRecoveryCannotSatisfyIt(latest: Bool) async {
        let source = FakeList(count: 12, pageSize: 4)
        let loader = makeLoader(source)
        await loader.loadInitial()
        source.gate(onRequest: 1)
        let older = Task {
            if latest { await loader.reload() }
            else { await loader.loadBelow() }
        }
        await source.waitForRequestCount(2)
        await loader.captureNextReloadForRecovery()
        source.release(request: 1)
        await older.value
        let prior = await loader.state
        #expect(await loader.takeCapturedRecoveryPage(generation: prior.generation) == nil)
        await loader.reload()
        let fresh = await loader.state
        #expect(await loader.takeCapturedRecoveryPage(generation: fresh.generation)?.items == fresh.items)
        #expect(source.requests.count == 3)
    }
    private func makeLoader(
        _ list: FakeList, pageSize: Int = 4, prefetch: Int = 2, cap: Int = 1000
    ) -> PageLoader<TestItem> {
        PageLoader(
            configuration: PageLoaderConfiguration(pageSize: pageSize, prefetchDistance: prefetch, maxRetainedItems: cap),
            fetch: list.fetch)
    }

    @Test("처음 한 페이지만 불러오고, 다시 부르면 요청하지 않는다")
    func initialLoadIsOnePageAndIdempotent() async {
        let list = FakeList(count: 20, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        await loader.loadInitial()
        let state = await loader.state
        #expect(list.requests == [PageRequest(limit: 4)])
        #expect(ids(state) == [1, 2, 3, 4])
        #expect(state.hasMoreBelow && !state.hasMoreAbove)
        #expect(state.phase == .idle && state.failure == nil && state.hasLoadedInitialPage)
    }

    @Test("끝에서 정해진 거리 안에 들어오면 다음 페이지를 미리 요청하고, 멀면 요청하지 않는다")
    func prefetchOnlyNearTheEnd() async {
        let list = FakeList(count: 40, pageSize: 10)
        let loader = makeLoader(list, pageSize: 10, prefetch: 3)
        await loader.loadInitial()

        await loader.viewportChanged(firstVisible: 1, lastVisible: 6)   // 끝까지 남은 항목 4 > 3
        #expect(list.requests.count == 1, "거리 밖에서는 요청하지 않는다")

        await loader.viewportChanged(firstVisible: 3, lastVisible: 7)   // 남은 항목 3 <= 3
        #expect(list.requests.count == 2)
        #expect(list.requests[1] == PageRequest(limit: 10, after: "a10"))
        #expect(ids(await loader.state) == Array(1...20))
    }

    @Test("요청이 진행 중일 때 같은 쪽을 다시 부르거나 보이는 범위가 다시 알려져도 중복 요청하지 않는다")
    func noDuplicateRequestWhileInFlight() async {
        let list = FakeList(count: 40, pageSize: 10)
        let loader = makeLoader(list, pageSize: 10, prefetch: 3)
        await loader.loadInitial()

        list.gate(onRequest: 1)
        let first = Task { await loader.loadBelow() }
        await list.waitForRequestCount(2)               // 첫 요청이 소스 안에서 멈춰 있다
        await loader.loadBelow()                         // 진행 중이므로 요청이 나가지 않는다
        await loader.viewportChanged(firstVisible: 8, lastVisible: 10)
        await loader.loadBelow()
        #expect(list.requests.count == 2, "진행 중에는 같은 페이지를 다시 요청하지 않는다")
        #expect(await loader.state.phase == .loadingBelow)

        list.release(request: 1)
        await first.value
        #expect(list.requests.count == 2)
        #expect(ids(await loader.state) == Array(1...20))
    }

    @Test("한 콜백이 양쪽을 미리 읽어도 방금 밀려난 페이지를 다시 요청하지 않는다")
    func prefetchDoesNotRepeatCursorAfterEviction() async {
        let list = FakeList(count: 16, pageSize: 4)
        let loader = makeLoader(list, prefetch: 4, cap: 6)
        await loader.loadInitial()
        await loader.loadBelow()
        // 고장으로 같은 커서를 반복하면 시험이 끝나도록, 예상한 요청 수를 넘긴 뒤 끊는다.
        list.behave(.fail(.connectionFailed(.timeout)), onRequest: 4)

        await loader.viewportChanged(firstVisible: 5, lastVisible: 6)

        #expect(list.requests == [
            PageRequest(limit: 4), PageRequest(limit: 4, after: "a4"),
            PageRequest(limit: 4, after: "a8"), PageRequest(limit: 4, before: "b5"),
        ])
        let state = await loader.state
        #expect(ids(state) == Array(1...8))
        #expect(state.failure == nil && state.hasMoreBelow)
    }

    @Test("겹친 항목만 받은 페이지도 커서가 이어지면 다음 페이지까지 읽는다", arguments: [false, true])
    func prefetchContinuesPastOverlappingPage(above: Bool) async {
        let list = FakeList(count: 6, pageSize: 2, startAtBottom: above)
        let first = PageRequest(limit: 2)
        let overlap = above ? PageRequest(limit: 2, before: "b5") : PageRequest(limit: 2, after: "a2")
        let next = above ? PageRequest(limit: 2, before: "b3") : PageRequest(limit: 2, after: "a4")
        let loader = PageLoader<TestItem>(
            configuration: PageLoaderConfiguration(pageSize: 2, prefetchDistance: 0)
        ) { request in
            var page = try await list.fetch(request)
            if request == overlap { page.items = (above ? [5, 6] : [1, 2]).map(TestItem.init) }
            return page
        }
        await loader.loadInitial()

        await loader.itemAppeared(above ? 5 : 2)

        #expect(list.requests == [first, overlap, next])
        let state = await loader.state
        #expect(ids(state) == [1, 2, 5, 6])
        #expect(!state.hasMoreAbove && !state.hasMoreBelow)
    }

    @Test("취소된 페이지의 성공과 커서 만료를 버리고 같은 커서를 다시 읽을 수 있다", arguments: [false, true])
    func cancellationDiscardsLatePage(expired: Bool) async {
        let list = FakeList(count: 12, pageSize: 4)
        let loader = makeLoader(list, prefetch: 4)
        await loader.loadInitial()
        let initial = await loader.state
        list.gate(onRequest: 1)
        if expired { list.behave(.expire, onRequest: 1) }

        let obsolete = Task { await loader.itemAppeared(4) }
        await list.waitForRequestCount(2)
        obsolete.cancel()
        list.release(request: 1)
        await obsolete.value

        let page = PageRequest(limit: 4, after: "a4")
        #expect(await loader.state == initial)
        #expect(list.requests == [PageRequest(limit: 4), page])

        await loader.loadBelow()
        #expect(ids(await loader.state) == Array(1...8))
        #expect(list.requests == [PageRequest(limit: 4), page, page])
    }

    @Test("취소된 재시도는 실패와 목록을 유지하고 다시 누르면 같은 페이지를 요청한다",
          arguments: [PageLoadDirection.initial, .above, .below], [false, true])
    func cancelledRetryRetainsFailure(direction: PageLoadDirection, lateError: Bool) async throws {
        let list = FakeList(count: 12, pageSize: 4, startAtBottom: direction == .above)
        let loader = makeLoader(list)
        let initial = PageRequest(limit: 4)
        if direction != .initial { await loader.loadInitial() }
        let setupRequests = direction == .initial ? [] : [initial]
        let failure = HejoError.connectionFailed(.refused)
        list.behave(.fail(failure), onRequest: setupRequests.count)

        let request: PageRequest
        let loaded: [Int]
        switch direction {
        case .initial:
            request = initial
            loaded = Array(1...4)
            await loader.loadInitial()
        case .above:
            request = PageRequest(limit: 4, before: "b9")
            loaded = Array(5...12)
            await loader.loadAbove()
        case .below:
            request = PageRequest(limit: 4, after: "a4")
            loaded = Array(1...8)
            await loader.loadBelow()
        }
        let failed = await loader.state
        try #require(failed.failure == PageLoadFailure(direction: direction, error: failure))
        let cancelledOrdinal = setupRequests.count + 1
        list.gate(onRequest: cancelledOrdinal)
        if lateError { list.behave(.fail(.connectionFailed(.timeout)), onRequest: cancelledOrdinal) }

        let cancelled = Task { await loader.retry() }
        await list.waitForRequestCount(cancelledOrdinal + 1)
        cancelled.cancel()
        list.release(request: cancelledOrdinal)
        await cancelled.value

        #expect(await loader.state == failed)
        await loader.itemAppeared(direction == .above ? 9 : 4)
        #expect(list.requests == setupRequests + [request, request])
        await loader.retry()
        let recovered = await loader.state
        #expect(list.requests == setupRequests + [request, request, request])
        #expect(ids(recovered) == loaded && recovered.phase == .idle && recovered.failure == nil)
    }

    @Test("재시도 중 커서 만료로 시작한 첫 페이지 조회를 취소해도 기존 실패를 복원한다")
    func cancelledCursorRefreshRetainsFailure() async throws {
        let list = FakeList(count: 12, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        list.behave(.fail(.connectionFailed(.refused)), onRequest: 1)
        await loader.loadBelow()
        let failed = await loader.state
        try #require(failed.failure == PageLoadFailure(direction: .below, error: .connectionFailed(.refused)))
        list.behave(.expire, onRequest: 2)
        list.gate(onRequest: 3)

        let cancelled = Task { await loader.retry() }
        await list.waitForRequestCount(4)
        #expect(await loader.state.phase == .reloading)
        cancelled.cancel()
        list.release(request: 3)
        await cancelled.value

        #expect(await loader.state == failed)
        await loader.retry()
        let initial = PageRequest(limit: 4)
        let next = PageRequest(limit: 4, after: "a4")
        #expect(list.requests == [initial, next, next, initial, next])
        let recovered = await loader.state
        #expect(ids(recovered) == Array(1...8) && recovered.failure == nil)
    }

    @Test("늦은 페이지는 요청 중 지운 항목을 복구하지 않고 새 요청은 서버 목록을 따른다", arguments: [false, true])
    func removalDuringFetchSurvivesLateResponse(reload: Bool) async {
        let list = FakeList(count: 8, pageSize: 4)
        let loader = PageLoader<TestItem> { request in
            var page = try await list.fetch(request)
            page.counts = TopicCounts(all: 8, active: 8, done: 0)
            return page
        }
        await loader.loadInitial()
        list.gate(onRequest: 1)
        let task = Task {
            if reload { await loader.reload() } else { await loader.loadBelow() }
        }
        await list.waitForRequestCount(2)
        let removed = await loader.remove(id: reload ? 2 : 6)
        await loader.updateCounts { $0 = TopicCounts(all: 7, active: 7, done: 0) }
        list.release(request: 1)
        await task.value
        #expect(removed == reload)
        #expect(await loader.state.counts?.all == 7)
        #expect(ids(await loader.state) == (reload ? [1, 3, 4] : [1, 2, 3, 4, 5, 7, 8]))

        await loader.reload()
        await loader.loadBelow()
        #expect(ids(await loader.state) == Array(1...8))
        #expect(await loader.state.counts?.all == 8)
    }

    @Test("첫 페이지를 기다리며 삭제한 항목은 개수에서도 한 번만 뺀다")
    func removeBeforeInitialPage() async {
        let list = FakeList(count: 8, pageSize: 4)
        let loader = PageLoader<TestItem> { request in
            var page = try await list.fetch(request)
            page.items.append(TestItem(id: 2))
            page.counts = TopicCounts(all: 8, active: 8, done: 0)
            return page
        }
        list.gate(onRequest: 0)
        let task = Task { await loader.loadInitial() }
        await list.waitForRequestCount(1)
        await loader.remove(id: 2) { counts, _ in
            counts.all -= 1
            counts.active -= 1
        }
        list.release(request: 0)
        await task.value
        #expect(ids(await loader.state) == [1, 3, 4])
        #expect(await loader.state.counts?.all == 7)
    }

    @Test("이미 받은 커서는 다시 요청하지 않는다(끝까지 가면 더 요청하지 않는다)")
    func noRepeatedCursorAndStopsAtEnd() async {
        let list = FakeList(count: 8, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        await loader.loadBelow()
        await loader.loadBelow()
        await loader.viewportChanged(firstVisible: 1, lastVisible: 8)
        await loader.loadAbove()
        #expect(list.requests == [PageRequest(limit: 4), PageRequest(limit: 4, after: "a4")])
        let state = await loader.state
        #expect(!state.hasMoreBelow && !state.hasMoreAbove)
    }

    @Test("서버가 겹치는 항목을 보내도 목록에 중복이 생기지 않는다")
    func overlappingItemsAreDeduplicated() async {
        let list = FakeList(count: 8, pageSize: 4)
        let loader = PageLoader<TestItem>(
            configuration: PageLoaderConfiguration(pageSize: 4, prefetchDistance: 2, maxRetainedItems: 100)
        ) { request in
            var page = try await list.fetch(request)
            if request.after != nil { page.items.insert(TestItem(id: 4), at: 0) }   // 4가 다시 온다
            return page
        }
        await loader.loadInitial()
        await loader.loadBelow()
        #expect(ids(await loader.state) == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test("보관 상한을 넘으면 화면에서 먼 쪽 페이지부터 내리고, 내린 쪽은 다시 불러올 수 있다")
    func evictsFarthestPageFirst() async {
        let list = FakeList(count: 40, pageSize: 4)
        let loader = makeLoader(list, prefetch: 0, cap: 10)
        await loader.loadInitial()
        await loader.viewportChanged(firstVisible: 1, lastVisible: 2)
        await loader.loadBelow()
        await loader.viewportChanged(firstVisible: 5, lastVisible: 6)
        await loader.loadBelow()                                   // 12개 > 10: 화면(5~6)에서 먼 위쪽 페이지를 내린다
        var state = await loader.state
        #expect(ids(state) == Array(5...12))
        #expect(state.hasMoreAbove, "내린 위쪽은 다시 불러올 수 있어야 한다")
        #expect(state.hasMoreBelow)

        await loader.viewportChanged(firstVisible: 6, lastVisible: 7)
        await loader.loadAbove()                                   // 위로 되돌아가면 반대쪽(아래) 끝을 내린다
        state = await loader.state
        #expect(ids(state) == Array(1...8))
        #expect(state.hasMoreBelow, "내린 아래쪽도 다시 불러올 수 있어야 한다")
        #expect(list.requests.last == PageRequest(limit: 4, before: "b5"))
    }

    @Test("보이는 페이지와 방금 불러온 페이지는 상한을 넘어도 내리지 않는다")
    func neverEvictsTheVisiblePage() async {
        let list = FakeList(count: 40, pageSize: 4)
        let loader = makeLoader(list, prefetch: 0, cap: 2)
        await loader.loadInitial()
        await loader.viewportChanged(firstVisible: 1, lastVisible: 2)
        await loader.loadBelow()
        let state = await loader.state
        #expect(ids(state) == Array(1...8))
    }

    @Test("첫 페이지를 내린 뒤에도 보이는 페이지와 새 페이지가 상한보다 우선한다")
    func protectsViewportAfterEviction() async {
        let list = FakeList(count: 12, pageSize: 4)
        let loader = makeLoader(list, prefetch: 0, cap: 6)
        await loader.loadInitial()
        await loader.viewportChanged(firstVisible: 1, lastVisible: 2)
        await loader.loadBelow()
        await loader.viewportChanged(firstVisible: 5, lastVisible: 6)
        await loader.loadBelow()
        let state = await loader.state
        #expect(ids(state) == Array(5...12))
        #expect(state.hasMoreAbove && !state.hasMoreBelow)
    }

    @Test("cursor_expired: 보이는 내용을 지우지 않고 처음부터 다시 불러와 성공하면 교체한다")
    func cursorExpiredReloadsWithoutClearing() async {
        let list = FakeList(count: 20, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        let generationBefore = await loader.state.generation

        list.behave(.expire, onRequest: 1)       // 다음 페이지 요청이 만료
        list.gate(onRequest: 2)                  // 이어지는 처음부터 다시 요청을 멈춰 둔다
        let task = Task { await loader.loadBelow() }
        await list.waitForRequestCount(3)
        let during = await loader.state
        #expect(ids(during) == [1, 2, 3, 4], "다시 불러오는 동안에도 보이는 내용이 그대로")
        #expect(during.phase == .reloading)

        list.replaceAll(Array(101...120))        // 서버 내용이 바뀐 뒤 처음 페이지
        list.release(request: 2)
        await task.value
        let after = await loader.state
        #expect(ids(after) == [101, 102, 103, 104])
        #expect(after.generation == generationBefore + 1)
        #expect(after.failure == nil && after.phase == .idle)
        #expect(list.requests == [
            PageRequest(limit: 4), PageRequest(limit: 4, after: "a4"), PageRequest(limit: 4),
        ])
    }

    @Test("cursor_expired 복구 요청도 실패하면 보이는 내용을 지키고 재시도 가능한 오류를 노출한다")
    func cursorExpiredThenReloadFailureKeepsContent() async {
        let list = FakeList(count: 20, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        list.behave(.expire, onRequest: 1)
        list.behave(.fail(.connectionFailed(.timeout)), onRequest: 2)
        await loader.loadBelow()
        var state = await loader.state
        #expect(ids(state) == [1, 2, 3, 4])
        #expect(state.failure == PageLoadFailure(direction: .initial, error: .connectionFailed(.timeout)))
        await loader.retry()
        state = await loader.state
        #expect(state.failure == nil && ids(state) == [1, 2, 3, 4])
        #expect(state.generation == 2)
    }

    @Test("페이지 요청 실패: 보인 내용 유지 + 재시도 가능한 오류 상태, 자동 재시도 없음")
    func pageFailureKeepsContentAndDoesNotRetrySilently() async {
        let list = FakeList(count: 20, pageSize: 4)
        let loader = makeLoader(list, prefetch: 4)
        await loader.loadInitial()
        list.behave(.fail(.connectionFailed(.refused)), onRequest: 1)

        await loader.viewportChanged(firstVisible: 1, lastVisible: 4)
        var state = await loader.state
        #expect(ids(state) == [1, 2, 3, 4], "실패해도 이미 보인 내용은 그대로")
        #expect(state.failure == PageLoadFailure(direction: .below, error: .connectionFailed(.refused)))
        #expect(state.phase == .idle)
        #expect(list.requests.count == 2)

        await loader.viewportChanged(firstVisible: 2, lastVisible: 4)   // 스크롤이 계속돼도 조용히 다시 시도하지 않는다
        #expect(list.requests.count == 2)

        await loader.retry()                                           // 사용자가 다시 시도
        state = await loader.state
        #expect(list.requests.count == 3)
        #expect(list.requests[2] == list.requests[1], "같은 커서로 다시 요청")
        #expect(ids(state) == Array(1...8) && state.failure == nil)
    }

    @Test("처음 불러오기 실패: 빈 목록 + 오류 상태, 재시도하면 불러온다")
    func initialFailureThenRetry() async {
        let list = FakeList(count: 6, pageSize: 4)
        list.behave(.fail(.unauthorized(ServerMessage())), onRequest: 0)
        let loader = makeLoader(list)
        await loader.loadInitial()
        var state = await loader.state
        #expect(state.items.isEmpty && !state.hasLoadedInitialPage)
        #expect(state.failure == PageLoadFailure(direction: .initial, error: .unauthorized(ServerMessage())))
        await loader.retry()
        state = await loader.state
        #expect(ids(state) == [1, 2, 3, 4] && state.failure == nil && state.hasLoadedInitialPage)
    }

    @Test("메시지형 목록: 처음은 가장 최신(끝) 페이지이고 위로 스크롤하면 과거를 앞에 붙인다")
    func newestFirstListLoadsAbove() async {
        let list = FakeList(count: 40, pageSize: 10, startAtBottom: true)
        let loader = makeLoader(list, pageSize: 10, prefetch: 2)
        await loader.loadInitial()
        var state = await loader.state
        #expect(ids(state) == Array(31...40))
        #expect(state.hasMoreAbove && !state.hasMoreBelow)

        await loader.viewportChanged(firstVisible: 33, lastVisible: 40)   // 맨 위까지 남은 항목 2 <= 2
        state = await loader.state
        #expect(ids(state) == Array(21...40), "과거 페이지가 표시 순서대로 앞에 붙는다")
        #expect(list.requests.last == PageRequest(limit: 10, before: "b31"))
    }

    @Test("실시간 갱신: 끝까지 불러온 쪽에만 끼워 넣고, 있는 항목은 그 자리에서 바꾼다")
    func liveMutationsRespectUnloadedEdges() async {
        let list = FakeList(count: 8, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        #expect(await loader.insertAtEnd(TestItem(id: 99)) == false, "아래에 아직 안 불러온 항목이 있으면 끼워 넣지 않는다")
        #expect(await loader.insertAtStart(TestItem(id: 0)) == true, "위쪽은 끝까지 불러왔으니 맨 앞에 넣는다")
        await loader.loadBelow()
        #expect(await loader.insertAtEnd(TestItem(id: 99)) == true)
        #expect(ids(await loader.state) == [0, 1, 2, 3, 4, 5, 6, 7, 8, 99])
        #expect(await loader.remove(id: 3) == true)
        #expect(await loader.remove(id: 3) == false)
        #expect(await loader.modify(id: 5) { _ in } == true)
        #expect(ids(await loader.state) == [0, 1, 2, 4, 5, 6, 7, 8, 99])
    }

    // hejo-v1-2(질문창 성공 처리): 이미 있는 항목은 건드리지 않고(`false`) 없을 때만 맨 앞에 넣는다.
    @Test("insertAtStartIfAbsent: 있으면 그대로 두고 false, 없으면 맨 앞에 넣고 true")
    func insertAtStartIfAbsentKeepsExistingItems() async {
        let list = FakeList(count: 3, pageSize: 4)
        let loader = makeLoader(list)
        await loader.loadInitial()
        #expect(await loader.insertAtStartIfAbsent(TestItem(id: 2)) == false)
        #expect(ids(await loader.state) == [1, 2, 3])
        #expect(await loader.insertAtStartIfAbsent(TestItem(id: 0)) == true)
        #expect(ids(await loader.state) == [0, 1, 2, 3])
    }

    @Test("상태 스트림은 현재 상태를 먼저 내고 이후 변화를 낸다")
    func stateStreamPublishesChanges() async {
        let list = FakeList(count: 8, pageSize: 4)
        let loader = makeLoader(list)
        var iterator = await loader.states().makeAsyncIterator()
        let initial = await iterator.next()
        #expect(initial?.items.isEmpty == true)
        await loader.loadInitial()
        var last = initial
        while let next = await iterator.next() {
            last = next
            if next.phase == .idle && next.hasLoadedInitialPage { break }
        }
        #expect(last.map(ids) == [1, 2, 3, 4])
    }

    @Test("설정값 보정: 보관 상한은 1 이상, 미리 요청 거리는 0 이상")
    func configurationIsSanitized() {
        let c = PageLoaderConfiguration(pageSize: 5, prefetchDistance: -3, maxRetainedItems: 0)
        #expect(c.prefetchDistance == 0 && c.maxRetainedItems == 1)
        #expect(PageLoaderConfiguration.defaultMaxRetainedItems == 300)
        #expect(PageLoaderConfiguration.defaultPrefetchDistance == 8)
    }
}

/// 번호가 바뀌는 메시지 목록을 흉내 내는 가짜 서버. 커서는 계약처럼 번호를 담는다.
/// `hold()` 뒤의 요청은 페이지를 **먼저 읽고** 풀어 줄 때까지 응답을 늦춘다(이동 전에 읽힌 늦은 응답).
private actor FakeMessages {
    private var all: [Message]
    private let pageSize: Int
    private var holding = false
    private var isRead = false
    private var reader: CheckedContinuation<Void, Never>?
    private var gate: CheckedContinuation<Void, Never>?

    init(_ seqs: ClosedRange<Int>, pageSize: Int) {
        all = seqs.map { FakeMessages.message($0) }
        self.pageSize = pageSize
    }

    /// id는 처음 번호로 만든다(`m5`). 번호가 바뀌어도 id는 그대로다.
    static func message(_ n: Int, seq: Int? = nil, text: String = "", state: MessageState = .completed) -> Message {
        Message(id: "m\(n)", topicID: "topic_1", seq: seq ?? n, authorKind: .agent, authorProfile: "atlas",
                text: text, state: state, createdAt: "2026-01-01T00:00:00Z")
    }

    func hold() { holding = true }
    func waitUntilRead() async { if !isRead { await withCheckedContinuation { reader = $0 } } }
    func release() {
        holding = false
        isRead = false
        gate?.resume()
        gate = nil
    }

    /// 끼워 넣기: 새 글 `n`을 넣고 `answer`를 맨 끝으로 옮긴다.
    func steer(_ n: Int, answer: String) {
        all.append(FakeMessages.message(n))
        guard let i = all.firstIndex(where: { $0.id == answer }) else { return }
        var moved = all.remove(at: i)
        moved.seq = n + 1
        all.append(moved)
    }

    func fetch(_ request: PageRequest) async -> Page<Message> {
        let page = read(request)
        if holding {
            await withCheckedContinuation { continuation in
                gate = continuation
                isRead = true
                reader?.resume()
                reader = nil
            }
        }
        return page
    }

    private func read(_ request: PageRequest) -> Page<Message> {
        let items: [Message]
        if let before = request.before.flatMap(Int.init) {
            items = Array(all.filter { $0.seq < before }.suffix(pageSize))
        } else if let after = request.after.flatMap(Int.init) {
            items = Array(all.filter { $0.seq > after }.prefix(pageSize))
        } else {
            items = Array(all.suffix(pageSize))
        }
        guard let first = items.first, let last = items.last else { return Page(items: [], page: PageInfo(limit: pageSize)) }
        return Page(items: items, page: PageInfo(
            limit: pageSize, before: first.id == all.first?.id ? nil : String(first.seq),
            after: last.id == all.last?.id ? nil : String(last.seq)))
    }
}

/// 보호하는 계약: 6절 '끼워 넣은 글의 순서'와 7절의 이동 예외(id로 합치고 큰 번호 쪽 자리를 지킨다).
@Suite("PageLoader: 끼워 넣은 글의 자리(place)")
struct MessagePlacementTests {
    private func makeLoader(_ server: FakeMessages, cap: Int = 1000) -> PageLoader<Message> {
        PageLoader(configuration: PageLoaderConfiguration(prefetchDistance: 0, maxRetainedItems: cap)) { await server.fetch($0) }
    }
    private func ids(_ loader: PageLoader<Message>) async -> [String] { await loader.state.items.map(\.id) }
    private func seqs(_ loader: PageLoader<Message>) async -> [Int] { await loader.state.items.map(\.seq) }
    private func names(_ numbers: [Int]) -> [String] { numbers.map { "m\($0)" } }
    private let message = FakeMessages.message(_:seq:text:state:)

    /// 응답이 읽힌 뒤 도착하기 전에 `body`를 한다.
    private func during(
        _ server: FakeMessages, _ load: @escaping @Sendable () async -> Void, _ body: () async -> Void
    ) async {
        await server.hold()
        let task = Task { await load() }
        await server.waitUntilRead()
        await body()
        await server.release()
        await task.value
    }

    @Test("한 번 끼워 넣으면 답이 글 아래로 가고, 두 번이면 두 글 아래로 간다")
    func steerOnceAndTwice() async {
        let server = FakeMessages(1...2, pageSize: 10)
        let loader = makeLoader(server)
        await loader.loadInitial()
        #expect(await loader.place(message(3, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 4)]))
        #expect(await ids(loader) == ["m1", "m3", "m2"])
        #expect(await loader.place(message(5, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 6)]))
        #expect(await ids(loader) == ["m1", "m3", "m5", "m2"])
        #expect(await seqs(loader) == [1, 3, 5, 6])
    }

    @Test("답이 여럿이면 서로의 앞뒤를 지키고, 멈춰 있던 다른 글은 그대로다")
    func severalAnswersKeepTheirOrder() async {
        let loader = makeLoader(FakeMessages(1...4, pageSize: 10))
        await loader.loadInitial()
        await loader.place(message(5, nil, "", .completed), moved: [
            MessageMove(messageID: "m2", seq: 6), MessageMove(messageID: "m3", seq: 7),
        ])
        #expect(await ids(loader) == names([1, 4, 5, 2, 3]))
    }

    @Test("작은 번호는 자리를 되돌리지 않고 내용만 바꾸며, 큰 번호로 온 글은 자리도 옮긴다")
    func smallerSeqKeepsPlace() async {
        let loader = makeLoader(FakeMessages(1...3, pageSize: 10))
        await loader.loadInitial()
        await loader.place(message(4, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 5)])
        await loader.place(message(2, 2, "늦은 본문", .completed), moved: [MessageMove(messageID: "m3", seq: 1)])
        #expect(await ids(loader) == names([1, 3, 4, 2]))
        #expect(await seqs(loader) == [1, 3, 4, 5])
        #expect(await loader.state.items.last?.text == "늦은 본문")
        await loader.place(message(3, 9, "", .completed), moved: [])
        #expect(await ids(loader) == names([1, 4, 2, 3]))
    }

    @Test("이동과 새 글을 한 번에 발행한다", .timeLimit(.minutes(1)))
    func publishesOnce() async {
        let loader = makeLoader(FakeMessages(1...2, pageSize: 10))
        await loader.loadInitial()
        let stream = await loader.states()
        let (subscribed, signal) = AsyncStream.makeStream(of: Void.self)
        let next = Task {
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()          // 구독 즉시 오는 지금 상태
            signal.finish()
            return await iterator.next()?.items.map(\.id)
        }
        // 기다리는 구독자는 첫 발행을 그대로 받는다. 이동만 반영된 중간 상태가 있으면 여기서 드러난다.
        for await _ in subscribed {}
        for _ in 0..<50 { await Task.yield() }
        await loader.place(message(3, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 4)])
        #expect(await next.value == ["m1", "m3", "m2"])
    }

    @Test("빈 목록에는 넣고, 첫 페이지 전에는 넣지 않는다")
    func emptyAndUnloadedLists() async {
        let empty = PageLoader<Message> { _ in Page(items: [], page: PageInfo(limit: 10)) }
        #expect(await empty.place(message(1, nil, "", .completed), moved: []) == false)
        #expect(await empty.state.items.isEmpty)
        await empty.loadInitial()
        #expect(await empty.place(message(1, nil, "", .completed), moved: [MessageMove(messageID: "없는 답", seq: 2)]))
        #expect(await ids(empty) == ["m1"])
    }

    @Test("첫 페이지를 기다리는 중에 온 글과 그 조각은 응답에 없어도 남는다")
    func placedBeforeInitialResponse() async {
        let server = FakeMessages(1...2, pageSize: 10)
        let loader = makeLoader(server)
        await during(server, { await loader.loadInitial() }) {
            #expect(await loader.place(message(3, nil, "앞", .streaming), moved: []) == false)
            await loader.modify(id: "m3") { $0.text += "뒤" }
            await loader.place(message(4, nil, "", .completed), moved: [
                MessageMove(messageID: "m2", seq: 5), MessageMove(messageID: "m3", seq: 6),
            ])
        }
        #expect(await ids(loader) == names([1, 4, 2, 3]))
        #expect(await loader.state.items.last?.text == "앞뒤")
    }

    @Test("새로 고침이 이동 전에 읽은 페이지로 끝나도 자리와 새 글을 지킨다", arguments: [2, 10])
    func staleReloadKeepsPlacement(pageSize: Int) async {
        // 2개짜리 페이지면 옮겨진 답(m2)이 이동 전 최신 페이지에 아예 없다.
        let server = FakeMessages(1...4, pageSize: pageSize)
        let loader = makeLoader(server)
        await loader.loadInitial()
        await loader.loadAbove()
        await during(server, { await loader.reload() }) {
            await loader.place(message(5, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 6)])
        }
        #expect(await ids(loader) == names(pageSize == 2 ? [3, 4, 5, 2] : [1, 3, 4, 5, 2]))
        #expect(await loader.state.generation == 2)
    }

    @Test("새로 고침 도중 나눈 답은 원래 자리와 새 자리의 본문이 다르다")
    func staleReloadKeepsSplitText() async {
        let stale = message(1, nil, "먼저", .streaming)
        let gate = FakeMessages(1...1, pageSize: 10)
        let loader = PageLoader<Message> { request in
            _ = await gate.fetch(request)
            return Page(items: [stale], page: PageInfo(limit: 10))
        }
        await loader.loadInitial()
        await during(gate, { await loader.reload() }) {
            await loader.place(message(1, 3, "", .streaming), moved: [])
            await loader.place(message(4, 1, "먼저", .completed), moved: [])
            await loader.modify(id: "m1") { $0.text += "다음" }
        }
        #expect(await loader.state.items.map(\.text) == ["먼저", "다음"])
    }

    @Test("새로 고침 중 답이 끝났으면 진행 중이던 페이지 내용으로 되돌리지 않는다")
    func staleReloadKeepsFinishedAnswer() async {
        let stale = message(1, nil, "쓰는 중", .streaming)
        let gate = FakeMessages(1...1, pageSize: 1)
        let loader = PageLoader<Message> { request in
            _ = await gate.fetch(request)
            return Page(items: [stale], page: PageInfo(limit: 10))
        }
        await loader.loadInitial()
        await during(gate, { await loader.reload() }) {
            await loader.place(message(1, nil, "다 썼다", .completed), moved: [])
        }
        #expect(await loader.state.items.map(\.text) == ["다 썼다"])
    }

    @Test("위쪽 페이지를 기다리는 중에 그 페이지의 답이 옮겨지면 옛 자리에 되살리지 않는다")
    func staleAbovePageDoesNotRestoreOldPlace() async {
        let server = FakeMessages(1...6, pageSize: 3)
        let loader = makeLoader(server)
        await loader.loadInitial()
        await during(server, { await loader.loadAbove() }) {
            await server.steer(7, answer: "m2")
            await loader.place(message(7, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 8)])
        }
        #expect(await ids(loader) == names([1, 3, 4, 5, 6, 7, 2]))
    }

    @Test("아래쪽을 덜 불러왔으면 넣지 않고, 옮겨진 답은 목록에서 빠졌다가 다음 페이지로 한 번만 돌아온다")
    func unloadedBelow() async {
        let server = FakeMessages(1...6, pageSize: 3)
        let loader = makeLoader(server, cap: 3)
        await loader.loadInitial()
        await loader.loadAbove()                       // 상한 때문에 아래쪽(4~6)을 내린다
        #expect(await ids(loader) == names([1, 2, 3]))
        await server.steer(7, answer: "m3")            // 커서가 가리키던 끝 항목이 옮겨진다
        #expect(await loader.place(message(7, nil, "", .completed), moved: [MessageMove(messageID: "m3", seq: 8)]) == false)
        #expect(await ids(loader) == names([1, 2]))
        #expect(await loader.state.hasMoreBelow)

        await loader.viewportChanged(firstVisible: "m1", lastVisible: "m1")
        await loader.loadBelow()
        await loader.loadBelow()
        #expect(await ids(loader) == names([1, 2, 4, 5, 6, 7, 3]))
        #expect(await loader.state.hasMoreBelow == false)
    }

    @Test("마지막 아래 페이지가 이동 전에 읽혔어도 옮겨진 답과 새 글을 잃지 않는다")
    func staleBelowPageKeepsMovedAnswer() async {
        let server = FakeMessages(1...6, pageSize: 3)
        let loader = makeLoader(server, cap: 3)
        await loader.loadInitial()
        await loader.loadAbove()
        await loader.viewportChanged(firstVisible: "m1", lastVisible: "m1")
        await during(server, { await loader.loadBelow() }) {
            #expect(await loader.place(message(7, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 8)]) == false)
        }
        #expect(await ids(loader) == names([1, 3, 4, 5, 6, 7, 2]))
    }

    @Test("이동 뒤에 읽은 아래 페이지에 같은 답이 다시 오면 큰 번호 쪽 자리에 한 번만 둔다")
    func mergePrefersLargerSeq() async {
        let server = FakeMessages(1...8, pageSize: 4)
        let loader = makeLoader(server, cap: 4)
        await loader.loadInitial()
        await loader.loadAbove()
        await loader.viewportChanged(firstVisible: "m1", lastVisible: "m1")
        await server.steer(9, answer: "m2")            // 이벤트는 아직 오지 않았다
        await loader.loadBelow()
        await loader.loadBelow()
        #expect(await ids(loader) == names([1, 3, 4, 5, 6, 7, 8, 9, 2]))
        await loader.place(message(9, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 10)])
        #expect(await seqs(loader) == [1, 3, 4, 5, 6, 7, 8, 9, 10])
    }

    @Test("위쪽에 아직 안 불러온 글이 있으면 그쪽 번호의 글은 넣지 않고, 올라가면 제자리에 한 번 나온다")
    func olderThanLoadedRange() async {
        let server = FakeMessages(1...6, pageSize: 3)
        let loader = makeLoader(server)
        await loader.loadInitial()
        #expect(await loader.place(message(2, nil, "", .completed), moved: []) == false)
        #expect(await ids(loader) == names([4, 5, 6]))
        await loader.loadAbove()
        #expect(await ids(loader) == names([1, 2, 3, 4, 5, 6]))
    }

    @Test("요청 중에 지운 글은 늦은 응답·이동·다시 온 글로 되살아나지 않는다")
    func removedMessageStaysRemoved() async {
        let server = FakeMessages(1...3, pageSize: 10)
        let loader = makeLoader(server)
        await loader.loadInitial()
        await during(server, { await loader.reload() }) {
            await loader.place(message(4, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 5)])
            await loader.remove(id: "m2")
            await loader.remove(id: "m4")
            #expect(await loader.place(message(4, nil, "", .completed), moved: [MessageMove(messageID: "m2", seq: 5)]) == false)
        }
        #expect(await ids(loader) == names([1, 3]))
    }
}

@Suite("PageLoader × PluginClient(세 목록 연결)", .serialized)
struct PageLoaderFactoryTests {
    @Test("메시지 로더: 커서 없이 최신 페이지를 받고 before 커서로 과거를 이어 받는다(예시 messages-list-ok)")
    func messagesLoaderUsesBeforeCursor() async throws {
        let example = try ExampleFiles.load("plugin", "messages-list-ok.json")
        let server = MockServer()
        server.stub(example.mockOutcome())
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let loader = PageLoader.messages(client: client, topicID: "topic_example_5")
        await loader.loadInitial()
        var state = await loader.state
        #expect(state.items.map(\.seq) == [4, 5, 6])
        #expect(state.hasMoreAbove && !state.hasMoreBelow)
        #expect(server.requests[0].queryItems == ["limit": String(ContractConstants.messagesLimitDefault)])

        await loader.loadAbove()
        state = await loader.state
        #expect(server.requests[1].queryItems["before"] == "cur_example_m1")
        #expect(server.requests[1].queryItems["after"] == nil)
        #expect(state.items.map(\.seq) == [4, 5, 6], "같은 응답이 다시 와도 중복되지 않는다")
    }

    @Test("프로젝트·주제 로더는 after 커서로 이어 받고 필터를 쿼리에 싣는다(예시 projects/topics-list-ok)")
    func projectAndTopicLoadersUseAfterCursor() async throws {
        let projects = try ExampleFiles.load("plugin", "projects-list-ok.json")
        let server = MockServer()
        server.stub(projects.mockOutcome())
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let projectLoader = PageLoader.projects(client: client)
        await projectLoader.loadInitial()
        await projectLoader.loadBelow()
        #expect(server.requests[0].queryItems == ["limit": String(ContractConstants.projectsLimitDefault)])
        #expect(server.requests[1].queryItems["after"] == "cur_example_p2")

        let topics = try ExampleFiles.load("plugin", "topics-list-ok.json")
        let topicServer = MockServer()
        topicServer.stub(topics.mockOutcome())
        let topicClient = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: topicServer.transport)
        let topicLoader = PageLoader.topics(client: topicClient, projectID: "proj_example_4", filter: .active, includeArchived: true)
        await topicLoader.loadInitial()
        let state = await topicLoader.state
        let query = topicServer.requests[0].queryItems
        #expect(query["filter"] == "active" && query["include_archived"] == "true")
        #expect(query["limit"] == String(ContractConstants.topicsLimitDefault))
        #expect(state.counts == TopicCounts(all: 1001, active: 1, done: 1000))
        #expect(state.items.map(\.flightNo) == [1001, 1000, 999])
    }

    @Test("서버가 cursor_expired(410)를 주면 로더가 처음부터 다시 불러온다(실제 오류 경로)")
    func expiredCursorFromServerTriggersReload() async throws {
        let ok = try ExampleFiles.load("plugin", "projects-list-ok.json")
        let expired = try ExampleFiles.load("plugin", "projects-list-cursor-expired.json")
        let server = MockServer()
        server.stub { request in
            request.queryItems["after"] != nil ? expired.mockOutcome() : ok.mockOutcome()
        }
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let loader = PageLoader.projects(client: client)
        await loader.loadInitial()
        await loader.loadBelow()
        let state = await loader.state
        #expect(server.requests.map { $0.queryItems["after"] } == [nil, "cur_example_p2", nil])
        #expect(state.failure == nil)
        #expect(state.items.map(\.id) == ["proj_example_1", "proj_example_2"])
        #expect(state.generation == 2)
    }
}

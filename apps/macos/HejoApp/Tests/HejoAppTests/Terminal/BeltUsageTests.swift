import Foundation
import Testing
@testable import HejoApp

// 보호하는 기준: REQ-HV11-19 AC-04(수락 시험 19.AC-04) — 프로젝트 선택 때 1회, 전달 완료 때 1회, 10초 안의 완료 여러 개는
// 10초가 끝날 때 1회로 모임(0회가 아님), 프로젝트를 바꾼 뒤 늦게 온 이전 프로젝트의 응답이 값을 덮어쓰지 않음,
// 실패하면 값 0과 오류 표시 없음, 날짜가 바뀌면 새 since.

/// 시험이 쥐는 읽기: 부른 기록을 남기고, `hold`면 시험이 풀 때까지 응답을 미룬다.
/// 저장소는 읽기를 메인 액터 밖(전역 실행기)에서 부르므로, 거의 동시에 시작한 두 읽기가 이 스텁에 들어오는 순서(= 번호)는 정해져 있지 않다.
/// 번호로 응답을 고르는 시험은 앞 읽기가 스텁에서 기다리는 것을 확인한 뒤에 다음 읽기를 시작해야 한다.
private final class FetchStub: @unchecked Sendable {
    struct Call: Equatable { let projectID: String; let since: Date }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var waiting: [Int: CheckedContinuation<Int, Error>] = [:]
    var values: [String: Int] = [:]
    var failing: Set<String> = []
    var hold = false

    var calls: [Call] { lock.withLock { _calls } }

    func callAsFunction(_ projectID: String, _ since: Date) async throws -> Int {
        let (index, held, value, fails) = lock.withLock { () -> (Int, Bool, Int, Bool) in
            _calls.append(Call(projectID: projectID, since: since))
            return (_calls.count - 1, hold, values[projectID] ?? 0, failing.contains(projectID))
        }
        if held {
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting[index] = continuation }
            }
        }
        if fails { throw URLError(.cannotConnectToHost) }
        return value
    }

    func isWaiting(_ index: Int) -> Bool { lock.withLock { waiting[index] != nil } }

    func release(_ index: Int, _ result: Result<Int, Error>) {
        let continuation = lock.withLock { waiting.removeValue(forKey: index) }
        continuation?.resume(with: result)
    }
}

/// 손으로 돌리는 시계와 예약.
@MainActor
private final class ManualTime {
    var current: Date
    var scheduled: [(at: Date, action: @MainActor () -> Void)] = []

    init(_ start: Date) { current = start }

    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        scheduled.append((current.addingTimeInterval(delay), action))
    }

    /// `seconds`만큼 시간을 보내고 그동안 때가 된 예약을 부른다.
    func advance(_ seconds: TimeInterval) {
        current = current.addingTimeInterval(seconds)
        let due = scheduled.filter { $0.at <= current }
        scheduled.removeAll { $0.at <= current }
        for item in due { item.action() }
    }
}

@MainActor
@Suite struct BeltUsageTests {
    private static let seoul = TimeZone(identifier: "Asia/Seoul")!

    private static func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    private func make(start: String = "2026-03-02T10:00:00+09:00") -> (BeltUsageStore, FetchStub, ManualTime) {
        let stub = FetchStub()
        let time = ManualTime(Self.date(start))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.seoul
        let store = BeltUsageStore(
            fetch: { try await stub($0, $1) },
            now: { time.current },
            calendar: calendar,
            schedule: { delay, action in time.schedule(delay, action) })
        return (store, stub, time)
    }

    @Test("프로젝트를 고르면 한 번 읽고, since는 기기 시간대의 오늘 0시다")
    func selectReadsOnce() async {
        let (store, stub, _) = make()
        stub.values = ["p1": 412_300]
        #expect(store.todayTokens == nil)
        store.selectProject("p1")
        await store.settle()
        #expect(stub.calls == [.init(projectID: "p1", since: Self.date("2026-03-02T00:00:00+09:00"))])
        #expect(store.todayTokens == 412_300)
    }

    @Test("전달 완료 이벤트 때 한 번 읽는다(10초가 지난 뒤)")
    func completionReadsOnce() async {
        let (store, stub, time) = make()
        stub.values = ["p1": 100]
        store.selectProject("p1")
        await store.settle()
        time.advance(15)
        stub.values = ["p1": 250]
        store.deliveryFinished(projectID: "p1")
        await store.settle()
        #expect(stub.calls.count == 2)
        #expect(store.todayTokens == 250)
    }

    @Test("10초 안의 완료 이벤트 여러 개는 10초가 끝날 때 정확히 한 번 읽는다(0회가 아님)")
    func completionsInsideTheWindowCoalesceIntoOneRead() async {
        let (store, stub, time) = make()
        stub.values = ["p1": 100]
        store.selectProject("p1")
        await store.settle()
        stub.values = ["p1": 180]
        time.advance(2)
        store.deliveryFinished(projectID: "p1")
        time.advance(3)
        store.deliveryFinished(projectID: "p1")
        store.deliveryFinished(projectID: "p1")
        await store.settle()
        #expect(stub.calls.count == 1)  // 창 안에서는 다시 읽지 않는다
        #expect(time.scheduled.count == 1)  // 예약은 하나
        time.advance(4)
        await store.settle()
        #expect(stub.calls.count == 1)
        time.advance(1)  // 처음 읽은 뒤 10초
        await store.settle()
        #expect(stub.calls.count == 2)
        #expect(store.todayTokens == 180)
        time.advance(30)  // 모아 둔 것이 없으면 더 읽지 않는다
        await store.settle()
        #expect(stub.calls.count == 2)
    }

    @Test("창 끝의 읽기 뒤 10초 안에 온 완료도 다음 창 끝에 한 번 읽는다")
    func nextWindowAlsoCoalesces() async {
        let (store, stub, time) = make()
        store.selectProject("p1")
        await store.settle()
        time.advance(1)
        store.deliveryFinished(projectID: "p1")
        time.advance(9)
        await store.settle()
        #expect(stub.calls.count == 2)
        time.advance(1)
        store.deliveryFinished(projectID: "p1")
        time.advance(8)
        #expect(stub.calls.count == 2)
        time.advance(1)
        await store.settle()
        #expect(stub.calls.count == 3)
    }

    @Test("다른 프로젝트의 완료 이벤트는 읽지 않는다")
    func otherProjectsCompletionIsIgnored() async {
        let (store, stub, time) = make()
        store.selectProject("p1")
        await store.settle()
        time.advance(20)
        store.deliveryFinished(projectID: "p2")
        await store.settle()
        #expect(stub.calls.map(\.projectID) == ["p1"])
    }

    @Test("프로젝트를 바꾼 뒤 늦게 온 이전 프로젝트의 응답은 값을 덮어쓰지 않는다")
    func lateResponseOfThePreviousProjectIsDiscarded() async throws {
        let (store, stub, _) = make()
        stub.hold = true
        store.selectProject("p1")
        try await waitUntil { stub.isWaiting(0) }  // 0번 = p1으로 정해 둔다
        store.selectProject("p2")
        try await waitUntil { stub.isWaiting(1) }
        #expect(stub.calls.map(\.projectID) == ["p1", "p2"])
        stub.release(1, .success(2_000))
        try await waitUntil { store.todayTokens == 2_000 }
        stub.release(0, .success(999_999))  // p1의 늦은 응답
        await store.settle()
        #expect(store.todayTokens == 2_000)
        #expect(stub.calls.map(\.projectID) == ["p1", "p2"])
    }

    @Test("이전 프로젝트의 창 예약은 프로젝트를 바꾸면 읽지 않는다")
    func scheduledReadOfThePreviousProjectIsDropped() async {
        let (store, stub, time) = make()
        store.selectProject("p1")
        await store.settle()
        time.advance(1)
        store.deliveryFinished(projectID: "p1")
        store.selectProject("p2")
        await store.settle()
        time.advance(20)
        await store.settle()
        #expect(stub.calls.map(\.projectID) == ["p1", "p2"])
    }

    @Test("같은 프로젝트의 옛 응답이 새 응답보다 늦게 와도 새 값을 지킨다")
    func olderResponseOfTheSameProjectIsDiscarded() async throws {
        let (store, stub, time) = make()
        stub.hold = true
        store.selectProject("p1")
        try await waitUntil { stub.isWaiting(0) }  // 0번 = 옛 읽기로 정해 둔다
        time.advance(11)
        store.deliveryFinished(projectID: "p1")
        try await waitUntil { stub.isWaiting(1) }  // 1번 = 새 읽기
        stub.release(1, .success(500))
        try await waitUntil { store.todayTokens == 500 }
        stub.release(0, .success(100))
        await store.settle()
        #expect(store.todayTokens == 500)
    }

    @Test("읽기에 실패하면 조용히 0으로 본다")
    func failureIsSilentlyZero() async {
        let (store, stub, _) = make()
        stub.failing = ["p1"]
        store.selectProject("p1")
        await store.settle()
        #expect(store.todayTokens == 0)
    }

    @Test("선택을 풀면 값이 없고 읽지 않는다")
    func deselect() async {
        let (store, stub, _) = make()
        stub.values = ["p1": 10]
        store.selectProject("p1")
        await store.settle()
        store.selectProject(nil)
        await store.settle()
        #expect(store.todayTokens == nil)
        store.deliveryFinished(projectID: "p1")
        await store.settle()
        #expect(stub.calls.count == 1)
    }

    @Test("날짜가 바뀌면 다음 읽기부터 새 0시를 since로 쓴다")
    func newMidnightAfterDateChange() async {
        let (store, stub, time) = make(start: "2026-03-02T23:59:55+09:00")
        store.selectProject("p1")
        await store.settle()
        time.advance(15)  // 2026-03-03T00:00:10+09:00
        store.deliveryFinished(projectID: "p1")
        await store.settle()
        #expect(stub.calls.map(\.since) == [
            Self.date("2026-03-02T00:00:00+09:00"), Self.date("2026-03-03T00:00:00+09:00"),
        ])
    }

    @Test("BeltUsageProviding으로 쓸 수 있다")
    func conformsToTheSharedProtocol() async {
        let (store, stub, _) = make()
        stub.values = ["p1": 7]
        let provider: any BeltUsageProviding = store
        provider.selectProject("p1")
        await store.settle()
        #expect(provider.todayTokens == 7)
    }

    /// 조건을 기다린다. 전체 시험을 함께 돌리면 메인 액터가 몇 초씩 붙잡히므로 횟수가 아니라 시각(10초)으로 끊는다.
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        if condition() { return }
        Issue.record("기다린 조건이 충족되지 않았다")
    }
}

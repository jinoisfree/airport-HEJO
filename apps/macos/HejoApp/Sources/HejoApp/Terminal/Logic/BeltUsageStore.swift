import Foundation
import Observation

/// 선택한 프로젝트의 오늘 토큰 사용량을 읽어 들고 있는다(REQ-HV11-19 AC-04, 계약 6절 `GET /projects/{project_id}/usage`).
///
/// - 프로젝트를 고를 때 한 번, 그 프로젝트의 전달이 끝났다는 이벤트를 받을 때 읽는다.
/// - 같은 프로젝트는 마지막으로 읽기 시작한 뒤 `window`(10초) 안에 다시 읽지 않는다. 그 사이에 온 완료 이벤트는 버리지 않고 모아
///   창이 끝날 때 **한 번** 읽는다(마지막 전달이 빠지지 않게).
/// - 응답이 왔을 때 선택한 프로젝트가 바뀌었거나 그 뒤에 더 새 읽기를 시작했으면 그 응답은 버린다.
/// - `since`는 `calendar`(기기 시간대)의 오늘 0시다. 읽을 때마다 지금 시각으로 구하므로 날짜가 바뀌면 다음 읽기부터 새 0시를 쓴다.
/// - 읽기에 실패하면 조용히 0으로 본다(오류 표시 없음, 사람 수는 기본).
@MainActor
@Observable
final class BeltUsageStore: BeltUsageProviding {
    /// 다시 읽지 않는 창(초) `[제안값]`.
    static let defaultWindow: TimeInterval = 10

    /// `(지연 초, 할 일)`: 지연 뒤에 할 일을 메인 액터에서 한 번 부른다.
    typealias Scheduler = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private(set) var todayTokens: Int?

    @ObservationIgnored private let fetch: @Sendable (String, Date) async throws -> Int
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let schedule: Scheduler
    @ObservationIgnored private let window: TimeInterval

    @ObservationIgnored private(set) var selectedProjectID: String?
    /// 프로젝트를 바꿀 때마다 올린다(이전 프로젝트의 응답·예약을 버리는 표).
    @ObservationIgnored private var generation = 0
    /// 읽기를 시작할 때마다 올린다(같은 프로젝트의 늦게 온 옛 응답을 버리는 표).
    @ObservationIgnored private var latestRead = 0
    @ObservationIgnored private var lastReadAt: Date?
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var windowScheduled = false
    @ObservationIgnored private var inFlight: [Int: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - fetch: `(프로젝트 id, since) → 토큰 합`. 앱에서는 `PluginClient.projectUsage(projectID:since:)`의 `totalTokens`.
    ///   - now: 지금 시각.
    ///   - calendar: 오늘 0시를 정하는 달력(시간대 포함).
    ///   - window: 같은 프로젝트를 다시 읽지 않는 시간(초).
    ///   - schedule: 창이 끝날 때 모아 둔 읽기를 부르는 예약.
    init(
        fetch: @escaping @Sendable (String, Date) async throws -> Int,
        now: @escaping @MainActor () -> Date = { Date() },
        calendar: Calendar = .current,
        window: TimeInterval = BeltUsageStore.defaultWindow,
        schedule: @escaping Scheduler = BeltUsageStore.sleepScheduler
    ) {
        self.fetch = fetch
        self.now = now
        self.calendar = calendar
        self.window = window
        self.schedule = schedule
    }

    /// 기본 예약: `Task.sleep` 뒤에 부른다.
    static let sleepScheduler: Scheduler = { delay, action in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            action()
        }
    }

    // MARK: BeltUsageProviding

    func selectProject(_ projectID: String?) {
        if projectID == selectedProjectID {
            guard projectID != nil else { return }
            readIfWindowAllows()
            return
        }
        selectedProjectID = projectID
        generation += 1
        todayTokens = nil
        lastReadAt = nil
        refreshPending = false
        windowScheduled = false
        if projectID != nil { read() }
    }

    func deliveryFinished(projectID: String) {
        guard projectID == selectedProjectID else { return }  // 다른 프로젝트는 고를 때 읽는다
        readIfWindowAllows()
    }

    // MARK: 읽기

    private func readIfWindowAllows() {
        guard let last = lastReadAt else {
            read()
            return
        }
        let elapsed = now().timeIntervalSince(last)
        if elapsed >= window || elapsed < 0 {  // 시계가 뒤로 갔으면 창을 기다리지 않는다
            read()
            return
        }
        refreshPending = true
        guard !windowScheduled else { return }
        windowScheduled = true
        let token = generation
        schedule(window - elapsed) { [weak self] in
            guard let self, self.generation == token else { return }
            self.windowScheduled = false
            guard self.refreshPending else { return }
            self.read()
        }
    }

    private func read() {
        guard let projectID = selectedProjectID else { return }
        let moment = now()
        let since = calendar.startOfDay(for: moment)
        lastReadAt = moment
        refreshPending = false
        latestRead += 1
        let readID = latestRead
        let token = generation
        let fetch = self.fetch
        inFlight[readID] = Task { @MainActor [weak self] in
            let value: Int
            do {
                value = max(0, try await fetch(projectID, since))
            } catch {
                value = 0  // 조용히 0으로 본다(오류 표시 없음)
            }
            guard let self else { return }
            self.inFlight[readID] = nil
            guard self.generation == token, self.selectedProjectID == projectID, readID == self.latestRead else { return }
            self.todayTokens = value
        }
    }

    /// 시작한 읽기가 모두 끝날 때까지 기다린다(시험용).
    func settle() async {
        while let task = inFlight.values.first {
            await task.value
        }
    }
}

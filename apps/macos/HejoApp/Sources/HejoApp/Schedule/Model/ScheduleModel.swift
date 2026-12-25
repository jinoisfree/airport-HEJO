// 예약 화면의 유일한 상태. 서버 호출과 판정은 여기서만 한다. 연결마다 하나이고 화면을 떠나도 살아 있다.
import Foundation
import HejoCore
import Observation

@MainActor
@Observable
final class ScheduleModel {
    private(set) var state = ScheduleState()
    @ObservationIgnored var host = ScheduleHost()
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let calendar: Calendar

    init(
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.calendar = calendar
        self.now = now
        self.sleep = sleep
        state.now = now()
    }

    /// 연결이 되거나(값) 끊기면(`nil`) 부른다. `serverID`가 다르면 다른 서버로 보고 불러온 것을 비운다.
    func connect(_ schedules: (any ScheduleService)?, links: (any ScheduleLinkService)?, serverID: String?) {}

    /// 화면이 보이거나 가려졌다. 보이는 동안만 자주 읽는다.
    func setVisible(_ visible: Bool) {}

    /// 결과가 새로 들어왔거나(`Message.schedule`) 허락·질문이 바뀌었다.
    func resultsChanged() {}

    /// 떠나도 되면 `go`를 부른다. 쓰던 예약이 있으면 먼저 묻는다.
    func requestLeave(_ go: @escaping @MainActor () -> Void) { go() }

    /// 다른 화면(결과 글의 `예약 · 이름`)에서 그 예약을 고른다.
    func reveal(_ id: ScheduleID) {}

    func send(_ action: ScheduleAction) {}
}

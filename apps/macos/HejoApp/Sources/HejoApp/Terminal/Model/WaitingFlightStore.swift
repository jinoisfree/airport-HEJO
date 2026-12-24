import Foundation
import HejoCore
import Observation

/// 주제 id마다 들고 있는 비행 기억. 화면 모델이 들고 있어, 줄이나 안내판이 다시 만들어져도 일이 끝날 때까지 같은 비행기를 쓴다.
/// 장면 전환은 `WaitingFlightTracker`가 정하고, 여기서는 값을 넣고 때맞춰 부르기만 한다. 부를 때가 없으면 아무것도 돌지 않는다.
@MainActor
@Observable
final class WaitingFlightStore {
    /// 주제 줄 하나가 지금 보일 값(`TopicWaiting`의 결과).
    struct Entry: Equatable {
        let id: String
        let input: WaitingInput
        let status: TopicStatus
        /// 맡기고 기다리는 직원(프로필 이름). 직접 하는 일은 빈 목록이다.
        let profiles: [String]

        init(id: String, input: WaitingInput, status: TopicStatus, profiles: [String] = []) {
            self.id = id
            self.input = input
            self.status = status
            self.profiles = profiles
        }

        init(topic: Topic, hasPending: Bool, answerSeq: Int, endedWithAnswer: Bool = true) {
            self.init(
                id: topic.id,
                input: TopicWaiting.input(for: topic, hasPending: hasPending, answerSeq: answerSeq, endedWithAnswer: endedWithAnswer),
                status: TopicWaiting.status(for: topic, hasPending: hasPending),
                profiles: topic.isDelegating ? TopicWaiting.profiles(for: topic) : [])
        }
    }

    struct Flight: Equatable {
        fileprivate var tracker = WaitingFlightTracker()
        fileprivate var entry: Entry
        fileprivate var visible = false
        /// 줄이 실제로 보이고 있는가(보이는 줄에서만 착륙·실패 장면이 재생된다).
        var isShown: Bool { visible }
        /// 글자판에 보일 상태. 착륙·실패 장면이 글자판을 넘기기 전에는 앞 상태다.
        fileprivate(set) var status: TopicStatus
        /// 제목 옆에 보일 직원. 일이 끝나도 마지막 장면이 끝날 때까지 남는다.
        fileprivate(set) var profiles: [String]

        fileprivate init(entry: Entry) {
            self.entry = entry
            status = entry.status
            profiles = entry.profiles
        }

        var playing: WaitingFlightPlaying? { tracker.playing }

        /// 일이 사라진 직후 아직 끝난 것으로 보지 않은 동안(`reappearGrace`)에도 비행기와 글자판이 어긋나지 않게 앞 단어를 둔다.
        fileprivate var holdsWord: Bool {
            tracker.holdsWord || (entry.input.phase == .none && (playing?.scene == .working || playing?.scene == .asking))
        }

        /// 일도 남은 장면도 없는가.
        fileprivate var isOver: Bool { entry.input.phase == .none && playing == nil && tracker.nextDeadline == nil }
    }

    private(set) var flights: [String: Flight] = [:]
    /// 지금 시각. 시험이 바꿔 넣는다.
    @ObservationIgnored var clock: () -> TimeInterval = { Date.timeIntervalSinceReferenceDate }
    @ObservationIgnored private var listed: Set<String> = []
    @ObservationIgnored private var inViewport: Set<String> = []
    @ObservationIgnored private var screenVisible = false
    @ObservationIgnored private var wake: Task<Void, Never>?

    /// 다음 전환을 기다리는 작업이 있는가.
    var isWaiting: Bool { wake != nil }

    /// 목록이나 화면의 보임이 바뀔 때마다 부른다. 목록에서 빠진 주제는 보이지 않는 것으로 치고, 일이 남아 있을 때만 기억해 둔다.
    func follow(_ entries: [Entry], screenVisible: Bool) {
        let now = clock()
        self.screenVisible = screenVisible
        listed = Set(entries.map(\.id))
        for flight in flights.values where !listed.contains(flight.entry.id) { update(flight.entry, now: now) }
        for entry in entries where flights[entry.id] != nil || entry.input.phase != .none { update(entry, now: now) }
        schedule(now: now)
    }

    /// 지켜보던 주제의 새 값. 필터나 프로젝트를 바꿔 목록에서 빠진 주제가 끝난 것도 이것으로 안다.
    func refresh(_ entry: Entry) {
        guard flights[entry.id] != nil else { return }
        let now = clock()
        update(entry, now: now)
        schedule(now: now)
    }

    /// 줄이 스크롤 영역에 들어오거나 나갔다.
    func setInViewport(_ id: String, _ shown: Bool) {
        guard inViewport.contains(id) != shown else { return }
        if shown { inViewport.insert(id) } else { inViewport.remove(id) }
        guard let entry = flights[id]?.entry else { return }
        let now = clock()
        update(entry, now: now)
        schedule(now: now)
    }

    func forget(_ id: String) {
        flights[id] = nil
        schedule(now: clock())
    }

    func keep(only ids: Set<String>) {
        guard flights.keys.contains(where: { !ids.contains($0) }) else { return }
        flights = flights.filter { ids.contains($0.key) }
        schedule(now: clock())
    }

    func forgetAll() { keep(only: []) }

    private func update(_ entry: Entry, now: TimeInterval) {
        var flight = flights[entry.id] ?? Flight(entry: entry)
        flight.entry = entry
        let visible = screenVisible && listed.contains(entry.id) && inViewport.contains(entry.id)
        // 보이지 않던 동안의 변화를 먼저 넣어, 다시 보이는 줄이 지나간 장면을 재생하지 않게 한다.
        if visible, !flight.visible { flight.tracker.update(entry.input, visible: false, now: now) }
        flight.tracker.update(entry.input, visible: visible, now: now)
        flight.visible = visible
        store(flight)
    }

    private func store(_ flight: Flight) {
        var flight = flight
        if !flight.holdsWord {
            // 실패가 먼저 닫혀 서버 상태가 넘어갔어도 고장 난 비행기가 보이는 동안은 실패로 둔다.
            flight.status = flight.playing?.scene == .failed ? .delayed : flight.entry.status
        }
        // 실패 장면을 마저 보이는 동안에는 실패한 직원의 사진도 남긴다. 먼저 바꾸면 다른 직원에게 오류 표시가 붙는다.
        let phase = flight.entry.input.phase
        if phase != .none, phase == .failed || flight.playing?.scene != .failed { flight.profiles = flight.entry.profiles }
        let next = flight.isOver ? nil : flight
        if flights[flight.entry.id] != next { flights[flight.entry.id] = next }
    }

    private func schedule(now: TimeInterval) {
        wake?.cancel()
        wake = nil
        guard let deadline = flights.values.compactMap(\.tracker.nextDeadline).min() else { return }
        // 아래 한도는 때가 막 지난 전환이 쉬지 않고 도는 것을 막는다.
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.01, deadline - now)))
            guard !Task.isCancelled else { return }
            self?.advance()
        }
    }

    private func advance() {
        let now = clock()
        for var flight in flights.values {
            flight.tracker.advance(now: now)
            store(flight)
        }
        schedule(now: now)
    }
}

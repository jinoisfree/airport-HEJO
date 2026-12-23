// 프로젝트 칸 직원 사진의 순서·고리·도착 장면 규칙(head-wait-flight REQ-4). 기대값의 원본은 docs/changes/head-wait-flight/handoff.md 1절이다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

private func member(_ name: String, _ profile: String? = nil, replies: Int = 0, status: MemberStatus = .standby) -> Member {
    Member(profile: profile ?? name, displayName: name, status: status, joinedAt: Fixture.ts, replyCount: replies)
}

@Suite("프로젝트 칸 직원 순서") struct GateCrewOrderTests {
    private func names(_ members: [Member]) -> [String] { GateCrew.ordered(members).map(\.displayName) }

    // AC-4.2. 한글이 로마자보다 앞이다(영어 정렬이면 반대라, 컴퓨터 언어를 따르지 않는지도 함께 본다).
    @Test func nobodyAnsweredIsAlphabeticalInKorean() {
        #expect(names([member("Zed"), member("하루"), member("atlas"), member("가온"), member("노바")])
            == ["가온", "노바", "하루", "atlas", "Zed"])
        #expect(names([]) == [])
        #expect(names([member("노바")]) == ["노바"])
    }

    @Test func onlyTheTopAnswererMovesToTheFront() {
        #expect(names([member("다온", replies: 8), member("하루", replies: 46), member("노바", replies: 21), member("가온")])
            == ["하루", "가온", "노바", "다온"])
        #expect(names([member("가온"), member("Zed", replies: 1), member("노바")]) == ["Zed", "가온", "노바"])
    }

    @Test func tiedAnswerersGoByNameThenProfile() {
        #expect(names([member("하루", replies: 5), member("노바", replies: 5), member("가온", replies: 2)]) == ["노바", "가온", "하루"])
        let twins = [member("노바", "p2", replies: 5), member("노바", "p1", replies: 5), member("가온", "p0")]
        #expect(GateCrew.ordered(twins).map(\.profile) == ["p1", "p0", "p2"])
        #expect(GateCrew.ordered(twins.reversed()).map(\.profile) == ["p1", "p0", "p2"])
        let silent = [member("노바", "p2"), member("노바", "p1")]
        #expect(GateCrew.ordered(silent).map(\.profile) == ["p1", "p2"])
    }

    /// 이름이 비어 있으면 화면에 보이는 프로필 이름으로 세운다.
    @Test func blankNamesSortByTheShownProfile() {
        #expect(GateCrew.ordered([member("Zed", "a"), member("", "mira")]).map(\.profile) == ["mira", "a"])
    }

    // AC-4.6: `reply_count`가 없는 예전 서버의 응답은 가나다순이다.
    @Test func oldServerResponseIsAlphabetical() throws {
        let json = "[\(Fixture.member("p1", "하루")),\(Fixture.member("p2", "가온"))]"
        let members = try JSONDecoder().decode([Member].self, from: Data(json.utf8))
        #expect(names(members) == ["가온", "하루"])
    }
}

@Suite("프로젝트 칸 고리") struct GateCrewMarkTests {
    private func gate(_ status: ProjectStatus, unread: Bool = false) -> GatePresentation {
        GatePresentation(status: status, hasUnread: unread)
    }

    // AC-4.3
    @Test func busyWaitingAndFailedMembersAreMarked() {
        let expected: [MemberStatus: GateMark?] = [
            .boarding: .working, .holding: .waiting, .paging: .waiting, .delayed: .error, .standby: nil,
        ]
        for status in MemberStatus.allCases {
            #expect(GateCrew.mark(for: member("노바", status: status), gate: gate(.boarding), unreadAuthors: []) == expected[status])
        }
    }

    @Test(arguments: [ProjectStatus.departed, .open]) func restingProjectHidesOldErrors(_ status: ProjectStatus) {
        let old = [member("노바", status: .delayed), member("가온", status: .boarding)]
        #expect(old.allSatisfy { GateCrew.mark(for: $0, gate: gate(status), unreadAuthors: []) == nil })
        #expect(GateCrew.hiddenMark(old, gate: gate(status), unreadAuthors: []) == nil)
    }

    @Test func arrivalMarksOnlyTheAuthors() {
        let arrived = gate(.departed, unread: true)
        #expect(GateCrew.mark(for: member("노바", "nova"), gate: arrived, unreadAuthors: ["nova"]) == .arrived)
        #expect(GateCrew.mark(for: member("가온", "gaon", status: .delayed), gate: arrived, unreadAuthors: ["nova"]) == nil)
        #expect(GateCrew.mark(for: member("노바", "nova"), gate: arrived, unreadAuthors: []) == nil)
    }

    /// 급한 상태에서는 안 읽은 답이 있어도 그 상태의 고리를 지킨다.
    @Test func urgentStateKeepsItsOwnMark() {
        let busy = gate(.boarding, unread: true)
        #expect(GateCrew.mark(for: member("노바", "nova", status: .boarding), gate: busy, unreadAuthors: ["nova"]) == .working)
        #expect(GateCrew.mark(for: member("가온", "gaon"), gate: busy, unreadAuthors: ["gaon"]) == nil)
    }

    @Test func hiddenMembersUseTheMostUrgentColor() {
        func hidden(_ statuses: [MemberStatus]) -> GateMark? {
            GateCrew.hiddenMark(statuses.map { member($0.rawValue, status: $0) }, gate: gate(.holding), unreadAuthors: [])
        }
        #expect(hidden([.boarding, .delayed, .paging]) == .waiting)
        #expect(hidden([.boarding, .delayed]) == .error)
        #expect(hidden([.standby, .boarding]) == .working)
        #expect(hidden([.standby]) == nil)
        #expect(hidden([]) == nil)
    }
}

@Suite("프로젝트 칸 도착 장면") struct GateArrivalTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)
    private let resting = GatePresentation(status: .departed, hasUnread: false)
    private let working = GatePresentation(status: .boarding, hasUnread: true)
    private let arrived = GatePresentation(status: .departed, hasUnread: true)

    /// 처음부터 끝까지 보이는 장면인가(물결만 되풀이하는 칸은 한 번짜리 장면이 이미 끝난 때에서 시작한다).
    private func playsScene(_ tracker: GateArrivalTracker, at time: Date) -> Bool {
        tracker.start.map { time.timeIntervalSince($0) < GateArrival.sceneEnd } ?? false
    }

    // AC-4.8
    @Test func playsOnceWhenTheStateBecomesArrived() {
        let before = GateArrivalTracker().updated(gate: working, moves: true, now: now)
        #expect(before.start == nil)
        let playing = before.updated(gate: arrived, moves: true, now: now)
        #expect(playing.start == now)
        #expect(playing.previous?.word == "BOARDING")
        // 다시 그려도, 도착한 채로 서버 상태만 바뀌어도 처음으로 돌아가지 않는다.
        #expect(playing.updated(gate: arrived, moves: true, now: now + 9) == playing)
        let open = GatePresentation(status: .open, hasUnread: true)
        #expect(playing.updated(gate: open, moves: true, now: now + 9).start == now)
        // 읽으면 멈추고, 다음 답에서 다시 보인다.
        let read = playing.updated(gate: resting, moves: true, now: now + 10)
        #expect(read.start == nil && read.previous == nil)
        #expect(read.updated(gate: arrived, moves: true, now: now + 20).start == now + 20)
    }

    @Test func alreadyArrivedCardStartsWithRipplesOnly() throws {
        let shown = GateArrivalTracker().updated(gate: arrived, moves: false, now: now).updated(gate: arrived, moves: true, now: now)
        let start = try #require(shown.start)
        #expect(!playsScene(shown, at: now))
        #expect(shown.previous == nil)
        #expect(GateArrival.closed(at: now.timeIntervalSince(start)) == 1)
        #expect(GateArrival.ripple(at: now.timeIntervalSince(start) + 0.1) != nil)
        // 뜨자마자 움직일 수 있는 칸도 같다.
        #expect(!playsScene(GateArrivalTracker().updated(gate: arrived, moves: true, now: now), at: now))
    }

    /// 창이 가려졌거나 다른 화면이 덮은 동안 온 답은 다시 보일 때 장면을 재생하지 않는다.
    @Test func arrivalWhileCoveredIsNotReplayed() {
        let covered = GateArrivalTracker().updated(gate: working, moves: true, now: now).updated(gate: working, moves: false, now: now + 1)
        let missed = covered.updated(gate: arrived, moves: false, now: now + 2)
        #expect(missed.start == nil)
        #expect(!playsScene(missed.updated(gate: arrived, moves: true, now: now + 3), at: now + 3))
        // 도착과 다시 보임이 한 번에 전해져도 같다.
        #expect(!playsScene(covered.updated(gate: arrived, moves: true, now: now + 3), at: now + 3))
        // 장면 도중에 덮였다 돌아와도 이어서 보이지 않는다.
        let cut = GateArrivalTracker().updated(gate: working, moves: true, now: now).updated(gate: arrived, moves: true, now: now)
            .updated(gate: arrived, moves: false, now: now + 0.2)
        #expect(cut.start == nil)
        #expect(!playsScene(cut.updated(gate: arrived, moves: true, now: now + 0.4), at: now + 0.4))
    }

    @Test func ringClosesInPointSixSecondsThenPhotoHops() {
        #expect(GateArrival.closed(at: 0) == 0)
        #expect(GateArrival.closed(at: 0.3) > 0.2 && GateArrival.closed(at: 0.3) < 1)
        #expect(GateArrival.closed(at: 0.6) == 1 && GateArrival.closed(at: 60) == 1)
        let hops = stride(from: 0.0, through: 3, by: 0.005).map(GateArrival.hop)
        #expect(abs((hops.max() ?? 0) - 1.16) < 0.005 && (hops.min() ?? 0) >= 1)
        #expect(GateArrival.hop(at: 0) == 1 && GateArrival.hop(at: 3) == 1)
    }

    @Test func tilesFlipOneByOneAndLightSweepsOnce() {
        let counts = stride(from: 0.0, through: GateArrival.sceneEnd, by: 0.01).map { time in
            (0..<8).count { GateArrival.isFlipped(cell: $0, at: time) }
        }
        #expect(counts.first == 0 && counts.last == 8)
        #expect(zip(counts, counts.dropFirst()).allSatisfy { $1 - $0 == 0 || $1 - $0 == 1 })
        let light = stride(from: 0.0, through: 30, by: 0.01).compactMap(GateArrival.sweep)
        #expect(!light.isEmpty && light == light.sorted(), "한 방향으로 한 번만 지나간다")
    }

    // 읽을 때까지 4초에 한 번.
    @Test func calmRippleRepeatsEveryFourSeconds() {
        let times = Array(stride(from: 3.0, through: 20, by: 0.01))
        let starts = zip(times, times.dropFirst()).compactMap { before, time in
            GateArrival.ripple(at: time) != nil && GateArrival.ripple(at: before) == nil ? time : nil
        }
        #expect(starts.count == 5)
        #expect(zip(starts, starts.dropFirst()).allSatisfy { abs($1 - $0 - 4) < 0.02 })
    }

    @Test func clockRestsWhenNothingMoves() throws {
        #expect(GateClock.still.next(after: now) == nil)
        #expect(GateClock.arrival(nil, until: 1, ripples: true) == .still)
        let working = try #require(GateClock.running.next(after: now))
        #expect(working.timeIntervalSince(now) >= 1.0 / 30 - 0.0001)
        // 물결이 없는 장면은 끝나면 시계도 끝난다.
        #expect(GateClock.arrival(now, until: GateArrival.sceneEnd).next(after: now + 2) == nil)
        // 물결만 남은 칸은 물결이 쉬는 동안 그리지 않는다: 12초에 그리는 횟수가 계속 그릴 때(360번)의 셋 중 하나를 넘지 않는다.
        let clock = GateClock.arrival(now, until: GateArrival.sceneEnd, ripples: true)
        var date = now + GateArrival.calmStart, draws = 0
        while date < now + GateArrival.calmStart + 12 {
            date = try #require(clock.next(after: date))
            draws += 1
            try #require(draws < 1_000)
        }
        #expect(draws > 60 && draws <= 120, "\(draws)")
    }
}

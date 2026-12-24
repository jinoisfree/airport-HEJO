// 탑승권의 앞자리·말·한 번만 뒤집기와 움직임의 셈(AC-1.6~1.8, 3.3). 시각을 값으로 넣어 기다리지 않는다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 지어낸 직원 다섯과 그들이 맡은 일. 사진이 없을 때의 바탕색이 모두 다르다.
enum TicketSample {
    static let people: [(profile: String, name: String)] = [
        ("nova", "노바"), ("mira", "미라"), ("sora", "소라"), ("kane", "케인"), ("rumi", "루미"),
    ]
    static let longTitle = "여름 안내문 초안을 다시 읽고 그림 순서를 맞추기"

    static func holder(_ index: Int, _ phase: TicketPhase?, tool: String? = nil, title: String = "안내문 고치기", role: String = "sent") -> TicketHolder {
        let link = DelegationLink(
            id: "hdg_\(index)", role: role, profile: people[index].profile, projectID: "proj_a", topicID: "topic_\(index)",
            flightCode: "HJ10\(index)", title: title)
        let activity = tool.map {
            Activity(id: "act_\($0)", kind: .tool, name: $0, label: $0, state: .running, startedAt: "2026-01-01T00:00:00Z")
        }
        return TicketHolder(link: link, phase: phase, activity: activity)
    }

    static func name(_ profile: String) -> String { people.first { $0.profile == profile }?.name ?? profile }
}

/// `TimelineView`가 그린 시각들. 어느 스레드에서든 적을 수 있다.
private final class ClockTicks: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Date] = []

    var dates: [Date] { lock.withLock { recorded } }
    func append(_ date: Date) { lock.withLock { recorded.append(date) } }
}

@MainActor
@Suite("말하는 탑승권: 앞자리, 말, 한 번만 뒤집기")
struct TicketTrackerTests {
    /// 카드가 하는 순서(셈하고, 담고, 보인 위임을 기억한다)를 시각을 넣어 따라간다.
    @MainActor private struct Rig {
        var tracker = TicketTracker()
        let memory = TicketFlipMemory()

        @discardableResult
        mutating func show(
            _ holders: [TicketHolder], at seconds: TimeInterval, visible: Bool = true, reduceMotion: Bool = false, pressed: String? = nil
        ) -> TicketTracker {
            tracker = tracker.updated(
                holders: holders, showsTools: true, visible: visible, reduceMotion: reduceMotion, pressedID: pressed,
                seen: memory.seen, now: date(seconds))
            memory.remember(tracker.shown)
            return tracker
        }
    }

    private static func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
    private func date(_ seconds: TimeInterval) -> Date { Self.date(seconds) }
    private func one(_ phase: TicketPhase?, tool: String? = nil) -> [TicketHolder] { [TicketSample.holder(0, phase, tool: tool)] }

    // MARK: 한 번만 뒤집기(AC-1.6)

    @Test("보이는 동안 결과 도착이나 실패로 바뀐 때에만 그 시각부터 뒤집히고, 끝나면 멈춘 모습이 된다", arguments: [TicketPhase.arrived, .failed])
    func flipsWhenChangedWhileVisible(phase: TicketPhase) {
        var rig = Rig()
        #expect(rig.show(one(.working), at: 10).flippedAt == nil)
        #expect(rig.show(one(phase), at: 12).flippedAt == date(12))
        #expect(rig.show(one(phase), at: 13).flippedAt == date(12))
        #expect(rig.tracker.wake == date(12 + TicketTracker.flipLength))
        #expect(rig.show(one(phase), at: 12 + TicketTracker.flipLength).flippedAt == nil)
        #expect(rig.tracker.wake == nil)
    }

    @Test("처음부터 끝난 모습이면 뒤집지 않고, 그 뒤 되돌아갔다 와도 뒤집지 않는다", arguments: [TicketPhase.arrived, .failed])
    func firstValueNeverFlips(phase: TicketPhase) {
        var rig = Rig()
        // 창이 보이는지는 첫 그림 뒤에 알려진다.
        #expect(rig.show(one(phase), at: 1, visible: false).flippedAt == nil)
        #expect(rig.show(one(phase), at: 2).flippedAt == nil)
        #expect(rig.show(one(.working), at: 5).flippedAt == nil)
        #expect(rig.show(one(phase), at: 8).flippedAt == nil)
    }

    @Test("결과 도착, 작업 중, 결과 도착이어도 한 번만 뒤집고 줄이 새로 생겨도 기억한다")
    func flipsOncePerDelegation() {
        var rig = Rig()
        rig.show(one(.working), at: 1)
        #expect(rig.show(one(.arrived), at: 2).flippedAt == date(2))
        #expect(rig.show(one(.working), at: 3).flippedAt == nil)
        #expect(rig.show(one(.arrived), at: 4).flippedAt == nil)
        rig.tracker = TicketTracker()
        rig.show(one(.working), at: 10)
        #expect(rig.show(one(.arrived), at: 11).flippedAt == nil)
    }

    @Test("안 보일 때 바뀌었으면 다시 보여도 끝난 모습이다")
    func hiddenChangeNeverFlips() {
        var rig = Rig()
        rig.show(one(.working), at: 1)
        rig.show(one(.working), at: 2, visible: false)
        #expect(rig.show(one(.arrived), at: 3, visible: false).flippedAt == nil)
        #expect(rig.memory.seen.isEmpty)
        #expect(rig.show(one(.arrived), at: 4).flippedAt == nil)
        #expect(rig.memory.seen == ["hdg_0"])
    }

    @Test("작은 사진일 때 결과가 도착한 직원은 앞에 나와도 뒤집지 않는다")
    func revealedMateDoesNotFlip() {
        var rig = Rig()
        let asking = TicketSample.holder(0, .asking(question: false))
        rig.show([asking, TicketSample.holder(1, .working)], at: 1)
        #expect(rig.show([asking, TicketSample.holder(1, .arrived)], at: 2).front?.id == "hdg_0")
        let revealed = rig.show([TicketSample.holder(0, .working), TicketSample.holder(1, .arrived)], at: 2.5)
        #expect(revealed.front?.id == "hdg_1")
        #expect(revealed.flippedAt == nil)
    }

    @Test("작은 사진이던 직원의 결과가 도착해 앞에 나오면 그때 뒤집고, 앞자리가 넘어가면 그 움직임은 끝난다")
    func arrivalTakesTheFrontAndFlips() {
        var rig = Rig()
        rig.show([TicketSample.holder(0, .working), TicketSample.holder(1, .working)], at: 0)
        let arrived = rig.show([TicketSample.holder(0, .working), TicketSample.holder(1, .arrived)], at: 1)
        #expect(arrived.front?.id == "hdg_1" && arrived.flippedAt == date(1))
        let failed = rig.show([TicketSample.holder(0, .failed), TicketSample.holder(1, .arrived)], at: 1.5)
        #expect(failed.front?.id == "hdg_0" && failed.flippedAt == date(1.5))
        #expect(rig.show([TicketSample.holder(0, nil), TicketSample.holder(1, .arrived)], at: 1.8).flippedAt == nil)
    }

    @Test("내 답 필요와 멈춤은 뒤집지 않는다", arguments: [TicketPhase.asking(question: true), .stopped])
    func otherPhasesNeverFlip(phase: TicketPhase) {
        var rig = Rig()
        rig.show(one(.working), at: 1)
        #expect(rig.show(one(phase), at: 2).flippedAt == nil)
        #expect(rig.memory.seen.isEmpty)
    }

    // MARK: 앞자리(AC-1.7, 1.8, 3.3)

    @Test("모두 작업 중이면 3초마다 돌아가고, 안 보이거나 동작 줄이기면 첫 직원이다")
    func turnsEveryThreeSeconds() {
        let crew = [0, 1, 2].map { TicketSample.holder($0, .working) }
        var rig = Rig()
        #expect([0, 2.9, 3, 6, 9].map { rig.show(crew, at: $0).front?.id } == ["hdg_0", "hdg_0", "hdg_1", "hdg_2", "hdg_0"])
        #expect(rig.show(crew, at: 12.5, reduceMotion: true).front?.id == "hdg_0")
        #expect(rig.show(crew, at: 13, visible: false).front?.id == "hdg_0")
        #expect(TicketTracker.takesTurns(crew))
        #expect(!TicketTracker.takesTurns([crew[0]]))
        #expect(!TicketTracker.takesTurns([crew[0], TicketSample.holder(1, nil)]))
        #expect(!TicketTracker.takesTurns([crew[0], TicketSample.holder(1, .arrived)]))
    }

    @Test("누르고 있는 동안에는 앞자리가 바뀌지 않아 누른 직원이 열린다")
    func pressHoldsTheFront() {
        let crew = [0, 1].map { TicketSample.holder($0, .working) }
        var rig = Rig()
        rig.show(crew, at: 2.9)
        #expect(rig.show(crew, at: 3.1, pressed: "hdg_0").front?.id == "hdg_0")
        #expect(rig.show([crew[0], TicketSample.holder(1, .failed)], at: 3.2, pressed: "hdg_0").front?.id == "hdg_0")
        #expect(rig.show(crew, at: 3.3).front?.id == "hdg_1")
        // 누르는 사이 그 직원이 먼저 끝나면 남은 직원이 앞에 온다.
        #expect(rig.show([TicketSample.holder(0, nil), crew[1]], at: 3.4, pressed: "hdg_0").front?.id == "hdg_1")
    }

    // MARK: 말

    @Test("새 말은 보이는 동안에만 올라오고, 처음 그린 말은 그대로 있다")
    func newSpeechRises() {
        var rig = Rig()
        #expect(rig.show(one(.working), at: 1, visible: false).speech == "일하고 있어요")
        #expect(rig.show(one(.working), at: 1.1).spokeAt == nil)
        let asking = rig.show(one(.asking(question: true)), at: 5)
        #expect(asking.speech == "여쭤볼 게 있어요" && asking.spokeAt == date(5))
        #expect(asking.swappedAt == nil)
        #expect(rig.show(one(.asking(question: true)), at: 5.3).spokeAt == nil)
        #expect(rig.show(one(.stopped), at: 7, visible: false).spokeAt == nil)
    }

    @Test("같은 상태에서 말이 이어 바뀌면 깨우는 때를 따라가 마지막 말에 이른다")
    func wakesLeadToTheLastWord() {
        var rig = Rig()
        rig.show(one(.working, tool: "web_search"), at: 1)
        rig.show(one(.working, tool: "read_file"), at: 1.2)
        rig.show(one(.working, tool: "terminal"), at: 1.4)
        for _ in 0..<5 {
            guard let wake = rig.tracker.wake else { break }
            rig.show(one(.working, tool: "terminal"), at: wake.timeIntervalSinceReferenceDate)
        }
        #expect(rig.tracker.wake == nil)
        #expect(rig.tracker.speech == "명령 실행하고 있어요")
    }

    @Test("같은 값을 다시 셈해도 그대로여서 되풀이해 그리지 않는다")
    func updateIsStable() {
        var rig = Rig()
        let crew = [TicketSample.holder(0, .working), TicketSample.holder(1, .working, tool: "patch")]
        rig.show(crew, at: 1)
        let once = rig.show([crew[0], TicketSample.holder(1, .arrived)], at: 1.5)
        #expect(rig.show([crew[0], TicketSample.holder(1, .arrived)], at: 1.51) == once)
    }

    // MARK: 시계와 움직임(AC-3.3)

    @Test("시계는 앞자리가 바뀌는 때와 깨울 때만 울리고, 할 일이 없으면 한 번으로 끝난다")
    func clockWakesOnlyWhenNeeded() {
        #expect(Array(TicketClock(takesTurns: false, wake: nil).entries(from: date(4), mode: .normal)) == [date(4)])
        // 맨 끝 시각은 그려지지 않으므로 깨울 때 뒤에 하나가 더 있다.
        #expect(Array(TicketClock(takesTurns: false, wake: date(5)).entries(from: date(4), mode: .normal)) == [date(4), date(5), date(6)])
        #expect(Array(TicketClock(takesTurns: false, wake: date(3)).entries(from: date(4), mode: .normal)) == [date(4)])
        let turns = TicketClock(takesTurns: true, wake: date(6.5)).entries(from: date(4), mode: .normal)
        #expect(Array(turns.prefix(5)) == [date(4), date(6), date(6.5), date(7.5), date(9)])
    }

    @Test("조각이 서 있는 동안에만 모서리와 테두리를 치우고, 그 앞뒤로 한 번씩만 다시 그린다")
    func stubFrameDates() {
        #expect(TicketStubFrame.dates(nil).count == 1)
        let elapsed = TicketStubFrame.dates(date(10)).map { ($0.timeIntervalSince(date(10)) * 100).rounded() }
        #expect(elapsed == [0, 32, 57, 157])
    }

    @Test("실제 시계가 깨울 때에 다시 그린다")
    func clockReallyWakes() async throws {
        let ticks = ClockTicks()
        let wake = Date.now.addingTimeInterval(0.3)
        // SwiftUI가 이 클로저를 메인 밖에서 부를 수 있다.
        let host = NSHostingView(rootView: TimelineView(TicketClock(takesTurns: false, wake: wake)) { @Sendable timeline in
            let _ = ticks.append(timeline.date)
            Color.clear
        })
        host.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        // 화면에 올리지 않은 창이다.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        for _ in 0..<500 where !ticks.dates.contains(where: { $0 >= wake }) {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(ticks.dates.contains { $0 >= wake })
    }

    @Test("사진은 초당 30번을 넘지 않게 그리고, 되풀이하는 것은 작업 중과 내 답 필요뿐이다")
    func photoMotion() {
        #expect(TicketMotion.step >= 1.0 / 30)
        #expect(TicketMotion.loops(.working) && TicketMotion.loops(.asking(question: false)))
        #expect(![TicketPhase.arrived, .failed, .stopped].contains(where: TicketMotion.loops))
        typealias Pose = TicketMotion.Pose
        #expect(TicketMotion.pose(.working, at: 1.5 * 0.25) == Pose(y: -2, degrees: -4))
        #expect(TicketMotion.pose(.working, at: 1.5) == TicketMotion.pose(.working, at: nil))
        #expect(TicketMotion.pose(.asking(question: true), at: 7.2).y < -3.9)
        #expect(TicketMotion.pose(.arrived, at: 0.5) == Pose())
        #expect(TicketMotion.pose(.arrived, at: 0.7 + 0.55 * 0.3).y < -4.9)
        #expect(TicketMotion.pose(.arrived, at: 5) == Pose())
        // 실패는 살짝 기운 채 멈춘다.
        #expect(TicketMotion.pose(.failed, at: 5) == Pose(y: 1, degrees: -6))
        #expect(TicketMotion.pose(.failed, at: nil) == Pose(y: 1, degrees: -6))
        #expect(TicketMotion.pose(.stopped, at: 0.4) == Pose())
    }

    @Test("한 번짜리 움직임은 시작 전 모습에서 끝난 모습으로 간다")
    func oneShotShares() {
        for share in [TicketMotion.rise, TicketMotion.swap, TicketMotion.markScale] as [(TimeInterval?) -> CGFloat] {
            #expect(share(0) == 0)
            #expect(share(0.1) > 0)
            #expect(share(1) == 1)
            #expect(share(nil) == 1)
        }
    }
}

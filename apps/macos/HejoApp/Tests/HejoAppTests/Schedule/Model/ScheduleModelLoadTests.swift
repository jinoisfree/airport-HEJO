// 읽기, 주기, 연결(REQ-SP-01 AC-01·03·04, REQ-SP-02).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct ScheduleModelLoadTests {
    private static let failed = ScheduleFixture.job { $0.latest = .at(9, "failed") }

    @Test func readsEveryStaffAndJoinsTheLinks() async {
        let rig = await ScheduleRig(
            [Self.failed, ScheduleFixture.job("words", profile: "mira", name: "영어 단어")],
            links: [.init(profile: "mira", jobID: "words", name: "영어 단어", destination: .topic, topicID: "t-study")]
        ).open()
        #expect(rig.state.phase == .ready)
        #expect(rig.state.staffCounts == ["atlas": 1, "mira": 1])
        #expect(rig.row("words")?.place == "HJ029 공부")
        #expect(rig.section("a1b2c3d4e5f6") == .attention)
        #expect(rig.state.attentionCount == 1)
        for profile in ["atlas", "mira", "nova"] { #expect(rig.cron.gate.count("jobs \(profile)") >= 1) }
    }

    /// 보이면 30초, 도는 예약이 있으면 5초, 안 보이면 배지용으로 60초.
    @Test func pollsAtTheRightPace() async {
        let rig = await ScheduleRig([Self.failed]).open(visible: false)
        #expect(rig.clock.polling == [.seconds(60)])
        #expect(rig.state.attentionCount == 1)
        // 안 보일 때는 목록만 읽는다.
        #expect(rig.cron.gate.count("runs") == 0)
        rig.model.setVisible(true)
        await rig.idle()
        #expect(rig.clock.polling == [.seconds(30)])
        rig.cron.edit("a1b2c3d4e5f6") { $0.live = .at(16, 20, id: "e2", "running") }
        await rig.poll()
        #expect(rig.clock.polling == [.seconds(5)])
        #expect(rig.row("a1b2c3d4e5f6")?.condition == .running)
        rig.model.setVisible(false)
        await rig.idle()
        #expect(rig.clock.polling == [.seconds(60)])
    }

    /// 한 직원을 읽지 못해도 나머지는 보이고, 그 직원의 앞서 읽은 예약은 남는다.
    @Test func oneStaffFailingKeepsTheRest() async {
        let rig = await ScheduleRig([Self.failed, ScheduleFixture.job("words", profile: "mira", name: "영어 단어")]).open()
        rig.cron.gate.breaks("jobs mira", ScheduleFakeCron.refusal(404, "Profile not found"))
        await rig.poll()
        await rig.send(.selectTab(.check))
        #expect(rig.state.phase == .ready)
        #expect(rig.row("words") != nil)
        #expect(rig.state.check.unreadable == ["미라"])
    }

    @Test func unavailableOnlyWhenEveryStaffSaysSo() async {
        let rig = ScheduleRig([Self.failed])
        rig.cron.gate.breaks("jobs", ScheduleError.unavailable)
        await rig.open()
        #expect(rig.state.phase == .unavailable)
        #expect(rig.state.attentionCount == 0)

        // 없는 직원의 404는 지원 여부와 상관없다.
        rig.cron.gate.breaks("jobs", nil)
        for profile in ["mira", "nova"] { rig.cron.gate.breaks("jobs \(profile)", ScheduleError.unavailable) }
        rig.cron.gate.breaks("jobs atlas", ScheduleFakeCron.refusal(404, "Profile 'atlas' not found"))
        await rig.send(.reload)
        guard case .failed = rig.state.phase else { return #expect(Bool(false), "\(rig.state.phase)") }

        rig.cron.gate.breaks("jobs atlas", nil)
        await rig.send(.reload)
        #expect(rig.state.phase == .ready)
    }

    @Test func noStaff() async {
        let rig = ScheduleRig()
        rig.staff = []
        await rig.open()
        #expect(rig.state.phase == .noStaff)
    }

    /// 옛 플러그인이어도 Hermes의 예약은 보인다.
    @Test func linksFailingKeepsTheList() async {
        let rig = ScheduleRig([Self.failed])
        rig.links.gate.breaks("links", ScheduleFakeCron.refusal(404, "Not Found"))
        await rig.open()
        #expect(rig.state.phase == .ready)
        #expect(rig.row("a1b2c3d4e5f6")?.place == "저장만")
    }

    /// 앞의 읽기가 뒤의 읽기보다 늦게 끝나면 버린다.
    @Test func lateListIsDropped() async {
        let rig = await ScheduleRig([Self.failed]).open()
        rig.staff = [ScheduleFixture.head]
        rig.cron.gate.hold("jobs")
        rig.model.send(.reload)
        #expect(await waitUntil { rig.cron.gate.waiting("jobs") == 1 })
        rig.model.send(.reload)
        #expect(await waitUntil { rig.cron.gate.waiting("jobs") == 2 })
        rig.cron.edit("a1b2c3d4e5f6") { $0.name = "새 이름" }
        rig.cron.gate.releaseLast("jobs")
        await rig.idle()
        #expect(rig.row("a1b2c3d4e5f6")?.name == "새 이름")
        rig.cron.edit("a1b2c3d4e5f6") { $0.name = "늦게 온 이름" }
        rig.cron.gate.release("jobs")
        await rig.idle()
        #expect(rig.row("a1b2c3d4e5f6")?.name == "새 이름")
    }

    /// 끊기면 읽은 것은 남고 잠긴다. 쓰던 창도 그대로다. 다시 연결되면 새로 읽는다.
    @Test func disconnectKeepsTheListAndTheEditor() async {
        let rig = await ScheduleRig([Self.failed]).open()
        await rig.send(.edit(.atlas("a1b2c3d4e5f6"), .basic))
        let session = rig.state.editor?.session
        rig.model.connect(nil, links: nil, serverID: nil)
        await rig.idle()
        #expect(!rig.state.isOnline)
        #expect(rig.state.phase == .ready)
        #expect(rig.row("a1b2c3d4e5f6") != nil)
        #expect(session != nil && rig.state.editor?.session == session)
        #expect(rig.clock.polling.isEmpty)

        rig.cron.edit("a1b2c3d4e5f6") { $0.name = "새 이름" }
        rig.model.connect(rig.cron, links: rig.links, serverID: "server-1")
        await rig.idle()
        #expect(rig.state.isOnline)
        #expect(rig.row("a1b2c3d4e5f6")?.name == "새 이름")
        #expect(rig.state.editor?.session == session)
    }

    @Test func neverConnectedIsOffline() async {
        let rig = ScheduleRig()
        rig.model.setVisible(true)
        #expect(rig.state.phase == .offline)
        rig.cron.gate.hold("jobs")
        rig.model.connect(rig.cron, links: rig.links, serverID: "server-1")
        #expect(rig.state.phase == .loading)
        rig.model.connect(nil, links: nil, serverID: nil)
        #expect(rig.state.phase == .offline)
        rig.cron.gate.release("jobs")
    }

    /// 다른 서버로 바뀌면 비우고, 앞의 서버에서 늦게 온 답은 쓰지 않는다.
    @Test func anotherServerStartsOver() async {
        let rig = await ScheduleRig([Self.failed]).open()
        await rig.send(.select(.atlas("a1b2c3d4e5f6")))
        rig.cron.gate.hold("pause")
        rig.model.send(.setOn(.atlas("a1b2c3d4e5f6"), false))
        #expect(await waitUntil { rig.cron.gate.waiting("pause") == 1 })
        let other = ScheduleFakeCron([ScheduleFixture.job("other", name: "다른 서버의 예약")])
        rig.model.connect(other, links: ScheduleFakeLinks(other), serverID: "server-2")
        #expect(rig.state.list.total == 0 && rig.state.selected == nil)
        rig.cron.gate.release("pause")
        await rig.idle()
        #expect(rig.state.list.sections.flatMap(\.rows).map(\.name) == ["다른 서버의 예약"])
        #expect(rig.state.toast == nil)
    }

    /// 결과가 잇따라 와도 1초 뒤에 한 번만 다시 읽는다.
    @Test func resultsReadTheListOnce() async {
        let rig = await ScheduleRig([Self.failed]).open()
        rig.cron.gate.clear()
        for _ in 0..<3 { rig.model.resultsChanged() }
        await rig.idle()
        #expect(rig.cron.gate.count("jobs atlas") == 0)
        rig.clock.fire(.seconds(1))
        await rig.idle()
        #expect(rig.cron.gate.count("jobs atlas") == 1)
    }

    /// 직원의 허락·질문이 그 대화에 남아 있을 때만 내 답을 기다린다고 한다.
    @Test func waitingAnswerNeedsTheTopicAndTheStaff() async {
        let job = ScheduleFixture.job("words", profile: "mira", name: "영어 단어") { $0.latest = .at(9, "completed") }
        let rig = await ScheduleRig(
            [job], links: [.init(profile: "mira", jobID: "words", name: "영어 단어", destination: .topic, topicID: "t-study")]).open()
        rig.waiting = [.init(topicID: "t-study", profile: "nova"), .init(topicID: "t-head", profile: "mira")]
        rig.model.resultsChanged()
        #expect(rig.row("words")?.last == .ok)
        rig.waiting = [.init(topicID: "t-study", profile: "mira")]
        rig.model.resultsChanged()
        #expect(rig.row("words")?.last == .needsAnswer)
        #expect(rig.row("words")?.quick == .answer)
        await rig.send(.select(.job(profile: "mira", jobID: "words")))
        #expect(rig.state.detail?.primary == .answer)
    }

    /// 실행은 됐는데 결과를 읽지 못한 것을 실행을 놓친 것으로 보이지 않는다.
    @Test(arguments: [(nil, ScheduleMark.undelivered), ("gateway_unavailable", .missed)] as [(String?, ScheduleMark)])
    func alertTellsUnreadResultsFromMissedRuns(fireError: String?, mark: ScheduleMark) async {
        let job = ScheduleFixture.job("words", profile: "mira", name: "영어 단어") {
            $0.latest = .at(9, "completed")
            $0.lastFireError = fireError
        }
        let rig = await ScheduleRig([job], links: [.init(
            profile: "mira", jobID: "words", name: "영어 단어", destination: .topic, topicID: "t-study", unreadSince: "2026-12-24T00:00:00Z")]).open()
        await rig.send(.select(.job(profile: "mira", jobID: "words")))
        #expect(rig.state.detail?.alert?.mark == mark)
        #expect(rig.state.detail?.alert?.canSkip == false)
    }

    /// `이번은 넘어가기`는 그 실행 하나만 뺀다.
    @Test func skipHidesOnlyThatRun() async {
        let rig = await ScheduleRig([Self.failed]).open()
        let id = ScheduleID.atlas("a1b2c3d4e5f6")
        await rig.send(.select(id))
        #expect(rig.state.detail?.alert?.canSkip == true)
        await rig.send(.skip(id))
        #expect(rig.links.sent == [.init(name: "아침 브리핑", seenExecutionID: .some("e1"))])
        #expect(rig.row("a1b2c3d4e5f6")?.problem == nil)
        #expect(rig.state.detail?.alert == nil)
        #expect(rig.state.attentionCount == 0)
        rig.cron.edit("a1b2c3d4e5f6") { $0.latest = .at(15, id: "e2", "failed") }
        await rig.poll()
        #expect(rig.section("a1b2c3d4e5f6") == .attention)
    }

    /// 연결 정보를 고치지 못하면 확인할 일이 그대로 남고 까닭을 보인다.
    @Test func skipFailureKeepsTheProblem() async {
        let rig = await ScheduleRig([Self.failed]).open()
        await rig.send(.select(.atlas("a1b2c3d4e5f6")))
        rig.links.gate.fail("setLink", ScheduleFakeCron.refusal(404, "Not Found"))
        await rig.send(.skip(.atlas("a1b2c3d4e5f6")))
        #expect(rig.state.attentionCount == 1)
        #expect(rig.state.detail?.error?.contains("플러그인") == true)
    }

    @Test func revealingADeletedJobSaysSo() async {
        let rig = await ScheduleRig([Self.failed]).open()
        rig.model.reveal(.atlas("gone"))
        await rig.send(.reload)
        #expect(rig.state.selected == nil)
        #expect(rig.state.toast?.text == "지워진 예약이에요.")
    }

    /// 최근 실행은 새 실행이 생긴 예약의 것만 다시 읽는다.
    @Test func runsAreReadAgainOnlyWhenSomethingRan() async {
        let rig = ScheduleRig([Self.failed, ScheduleFixture.job("fresh", name: "새 예약")])
        rig.cron.setRuns("a1b2c3d4e5f6", [.at(ScheduleFixture.date(2026, 12, 24, 9), execution: "e1", "failed")])
        await rig.open()
        // 한 번도 돌지 않은 예약은 묻지 않는다.
        #expect(rig.cron.gate.count("runs atlas/fresh") == 0)
        await rig.poll()
        #expect(rig.cron.gate.count("runs") == 1)
        rig.cron.edit("a1b2c3d4e5f6") { $0.latest = .at(15, id: "e2", "completed") }
        await rig.poll()
        #expect(rig.cron.gate.count("runs") == 2)
    }
}

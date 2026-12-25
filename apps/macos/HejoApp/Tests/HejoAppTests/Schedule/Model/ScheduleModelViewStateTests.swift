// 화면 값: 목록·안내판·주간·상세·점검·대화 칸(REQ-SP-01, 02, 08의 모델 쪽).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct ScheduleModelViewStateTests {
    private static let jobID = "a1b2c3d4e5f6"
    private static let id = ScheduleID.atlas(jobID)
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { ScheduleFixture.date(2026, 12, day, hour, minute) }

    // MARK: 목록

    /// 손볼 것부터: 확인 필요 → 예정(도는 것 먼저, 이른 것부터) → 멈춤 → 끝남.
    @Test func sectionsAndOrder() async {
        let rig = await ScheduleRig([
            ScheduleFixture.job("done", name: "끝난 것") { ($0.enabled, $0.state) = (false, "completed") },
            ScheduleFixture.job("rest", name: "멈춘 것") { ($0.enabled, $0.state) = (false, "paused") },
            ScheduleFixture.job("late", name: "나중") { $0.nextRunAt = Self.at(26, 9) },
            ScheduleFixture.job("soon", name: "먼저") { $0.nextRunAt = Self.at(25, 9) },
            ScheduleFixture.job("live", name: "도는 것") { $0.live = .at(16, 20, "running") },
            ScheduleFixture.job("missed", name: "놓친 것") { $0.latest = .at(15, "missed") },
            ScheduleFixture.job("bad", name: "실패한 것") { $0.latest = .at(9, "failed") },
        ]).open()
        #expect(rig.state.list.sections.map(\.kind) == [.attention, .upcoming, .paused, .finished])
        #expect(rig.state.list.sections.map { $0.rows.map(\.name) } == [["실패한 것", "놓친 것"], ["도는 것", "먼저", "나중"], ["멈춘 것"], ["끝난 것"]])
        #expect(rig.state.attentionCount == 2)
        #expect(rig.row("bad")?.quick == .rerun)
        #expect(rig.row("rest")?.next == nil)
    }

    /// 찾기는 띄어쓰기를 가리지 않고, 안내판과 배지는 줄이지 않는다.
    @Test func searchAndStaffFilter() async {
        let rig = await ScheduleRig([
            ScheduleFixture.job { $0.nextRunAt = Self.at(24, 20) },
            ScheduleFixture.job("words", profile: "mira", name: "영어 단어") { $0.nextRunAt = Self.at(24, 21); $0.latest = .at(9, "failed") },
        ]).open()
        await rig.send(.setQuery("영어단어"))
        #expect(rig.state.list.sections.flatMap(\.rows).map(\.name) == ["영어 단어"])
        #expect(rig.state.list.filtered && rig.state.list.total == 2)
        #expect(rig.state.board.headline?.name == "아침 브리핑")
        await rig.send(.setQuery("없는 말"))
        #expect(rig.state.list.sections.isEmpty && rig.state.attentionCount == 1)
        await rig.send(.clearFilters)
        await rig.send(.filterStaff("mira"))
        #expect(rig.state.list.sections.flatMap(\.rows).map(\.name) == ["영어 단어"])
        // 찾기는 할 일과 직원, 일정 말로도 된다.
        await rig.send(.filterStaff(nil))
        for (word, count) in [("일정을 정리", 2), ("미라", 1), ("매일", 2)] {
            await rig.send(.setQuery(word))
            #expect(rig.state.list.sections.flatMap(\.rows).count == count, "\(word)")
        }
    }

    // MARK: 안내판과 주간

    /// 오늘의 지난 실행과 예정이 시간순이다.
    @Test func boardShowsToday() async {
        let rig = ScheduleRig([ScheduleFixture.job(cron: "0 9,20 * * *") {
            $0.nextRunAt = Self.at(24, 20)
            $0.latest = .at(9, "completed")
        }])
        rig.cron.setRuns(Self.jobID, [.at(Self.at(24, 9), execution: "e1"), .at(Self.at(23, 20), execution: "e0")])
        await rig.open()
        #expect(rig.state.board.events.map(\.at) == [Self.at(24, 9), Self.at(24, 20)])
        #expect(rig.state.board.events.map(\.mark) == [.ok, .next])
        // 하루에 여러 번이면 첫 점에만 횟수가 있다.
        #expect(rig.state.board.events.map(\.count) == [2, nil])
        #expect(rig.state.board.headline?.at == Self.at(24, 20) && rig.state.board.headline?.running == false)

        rig.cron.edit(Self.jobID) { $0.live = .at(16, 20, id: "e2", "running") }
        await rig.poll()
        #expect(rig.state.board.headline?.running == true && rig.state.board.headline?.at == Self.at(24, 16, 20))
        #expect(rig.state.board.events.map(\.mark) == [.ok, .running, .next])
    }

    /// 남은 횟수만큼만 예정으로 보인다.
    @Test func remainingCountLimitsTheFuture() async {
        let rig = await ScheduleRig([ScheduleFixture.job(cron: "0 * * * *") {
            ($0.repeatTimes, $0.repeatCompleted) = (5, 3)
            $0.nextRunAt = Self.at(24, 17)
        }]).open()
        #expect(rig.state.board.events.map(\.at) == [Self.at(24, 17), Self.at(24, 18)])
    }

    /// 계산한 시각이 Hermes가 준 시각과 다르면 준 시각만 쓴다.
    @Test func onlyTheGivenTimeWhenTheRuleDisagrees() async {
        let rig = await ScheduleRig([
            ScheduleFixture.job(cron: "0 * * * *") { $0.nextRunAt = Self.at(24, 17, 30) },
            ScheduleFixture.job("odd", cron: "0 9 L * *") { $0.nextRunAt = Self.at(24, 21) },
        ]).open()
        #expect(rig.state.board.events.map(\.at) == [Self.at(24, 17, 30), Self.at(24, 21)])
    }

    /// 월요일부터 이레. 하루에 여러 번은 한 묶음이고, 다른 주로 넘길 수 있다.
    @Test func weekGroupsRepeats() async {
        let rig = await ScheduleRig([
            ScheduleFixture.job { $0.nextRunAt = Self.at(25, 9) },
            ScheduleFixture.job("often", name: "자주", cron: "0 */6 * * *") { $0.nextRunAt = Self.at(24, 18) },
        ]).open()
        await rig.send(.selectTab(.week))
        let days = rig.state.week.days
        #expect(days.map(\.date) == (21...27).map { Self.at($0, 0) })
        #expect(days.firstIndex(where: \.isToday) == 3)
        // 24일은 18시 한 번, 25일은 네 번.
        #expect(days[3].items.map(\.count) == [nil])
        #expect(days[4].items.first { $0.name == "자주" }?.count == 4)
        #expect(days[4].items.first { $0.name == "자주" }?.at == Self.at(25, 0))
        #expect(days[4].items.first { $0.name == "아침 브리핑" }?.mark == .next)
        await rig.send(.showWeek(1))
        #expect(rig.state.week.days.first?.date == Self.at(28, 0))
        #expect(rig.state.week.days.allSatisfy { $0.items.count == 2 && !$0.isToday })
    }

    // MARK: 상세

    @Test func placesAndFacts() async {
        let rig = ScheduleRig([ScheduleFixture.job {
            $0.deliver = "telegram,email"
            $0.failureDeliver = "local"
            $0.contextFrom = ["self", "gone"]
            $0.enabledToolsets = []
            $0.graceMinutes = 30
            ($0.repeatTimes, $0.repeatCompleted) = (12, 4)
        }], links: [.init(profile: "atlas", jobID: Self.jobID, name: "아침 브리핑", destination: .lost)])
        rig.cron.setTargets("atlas", [.init(id: "telegram", name: "Telegram"), .init(id: "email", name: "Email", ready: false)])
        await rig.open()
        await rig.send(.select(Self.id))
        let detail = rig.state.detail
        #expect(detail?.places.map(\.title) == ["받을 대화가 없어졌어요", "텔레그램", "이메일"])
        #expect(detail?.places.map { $0.warning != nil } == [false, false, true])
        #expect(detail?.when == "매일 오전 9:00")
        #expect(detail?.weekdays == Set(0...6))
        #expect(detail?.facts == [
            .init(label: "실패 알림", value: "보내지 않음"), .init(label: "지난 결과", value: "기억하고 이어서 해요"),
            .init(label: "참고 예약", value: "지운 예약"), .init(label: "도구", value: "쓰지 않음"),
            .init(label: "늦은 실행", value: "30분까지"), .init(label: "횟수", value: "12번 중 4번 실행"),
        ])
    }

    @Test func savedOnlyPlace() async {
        let rig = await ScheduleRig([ScheduleFixture.job()]).open()
        await rig.send(.select(Self.id))
        #expect(rig.state.detail?.places.map(\.title) == ["저장만 해요. 아래 최근 실행에서 볼 수 있어요."])
        #expect(rig.state.detail?.facts == [])
    }

    /// 처음 여섯 개, 더 보기는 스무 개씩. 대화로 받는 예약의 끝난 실행만 대화에서 볼 수 있다.
    @Test func recentRunsAndMore() async {
        let rig = ScheduleRig(
            [ScheduleFixture.job { $0.latest = .at(9, id: "e0", "completed", delivery: "not_configured") }],
            links: [.init(profile: "atlas", jobID: Self.jobID, name: "아침 브리핑", destination: .topic, topicID: "t-head")])
        rig.cron.setRuns(Self.jobID, (0..<40).map {
            .at(Self.at(24, 9).addingTimeInterval(Double(-$0) * 86400), execution: "e\($0)", $0 == 1 ? "failed" : "completed",
                delivery: $0 == 0 ? "not_configured" : "delivered")
        })
        await rig.open()
        await rig.send(.select(Self.id))
        #expect(rig.state.detail?.runs.count == 6 && rig.state.detail?.canLoadMoreRuns == true)
        // 대화로 받으므로 Hermes가 받을 곳을 몰라도 성공이다.
        #expect(rig.state.detail?.runs.prefix(2).map(\.mark) == [.ok, .failed])
        #expect(rig.state.detail?.runs.first?.duration == 72 && rig.state.detail?.runs.first?.opensTopic == true)
        await rig.send(.loadMoreRuns)
        #expect(rig.state.detail?.runs.count == 26)
        await rig.send(.loadMoreRuns)
        #expect(rig.state.detail?.runs.count == 40 && rig.state.detail?.canLoadMoreRuns == false)
    }

    /// 직원의 답은 펼친 실행만 한 번 읽는다. 할 일의 앞부분(`preview`)은 답으로 보이지 않는다.
    @Test func answersAreReadOnDemand() async {
        let rig = ScheduleRig([ScheduleFixture.job { $0.latest = .at(9, id: "e0", "completed") }])
        func run(_ index: Int, _ outcome: String = "completed", end: String? = "cron_complete", source: String = "cron", preview: String?) -> ScheduleRun {
            var run = ScheduleRun.at(Self.at(24, 9).addingTimeInterval(Double(-index) * 3600), execution: "e\(index)", outcome)
            (run.endReason, run.source, run.preview) = (end, source, preview)
            if source == "cron_output" { run.title = outcome == "missed" ? "MISSED" : "OK · 아침 브리핑" }
            return run
        }
        rig.cron.setRuns(Self.jobID, [
            run(0, preview: "할 일의 첫 줄"), run(1, preview: "할 일의 첫 줄"), run(2, "failed", end: "cron_incomplete_no_output", preview: "할 일의 첫 줄"),
            run(3, source: "cron_output", preview: "스크립트가 쓴 글"), run(4, "missed", end: nil, source: "cron_output", preview: "놓친 까닭"),
        ])
        rig.cron.setAnswer("s-e0", "새 소식 세 가지")
        await rig.open()
        await rig.send(.select(Self.id))
        var answers: [ScheduleRunRow.Answer?] { rig.state.detail?.runs.map(\.answer) ?? [] }
        #expect(answers == [.unread, .unread, nil, .text("스크립트가 쓴 글"), nil])

        rig.cron.gate.hold("answer")
        rig.model.send(.readAnswer(runID: "e0"))
        rig.model.send(.readAnswer(runID: "e0"))
        #expect(answers.first == .loading)
        rig.cron.gate.release("answer")
        await rig.idle()
        #expect(answers.first == .text("새 소식 세 가지"))
        await rig.send(.readAnswer(runID: "e0"))
        #expect(rig.cron.gate.count("answer") == 1, "읽은 답은 다시 읽지 않는다")

        rig.cron.gate.fail("answer", ScheduleFakeCron.refusal(503, "busy"))
        await rig.send(.readAnswer(runID: "e1"))
        guard case .failed(let reason)?? = answers.dropFirst().first else { return #expect(Bool(false), "\(answers)") }
        #expect(!reason.contains("busy"))
        await rig.send(.readAnswer(runID: "e1"))
        #expect(answers.dropFirst().first == .empty, "글을 남기지 않고 끝난 실행")
    }

    @Test func runsFailureCanBeRetried() async {
        let rig = ScheduleRig([ScheduleFixture.job { $0.latest = .at(9, "completed") }])
        rig.cron.gate.fail("runs", ScheduleFakeCron.refusal(503, "busy"))
        rig.cron.setRuns(Self.jobID, [.at(Self.at(24, 9), execution: "e1")])
        await rig.open()
        rig.model.state.selected = Self.id
        rig.model.render()
        guard case .failed = rig.state.detail?.runsPhase else { return #expect(Bool(false), "\(String(describing: rig.state.detail?.runsPhase))") }
        await rig.send(.retryRuns)
        #expect(rig.state.detail?.runsPhase == .ready && rig.state.detail?.runs.count == 1)
    }

    // MARK: 점검

    @Test func recheckReportsOnlyWhatWasRead() async {
        let rig = await ScheduleRig().open()
        await rig.send(.selectTab(.check))
        rig.cron.gate.breaks("jobs mira", ScheduleFakeCron.refusal(503, "busy"))
        await rig.send(.recheck)
        #expect(rig.state.check.unreadable == ["미라"])
        #expect(rig.state.toast?.text == "읽은 예약 가운데 고칠 것은 없어요.")
        rig.cron.gate.breaks("jobs mira", nil)
        await rig.send(.recheck)
        #expect(rig.state.toast?.text == "고칠 것이 없어요.")
    }

    @Test func checkTab() async {
        let rig = ScheduleRig([
            ScheduleFixture.job { $0.nextRunAt = Self.at(25, 9); $0.heartbeatAge = 8 },
            // 15분이 넘게 지난 예약만 밀린 것이다.
            ScheduleFixture.job("stuck", name: "밀린 것") { $0.nextRunAt = Self.at(24, 16) },
            ScheduleFixture.job("near", name: "조금 늦은 것") { $0.nextRunAt = Self.at(24, 16, 10) },
            ScheduleFixture.job("script", name: "스크립트") { $0.noAgent = true; $0.nextRunAt = Self.at(25, 9) },
            ScheduleFixture.job("off", name: "멈춘 것") { ($0.enabled, $0.state, $0.noAgent, $0.heartbeatAge) = (false, "paused", true, 900) },
        ], links: [.init(profile: "atlas", jobID: Self.jobID, name: "아침 브리핑", destination: .lost)])
        rig.links.setIncidents("atlas", [
            .init(id: "i1", state: "closed", jobID: Self.jobID, failureType: "auth", lastSeenAt: "2026-12-24T01:00:00Z"),
            .init(id: "i2", state: "detected", jobID: "gone", failureType: "rate_limit", lastSeenAt: "2026-12-23T01:00:00Z",
                  error: "HTTP 429 at $HERMES_HOME/x"),
        ])
        rig.links.edit { $0.moving = 2 }
        await rig.open()
        await rig.send(.selectTab(.check))
        let check = rig.state.check
        #expect(check.runner == .alive(seconds: 8))
        #expect(check.overdue == 1 && check.moving == 2)
        #expect(check.findings.map(\.name) == ["아침 브리핑", "스크립트"])
        #expect(check.findings.map(\.fix) == [.basic, .materials])
        // 확인하지 않은 것이 먼저다. 원문은 보이지 않는다.
        #expect(check.incidents.map(\.incidentID) == ["i2", "i1"])
        #expect(check.incidents.map(\.state) == [.open, .closed])
        #expect(check.incidents.first?.kind == "사용량" && check.incidents.first?.name == "지운 예약")
        #expect(check.incidents.first?.detail?.contains("HERMES") == false)

        await rig.send(.acknowledge(incident: "atlas.i2"))
        #expect(rig.links.gate.count("acknowledge atlas/i2") == 1)
        #expect(rig.state.check.incidents.allSatisfy { $0.state == .closed })
        #expect(rig.state.toast?.text.contains("같은 문제는 다시 알리지 않아요") == true)
        await rig.send(.recheck)
        #expect(rig.state.toast?.text == "고칠 것이 2개 있어요.")
        #expect(!rig.state.check.checking)
    }

    @Test func acknowledgeFailureStaysOpen() async {
        let rig = ScheduleRig([ScheduleFixture.job()])
        rig.links.setIncidents("atlas", [.init(id: "i1", state: "alerted")])
        await rig.open()
        await rig.send(.selectTab(.check))
        rig.links.gate.fail("acknowledge", HejoError.hermesError(ServerMessage(code: "hermes_error")))
        await rig.send(.acknowledge(incident: "atlas.i1"))
        #expect(rig.state.check.incidents.map(\.state) == [.alerted])
        #expect(rig.state.check.incidents.first?.busy == false)
        #expect(rig.state.toast != nil)
    }

    @Test func stalledRunner() async {
        let rig = await ScheduleRig([ScheduleFixture.job { $0.heartbeatAge = 320 }]).open()
        await rig.send(.selectTab(.check))
        #expect(rig.state.check.runner == .stalled(seconds: 320))
        rig.model.connect(nil, links: nil, serverID: nil)
        #expect(rig.state.check.runner == .unknown)
    }

    /// 밀린 예약은 하나씩 차례로 보낸다. 답이 늦은 것은 실패로 세지 않는다.
    @Test func overdueRunsOneByOne() async {
        let rig = await ScheduleRig(["one", "two", "three"].map { id in
            ScheduleFixture.job(id, name: id) { $0.nextRunAt = Self.at(24, 12) }
        }).open()
        await rig.send(.selectTab(.check))
        rig.cron.gate.hold("trigger")
        rig.cron.gate.fail("trigger", HejoError.connectionFailed(.timeout))
        rig.cron.gate.fail("trigger", ScheduleFakeCron.refusal(409, "locked"))
        rig.model.send(.runOverdue)
        rig.model.send(.runOverdue)
        #expect(await waitUntil { rig.cron.gate.waiting("trigger") == 1 })
        #expect(rig.cron.gate.count("trigger") == 1 && rig.state.check.runningOverdue)
        rig.cron.gate.release("trigger")
        await rig.idle()
        #expect(rig.cron.gate.count("trigger") == 3)
        #expect(!rig.state.check.runningOverdue)
        #expect(rig.state.toast?.text == "밀린 예약 2개에 실행을 요청했어요. 1개는 하지 못했어요.")
    }

    /// 모든 예약의 실행을 새것부터. 누르면 그 예약의 그 기록을 펼친다.
    @Test func recentRunsAcrossJobs() async {
        let rig = ScheduleRig([
            ScheduleFixture.job { $0.latest = .at(9, id: "a0", "completed") },
            ScheduleFixture.job("words", profile: "mira", name: "영어 단어") { $0.latest = .at(8, id: "b0", "failed") },
        ])
        rig.cron.setRuns(Self.jobID, (0..<20).map { .at(Self.at(24, 9).addingTimeInterval(Double(-$0) * 86400), execution: "a\($0)") })
        rig.cron.setRuns("words", (0..<5).map { .at(Self.at(24, 8).addingTimeInterval(Double(-$0) * 86400), execution: "b\($0)", "failed") })
        await rig.open()
        await rig.send(.selectTab(.check))
        #expect(rig.state.check.recent.prefix(3).map(\.runID) == ["a0", "b0", "a1"])
        #expect(rig.state.check.recent.count == 20 && rig.state.check.canLoadMore)
        await rig.send(.loadMoreRecent)
        #expect(rig.state.check.recent.count == 25 && !rig.state.check.canLoadMore)
        await rig.send(.showOnlyProblems(true))
        #expect(rig.state.check.recent.map(\.runID) == ["b0", "b1", "b2", "b3", "b4"])

        await rig.send(.openRun(Self.id, runID: "a9"))
        #expect(rig.state.selected == Self.id && rig.state.detail?.openRun == "a9")
        #expect(rig.state.detail?.runs.contains { $0.id == "a9" } == true)
        await rig.send(.select(.job(profile: "mira", jobID: "words")))
        #expect(rig.state.detail?.openRun == nil && rig.state.detail?.runs.count == 5)
    }

    // MARK: 대화 칸

    @Test func talkPane() async {
        let rig = await ScheduleRig(
            [ScheduleFixture.job(), ScheduleFixture.job("words", profile: "mira", name: "영어 단어")],
            links: [.init(profile: "mira", jobID: "words", name: "영어 단어", destination: .topic, topicID: "t-study")]).open()
        await rig.send(.selectTab(.templates))
        await rig.send(.talkToHead)
        #expect(rig.state.talk == .head && rig.state.tab == .list)
        await rig.send(.openTopic(.job(profile: "mira", jobID: "words")))
        #expect(rig.state.talk == .topic("t-study", title: "HJ029 공부, 미라"))
        await rig.send(.closeTalk)
        #expect(rig.state.talk == nil && rig.talks.last == .some(nil))
        // 대화로 받지 않는 예약은 열 대화가 없다.
        await rig.send(.openTopic(Self.id))
        #expect(rig.state.talk == nil && rig.state.toast != nil)
    }

    /// 화면을 떠나면 칸을 접는다. 원래 대화로는 터미널이 되돌린다.
    @Test func leavingTheScreenForgetsTheTalk() async {
        let rig = await ScheduleRig([ScheduleFixture.job()]).open()
        await rig.send(.talkToHead)
        rig.model.setVisible(false)
        await rig.idle()
        #expect(rig.state.talk == nil)
        #expect(rig.talks == [.head])
    }
}

// 상태 판정표(핸드오프 REQ-SP-02). Hermes 값의 뜻은 `cron/jobs.py`, `cron/executions.py`, `cron/missed_runs.py`에서 읽었다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

struct ScheduleStatusTests {
    private static let now = ScheduleFixture.now
    private static let started = ScheduleFixture.date(2026, 12, 24, 9)

    private static func run(_ status: String, delivery: String? = nil, error: String? = nil, id: String = "e1") -> ScheduleExecution {
        ScheduleExecution(id: id, status: status, claimedAt: started, startedAt: status == "missed" ? nil : started,
                          finishedAt: started.addingTimeInterval(60), error: error, deliveryOutcome: delivery)
    }

    private static func status(
        seen: String? = nil, topic: String? = nil, unread: String? = nil, needsAnswer: Bool = false, _ edit: (inout ScheduleJob) -> Void
    ) -> ScheduleStatus {
        let link = ScheduleLink(profile: "atlas", jobID: "a1b2c3d4e5f6", name: "아침 브리핑", destination: topic == nil ? .none : .topic,
                                topicID: topic, seenExecutionID: seen, unreadSince: unread)
        var job = ScheduleFixture.job()
        edit(&job)
        return ScheduleStatus.of(job, link: link, needsAnswer: needsAnswer, now: now, text: ScheduleFixture.text)
    }

    /// `실행 중 → 끝남 → 멈춤 → 일정 오류 → 실행기 멈춤 → 예정`. 앞의 것이 이긴다.
    @Test func conditionOrder() {
        #expect(Self.status { _ in }.condition == .scheduled)
        #expect(Self.status { $0.heartbeatAge = 200 }.condition == .scheduled)
        #expect(Self.status { $0.heartbeatAge = nil }.condition == .scheduled)
        #expect(Self.status { $0.heartbeatAge = 200.5 }.condition == .stalled)
        #expect(Self.status { $0.heartbeatAge = 900; $0.state = "error" }.condition == .broken)
        #expect(Self.status { $0.heartbeatAge = 900; $0.state = "error"; $0.enabled = false }.condition == .paused)
        #expect(Self.status { $0.state = "paused" }.condition == .paused)
        #expect(Self.status { $0.state = "completed"; $0.enabled = false }.condition == .finished)
        #expect(Self.status { $0.state = "completed"; $0.enabled = false; $0.live = Self.run("running") }.condition == .running)
    }

    @Test func sectionsFollowTheCondition() {
        #expect(Self.status { _ in }.section == .upcoming)
        #expect(Self.status { $0.live = Self.run("claimed") }.section == .upcoming)
        #expect(Self.status { $0.heartbeatAge = 900 }.section == .upcoming)
        #expect(Self.status { $0.enabled = false }.section == .paused)
        #expect(Self.status { $0.state = "completed" }.section == .finished)
        let broken = Self.status { $0.state = "error" }
        #expect(broken.section == .attention)
        #expect(broken.problem != nil)
        #expect(broken.executionID == nil)
    }

    /// 지난 한 번짜리와 횟수를 채운 예약은 Hermes가 아직 표시하지 않았어도 끝난 것이다.
    @Test func finishedWithoutTheFlag() {
        func once(_ runAt: Date, _ edit: @escaping (inout ScheduleJob) -> Void = { _ in }) -> ScheduleCondition {
            Self.status { $0.timing = ScheduleTiming(kind: .once, runAt: runAt); $0.nextRunAt = runAt; edit(&$0) }.condition
        }
        let past = Self.now.addingTimeInterval(-600)
        #expect(once(past) == .finished)
        #expect(once(past) { $0.enabled = false; $0.state = "paused" } == .finished)
        // Hermes는 120초까지는 늦게라도 실행한다.
        #expect(once(Self.now.addingTimeInterval(-90)) == .scheduled)
        #expect(once(Self.now.addingTimeInterval(600)) == .scheduled)
        // 놓치면 한 번 실행하기로 한 예약은 아직 돈다. 멈춰 있으면 다시 켤 수 없다.
        #expect(once(past) { $0.catchUp = true } == .scheduled)
        #expect(once(past) { $0.catchUp = true; $0.enabled = false } == .finished)
        // 되살린 예약은 다음 실행이 앞에 있다.
        #expect(once(past) { $0.nextRunAt = Self.now.addingTimeInterval(600) } == .scheduled)

        #expect(Self.status { $0.repeatTimes = 3; $0.repeatCompleted = 3 }.condition == .finished)
        #expect(Self.status { $0.repeatTimes = 3; $0.repeatCompleted = 2 }.condition == .scheduled)
        // 횟수를 줄여도 정해진 다음 실행이 남아 있으면 끝난 것이 아니다.
        #expect(Self.status { $0.repeatTimes = 3; $0.repeatCompleted = 4; $0.nextRunAt = Self.now.addingTimeInterval(60) }.condition == .scheduled)
    }

    /// 장부의 마지막 행 → 결과와 묶음.
    @Test(arguments: [
        ("completed", nil, ScheduleMark.ok, false),
        ("completed", "delivered", .ok, false),
        ("completed", "suppressed", .ok, false),
        ("completed", "suppressed_acked", .ok, false),
        ("completed", "queued", .sending, false),
        ("completed", "failed", .undelivered, true),
        ("completed", "not_configured", .undelivered, true),
        ("failed", nil, .failed, true),
        ("failed", "delivered", .failed, true),
        ("missed", nil, .missed, true),
        ("cancelled", nil, .stopped, false),
        ("unknown", nil, .unknown, false),
        ("brand_new", nil, .unknown, false),
    ] as [(String, String?, ScheduleMark, Bool)])
    func lastResult(_ status: String, _ delivery: String?, _ mark: ScheduleMark, _ attention: Bool) {
        let result = Self.status { $0.latest = Self.run(status, delivery: delivery) }
        #expect(result.last == mark)
        #expect(result.section == (attention ? .attention : .upcoming))
        #expect((result.problem != nil) == attention)
        #expect(result.executionID == (attention ? "e1" : nil))
    }

    /// 장부를 읽지 못하면 예약에 적힌 마지막 상태로 판정한다.
    @Test(arguments: [
        (nil, nil), ("ok", ScheduleMark.ok), ("error", .failed), ("blocked_config", .failed), ("delivery_failed", .undelivered),
        ("delivery_queued", .sending), ("cancelled", .stopped), ("brand_new", .unknown),
    ] as [(String?, ScheduleMark?)])
    func lastResultWithoutLedger(_ status: String?, _ mark: ScheduleMark?) {
        let result = Self.status { $0.lastStatus = status; $0.lastRunAt = status == nil ? nil : Self.started }
        #expect(result.last == mark)
        #expect(result.lastAt == (mark == nil ? nil : Self.started))
        #expect(result.executionID == nil)
    }

    /// 겹쳐서 거절된 실행은 결과가 아니다. 진짜 마지막 결과가 보인다.
    @Test func refusedFireIsNotAFailure() {
        let refused = Self.run("failed", error: "Fire claim was not acquired", id: "e2")
        let healthy = Self.status { $0.latest = refused; $0.lastStatus = "ok"; $0.lastRunAt = Self.started }
        #expect(healthy.last == .ok)
        #expect(healthy.section == .upcoming)
        #expect(Self.status { $0.latest = refused }.last == nil)
        // 그 앞의 실행이 정말 실패했으면 여전히 확인이 필요하고, 넘길 수도 있다.
        let failing = Self.status { $0.latest = refused; $0.lastStatus = "error"; $0.lastRunAt = Self.started }
        #expect(failing.last == .failed)
        #expect(failing.executionID == "e2")
        #expect(Self.status(seen: "e2") { $0.latest = refused; $0.lastStatus = "error" }.section == .upcoming)
        // 이름이 비슷한 다른 실패는 실패다.
        #expect(Self.status { $0.latest = Self.run("failed", error: "Fire claim lost; execution was not started.") }.last == .failed)
    }

    /// 밀린 것을 모아 늦게 한 번 실행한 놓침은 확인할 일이 아니다.
    @Test func collapsedMissesAreNotAProblem() {
        let collapsed = Self.status {
            $0.latest = Self.run("missed", error: "missed ×4 (collapsed into one catch-up run)")
            $0.lastStatus = "ok"
            $0.lastRunAt = Self.started
        }
        #expect(collapsed.last == .ok)
        #expect(collapsed.section == .upcoming)
        let skipped = Self.status { $0.latest = Self.run("missed", error: "missed ×4 (skipped, catch-up off; next run 2026-12-25T09:00:00+09:00)") }
        #expect(skipped.last == .missed)
        #expect(skipped.problem == "제시간에 실행하지 못했어요(4번)")
    }

    /// 놓친 실행의 시각은 원래 예정한 때다.
    @Test func missedShowsThePlannedTime() {
        let planned = ScheduleFixture.date(2026, 12, 24, 8, 30)
        let result = Self.status { job in
            var run = Self.run("missed")
            run.scheduledInstant = planned
            job.latest = run
        }
        #expect(result.lastAt == planned)
        #expect(Self.status { $0.latest = Self.run("failed") }.lastAt == Self.started)
    }

    /// `이번은 넘어가기`는 그 실행 하나만 뺀다.
    @Test func skippingCoversOneRun() {
        let skipped = Self.status(seen: "e1") { $0.latest = Self.run("failed") }
        #expect(skipped.last == .failed)
        #expect(skipped.section == .upcoming)
        #expect(skipped.problem == nil)
        #expect(skipped.executionID == nil)
        #expect(Self.status(seen: "e1") { $0.latest = Self.run("failed", id: "e2") }.section == .attention)
        #expect(Self.status(seen: "e1", needsAnswer: true) { $0.latest = Self.run("completed") }.section == .upcoming)
    }

    @Test func pausedJobsDoNotNag() {
        let paused = Self.status { $0.enabled = false; $0.latest = Self.run("failed"); $0.lastFireError = "gateway_unavailable" }
        #expect(paused.last == .failed)
        #expect(paused.section == .paused)
        #expect(paused.problem == nil)
        // 끝난 한 번짜리가 실패했으면 알려야 한다.
        let finished = Self.status { $0.state = "completed"; $0.enabled = false; $0.latest = Self.run("failed") }
        #expect(finished.condition == .finished)
        #expect(finished.section == .attention)
    }

    @Test func answersWaitEvenWhenPaused() {
        let waiting = Self.status(needsAnswer: true) { $0.enabled = false; $0.latest = Self.run("completed") }
        #expect(waiting.last == .needsAnswer)
        #expect(waiting.lastAt == Self.started)
        #expect(waiting.section == .attention)
        #expect(waiting.executionID == "e1")
        #expect(waiting.problem == "대화에서 내 답을 기다리고 있어요")
        // 다시 도는 동안에는 실행 중이 먼저다.
        #expect(Self.status(needsAnswer: true) { $0.live = Self.run("running", id: "e2") }.section == .upcoming)
    }

    /// 도는 동안에는 지난 실패를 확인할 일로 세지 않는다. 지금 도는 행은 마지막 결과가 아니다.
    @Test func runningKeepsThePreviousResult() {
        let live = Self.run("running", id: "e2")
        let result = Self.status { $0.live = live; $0.latest = live; $0.lastStatus = "error"; $0.lastRunAt = Self.started }
        #expect(result.condition == .running)
        #expect(result.last == .failed)
        #expect(result.lastAt == Self.started)
        #expect(result.problem == nil)
    }

    /// 실행기에 넘기지 못한 기록은 마지막 결과와 따로 알린다.
    @Test func reportsRunsThatNeverStarted() {
        let result = Self.status { $0.latest = Self.run("completed"); $0.lastFireError = "gateway_unavailable: refused" }
        #expect(result.last == .ok)
        #expect(result.section == .attention)
        #expect(result.problem == "정한 시각에 실행을 시작하지 못했어요")
        #expect(result.executionID == nil)
    }

    /// 대화로 받는 예약의 결과를 오래 읽지 못하면 알린다. 실행이 실패했으면 그 까닭이 먼저다.
    @Test func reportsResultsThatCannotBeRead() {
        let since = "2026-12-24T00:00:00Z"
        let result = Self.status(topic: "t1", unread: since) { $0.latest = Self.run("completed") }
        #expect(result.last == .ok)
        #expect(result.section == .attention)
        #expect(result.problem == "12월 24일(목) 오전 9:00부터 결과를 대화로 가져오지 못하고 있어요")
        #expect(result.executionID == nil)
        #expect(Self.status(topic: "t1") { $0.latest = Self.run("completed") }.problem == nil)
        #expect(Self.status(unread: since) { $0.latest = Self.run("completed") }.problem == nil)
        #expect(Self.status(topic: "t1", unread: since) { $0.latest = Self.run("failed") }.problem == "일을 끝내지 못했어요")
        #expect(Self.status(topic: "t1", unread: since) { $0.enabled = false }.section == .paused)
    }

    /// 대화로 받는 예약은 Hermes가 받을 곳을 몰라도 결과가 온다.
    @Test func linkedTopicsReceiveWithoutATarget() {
        #expect(Self.status(topic: "t1") { $0.latest = Self.run("completed", delivery: "not_configured") }.last == .ok)
        #expect(Self.status(topic: "t1") { $0.latest = Self.run("completed", delivery: "failed") }.last == .undelivered)
    }

    /// 까닭은 한국어 한 줄이고 받은 오류를 그대로 보이지 않는다.
    @Test(arguments: [
        ("Error code: 429 - rate limit reached", "AI 사용량 한도에 걸려서 하지 못했어요"),
        ("HTTP 401: Unauthorized", "AI 서비스에 다시 로그인해야 해요"),
        ("ReadTimeout: request timed out", "답이 너무 오래 걸려서 중간에 끝났어요"),
        ("Script exited with code 1\nTraceback: HTTP 429 token=abc", "스크립트가 제대로 끝나지 않았어요"),
        ("monitor_url fetch failed: timed out", "지켜볼 주소를 읽지 못했어요"),
        ("Model 'x-1' not found", "고른 모델을 쓸 수 없어요"),
        ("Connection error.", "AI 서비스에 연결하지 못했어요"),
        ("Fire claim lost; execution was not started.", "실행기가 이어서 하지 못하고 중간에 끝났어요"),
        ("KeyError: 'token-abc'", "일을 끝내지 못했어요"),
        (nil, "일을 끝내지 못했어요"),
    ] as [(String?, String)])
    func explainsFailuresPlainly(_ error: String?, _ reason: String) {
        #expect(Self.status { $0.latest = Self.run("failed", error: error) }.problem == reason)
        #expect(Self.status { $0.lastStatus = "error"; $0.lastError = error }.problem == reason)
    }

    @Test func countsFailuresInARow() {
        #expect(Self.status { $0.latest = Self.run("failed"); $0.failureStreak = 1 }.problem == "일을 끝내지 못했어요")
        #expect(Self.status { $0.latest = Self.run("failed"); $0.failureStreak = 3 }.problem == "일을 끝내지 못했어요. 3번 이어서 실패했어요")
        #expect(Self.status { $0.lastStatus = "blocked_config" }.problem == "설정에 문제가 있어서 하지 못했어요")
        // 연속 실패 수는 놓침이나 못 보냄의 까닭에 붙이지 않는다.
        #expect(Self.status { $0.latest = Self.run("completed", delivery: "failed"); $0.failureStreak = 3 }.problem == "결과를 받을 곳에 보내지 못했어요")
        #expect(Self.status { $0.latest = Self.run("completed", delivery: "not_configured") }.problem == "결과를 받을 곳이 정해지지 않았어요")
    }

    // MARK: 지난 실행 한 줄

    private static func session(_ edit: (inout ScheduleRun) -> Void) -> ScheduleRun {
        var run = ScheduleRun(id: "s1", source: "cron", title: "아침 브리핑", preview: "오늘 일정을 정리해 줘", startedAt: started)
        run.endedAt = started.addingTimeInterval(60)
        edit(&run)
        return run
    }

    private static func output(_ title: String?) -> ScheduleRun {
        ScheduleRun(id: "cron_output:a:exec:0", source: "cron_output", title: title, startedAt: started)
    }

    @Test func marksSessionRuns() {
        func mark(_ edit: (inout ScheduleRun) -> Void) -> ScheduleMark { ScheduleStatus.mark(of: Self.session(edit)) }
        #expect(mark { $0.outcome = "completed" } == .ok)
        #expect(mark { $0.outcome = "completed"; $0.deliveryOutcome = "failed" } == .undelivered)
        #expect(mark { $0.outcome = "completed"; $0.deliveryOutcome = "queued" } == .sending)
        #expect(mark { $0.outcome = "failed"; $0.endReason = "cron_complete" } == .failed)
        #expect(mark { $0.outcome = "cancelled" } == .stopped)
        // Hermes 1.0.2에는 실행 결과 칸이 없다. 끝난 까닭으로 판정한다.
        #expect(mark { $0.endReason = "cron_complete" } == .ok)
        #expect(mark { $0.endReason = "cron_incomplete_no_output" } == .failed)
        #expect(mark { $0.endReason = "cron_suppressed" } == .unknown)
        #expect(mark { $0.title = "CANCELLED · cancelled on request (Stop)"; $0.endReason = "cron_complete" } == .stopped)
        #expect(mark { _ in } == .unknown)
        #expect(mark { $0.endedAt = nil; $0.isActive = true } == .running)
        #expect(mark { $0.endedAt = nil } == .unknown)
        // 직원 대화의 제목은 자유로운 글이다. 상태로 읽지 않는다.
        #expect(mark { $0.title = "FAILED · 배포 돌아보기"; $0.endReason = "cron_complete" } == .ok)
    }

    @Test(arguments: [
        ("COMPLETED · 정리했습니다", ScheduleMark.ok), ("OK", .ok), ("FAILED · Connection error.", .failed), ("ERROR · boom", .failed),
        ("BLOCKED CONFIG · no model", .failed), ("MISSED · missed ×2 (skipped, catch-up off)", .missed), ("CANCELLED · cancelled on request (Stop)", .stopped),
        ("DELIVERY FAILED", .undelivered), ("DELIVERY QUEUED", .sending), ("FAILED · Fire claim was not acquired", .unknown),
        ("# Cron Job: 아침 브리핑", .unknown), (nil, .unknown),
    ] as [(String?, ScheduleMark)])
    func marksRunsWithoutASession(_ title: String?, _ mark: ScheduleMark) {
        #expect(ScheduleStatus.mark(of: Self.output(title)) == mark)
    }

    /// 세션 행의 `preview`는 답이 아니라 첫 사용자 글(할 일)이다. 답처럼 보이지 않는다.
    @Test func textNeverShowsThePromptAsAnAnswer() {
        #expect(ScheduleStatus.text(of: Self.session { $0.outcome = "completed" }) == nil)
        #expect(ScheduleStatus.text(of: Self.session { $0.endReason = "cron_incomplete_no_output" }) == "답 없이 끝났어요")
        #expect(ScheduleStatus.text(of: Self.session { $0.endReason = "cron_suppressed" }) == "조건이 맞지 않아 쉬었어요")
        #expect(ScheduleStatus.text(of: Self.session { $0.outcome = "failed" }) == "일을 끝내지 못했어요")
        #expect(ScheduleStatus.text(of: Self.session { $0.outcome = "completed"; $0.deliveryOutcome = "failed" }) == "결과를 받을 곳에 보내지 못했어요")
        #expect(ScheduleStatus.text(of: Self.output("FAILED · Error code: 429")) == "AI 사용량 한도에 걸려서 하지 못했어요")
        #expect(ScheduleStatus.text(of: Self.output("MISSED · missed ×2 (skipped, catch-up off)")) == "제시간에 실행하지 못했어요(2번)")
        #expect(ScheduleStatus.text(of: Self.output("FAILED · Fire claim was not acquired")) == "이미 실행 중이어서 겹친 실행은 하지 않았어요")
        #expect(ScheduleStatus.text(of: Self.output("COMPLETED · 정리했습니다")) == nil)
    }
}

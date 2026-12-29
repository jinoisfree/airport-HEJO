// 예약과 실행 기록에서 지금 상태와 마지막 결과를 정한다(핸드오프 REQ-SP-02).
import Foundation
import HejoCore

struct ScheduleStatus: Equatable {
    var condition: ScheduleCondition
    /// 마지막 실행의 결과. 없으면 `nil`.
    var last: ScheduleMark?
    var lastAt: Date?
    /// 확인이 필요한 까닭(한국어 한 줄). 확인할 것이 없으면 `nil`.
    var problem: String?
    /// `이번은 넘어가기`로 넘길 실행의 번호.
    var executionID: String?
    var section: ScheduleSection.Kind

    /// 실행기의 신호가 이 시간(초)을 넘으면 멈춘 것으로 본다.
    static let heartbeatLimit: Double = 200
    /// 지난 한 번짜리를 Hermes가 늦게라도 실행하는 시간(`ONESHOT_GRACE_SECONDS`).
    private static let onceGrace: Double = 120

    static func of(
        _ job: ScheduleJob, link: ScheduleLink?, needsAnswer: Bool, now: Date, text: ScheduleText = ScheduleText()
    ) -> ScheduleStatus {
        let condition = condition(of: job, now: now)
        let received = link?.destination == .topic
        let result = Result(job, received: received)
        let skipped = job.latest != nil && job.latest?.id == link?.seenExecutionID
        let waiting = needsAnswer && !skipped

        var status = ScheduleStatus(condition: condition, last: waiting ? .needsAnswer : result.mark, lastAt: result.at, section: .upcoming)
        if condition == .running {
            // 도는 동안에는 지난 실패를 확인할 일로 세지 않는다.
        } else if waiting {
            status.problem = "대화에서 내 답을 기다리고 있어요"
            status.executionID = job.latest?.id
        } else if condition == .paused {
            // 멈춰 둔 예약의 지난 실패는 재촉하지 않는다.
        } else if condition == .broken {
            status.problem = "일정이 잘못돼서 실행하지 못해요"
        } else if let mark = result.mark, mark.isProblem, !skipped {
            status.problem = result.reason
            status.executionID = job.latest?.id
        } else if condition != .finished, job.lastFireError != nil {
            status.problem = "정한 시각에 실행을 시작하지 못했어요"
        } else if received, let since = link?.unreadSince.flatMap(Timestamp.date) {
            status.problem = "\(text.full(since))부터 결과를 대화로 가져오지 못하고 있어요"
        }
        if status.problem != nil {
            status.section = .attention
        } else if condition == .paused {
            status.section = .paused
        } else if condition == .finished {
            status.section = .finished
        }
        return status
    }

    /// 실행 중 → 끝남 → 멈춤 → 일정 오류 → 실행기 멈춤 → 예정.
    private static func condition(of job: ScheduleJob, now: Date) -> ScheduleCondition {
        if job.live != nil { return .running }
        if isFinished(job, now: now) { return .finished }
        if !job.enabled || job.state == "paused" { return .paused }
        if job.state == "error" { return .broken }
        if let age = job.heartbeatAge, age > heartbeatLimit { return .stalled }
        return .scheduled
    }

    private static func isFinished(_ job: ScheduleJob, now: Date) -> Bool {
        if job.state == "completed" { return true }
        if let next = job.nextRunAt, next > now { return false }
        if let times = job.repeatTimes, times > 0, job.repeatCompleted >= times { return true }
        guard job.timing.kind == .once, let runAt = job.timing.runAt, runAt.addingTimeInterval(onceGrace) < now else { return false }
        // 놓치면 한 번 실행하기로 한 예약은 켜져 있는 동안 아직 돈다.
        return !(job.enabled && job.catchUp == true && job.nextRunAt != nil)
    }

    // MARK: 마지막 결과

    private struct Result {
        var mark: ScheduleMark?
        var at: Date?
        var reason: String?

        init(_ job: ScheduleJob, received: Bool) {
            if let run = job.latest, Self.isResult(run) {
                mark = ScheduleStatus.mark(status: run.status, delivery: run.deliveryOutcome, received: received)
                at = run.status == "missed" ? run.scheduledInstant ?? run.finishedAt : run.startedAt ?? run.claimedAt ?? run.finishedAt
                reason = mark.flatMap { ScheduleStatus.reason($0, error: run.error, delivery: run.deliveryOutcome) }
            } else if let status = job.lastStatus {
                mark = Self.legacy[status] ?? .unknown
                at = job.lastRunAt
                reason = status == "blocked_config" ? "설정에 문제가 있어서 하지 못했어요"
                    : mark.flatMap { ScheduleStatus.reason($0, error: job.lastError, delivery: nil) }
            }
            if mark == .failed, job.failureStreak >= 2 { reason = (reason ?? "") + ". \(job.failureStreak)번 이어서 실패했어요" }
        }

        /// 도는 중인 행, 겹쳐서 거절된 실행, 늦게 한 번 몰아 실행한 놓침은 마지막 결과가 아니다.
        private static func isResult(_ run: ScheduleExecution) -> Bool {
            switch run.status {
            case "claimed", "running": false
            case "failed": !ScheduleStatus.isRefused(run.error)
            case "missed": run.error?.contains("collapsed into one catch-up run") != true
            default: true
            }
        }

        private static let legacy: [String: ScheduleMark] = [
            "ok": .ok, "error": .failed, "blocked_config": .failed, "delivery_failed": .undelivered, "delivery_queued": .sending,
            "cancelled": .stopped,
        ]
    }

    private static func isRefused(_ error: String?) -> Bool { error?.contains("Fire claim was not acquired") == true }

    /// `received`: 대화로 받는 예약은 Hermes가 받을 곳을 몰라도 결과가 온다.
    private static func mark(status: String, delivery: String?, received: Bool) -> ScheduleMark {
        switch status {
        case "claimed", "running": .running
        case "failed": .failed
        case "missed": .missed
        case "cancelled": .stopped
        case "completed":
            switch delivery {
            case "failed": .undelivered
            case "queued": .sending
            case "not_configured": received ? .ok : .undelivered
            default: .ok
            }
        default: .unknown
        }
    }

    // MARK: 지난 실행

    /// 지난 실행 한 줄의 결과.
    static func mark(of run: ScheduleRun) -> ScheduleMark {
        if run.source == "cron_output" { return isRefused(run.title) ? .unknown : label(of: run).flatMap { labels[$0] } ?? .unknown }
        // Hermes 1.0.2는 중지한 실행의 제목에만 표시를 남긴다.
        if label(of: run) == "CANCELLED" { return .stopped }
        if let outcome = run.outcome { return mark(status: outcome, delivery: run.deliveryOutcome, received: false) }
        if run.isActive { return .running }
        switch run.endReason {
        case "cron_complete": return mark(status: "completed", delivery: run.deliveryOutcome, received: false)
        case "cron_incomplete_no_output": return .failed
        default: return .unknown
        }
    }

    /// 지난 실행 한 줄에 보일 까닭. 답의 앞부분은 Hermes가 주지 않는다(`preview`는 할 일의 첫 글이다).
    static func text(of run: ScheduleRun) -> String? {
        if isRefused(run.title) { return "이미 실행 중이어서 겹친 실행은 하지 않았어요" }
        if run.endReason == "cron_incomplete_no_output" { return "답 없이 끝났어요" }
        if run.outcome == nil, run.endReason == "cron_suppressed" { return "조건이 맞지 않아 쉬었어요" }
        if run.source == "cron_output", label(of: run) == "BLOCKED CONFIG" { return "설정에 문제가 있어서 하지 못했어요" }
        return reason(mark(of: run), error: run.source == "cron_output" ? run.title : nil, delivery: run.deliveryOutcome)
    }

    /// `FAILED · 까닭`의 앞말.
    private static func label(of run: ScheduleRun) -> String? { run.title?.split(separator: " · ").first.map(String.init) }

    private static let labels: [String: ScheduleMark] = [
        "OK": .ok, "COMPLETED": .ok, "FAILED": .failed, "ERROR": .failed, "BLOCKED CONFIG": .failed, "MISSED": .missed,
        "CANCELLED": .stopped, "DELIVERY FAILED": .undelivered, "DELIVERY QUEUED": .sending,
    ]

    // MARK: 까닭

    /// 오류의 원문은 보이지 않는다. 갈래만 알아보고 쉬운 말로 바꾼다.
    private static func reason(_ mark: ScheduleMark, error: String?, delivery: String?) -> String? {
        switch mark {
        case .failed:
            let text = error ?? ""
            return failures.first { text.range(of: $0.pattern, options: [.regularExpression, .caseInsensitive]) != nil }?.reason
                ?? "일을 끝내지 못했어요"
        case .missed:
            let count = error?.firstMatch(of: #/missed ×(\d+)/#).flatMap { Int($0.1) } ?? 1
            return "제시간에 실행하지 못했어요" + (count > 1 ? "(\(count)번)" : "")
        case .undelivered:
            return delivery == "not_configured" ? "결과를 받을 곳이 정해지지 않았어요" : "결과를 받을 곳에 보내지 못했어요"
        default:
            return nil
        }
    }

    /// 앞의 것이 이긴다. 스크립트의 출력에는 다른 오류 글이 섞여 있어 먼저 본다.
    private static let failures: [(pattern: String, reason: String)] = [
        ("blocked_config", "설정에 문제가 있어서 하지 못했어요"),
        ("script (exited|timed out|not found|execution failed|path)|interpreter (not found|path)", "스크립트가 제대로 끝나지 않았어요"),
        ("monitor_(url|script)", "지켜볼 주소를 읽지 못했어요"),
        (#"\b429\b|rate.?limit|usage limit|quota|insufficient credit|billing"#, "AI 사용량 한도에 걸려서 하지 못했어요"),
        (#"\b40[13]\b|unauthorized|authentication|api key|not logged in"#, "AI 서비스에 다시 로그인해야 해요"),
        ("model.{0,80}(not found|does not exist)", "고른 모델을 쓸 수 없어요"),
        ("timed? ?out|stalled", "답이 너무 오래 걸려서 중간에 끝났어요"),
        ("context (length|window)|too many tokens", "읽을 내용이 너무 길어서 하지 못했어요"),
        (#"connection|overloaded|\b5(00|02|03|29)\b"#, "AI 서비스에 연결하지 못했어요"),
        ("claim lost|ownership|interrupted", "실행기가 이어서 하지 못하고 중간에 끝났어요"),
    ]
}

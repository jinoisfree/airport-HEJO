import Foundation
import HejoCore
@testable import HejoApp

/// 푸시 검토 시험의 가짜 서버 값. 저장소 이름은 쓰지 않는다(논리 대상만).
enum PushFixtures {
    static let commit = String(repeating: "a", count: 40)
    static let checks = String(repeating: "b", count: 64)

    /// pushed는 서버가 원격에서 확인한 푸시 완료다. completed만 참이면 손으로 완료 처리한 작업이다.
    static func job(completed: Bool = false, pushed: Bool = false,
                    capabilities: [String] = ["status", "prepare_push", "archive"]) -> StudioDevJob {
        var fields: [String: Any] = [
            "job_id": "job_1", "request_id": "req-0", "revision": 3, "developer": "atlas", "beneficiary": "helper",
            "target": "tool", "title": "도구", "preview": "", "state": completed ? "completed" : "waiting", "busy": false,
            "completed": completed, "capabilities": capabilities, "model": NSNull(), "reasoning": NSNull(), "models": [String](),
            "usage": NSNull(), "session": NSNull(), "workflow": NSNull(), "archived": false, "updated_at": "2026-12-15T00:00:00Z"
        ]
        if pushed { fields["pushed"] = true }
        return decode(StudioDevJob.self, fields)
    }

    /// approval이 nil이면 승인 기록이 없는 막힌 검토다.
    static func push(approval: String? = "ap_1", title: String = "도구", target: String = "tool", commit: String = commit,
                     failed: String? = nil, conflicts: [String] = [], reasons: [[String: Any]] = [],
                     shownAt: Date = Date()) -> StudioDevPush {
        let record: [String: Any]? = approval.map { [
            "approval_id": $0, "kind": "push", "job_id": "job_1", "developer": "atlas", "flight": NSNull(),
            "topic_id": NSNull(), "title": title, "target": target, "remote": "origin", "branch": "main", "commit": commit,
            "base": NSNull(), "checks_sha256": checks, "shown_at": Int(shownAt.timeIntervalSince1970)
        ] }
        return decode(StudioDevPush.self, [
            "target": target, "remote": "origin", "branch": "main", "commit": commit, "base": NSNull(),
            "files": ["src/demo.py", "tests/fake/test_demo.py"], "summary": "커밋 1개, 파일 2개",
            "checks": ["policy", "conflicts", "paths", "changes"].map { ["name": $0, "passed": $0 != failed] as [String: Any] },
            "checks_sha256": checks, "conflicts": conflicts, "reasons": reasons, "approval": record ?? NSNull(),
            "expires_at": record == nil ? NSNull() : ISO8601DateFormatter().string(from: shownAt + 24 * 60 * 60)
        ])
    }

    static func review(_ push: StudioDevPush, enrollment: StudioEnrollment = .ready) -> StudioPushReview {
        StudioPushReview(job: job(), push: push, enrollment: enrollment, serverID: "fixture")
    }

    /// 계약 예시의 막힌 검토(원격이 앞섬, 등록된 기기 없음).
    static func blockedExample() throws -> StudioDevPrepared {
        let response = try ConsentFixtures.example("studio-jobs-post-prepare-push-blocked").response
        return decode(StudioDevPrepared.self, response)
    }

    /// 계약 예시의 막힌 이유 가운데 하나.
    static func reason(_ code: String) throws -> StudioDevPushReason {
        try blockedExample().push.reasons.first { $0.code == code }!
    }

    static func object(_ reason: StudioDevPushReason) -> [String: Any] {
        ["code": reason.code, "title": reason.title, "action": reason.action, "say": reason.say ?? NSNull()]
    }

    static func result(_ state: String, job: StudioDevJob, commit: String?) -> StudioDevPushResult {
        // swiftlint:disable:next force_try
        let encoded = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(job))
        return decode(StudioDevPushResult.self, ["job": encoded, "push": ["state": state, "commit": commit ?? NSNull()] as [String: Any]])
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) -> T {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }
}

/// 서버 대역(계약 6절 **푸시 검토**·**푸시 승인**). 내용이 같고 24시간 안이면 같은 승인을 다시 주고, 승인 하나는 한 번만 실행한다.
actor FakePushServer {
    enum Lost: Error { case response }
    /// 승인 요청의 결말. refused는 승인을 쓰지 않은 거절, stale은 승인을 쓴 뒤의 거절이다. 셋 다 실행 0회다.
    enum Answer: Sendable { case pushed, unknown, lost, refused(any Error), stale([StudioDevPushReason]), dropped }
    /// 작업의 지금 상태: 원격에서 확인됨, 확인하는 중, 반영되지 않은 것이 확인됨, 다른 기기에서 손으로 완료 처리함.
    enum Outcome: Sendable { case pushed, checking, open, finished }

    private(set) var prepares = 0, statuses = 0, executions = 0
    /// 승인 요청으로 받은 번호.
    private(set) var confirms = [String]()
    private var consumed = Set<String>()
    private var made = 0
    private var shown: (id: String, at: Date)?

    var answer = Answer.pushed
    var outcome = Outcome.open
    var enrollment = StudioEnrollment.ready
    /// 원격·작업 사본이 막은 이유. 있으면 승인 기록이 없다.
    var blocking = [StudioDevPushReason]()
    /// 기기 등록의 이유. 승인 기록을 막지 않는다.
    var device = [StudioDevPushReason]()
    var failed: String?
    var prepareError: (any Error)?
    var statusError: (any Error)?
    /// 서버의 시계. 만료 시험은 모델과 같은 시계를 넣는다.
    var now = Date()

    func configure(_ change: @Sendable (isolated FakePushServer) -> Void) { change(self) }

    func prepare() throws -> StudioPushReview {
        prepares += 1
        if let prepareError { throw prepareError }
        let reasons = (blocking + device).map(PushFixtures.object)
        guard blocking.isEmpty else {
            shown = nil
            return PushFixtures.review(PushFixtures.push(approval: nil, failed: "conflicts", conflicts: blocking.map(\.code),
                                                         reasons: reasons), enrollment: enrollment)
        }
        if shown.map({ now >= $0.at + 24 * 60 * 60 }) ?? true {
            made += 1
            shown = ("ap_\(made)", now)
        }
        return PushFixtures.review(PushFixtures.push(approval: shown?.id, failed: failed, reasons: reasons, shownAt: shown?.at ?? now),
                                   enrollment: enrollment)
    }

    func confirm(_ review: StudioPushReview) throws -> StudioDevPushResult {
        let id = review.push.approval?.approvalID ?? ""
        confirms.append(id)
        switch answer {
        case .refused(let error): throw error
        case .dropped: throw HejoError.connectionFailed(.timeout)
        default: break
        }
        guard shown?.id == id, consumed.insert(id).inserted else { throw HejoError.conflict(.other, ServerMessage()) }
        shown = nil
        if case .stale(let reasons) = answer { throw PushConfirmError.invalidated(reasons) }
        executions += 1
        switch answer {
        case .lost: throw HejoError.connectionFailed(.timeout)
        case .unknown: return PushFixtures.result("unknown", job: PushFixtures.job(capabilities: ["status"]), commit: review.push.commit)
        default:
            outcome = .pushed
            return PushFixtures.result("pushed", job: job, commit: review.push.commit)
        }
    }

    func status() throws -> StudioDevJob {
        statuses += 1
        if let statusError { throw statusError }
        return job
    }

    private var job: StudioDevJob {
        switch outcome {
        case .pushed: PushFixtures.job(completed: true, pushed: true, capabilities: ["status", "reopen", "archive"])
        case .finished: PushFixtures.job(completed: true, capabilities: ["status", "reopen", "archive"])
        case .checking: PushFixtures.job(capabilities: ["status"])
        case .open: PushFixtures.job()
        }
    }
}

struct FakePushClient: PushReviewClient {
    let server: FakePushServer
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioPushReview { try await server.prepare() }
    func confirm(_ review: StudioPushReview) async throws -> StudioDevPushResult { try await server.confirm(review) }
    func status(jobID: String) async throws -> StudioDevJob { try await server.status() }
}

/// 항상 같은 검토를 주는 클라이언트(표시 시험용).
struct StaticPushClient: PushReviewClient {
    let review: StudioPushReview
    /// 검사에 걸리는 시간. 창은 이 답보다 먼저 뜬다.
    var delay = Duration.zero
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioPushReview {
        try await Task.sleep(for: delay)
        return review
    }
    func confirm(_ review: StudioPushReview) async throws -> StudioDevPushResult { throw PushConfirmError.notSent }
    func status(jobID: String) async throws -> StudioDevJob { review.job }
}

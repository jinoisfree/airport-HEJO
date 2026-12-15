import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 푸시 검토 시험의 가짜 서버 값. 저장소 이름은 쓰지 않는다(논리 대상만).
enum PushFixtures {
    static let commit = String(repeating: "a", count: 40)
    static let checks = String(repeating: "b", count: 64)

    static func job(revision: Int = 3, developer: String = "atlas", jobID: String = "job_1") -> StudioDevJob {
        let json = """
        {"job_id":"\(jobID)","request_id":"req-0","revision":\(revision),"developer":"\(developer)","beneficiary":"helper",
         "target":"tool","title":"도구","preview":"","state":"ready","busy":false,"completed":false,
         "capabilities":["prepare_push"],"model":null,"reasoning":null,"models":[],"usage":null,
         "session":null,"workflow":null,"conflict":null,"updated_at":"2026-12-15T00:00:00Z"}
        """
        return try! JSONDecoder().decode(StudioDevJob.self, from: Data(json.utf8))
    }

    static func push(approval: String = "ap_1", target: String = "tool", commit: String = commit,
                     base: String = "", remote: String = "origin", branch: String = "hejo/job-1",
                     checks: [(String, Bool)] = [("unit", true)], conflicts: [String] = [],
                     expiresAt: Date = Date().addingTimeInterval(30)) -> StudioDevPush {
        let formatter = ISO8601DateFormatter()
        let object: [String: Any] = [
            "approval_id": approval, "target": target, "remote": remote, "branch": branch,
            "commit": commit, "base": base, "files": ["src/demo.py", "tests/fake/test_demo.py"],
            "summary": "도구 한 개 추가", "checks": checks.map { ["name": $0.0, "passed": $0.1] },
            "checks_sha256": Self.checks, "conflicts": conflicts, "expires_at": formatter.string(from: expiresAt)
        ]
        let data = try! JSONSerialization.data(withJSONObject: object)
        return try! JSONDecoder().decode(StudioDevPush.self, from: data)
    }

    static func prepared(_ push: StudioDevPush, job: StudioDevJob = job()) -> StudioDevPrepared {
        decode(StudioDevPrepared.self, job: job, push: try! JSONEncoder().encode(push))
    }

    static func result(_ state: String, job: StudioDevJob = job(), commit: String? = commit) -> StudioDevPushResult {
        let push = try! JSONSerialization.data(withJSONObject: ["state": state, "commit": commit as Any? ?? NSNull()])
        return decode(StudioDevPushResult.self, job: job, push: push)
    }

    private static func decode<T: Decodable>(_ type: T.Type, job: StudioDevJob, push: Data) -> T {
        let jobData = try! JSONEncoder().encode(job)
        let text = #"{"job":"# + String(decoding: jobData, as: UTF8.self) + #","push":"# + String(decoding: push, as: UTF8.self) + "}"
        return try! JSONDecoder().decode(type, from: Data(text.utf8))
    }
}

/// 서버 대역. 한 승인 ID는 처음 한 번만 실행하고 그 뒤는 409로 거절한다.
actor FakePushServer {
    enum Lost: Error { case response }
    struct Call: Sendable { let approval: String; let requestID: String }

    private(set) var prepares = 0
    private(set) var confirms = [Call]()
    private(set) var executions = 0
    private(set) var rechecks = 0
    private var consumed = Set<String>()
    private var pushes = [StudioDevPush]()
    var loseResponse = false
    var recheckState = "pushed"
    var changedTarget = false
    var failingCheck = false
    var conflicts = [String]()
    var expiresIn: TimeInterval = 30
    /// 만료 시각의 기준 시계. nil이면 실제 시각. 만료 시험은 모델과 같은 시계를 넣어 실제 경과 시간과 무관하게 한다.
    var now: Date?
    /// 두 창이 같은 대기 승인을 받는 경우를 흉내 낸다.
    var sameApproval = false

    func configure(loseResponse: Bool? = nil, recheckState: String? = nil, changedTarget: Bool? = nil,
                   failingCheck: Bool? = nil, conflicts: [String]? = nil, expiresIn: TimeInterval? = nil,
                   now: Date? = nil, sameApproval: Bool? = nil) {
        if let now { self.now = now }
        if let sameApproval { self.sameApproval = sameApproval }
        if let loseResponse { self.loseResponse = loseResponse }
        if let recheckState { self.recheckState = recheckState }
        if let changedTarget { self.changedTarget = changedTarget }
        if let failingCheck { self.failingCheck = failingCheck }
        if let conflicts { self.conflicts = conflicts }
        if let expiresIn { self.expiresIn = expiresIn }
    }

    func prepare(job: StudioDevJob) -> StudioDevPrepared {
        prepares += 1
        if sameApproval, let first = pushes.first { return PushFixtures.prepared(first, job: job) }
        let push = PushFixtures.push(approval: "ap_\(prepares)", checks: [("unit", !failingCheck)], conflicts: conflicts,
                                     expiresAt: (now ?? Date()).addingTimeInterval(expiresIn))
        pushes.append(push)
        return PushFixtures.prepared(push, job: job)
    }

    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) throws -> StudioDevPushResult {
        confirms.append(Call(approval: push.approvalID, requestID: requestID))
        guard !changedTarget, pushes.contains(push), consumed.insert(push.approvalID).inserted else {
            throw HejoError.conflict(.other, ServerMessage())
        }
        executions += 1
        if loseResponse { throw HejoError.connectionFailed(.timeout) }
        return PushFixtures.result("pushed", job: job, commit: push.commit)
    }

    func recheck(job: StudioDevJob) -> StudioDevPushResult {
        rechecks += 1
        return PushFixtures.result(recheckState, job: job)
    }
}

struct FakePushClient: PushReviewClient {
    let server: FakePushServer
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioDevPrepared { await server.prepare(job: job) }
    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) async throws -> StudioDevPushResult {
        try await server.confirm(requestID: requestID, job: job, push: push)
    }
    func recheck(job: StudioDevJob) async throws -> StudioDevPushResult { await server.recheck(job: job) }
}

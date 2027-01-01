import HejoCore

/// 작업별로 이미 채택한 응답의 순서만 기억한다. 본문과 카드는 보관하지 않는다.
struct StudioJobResponseOrder {
    private var sequence: UInt64 = 0
    private struct Accepted {
        var revision: Int?
        var issuedThrough: UInt64 = 0
        var latestRequest: UInt64 = 0
        var ignoredThrough: UInt64 = 0
    }
    private var accepted: [String: Accepted] = [:]

    mutating func issue() -> UInt64 {
        sequence += 1
        return sequence
    }

    /// 작업이나 탭을 다시 고르면 이전 선택에서 발행한 목록·상태 응답은 개정과 무관하게 버린다.
    mutating func beginSelection(_ id: String) {
        accepted[id] = Accepted(ignoredThrough: sequence)
    }

    func superseded(_ id: String, request: UInt64) -> Bool {
        guard let previous = accepted[id] else { return false }
        return request <= previous.ignoredThrough || request < previous.latestRequest
    }

    mutating func accept(_ job: StudioDevJob, request: UInt64) -> Bool {
        let revision = job.reportedRevision
        var previous = accepted[job.jobID] ?? Accepted()
        guard request > previous.ignoredThrough else { return false }
        // 채택 시점까지 발행된 요청만 겹친다. 그 뒤의 조회는 백업 복원으로 개정이 작아져도 받는다.
        if request <= previous.issuedThrough {
            if let revision, let prior = previous.revision, revision != prior {
                guard revision > prior else { return false }
            } else if request < previous.latestRequest {
                return false
            }
        }
        previous.revision = revision
        previous.issuedThrough = sequence
        // 먼저 보낸 요청에서 높은 개정을 받아도 뒤에 보낸 요청의 순번은 보존한다.
        previous.latestRequest = max(previous.latestRequest, request)
        accepted[job.jobID] = previous
        return true
    }

    mutating func recordFailure(_ id: String, request: UInt64) {
        guard !superseded(id, request: request) else { return }
        // 실패는 앞선 응답을 막되, 직전 성공의 개정과 그때 겹쳤던 요청 범위는 바꾸지 않는다.
        accepted[id, default: Accepted()].ignoredThrough = request
    }

    mutating func discard(_ id: String) { accepted[id] = nil }
}

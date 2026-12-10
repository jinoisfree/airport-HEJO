import Foundation

/// 허락·질문 대기 목록과 '내 답 필요 N' 집계. `GET /pending`으로 채우고 이벤트로 이어 간다.
public struct PendingBoard: Sendable, Equatable {
    /// 오래된 것부터.
    public private(set) var items: [Pending]
    /// 서버가 `PENDING_MAX_ITEMS`로 잘랐는가.
    public private(set) var truncated: Bool

    public init(items: [Pending] = [], truncated: Bool = false) {
        self.items = items
        self.truncated = truncated
    }

    public init(list: PendingList) {
        self.init(items: list.items, truncated: list.truncated)
    }

    /// 대기 항목 수(허락 + 질문).
    public var count: Int { items.count }

    public var approvalCount: Int { items.filter { $0.kind == .approval }.count }
    public var questionCount: Int { items.filter { $0.kind == .question }.count }

    /// 답이 필요한 주제 id들. 대기 목록의 순서(오래된 것부터)로 처음 나온 순서다.
    /// '내 답 필요 N'의 N은 `topicIDsNeedingAnswer.count`이고, 누르면 이 순서대로 이동한다.
    public var topicIDsNeedingAnswer: [String] {
        var seen = Set<String>()
        return items.compactMap { seen.insert($0.topicID).inserted ? $0.topicID : nil }
    }

    /// '내 답 필요 N'.
    public var needsAnswerCount: Int { topicIDsNeedingAnswer.count }

    public func items(forTopic topicID: String) -> [Pending] {
        items.filter { $0.topicID == topicID }
    }

    /// 대기 이벤트를 반영한다. `approval.requested`·`question.requested`는 추가(같은 id는 무시),
    /// `approval.resolved`·`question.resolved`는 제거한다.
    public mutating func apply(_ event: HejoEvent) {
        switch event {
        case .approvalRequested(let data): add(.approval(data.pending))
        case .questionRequested(let data): add(.question(data.pending))
        case .approvalResolved(let data): items.removeAll { $0.id == data.pendingID }
        case .questionResolved(let data): items.removeAll { $0.id == data.pendingID }
        default: break
        }
    }

    /// 응답이 성공한 항목을 뺀다(이벤트보다 응답이 먼저 올 때). 응답 실패 때는 부르지 않는다.
    public mutating func remove(pendingID: String) {
        items.removeAll { $0.id == pendingID }
    }

    private mutating func add(_ pending: Pending) {
        guard !items.contains(where: { $0.id == pending.id }) else { return }
        items.append(pending)
    }
}

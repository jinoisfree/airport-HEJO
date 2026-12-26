import Foundation

/// 허락·질문 대기 목록, 카드 대기 주제 목록(고객 카드·개발 결정)과 '내 답 필요 N' 집계. `GET /pending`으로 채우고 이벤트로 이어 간다.
/// '내 답 필요'의 주제 목록은 이 타입 한 곳에서만 만든다(계약 6절 `GET /pending`, 8절 파생 규칙).
public struct PendingBoard: Sendable, Equatable {
    /// 오래된 것부터.
    public private(set) var items: [Pending]
    /// 서버가 `PENDING_MAX_ITEMS`로 잘랐는가.
    public private(set) var truncated: Bool
    /// 카드 대기 주제(답을 기다리는 고객 카드, 개발 결정 대기, 설정 확인 카드). 항상 (`createdAt`, `topicID`) 오름차순이고 주제마다 하나다.
    public private(set) var cardTopics: [CardTopic]

    public init(items: [Pending] = [], truncated: Bool = false, cardTopics: [CardTopic] = []) {
        self.items = items
        self.truncated = truncated
        self.cardTopics = []
        for card in cardTopics { insertCardTopic(card) }
    }

    public init(list: PendingList) {
        self.init(items: list.items, truncated: list.truncated, cardTopics: list.cardTopics)
    }

    /// 대기 항목 수(허락 + 질문).
    public var count: Int { items.count }

    public var approvalCount: Int { items.filter { $0.kind == .approval }.count }
    public var questionCount: Int { items.filter { $0.kind == .question }.count }

    /// 답이 필요한 주제 id들. 대기 목록의 순서(오래된 것부터)로 처음 나온 답할 주제들(`Pending.answerTopicID`) 다음에
    /// 카드 대기 주제들(`cardTopics` 순서, 이미 나온 주제는 건너뜀)이다.
    /// '내 답 필요 N'의 N은 `topicIDsNeedingAnswer.count`이고, 누르면 이 순서대로 이동한다.
    public var topicIDsNeedingAnswer: [String] {
        var seen = Set<String>()
        return (items.map(\.answerTopicID) + cardTopics.map(\.topicID)).filter { seen.insert($0).inserted }
    }

    /// '내 답 필요 N'.
    public var needsAnswerCount: Int { topicIDsNeedingAnswer.count }

    /// 그 주제에서 보일 대기 항목: 그 주제의 것과, 헤드가 그 주제에서 넘긴 글에서 생긴 것(`origin.topicID`, V7.7).
    public func items(forTopic topicID: String) -> [Pending] {
        items.filter { $0.topicID == topicID || $0.origin?.topicID == topicID }
    }

    /// 그 주제의 프로젝트 id(대기가 생긴 주제, 대기의 원래 주제, 카드 대기 주제 순서로 찾는다). 목록에 없으면 `nil`.
    public func projectID(forTopic topicID: String) -> String? {
        items.first { $0.topicID == topicID }?.projectID
            ?? items.first { $0.answerTopicID == topicID }?.answerProjectID
            ?? cardTopics.first { $0.topicID == topicID }?.projectID
    }

    /// 이벤트를 반영한다. `approval.requested`·`question.requested`는 추가(같은 id는 그 자리에서 교체),
    /// `approval.resolved`·`question.resolved`는 제거한다. `topic.updated`는 카드 대기 목록을 이어 간다:
    /// 보관되지 않은 주제가 "`HOLDING`이고 `pending_count == 0`"이거나 "`dev_link.attention`이 있음"(개발 결정 대기)이거나 `setting_waiting`(설정 확인 카드)이면
    /// 순서 자리에 넣고(이미 있으면 그대로), 그 밖이면(보관된 주제 포함) 뺀다.
    public mutating func apply(_ event: HejoEvent) {
        switch event {
        case .approvalRequested(let data): add(.approval(data.pending))
        case .questionRequested(let data): add(.question(data.pending))
        case .approvalResolved(let data): items.removeAll { $0.id == data.pendingID }
        case .questionResolved(let data): items.removeAll { $0.id == data.pendingID }
        case .topicUpdated(let data):
            let topic = data.topic
            let cardWaits = topic.status == .holding && topic.pendingCount == 0
            if !topic.archived && (cardWaits || topic.devLink?.attention != nil || topic.settingWaiting) {
                insertCardTopic(CardTopic(projectID: topic.projectID, topicID: topic.id, createdAt: topic.createdAt))
            } else {
                cardTopics.removeAll { $0.topicID == topic.id }
            }
        default: break
        }
    }

    /// 응답이 성공한 항목을 뺀다(이벤트보다 응답이 먼저 올 때). 응답 실패 때는 부르지 않는다.
    public mutating func remove(pendingID: String) {
        items.removeAll { $0.id == pendingID }
    }

    /// (`createdAt`, `topicID`) 순서 자리에 넣는다. 같은 주제가 이미 있으면 그대로 둔다.
    private mutating func insertCardTopic(_ card: CardTopic) {
        guard !cardTopics.contains(where: { $0.topicID == card.topicID }) else { return }
        let index = cardTopics.firstIndex { ($0.createdAt, $0.topicID) > (card.createdAt, card.topicID) } ?? cardTopics.endIndex
        cardTopics.insert(card, at: index)
    }

    private mutating func add(_ pending: Pending) {
        if let index = items.firstIndex(where: { $0.id == pending.id }) {
            items[index] = pending
        } else {
            items.append(pending)
        }
    }
}

import HejoCore

/// 인스타 고객 메시지를 받은 순서와 읽음 상태를 메모리에만 보관한다.
struct InstagramActivity {
    private struct Entry {
        let seq: Int
        let order: Int
        /// 도착 때 받은 `topic.projectID`의 사본(프로젝트 박스의 안 읽음 표시용).
        let projectID: String
        var unread: Bool
    }

    private var entries: [String: Entry] = [:]
    private var order = 0

    static func isCandidate(_ message: Message) -> Bool {
        message.authorKind == .agent && message.state == .completed && message.deliveryID == nil
    }

    mutating func observe(topic: Topic, message: Message, arrival: Int? = nil) -> Bool {
        guard topic.isCustomer, topic.origin?.source == CustomerSource.instagram,
              message.topicID == topic.id, Self.isCandidate(message),
              message.seq > (entries[topic.id]?.seq ?? 0) else { return false }

        // seq는 주제 안에서만 비교할 수 있어 주제 간 정렬에는 수신 순서를 쓴다.
        let received = arrival ?? (order + 1)
        order = max(order, received)
        entries[topic.id] = Entry(seq: message.seq, order: received, projectID: topic.projectID, unread: true)
        return true
    }

    mutating func markRead(topicID: String) {
        entries[topicID]?.unread = false
    }

    mutating func remove(topicID: String) {
        entries[topicID] = nil
    }

    func isUnread(topicID: String) -> Bool {
        entries[topicID]?.unread == true
    }

    /// 그 프로젝트의 인스타 주제 중 안 읽은 메시지가 하나라도 있는가.
    func hasUnread(projectID: String) -> Bool {
        entries.values.contains { $0.unread && $0.projectID == projectID }
    }

    func ordered(_ topics: [Topic]) -> [Topic] {
        topics.sorted { (entries[$0.id]?.order ?? .min) > (entries[$1.id]?.order ?? .min) }
    }
}

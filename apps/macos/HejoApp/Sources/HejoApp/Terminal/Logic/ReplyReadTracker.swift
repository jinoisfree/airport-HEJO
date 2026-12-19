import HejoCore

/// 세션 동안 주제별로 받은 답과 화면에 표시한 답의 마지막 순번만 기억한다.
struct ReplyReadTracker: Equatable {
    private var latestReply: [String: Int] = [:]
    private var readThrough: [String: Int] = [:]

    mutating func observe(_ message: Message) {
        guard message.authorKind == .agent, message.state == .completed,
              message.deliveryID != nil, !SilentReply.isSilent(message) else { return }
        latestReply[message.topicID] = max(latestReply[message.topicID] ?? 0, message.seq)
    }

    mutating func markRead(topicID: String, through seq: Int) {
        // 페이지가 완료 이벤트보다 먼저 표시되어도 재수신으로 읽음이 되돌아가지 않는다.
        readThrough[topicID] = max(readThrough[topicID] ?? 0, seq)
    }

    func hasUnreadReply(_ topicID: String) -> Bool {
        (latestReply[topicID] ?? 0) > (readThrough[topicID] ?? 0)
    }

    mutating func remove(topicID: String) {
        latestReply[topicID] = nil
        readThrough[topicID] = nil
    }
}

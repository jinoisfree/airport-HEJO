// 내 글별 전달 상태를 모아 '읽음'을 판정하는 장부. **메모리에만** 둔다: 디스크·UserDefaults·로그에 쓰지 않는다.
// 입력창 위 전달 줄(`TopicDraft.deliveries`)은 마지막 전송 결과로 교체되고 끝난 전달이 빠지므로 글별 판정에 쓸 수 없다.
import HejoCore

struct ReadReceiptLedger: Sendable, Equatable {
    private struct Entry: Sendable, Equatable {
        var topicID: String
        var deliveries: [String: DeliveryState]
        /// 전달 중 하나라도 답하는 중·끝남이 된 적이 있다. 한 번 켜지면 꺼지지 않는다.
        var read: Bool
    }

    /// 글 id → 그 글의 전달들.
    private var entries: [String: Entry] = [:]
    /// 전달 id → 글 id(`advance`가 글을 찾는 데 쓴다).
    private var owners: [String: String] = [:]

    /// 이번 실행에서 그 글의 전달을 본 적이 없으면 `nil`(지난 글), 직원이 처리를 시작한 적이 있으면 `true`.
    func isRead(messageID: String) -> Bool? { entries[messageID]?.read }

    /// 내 글이 새로 생겼다(전송 응답, 사용자 글의 `message.created`). 전달이 비어 있어도 그 글의 기록을 만든다.
    mutating func record(messageID: String, topicID: String, deliveries: [Delivery]) {
        var entry = entries[messageID] ?? Entry(topicID: topicID, deliveries: [:], read: false)
        for delivery in deliveries where delivery.messageID == messageID { apply(delivery, to: &entry) }
        entries[messageID] = entry
    }

    /// 다시 시도 응답: 이미 기록이 있는 글에만 새 전달을 더한다. 기록이 없는 지난 글은 그대로 `nil`이다.
    mutating func recordRetry(_ deliveries: [Delivery]) {
        for delivery in deliveries {
            guard var entry = entries[delivery.messageID] else { continue }
            apply(delivery, to: &entry)
            entries[delivery.messageID] = entry
        }
    }

    /// 전달 이벤트. 기록이 없는 글은 답하는 중·끝남일 때만 기록을 만들고, 대기·실패는 버린다.
    mutating func update(_ delivery: Delivery, topicID: String) {
        if var entry = entries[delivery.messageID] {
            apply(delivery, to: &entry)
            entries[delivery.messageID] = entry
        } else if Self.marksRead(delivery.state) {
            var entry = Entry(topicID: topicID, deliveries: [:], read: false)
            apply(delivery, to: &entry)
            entries[delivery.messageID] = entry
        }
    }

    /// 직원의 답이 시작됐다: 아는 전달이면 그 상태로 올린다.
    mutating func advance(deliveryID: String, to state: DeliveryState) {
        guard let messageID = owners[deliveryID], var entry = entries[messageID] else { return }
        set(deliveryID, state, in: &entry)
        entries[messageID] = entry
    }

    mutating func forget(topicID: String) {
        for (messageID, entry) in entries where entry.topicID == topicID {
            for deliveryID in entry.deliveries.keys { owners[deliveryID] = nil }
            entries[messageID] = nil
        }
    }

    mutating func reset() {
        entries.removeAll()
        owners.removeAll()
    }

    private mutating func apply(_ delivery: Delivery, to entry: inout Entry) {
        owners[delivery.id] = delivery.messageID
        set(delivery.id, delivery.state, in: &entry)
    }

    /// 전달 상태는 뒤로 가지 않는다(늦게 온 `queued` 응답이 `running`·`done`을 되돌리지 않는다).
    private func set(_ deliveryID: String, _ state: DeliveryState, in entry: inout Entry) {
        if let old = entry.deliveries[deliveryID], Self.rank(state) < Self.rank(old) { return }
        entry.deliveries[deliveryID] = state
        if Self.marksRead(state) { entry.read = true }
    }

    private static func marksRead(_ state: DeliveryState) -> Bool { state == .running || state == .done }

    private static func rank(_ state: DeliveryState) -> Int {
        switch state {
        case .queued: 0
        case .running: 1
        case .done, .failed: 2
        }
    }
}

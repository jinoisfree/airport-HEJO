import HejoCore

/// 헤드가 맡긴 일마다 직원이 지금 하는 단계를 기억한다. 메모리에만 있다.
struct DelegationActivityLedger: Equatable {
    private struct Watched: Equatable {
        /// 활동만 담는 빈 답. `ActivityMerge`를 그대로 써서 채팅과 같은 순서와 최대 개수를 지킨다.
        var reply: Message
        /// 읽어야 할 항목으로 이미 돌려주었는가.
        var requested = false

        var ended: Bool { reply.state != .streaming }

        init(_ entry: WaitingOn) {
            reply = Message(
                id: "", topicID: entry.topicID, seq: 0, authorKind: .agent, authorProfile: entry.profile,
                deliveryID: entry.deliveryID, text: "", state: .streaming, createdAt: "")
        }

        mutating func merge(_ activity: Activity) {
            // 늦게 온 옛 값이 끝난 활동을 진행 중으로 되돌리지 않게 한다.
            if activity.state == .running, reply.activities.contains(where: { $0.id == activity.id && $0.state != .running }) { return }
            ActivityMerge.merging(activity, into: &reply)
        }
    }

    private var watched: [String: Watched] = [:]

    /// 지켜볼 전달을 이 목록으로 맞추고, 최근 메시지를 새로 읽어야 할 항목을 돌려준다.
    /// 단계는 작업 중일 때만 말하므로 작업 중인 항목만, 전달마다 한 번 돌려준다.
    mutating func watch(_ entries: [WaitingOn]) -> [WaitingOn] {
        var next: [String: Watched] = [:]
        var unread: [WaitingOn] = []
        for entry in entries {
            guard let deliveryID = entry.deliveryID else { continue }
            var item = next[deliveryID] ?? watched[deliveryID] ?? Watched(entry)
            if entry.state == .working, !item.requested {
                item.requested = true
                unread.append(entry)
            }
            next[deliveryID] = item
        }
        watched = next
        return unread
    }

    /// 맡은 주제에서 읽은 답의 활동을 넣는다. 지켜보는 전달의 답이 아니면 무시한다.
    mutating func seed(_ message: Message) {
        guard !message.replyPart, let deliveryID = message.deliveryID, var item = watched[deliveryID], !item.ended else { return }
        let received = item.reply.activities
        // 끝난 답에는 진행 중인 단계가 없다.
        item.reply.state = message.state
        item.reply.activities = item.ended ? [] : message.activities
        item.reply.activitiesTruncated = message.activitiesTruncated
        if !item.ended {
            // 읽는 동안 먼저 온 활동은 읽은 것보다 새것이라 뒤에 잇는다. 서버가 버린 오래된 활동은 되살리지 않는다.
            let last = message.activities.last?.startedAt ?? ""
            for activity in received {
                let read = message.activities.contains { $0.id == activity.id }
                if read || !message.activitiesTruncated || activity.startedAt >= last { item.merge(activity) }
            }
        }
        watched[deliveryID] = item
    }

    mutating func apply(_ data: MessageActivityData) {
        guard var item = watched[data.deliveryID], !item.ended else { return }
        item.merge(data.activity)
        watched[data.deliveryID] = item
    }

    /// 그 전달에서 진행 중인 가장 최근 단계(생각 제외).
    func activity(deliveryID: String?) -> Activity? {
        guard let deliveryID else { return nil }
        return watched[deliveryID]?.reply.activities.last { $0.state == .running && $0.kind != .thinking }
    }

    mutating func reset() { self = Self() }
}

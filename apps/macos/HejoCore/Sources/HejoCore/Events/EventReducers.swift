import Foundation

// 이벤트를 목록 상태에 반영하는 작은 규칙들. 화면(D)이 이벤트를 받을 때마다 부른다.
// 아직 불러오지 않은 쪽(`hasMore`)에는 끼워 넣지 않는다: 스크롤해서 가면 서버에서 받는다.

extension PageLoader where Item == Message {
    /// 메시지 이벤트를 이 주제(`topicID`)의 메시지 목록에 반영한다.
    /// - `message.created`: 옮겨진 답(`moved`)을 먼저 옮기고 `seq` 자리에 추가(이미 있으면 내용은 그대로 둔다).
    /// - `message.delta`: 그 메시지 본문에 조각을 이어 붙인다.
    /// - `message.activity`: 그 메시지의 활동에 id로 합친다(`ActivityMerge`, 최대 50개). 목록에 없는 메시지면 무시한다.
    /// - `message.completed`: 전체 본문·상태로 바꾸고, 목록에 없으면 `seq` 자리에 추가한다.
    ///
    /// 같은 메시지의 `seq`는 커질 때만 반영한다(계약 6절).
    public func apply(_ event: HejoEvent, topicID: String) {
        switch event {
        case .messageCreated(let data) where data.topicID == topicID:
            var message = data.message
            if var known = held(id: message.id) {
                // 늦거나 다시 온 시작 이벤트가 이미 받은 본문을 지우지 않게 번호만 넘긴다.
                known.seq = message.seq
                message = known
            }
            place(message, moved: data.moved ?? [])
        case .messageDelta(let data) where data.topicID == topicID:
            modify(id: data.messageID) { $0.text += data.text }
        case .messageActivity(let data) where data.topicID == topicID:
            modify(id: data.messageID) { message in
                if let part = data.prelude, message.state == .streaming, message.authorKind == .agent,
                   message.deliveryID == data.deliveryID, part.index == (message.preludes?.count ?? 0) {
                    message.preludes = (message.preludes ?? []) + [part]
                }
                ActivityMerge.merging(data.activity, into: &message)
            }
        case .messageCompleted(let data) where data.topicID == topicID:
            var completed = data.message
            // 평가를 싣지 않는 완료 이벤트의 재전송으로 기존 선택·취소를 잃지 않는다.
            if !completed.ratingProvided,
               let previous = held(id: completed.id), previous.ratingProvided {
                completed.rating = previous.rating
            }
            place(completed, moved: [])
        default:
            break
        }
    }
}

extension PageLoader where Item == Topic {
    /// `topic.updated`를 이 프로젝트(`projectID`)의 주제 목록에 반영한다.
    /// 보관되었거나 이 목록의 필터에 맞지 않게 된 주제는 목록에서 빼고, 새 주제는 맨 위에 넣고, 있는 주제는 그 자리에서 바꾼다.
    /// `counts`(ALL/ACTIVE/DONE)도 맞춘다. 필터와 개수는 맡긴 일까지 본다(`TopicFilter.includes(_: Topic)`, 서버와 같은 규칙).
    ///
    /// 이벤트는 이미 받은 응답에 반영된 변경을 다시 알릴 수 있다(늦은 이벤트, 재생). 그래서 이벤트가 말하는 이전 상태보다 목록에 있던 줄을
    /// 믿고, 다 읽은 목록이면 줄을 세고, 모르는 줄이라 확정할 수 없으면 서버의 개수를 다시 읽는다. 어느 경우에도 `all = active + done`이다.
    public func apply(_ event: HejoEvent, projectID: String, filter: TopicFilter = .all, includeArchived: Bool = false) {
        guard case .topicUpdated(let data) = event, data.topic.projectID == projectID else { return }
        // 요청 중이면 그 응답이 이 변경보다 먼저 만들어졌을 수 있다. 응답을 반영한 뒤 다시 적용한다.
        afterRequest { $0.reflect(data, filter: filter, includeArchived: includeArchived, again: true) }
        reflect(data, filter: filter, includeArchived: includeArchived, again: false)
    }

    private func reflect(_ data: TopicUpdatedData, filter: TopicFilter, includeArchived: Bool, again: Bool) {
        let topic = data.topic
        let belongs = (includeArchived || !topic.archived) && filter.includes(topic)
        let listed = state.items.first { $0.id == topic.id }
        let isComplete = state.hasLoadedInitialPage && state.phase == .idle && !state.hasMoreAbove && !state.hasMoreBelow
        if belongs {
            // 다시 적용할 때 받은 쪽에 없는 옛 주제는 아직 안 읽은 쪽의 것이다.
            let isBelow = again && listed == nil && data.reason != .created && state.hasMoreBelow
            if !isBelow { insertAtStart(topic) }
        } else {
            remove(id: topic.id)
        }
        if isComplete, filter == .all, !includeArchived {
            let rows = state.items, active = rows.count { TopicFilter.active.includes($0) }
            updateCounts { $0 = TopicCounts(all: rows.count, active: active, done: rows.count - active) }
            return
        }
        // 개수는 보관되지 않은 주제만 센다. 이벤트 앞뒤로 세어지는 칸이고, 세지 않으면 `nil`이다.
        typealias Bucket = WritableKeyPath<TopicCounts, Int> & Sendable
        func bucket(_ topic: Topic) -> Bucket? {
            topic.archived ? nil : TopicFilter.active.includes(topic) ? \.active : \.done
        }
        let after = bucket(topic)
        let before: Bucket?
        if let listed {
            before = bucket(listed)
        } else if again {
            before = after  // 모르는 줄은 응답의 개수에 들어 있는지 알 수 없다. 옮기지 않고 서버에 묻는다
        } else {
            switch data.reason {
            case .created, .unarchived:
                before = nil
            case .status where topic.archived, .responder where topic.archived, .renamed where topic.archived:
                before = nil
            case .archived, .status, .responder, .renamed:
                if isComplete, filter != .all {
                    before = filter == .done ? \.active : \.done  // 다 불러온 필터 목록에 없던 주제는 방금까지 반대 칸이었다
                } else {
                    var earlier = topic
                    earlier.archived = false
                    earlier.status = data.previousStatus ?? topic.status
                    before = bucket(earlier)
                }
            }
        }
        if before != after {
            updateCounts { counts in
                if let before {
                    // 뺄 것이 없으면 이 변경은 받은 개수에 이미 들어 있다.
                    guard counts[keyPath: before] > 0 else { return }
                    counts[keyPath: before] -= 1
                }
                if let after { counts[keyPath: after] += 1 }
                counts.all = counts.active + counts.done
            }
        }
        if before != after || listed == nil { syncCountsSoon() }
    }
}

extension PageLoader where Item == Project {
    /// `agent.status`를 프로젝트 목록의 직원 상태에 반영한다.
    /// 프로젝트 요약 상태(`status`)에는 이벤트가 없다(계약 8절). 주제가 전부 로드되지 않았을 수 있으므로
    /// `topic.updated` 뒤에는 `PluginClient.project(id:)`로 다시 읽어 `replace(_:)`하는 것을 권한다.
    public func apply(_ event: HejoEvent) {
        guard case .agentStatus(let data) = event else { return }
        modify(id: data.projectID) { project in
            if let index = project.members.firstIndex(where: { $0.profile == data.profile }) {
                project.members[index].status = data.status
            }
        }
    }
}

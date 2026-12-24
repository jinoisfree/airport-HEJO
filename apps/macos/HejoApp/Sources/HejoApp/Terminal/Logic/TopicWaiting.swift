import HejoCore

/// 주제와 대기 항목을 비행기 입력, 상태 단어, 맡은 직원으로 옮긴다.
enum TopicWaiting {
    static func input(for topic: Topic, hasPending: Bool, answerSeq: Int, endedWithAnswer: Bool = true) -> WaitingInput {
        guard !topic.archived else { return WaitingInput(answerSeq: answerSeq, endedWithAnswer: endedWithAnswer) }
        let phase = topic.isDelegating
            ? delegatedPhase(of: topic, hasPending: hasPending) : directPhase(of: topic, hasPending: hasPending)
        let landed = topic.devLink?.status == .departed
        let kind: WaitingInput.Kind
        let key: String
        if let first = topic.waitingOn.first {
            (kind, key) = (.delegation, first.delegationID)
        } else if let link = topic.devLink, !landed {
            (kind, key) = (.development, link.jobID)
        } else {
            // 할 일이 없을 때의 `.development`는 짝이 반영됐다는 뜻이다. 짝이 풀려 끝난 것과 가린다.
            kind = phase == .none && landed ? .development : .direct
            key = "\(topic.id)#\(topic.lastMessageAt ?? topic.createdAt)"
        }
        return WaitingInput(
            key: phase == .none ? "" : key, kind: kind, phase: phase,
            settled: kind == .development ? landed : topic.status == .departed, answerSeq: answerSeq, endedWithAnswer: endedWithAnswer)
    }

    /// 주제 줄의 상태 단어(계약 8절 **맡긴 일이 있는 주제의 상태 단어**).
    static func status(for topic: Topic, hasPending: Bool) -> TopicStatus {
        hasPending && topic.isDelegating ? .paging : topic.boardStatus
    }

    /// 맡은 직원의 프로필 이름(맡긴 순서, 중복 없음). 직접 하는 일은 빈 목록이다.
    static func profiles(for topic: Topic) -> [String] {
        guard topic.isDelegating else { return [] }
        var names = topic.waitingOn.map(\.profile)
        if let link = topic.devLink, link.status != .departed { names.append(link.lead) }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    // 두 장면 모두 상태 단어에서 정해 비행기 색과 글자판이 어긋나지 않게 한다.

    private static func delegatedPhase(of topic: Topic, hasPending: Bool) -> WaitingInput.Phase {
        switch status(for: topic, hasPending: hasPending) {
        case .holding, .paging: return .asking
        case .delayed: return .failed
        case .boarding, .departed:
            let reporting = !topic.waitingOn.isEmpty && topic.waitingOn.allSatisfy { $0.state == .reporting }
            return reporting ? .reporting : .working
        }
    }

    private static func directPhase(of topic: Topic, hasPending: Bool) -> WaitingInput.Phase {
        switch topic.boardStatus {
        case .holding, .paging:
            // 답한 직후에는 대기 항목이 주제 상태보다 먼저 사라진다. 그 사이 비행이 끊기지 않게 서버가 센 수도 본다.
            // 고객 카드 대기는 `pendingCount`에 들지 않는다.
            let asking = hasPending || topic.devLink?.attention != nil || topic.pendingCount > 0
            return asking ? .asking : .none
        case .boarding: return .working
        case .delayed: return .failed
        case .departed: return .none
        }
    }
}

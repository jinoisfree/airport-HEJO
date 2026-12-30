// 통화로 이미 들은 일을 이륙·완료 알림과 안 읽음에서 빼는 규칙은 여기 한 곳에만 둔다.
import HejoCore

enum VoiceQuietRules {
    /// 통화 중인 음성 주제의 완료·이륙만 뺀다. 허락·질문·실패, 소리로 읽지 않는 후속 답과 다른 주제의 일은 그대로 알린다.
    static func quiets(_ event: HejoEvent, inCall: Bool, topicID: String?) -> Bool {
        guard inCall, let topicID, event.voiceTopicID == topicID else { return false }
        switch event {
        case .messageCompleted(let data): return data.message.state != .failed && !data.message.followUp
        case .topicUpdated(let data): return data.topic.status == .departed
        default: return false
        }
    }
}

extension HejoEvent {
    /// 이벤트가 속한 주제. 주제가 없는 이벤트는 `nil`.
    var voiceTopicID: String? {
        switch self {
        case .messageCreated(let data): data.topicID
        case .messageDelta(let data): data.topicID
        case .messageActivity(let data): data.topicID
        case .messageCompleted(let data): data.topicID
        case .approvalRequested(let data): data.pending.topicID
        case .approvalResolved(let data): data.topicID
        case .questionRequested(let data): data.pending.topicID
        case .questionResolved(let data): data.topicID
        case .topicUpdated(let data): data.topic.id
        case .agentStatus(let data): data.topicID
        case .topicGroupsUpdated, .unknown: nil
        }
    }
}

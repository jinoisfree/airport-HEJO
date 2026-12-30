import Foundation

// 계약 11절 이벤트 11종의 타입 있는 `data`.

public struct MessageCreatedData: Sendable, Equatable, Codable {
    public var topicID: String
    public var message: Message
    /// 사용자 메시지면 방금 만든 전달들, 직원 답 메시지면 빈 배열.
    public var deliveries: [Delivery]
    /// 사용자 글이면 그 전송 요청이 보낸 값. 없거나 옛 서버면 `nil`.
    public var clientMessageID: String?
    /// 끼워 넣은 글 때문에 옮겨진 답들. 없거나 옛 서버면 `nil`.
    public var moved: [MessageMove]?

    public init(
        topicID: String, message: Message, deliveries: [Delivery], clientMessageID: String? = nil, moved: [MessageMove]? = nil
    ) {
        self.topicID = topicID
        self.message = message
        self.deliveries = deliveries
        self.clientMessageID = clientMessageID
        self.moved = moved
    }

    enum CodingKeys: String, CodingKey {
        case message, deliveries, moved
        case topicID = "topic_id"
        case clientMessageID = "client_message_id"
    }
}

public struct MessageDeltaData: Sendable, Equatable, Codable {
    public var topicID: String
    public var messageID: String
    public var deliveryID: String
    public var authorProfile: String
    /// 그 메시지에서 0부터 늘어나는 조각 번호.
    public var index: Int
    /// 이번 조각만.
    public var text: String

    public init(topicID: String, messageID: String, deliveryID: String, authorProfile: String, index: Int, text: String) {
        self.topicID = topicID
        self.messageID = messageID
        self.deliveryID = deliveryID
        self.authorProfile = authorProfile
        self.index = index
        self.text = text
    }

    enum CodingKeys: String, CodingKey {
        case index, text
        case topicID = "topic_id"
        case messageID = "message_id"
        case deliveryID = "delivery_id"
        case authorProfile = "author_profile"
    }
}

/// `message.activity`: 직원 답 안에서 활동이 시작·끝났다. 같은 `activity.id`는 같은 활동의 상태 갱신이다.
public struct MessageActivityData: Sendable, Equatable, Codable {
    public var topicID: String
    public var messageID: String
    public var deliveryID: String
    public var authorProfile: String
    public var activity: Activity
    public var prelude: MessagePrelude?

    public init(topicID: String, messageID: String, deliveryID: String, authorProfile: String, activity: Activity) {
        self.topicID = topicID
        self.messageID = messageID
        self.deliveryID = deliveryID
        self.authorProfile = authorProfile
        self.activity = activity
    }

    enum CodingKeys: String, CodingKey {
        case activity, prelude
        case topicID = "topic_id"
        case messageID = "message_id"
        case deliveryID = "delivery_id"
        case authorProfile = "author_profile"
    }
}

public struct ApprovalRequestedData: Sendable, Equatable, Codable {
    public var pending: ApprovalPending

    public init(pending: ApprovalPending) { self.pending = pending }
}

public struct ApprovalResolvedData: Sendable, Equatable, Codable {
    public var pendingID: String
    public var topicID: String
    public var profile: String
    public var deliveryID: String
    public var choice: ApprovalChoice
    public var resolvedBy: ResolvedBy
    public var resolvedAt: String

    public init(
        pendingID: String, topicID: String, profile: String, deliveryID: String,
        choice: ApprovalChoice, resolvedBy: ResolvedBy, resolvedAt: String
    ) {
        self.pendingID = pendingID
        self.topicID = topicID
        self.profile = profile
        self.deliveryID = deliveryID
        self.choice = choice
        self.resolvedBy = resolvedBy
        self.resolvedAt = resolvedAt
    }

    enum CodingKeys: String, CodingKey {
        case profile, choice
        case pendingID = "pending_id"
        case topicID = "topic_id"
        case deliveryID = "delivery_id"
        case resolvedBy = "resolved_by"
        case resolvedAt = "resolved_at"
    }
}

public struct QuestionRequestedData: Sendable, Equatable, Codable {
    public var pending: QuestionPending

    public init(pending: QuestionPending) { self.pending = pending }
}

public struct QuestionResolvedData: Sendable, Equatable, Codable {
    public var pendingID: String
    public var topicID: String
    public var profile: String
    public var deliveryID: String
    /// 시간 초과면 모든 값이 `nil`.
    public var answers: [String: String?]
    public var resolvedBy: ResolvedBy
    public var resolvedAt: String

    public init(
        pendingID: String, topicID: String, profile: String, deliveryID: String,
        answers: [String: String?], resolvedBy: ResolvedBy, resolvedAt: String
    ) {
        self.pendingID = pendingID
        self.topicID = topicID
        self.profile = profile
        self.deliveryID = deliveryID
        self.answers = answers
        self.resolvedBy = resolvedBy
        self.resolvedAt = resolvedAt
    }

    enum CodingKeys: String, CodingKey {
        case profile, answers
        case pendingID = "pending_id"
        case topicID = "topic_id"
        case deliveryID = "delivery_id"
        case resolvedBy = "resolved_by"
        case resolvedAt = "resolved_at"
    }
}

/// `message.completed`의 `context {used, limit}`.
public struct ContextUsage: Sendable, Equatable, Codable {
    public var used: Int?
    public var limit: Int?

    public init(used: Int? = nil, limit: Int? = nil) {
        self.used = used
        self.limit = limit
    }

    enum CodingKeys: String, CodingKey { case used, limit }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(used, forKey: .used)
        try c.encode(limit, forKey: .limit)
    }
}

public struct MessageCompletedData: Sendable, Equatable, Codable {
    public var topicID: String
    /// 전체 본문을 담는다(`state`: completed·failed·cancelled).
    public var message: Message
    public var delivery: Delivery
    public var context: ContextUsage?

    public init(topicID: String, message: Message, delivery: Delivery, context: ContextUsage? = nil) {
        self.topicID = topicID
        self.message = message
        self.delivery = delivery
        self.context = context
    }

    enum CodingKeys: String, CodingKey {
        case message, delivery, context
        case topicID = "topic_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(message, forKey: .message)
        try c.encode(delivery, forKey: .delivery)
        try c.encode(context, forKey: .context)
    }
}

public struct AgentStatusData: Sendable, Equatable, Codable {
    public var projectID: String
    public var profile: String
    public var status: MemberStatus
    public var previous: MemberStatus
    /// 원인이 된 주제.
    public var topicID: String?

    public init(projectID: String, profile: String, status: MemberStatus, previous: MemberStatus, topicID: String? = nil) {
        self.projectID = projectID
        self.profile = profile
        self.status = status
        self.previous = previous
        self.topicID = topicID
    }

    enum CodingKeys: String, CodingKey {
        case profile, status, previous
        case projectID = "project_id"
        case topicID = "topic_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(profile, forKey: .profile)
        try c.encode(status, forKey: .status)
        try c.encode(previous, forKey: .previous)
        try c.encode(topicID, forKey: .topicID)
    }
}

public struct TopicUpdatedData: Sendable, Equatable, Codable {
    /// 바뀐 뒤의 주제 전체.
    public var topic: Topic
    /// 만들 때는 `nil`.
    public var previousStatus: TopicStatus?
    public var reason: TopicUpdateReason
    /// `previous_status`가 DEPARTED가 아니고 새 상태가 DEPARTED일 때만 `true`(이륙).
    public var takeoff: Bool

    public init(topic: Topic, previousStatus: TopicStatus?, reason: TopicUpdateReason, takeoff: Bool) {
        self.topic = topic
        self.previousStatus = previousStatus
        self.reason = reason
        self.takeoff = takeoff
    }

    enum CodingKeys: String, CodingKey {
        case topic, reason, takeoff
        case previousStatus = "previous_status"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(topic, forKey: .topic)
        try c.encode(previousStatus, forKey: .previousStatus)
        try c.encode(reason, forKey: .reason)
        try c.encode(takeoff, forKey: .takeoff)
    }
}

/// 이벤트 11종. 모르는 이름은 `.unknown`(스트림을 끊지 않는다).
public enum HejoEvent: Sendable, Equatable {
    case messageCreated(MessageCreatedData)
    case messageDelta(MessageDeltaData)
    case approvalRequested(ApprovalRequestedData)
    case approvalResolved(ApprovalResolvedData)
    case questionRequested(QuestionRequestedData)
    case questionResolved(QuestionResolvedData)
    case messageCompleted(MessageCompletedData)
    case agentStatus(AgentStatusData)
    case topicUpdated(TopicUpdatedData)
    case messageActivity(MessageActivityData)
    case topicGroupsUpdated(TopicGroupsUpdatedData)
    case unknown(name: String)

    /// 계약 11.2절의 이벤트 이름.
    public var name: String {
        switch self {
        case .messageCreated: return "message.created"
        case .messageDelta: return "message.delta"
        case .approvalRequested: return "approval.requested"
        case .approvalResolved: return "approval.resolved"
        case .questionRequested: return "question.requested"
        case .questionResolved: return "question.resolved"
        case .messageCompleted: return "message.completed"
        case .agentStatus: return "agent.status"
        case .topicUpdated: return "topic.updated"
        case .messageActivity: return "message.activity"
        case .topicGroupsUpdated: return "topic_groups.updated"
        case .unknown(let name): return name
        }
    }

    /// 이름과 `data` JSON으로 타입 있는 이벤트를 만든다. `data`가 계약 모양이 아니면 `HejoError.decoding`.
    public static func decode(name: String, data: Data) throws -> HejoEvent {
        let decoder = JSONDecoder()
        do {
            switch name {
            case "message.created": return .messageCreated(try decoder.decode(MessageCreatedData.self, from: data))
            case "message.delta": return .messageDelta(try decoder.decode(MessageDeltaData.self, from: data))
            case "approval.requested": return .approvalRequested(try decoder.decode(ApprovalRequestedData.self, from: data))
            case "approval.resolved": return .approvalResolved(try decoder.decode(ApprovalResolvedData.self, from: data))
            case "question.requested": return .questionRequested(try decoder.decode(QuestionRequestedData.self, from: data))
            case "question.resolved": return .questionResolved(try decoder.decode(QuestionResolvedData.self, from: data))
            case "message.completed": return .messageCompleted(try decoder.decode(MessageCompletedData.self, from: data))
            case "agent.status": return .agentStatus(try decoder.decode(AgentStatusData.self, from: data))
            case "topic.updated": return .topicUpdated(try decoder.decode(TopicUpdatedData.self, from: data))
            case "message.activity": return .messageActivity(try decoder.decode(MessageActivityData.self, from: data))
            case "topic_groups.updated": return .topicGroupsUpdated(try decoder.decode(TopicGroupsUpdatedData.self, from: data))
            default: return .unknown(name: name)
            }
        } catch {
            throw HejoError.decoding("이벤트 \(name)의 data를 읽지 못했다: \(String(describing: error))")
        }
    }
}

/// 스트림에서 받은 이벤트와 그 `id`. 끊긴 뒤 다시 연결할 때 마지막 `id`를 `since`로 쓴다.
public struct StreamedEvent: Sendable, Equatable {
    public let id: String?
    public let event: HejoEvent

    public init(id: String?, event: HejoEvent) {
        self.id = id
        self.event = event
    }
}

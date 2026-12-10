import Foundation

// 계약 5절 리소스. 모든 필드는 항상 존재하고 값이 없으면 null이다(키 생략 없음).
// 그래서 선택 값은 직접 encode해 `null`을 그대로 다시 내보낸다(예시와 같은 JSON을 되돌려 만들 수 있다).
// 디코드 때 모르는 키는 무시한다.

/// 시각은 UTC ISO-8601 문자열이다(`2026-01-01T00:00:00Z`). 왕복 보존을 위해 문자열로 두고 변환 함수를 준다.
public enum Timestamp {
    public static func date(from string: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: string) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string)
    }
}

// MARK: - Member / Project

public struct Member: Sendable, Equatable, Codable, Identifiable {
    public var profile: String
    public var displayName: String
    public var role: String?
    public var status: MemberStatus
    public var joinedAt: String

    public var id: String { profile }

    public init(profile: String, displayName: String, role: String? = nil, status: MemberStatus, joinedAt: String) {
        self.profile = profile
        self.displayName = displayName
        self.role = role
        self.status = status
        self.joinedAt = joinedAt
    }

    enum CodingKeys: String, CodingKey {
        case profile, role, status
        case displayName = "display_name"
        case joinedAt = "joined_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(role, forKey: .role)
        try c.encode(status, forKey: .status)
        try c.encode(joinedAt, forKey: .joinedAt)
    }
}

public struct Project: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var description: String
    public var leadProfile: String?
    public var status: ProjectStatus
    /// 보관되지 않은 주제 수.
    public var topicCount: Int
    public var members: [Member]
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String, name: String, description: String = "", leadProfile: String? = nil,
        status: ProjectStatus, topicCount: Int, members: [Member] = [],
        createdAt: String, updatedAt: String
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.leadProfile = leadProfile
        self.status = status
        self.topicCount = topicCount
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, status, members
        case leadProfile = "lead_profile"
        case topicCount = "topic_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encode(leadProfile, forKey: .leadProfile)
        try c.encode(status, forKey: .status)
        try c.encode(topicCount, forKey: .topicCount)
        try c.encode(members, forKey: .members)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

// MARK: - Topic

public struct DefaultRecipient: Sendable, Equatable, Codable {
    public var profile: String
    public var reason: DefaultRecipientReason

    public init(profile: String, reason: DefaultRecipientReason) {
        self.profile = profile
        self.reason = reason
    }
}

public struct Topic: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var projectID: String
    public var title: String
    public var flightNo: Int
    /// 전체 편명(예: `HJ108`). 탑승권 머리와 도움말에는 항상 이 값을 쓴다.
    public var flightCode: String
    public var status: TopicStatus
    public var archived: Bool
    /// 이 주제에 (주제, 직원) 세션이 있는 프로필(처음 받은 순서).
    public var agents: [String]
    /// 다음 멘션 없는 메시지를 받을 직원('받는 직원 표시').
    public var defaultRecipient: DefaultRecipient?
    /// 이 주제의 대기 중인 허락·질문 수.
    public var pendingCount: Int
    public var createdAt: String
    public var updatedAt: String
    public var lastMessageAt: String?

    public init(
        id: String, projectID: String, title: String, flightNo: Int, flightCode: String,
        status: TopicStatus, archived: Bool = false, agents: [String] = [],
        defaultRecipient: DefaultRecipient? = nil, pendingCount: Int = 0,
        createdAt: String, updatedAt: String, lastMessageAt: String? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.flightNo = flightNo
        self.flightCode = flightCode
        self.status = status
        self.archived = archived
        self.agents = agents
        self.defaultRecipient = defaultRecipient
        self.pendingCount = pendingCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastMessageAt = lastMessageAt
    }

    /// 글자판 5칸 표시 문자열. `flightNo`가 1보다 작은 비정상 값이면 `FlightNumber.invalidBoardText`.
    public var flightBoardText: String {
        FlightNumber(number: flightNo)?.boardText ?? FlightNumber.invalidBoardText
    }

    enum CodingKeys: String, CodingKey {
        case id, title, status, archived, agents
        case projectID = "project_id"
        case flightNo = "flight_no"
        case flightCode = "flight_code"
        case defaultRecipient = "default_recipient"
        case pendingCount = "pending_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastMessageAt = "last_message_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(title, forKey: .title)
        try c.encode(flightNo, forKey: .flightNo)
        try c.encode(flightCode, forKey: .flightCode)
        try c.encode(status, forKey: .status)
        try c.encode(archived, forKey: .archived)
        try c.encode(agents, forKey: .agents)
        try c.encode(defaultRecipient, forKey: .defaultRecipient)
        try c.encode(pendingCount, forKey: .pendingCount)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(lastMessageAt, forKey: .lastMessageAt)
    }
}

// MARK: - Message / Delivery

/// 메시지·전달의 `error {code, message}`.
public struct ItemError: Sendable, Equatable, Codable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct Message: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var topicID: String
    /// 주제 안에서 1부터 늘어나는 순번(재사용 안 함).
    public var seq: Int
    public var authorKind: AuthorKind
    /// 직원 답이면 작성 직원.
    public var authorProfile: String?
    /// 직원 답이면 자기 전달.
    public var deliveryID: String?
    public var text: String
    public var state: MessageState
    /// 사용자 메시지의 받는 직원들(직원 답이면 `nil`).
    public var recipients: [String]?
    /// 그 답을 만드는 동안 사용자가 허락한 일이 있으면 `true`(CLEARED 도장).
    public var cleared: Bool
    public var error: ItemError?
    public var createdAt: String
    public var completedAt: String?

    public init(
        id: String, topicID: String, seq: Int, authorKind: AuthorKind,
        authorProfile: String? = nil, deliveryID: String? = nil, text: String,
        state: MessageState, recipients: [String]? = nil, cleared: Bool = false,
        error: ItemError? = nil, createdAt: String, completedAt: String? = nil
    ) {
        self.id = id
        self.topicID = topicID
        self.seq = seq
        self.authorKind = authorKind
        self.authorProfile = authorProfile
        self.deliveryID = deliveryID
        self.text = text
        self.state = state
        self.recipients = recipients
        self.cleared = cleared
        self.error = error
        self.createdAt = createdAt
        self.completedAt = completedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, seq, text, state, recipients, cleared, error
        case topicID = "topic_id"
        case authorKind = "author_kind"
        case authorProfile = "author_profile"
        case deliveryID = "delivery_id"
        case createdAt = "created_at"
        case completedAt = "completed_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(seq, forKey: .seq)
        try c.encode(authorKind, forKey: .authorKind)
        try c.encode(authorProfile, forKey: .authorProfile)
        try c.encode(deliveryID, forKey: .deliveryID)
        try c.encode(text, forKey: .text)
        try c.encode(state, forKey: .state)
        try c.encode(recipients, forKey: .recipients)
        try c.encode(cleared, forKey: .cleared)
        try c.encode(error, forKey: .error)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(completedAt, forKey: .completedAt)
    }
}

public struct Delivery: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// 사용자 메시지 id.
    public var messageID: String
    public var recipientProfile: String
    /// (주제, 직원) 세션 행의 id. Hermes 세션 id가 아니다.
    public var topicSessionID: String
    public var state: DeliveryState
    public var replyMessageID: String?
    public var error: ItemError?

    public init(
        id: String, messageID: String, recipientProfile: String, topicSessionID: String,
        state: DeliveryState, replyMessageID: String? = nil, error: ItemError? = nil
    ) {
        self.id = id
        self.messageID = messageID
        self.recipientProfile = recipientProfile
        self.topicSessionID = topicSessionID
        self.state = state
        self.replyMessageID = replyMessageID
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case id, state, error
        case messageID = "message_id"
        case recipientProfile = "recipient_profile"
        case topicSessionID = "topic_session_id"
        case replyMessageID = "reply_message_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(messageID, forKey: .messageID)
        try c.encode(recipientProfile, forKey: .recipientProfile)
        try c.encode(topicSessionID, forKey: .topicSessionID)
        try c.encode(state, forKey: .state)
        try c.encode(replyMessageID, forKey: .replyMessageID)
        try c.encode(error, forKey: .error)
    }
}

/// `POST /topics/{id}/messages`의 응답: 사용자 메시지 한 줄 + 수신자마다 전달 한 줄.
public struct SendResult: Sendable, Equatable, Codable {
    public var message: Message
    public var deliveries: [Delivery]
    public var recipientRule: RecipientRule

    public init(message: Message, deliveries: [Delivery], recipientRule: RecipientRule) {
        self.message = message
        self.deliveries = deliveries
        self.recipientRule = recipientRule
    }

    enum CodingKeys: String, CodingKey {
        case message, deliveries
        case recipientRule = "recipient_rule"
    }
}

// MARK: - Pending (허락·질문)

public struct PendingQuestion: Sendable, Equatable, Codable {
    public var qid: String
    public var question: String
    public var choices: [String]?
    public var multiSelect: Bool

    public init(qid: String, question: String, choices: [String]? = nil, multiSelect: Bool = false) {
        self.qid = qid
        self.question = question
        self.choices = choices
        self.multiSelect = multiSelect
    }

    enum CodingKeys: String, CodingKey {
        case qid, question, choices
        case multiSelect = "multi_select"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(qid, forKey: .qid)
        try c.encode(question, forKey: .question)
        try c.encode(choices, forKey: .choices)
        try c.encode(multiSelect, forKey: .multiSelect)
    }
}

/// 허락 요청(`kind: "approval"`).
public struct ApprovalPending: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var state: PendingState
    public var projectID: String
    public var topicID: String
    public var flightCode: String
    public var profile: String
    public var deliveryID: String
    public var toolName: String?
    /// Hermes가 가려서 보낸 명령.
    public var command: String
    public var description: String
    public var patternKey: String?
    public var choices: [ApprovalChoice]
    public var createdAt: String

    public init(
        id: String, state: PendingState = .pending, projectID: String, topicID: String,
        flightCode: String, profile: String, deliveryID: String, toolName: String? = nil,
        command: String, description: String, patternKey: String? = nil,
        choices: [ApprovalChoice] = ApprovalChoice.allCases, createdAt: String
    ) {
        self.id = id
        self.state = state
        self.projectID = projectID
        self.topicID = topicID
        self.flightCode = flightCode
        self.profile = profile
        self.deliveryID = deliveryID
        self.toolName = toolName
        self.command = command
        self.description = description
        self.patternKey = patternKey
        self.choices = choices
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, state, profile, command, description, choices
        case projectID = "project_id"
        case topicID = "topic_id"
        case flightCode = "flight_code"
        case deliveryID = "delivery_id"
        case toolName = "tool_name"
        case patternKey = "pattern_key"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(PendingKind.self, forKey: .kind)
        guard kind == .approval else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "approval이 아닌 kind")
        }
        id = try c.decode(String.self, forKey: .id)
        state = try c.decode(PendingState.self, forKey: .state)
        projectID = try c.decode(String.self, forKey: .projectID)
        topicID = try c.decode(String.self, forKey: .topicID)
        flightCode = try c.decode(String.self, forKey: .flightCode)
        profile = try c.decode(String.self, forKey: .profile)
        deliveryID = try c.decode(String.self, forKey: .deliveryID)
        toolName = try c.decode(String?.self, forKey: .toolName)
        command = try c.decode(String.self, forKey: .command)
        description = try c.decode(String.self, forKey: .description)
        patternKey = try c.decode(String?.self, forKey: .patternKey)
        choices = try c.decode([ApprovalChoice].self, forKey: .choices)
        createdAt = try c.decode(String.self, forKey: .createdAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(PendingKind.approval, forKey: .kind)
        try c.encode(state, forKey: .state)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(flightCode, forKey: .flightCode)
        try c.encode(profile, forKey: .profile)
        try c.encode(deliveryID, forKey: .deliveryID)
        try c.encode(toolName, forKey: .toolName)
        try c.encode(command, forKey: .command)
        try c.encode(description, forKey: .description)
        try c.encode(patternKey, forKey: .patternKey)
        try c.encode(choices, forKey: .choices)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 직원의 질문(`kind: "question"`).
public struct QuestionPending: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var state: PendingState
    public var projectID: String
    public var topicID: String
    public var flightCode: String
    public var profile: String
    public var deliveryID: String
    public var questions: [PendingQuestion]
    public var createdAt: String

    public init(
        id: String, state: PendingState = .pending, projectID: String, topicID: String,
        flightCode: String, profile: String, deliveryID: String,
        questions: [PendingQuestion], createdAt: String
    ) {
        self.id = id
        self.state = state
        self.projectID = projectID
        self.topicID = topicID
        self.flightCode = flightCode
        self.profile = profile
        self.deliveryID = deliveryID
        self.questions = questions
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, state, profile, questions
        case projectID = "project_id"
        case topicID = "topic_id"
        case flightCode = "flight_code"
        case deliveryID = "delivery_id"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(PendingKind.self, forKey: .kind)
        guard kind == .question else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "question이 아닌 kind")
        }
        id = try c.decode(String.self, forKey: .id)
        state = try c.decode(PendingState.self, forKey: .state)
        projectID = try c.decode(String.self, forKey: .projectID)
        topicID = try c.decode(String.self, forKey: .topicID)
        flightCode = try c.decode(String.self, forKey: .flightCode)
        profile = try c.decode(String.self, forKey: .profile)
        deliveryID = try c.decode(String.self, forKey: .deliveryID)
        questions = try c.decode([PendingQuestion].self, forKey: .questions)
        createdAt = try c.decode(String.self, forKey: .createdAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(PendingKind.question, forKey: .kind)
        try c.encode(state, forKey: .state)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(flightCode, forKey: .flightCode)
        try c.encode(profile, forKey: .profile)
        try c.encode(deliveryID, forKey: .deliveryID)
        try c.encode(questions, forKey: .questions)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 대기 항목: 허락 또는 질문. `kind`로 갈라 읽는다.
public enum Pending: Sendable, Equatable, Codable, Identifiable {
    case approval(ApprovalPending)
    case question(QuestionPending)

    public var id: String {
        switch self {
        case .approval(let p): return p.id
        case .question(let p): return p.id
        }
    }
    public var kind: PendingKind {
        switch self {
        case .approval: return .approval
        case .question: return .question
        }
    }
    public var projectID: String {
        switch self {
        case .approval(let p): return p.projectID
        case .question(let p): return p.projectID
        }
    }
    public var topicID: String {
        switch self {
        case .approval(let p): return p.topicID
        case .question(let p): return p.topicID
        }
    }
    public var flightCode: String {
        switch self {
        case .approval(let p): return p.flightCode
        case .question(let p): return p.flightCode
        }
    }
    public var profile: String {
        switch self {
        case .approval(let p): return p.profile
        case .question(let p): return p.profile
        }
    }
    public var deliveryID: String {
        switch self {
        case .approval(let p): return p.deliveryID
        case .question(let p): return p.deliveryID
        }
    }
    public var createdAt: String {
        switch self {
        case .approval(let p): return p.createdAt
        case .question(let p): return p.createdAt
        }
    }

    private enum KindKey: String, CodingKey { case kind }

    public init(from decoder: Decoder) throws {
        let kind = try decoder.container(keyedBy: KindKey.self).decode(PendingKind.self, forKey: .kind)
        switch kind {
        case .approval: self = .approval(try ApprovalPending(from: decoder))
        case .question: self = .question(try QuestionPending(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .approval(let p): try p.encode(to: encoder)
        case .question(let p): try p.encode(to: encoder)
        }
    }
}

/// `GET /pending`의 응답. 오래된 것부터 최대 `PENDING_MAX_ITEMS`개.
public struct PendingList: Sendable, Equatable, Codable {
    public var items: [Pending]
    public var count: Int
    public var truncated: Bool

    public init(items: [Pending], count: Int? = nil, truncated: Bool = false) {
        self.items = items
        self.count = count ?? items.count
        self.truncated = truncated
    }
}

/// `POST /pending/{id}/respond`의 응답. 허락이면 `choice`, 질문이면 `answers`만 있다(다른 쪽 키는 없다).
public struct PendingResolution: Sendable, Equatable, Codable {
    public var id: String
    public var kind: PendingKind
    public var state: PendingState
    public var choice: ApprovalChoice?
    public var answers: [String: String?]?
    public var resolvedBy: ResolvedBy
    public var resolvedAt: String

    public init(
        id: String, kind: PendingKind, state: PendingState = .resolved,
        choice: ApprovalChoice? = nil, answers: [String: String?]? = nil,
        resolvedBy: ResolvedBy, resolvedAt: String
    ) {
        self.id = id
        self.kind = kind
        self.state = state
        self.choice = choice
        self.answers = answers
        self.resolvedBy = resolvedBy
        self.resolvedAt = resolvedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, state, choice, answers
        case resolvedBy = "resolved_by"
        case resolvedAt = "resolved_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(choice, forKey: .choice)
        try c.encodeIfPresent(answers, forKey: .answers)
        try c.encode(resolvedBy, forKey: .resolvedBy)
        try c.encode(resolvedAt, forKey: .resolvedAt)
    }
}

// MARK: - Page

public struct PageInfo: Sendable, Equatable, Codable {
    public var limit: Int
    /// 이 페이지의 첫 항목보다 위(표시 순서)에 더 있으면 그것을 가져올 커서, 없으면 `nil`.
    public var before: String?
    /// 마지막 항목 아래에 더 있으면 커서, 없으면 `nil`.
    public var after: String?
    public var bytesCapped: Bool

    public init(limit: Int, before: String? = nil, after: String? = nil, bytesCapped: Bool = false) {
        self.limit = limit
        self.before = before
        self.after = after
        self.bytesCapped = bytesCapped
    }

    enum CodingKeys: String, CodingKey {
        case limit, before, after
        case bytesCapped = "bytes_capped"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(limit, forKey: .limit)
        try c.encode(before, forKey: .before)
        try c.encode(after, forKey: .after)
        try c.encode(bytesCapped, forKey: .bytesCapped)
    }
}

/// 주제 목록의 필터별 개수(출발 안내판 `ALL n / ACTIVE n / DONE n`). 보관되지 않은 주제 기준.
public struct TopicCounts: Sendable, Equatable, Codable {
    public var all: Int
    public var active: Int
    public var done: Int

    public init(all: Int, active: Int, done: Int) {
        self.all = all
        self.active = active
        self.done = done
    }
}

/// 목록 응답 공통 모양. `counts`는 주제 목록에만 있다(없으면 키가 없다).
public struct Page<Item: Sendable>: Sendable {
    public var items: [Item]
    public var page: PageInfo
    public var counts: TopicCounts?

    public init(items: [Item], page: PageInfo, counts: TopicCounts? = nil) {
        self.items = items
        self.page = page
        self.counts = counts
    }

    enum CodingKeys: String, CodingKey { case items, page, counts }
}

extension Page: Equatable where Item: Equatable {}

extension Page: Codable where Item: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Item].self, forKey: .items)
        page = try c.decode(PageInfo.self, forKey: .page)
        counts = try c.decodeIfPresent(TopicCounts.self, forKey: .counts)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(page, forKey: .page)
        try c.encodeIfPresent(counts, forKey: .counts)
    }
}

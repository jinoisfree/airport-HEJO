/// 헤드가 보내려는 문자의 확인 카드(계약 5절 `SmsCard`). `waiting`일 때만 보내기·취소를 누를 수 있다.
public struct SmsCard: Sendable, Equatable, Codable, Identifiable {
    public enum State: Sendable, Equatable, Codable {
        case waiting, sending, sent, denied, expired, stale, failed, unconfirmed
        /// 이 앱이 모르는 상태. 단추 없는 카드로 보이고, 다시 쓰면 원래 글자가 나간다.
        case unknown(String)

        private var name: String {
            switch self {
            case .waiting: "waiting"
            case .sending: "sending"
            case .sent: "sent"
            case .denied: "denied"
            case .expired: "expired"
            case .stale: "stale"
            case .failed: "failed"
            case .unconfirmed: "unconfirmed"
            case .unknown(let name): name
            }
        }

        private static let known: [State] = [.waiting, .sending, .sent, .denied, .expired, .stale, .failed, .unconfirmed]

        public init(from decoder: Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            self = Self.known.first { $0.name == name } ?? .unknown(name)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(name)
        }
    }

    public var id: String
    /// 받는 사람 이름. 연락처에 없으면 번호, 단체 대화면 대화 이름.
    public var name: String
    /// 전화번호나 메일. 단체 대화면 `n명`.
    public var handle: String
    public var isGroup: Bool
    /// 보낼 글 전체.
    public var text: String
    public var state: State
    /// 처음 보내는 번호라는 안내나 실패 이유 한 문장.
    public var note: String?
    public var createdAt: String
    public var resolvedAt: String?

    public init(
        id: String, name: String, handle: String, isGroup: Bool = false, text: String, state: State,
        note: String? = nil, createdAt: String, resolvedAt: String? = nil
    ) {
        self.id = id
        self.name = name
        self.handle = handle
        self.isGroup = isGroup
        self.text = text
        self.state = state
        self.note = note
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, handle, text, state, note
        case isGroup = "is_group"
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }

    /// 계약 5절: `resolved_at`은 `null`로, `note`는 있을 때만 싣는다.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(handle, forKey: .handle)
        try c.encode(isGroup, forKey: .isGroup)
        try c.encode(text, forKey: .text)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(resolvedAt, forKey: .resolvedAt)
    }
}

/// 카드 답의 응답. 주제가 지워졌으면 `topic`은 `nil`.
public struct SmsCardResult: Sendable, Equatable, Codable {
    public var card: SmsCard
    public var topic: Topic?

    public init(card: SmsCard, topic: Topic? = nil) {
        self.card = card
        self.topic = topic
    }

    enum CodingKeys: String, CodingKey { case card, topic }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(card, forKey: .card)
        try c.encode(topic, forKey: .topic)
    }
}

public enum SmsCardAction: String, Codable, Sendable { case send, deny }

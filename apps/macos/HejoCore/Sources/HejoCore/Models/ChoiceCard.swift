import Foundation

/// 직원의 질문에 붙는 단추. 서버에는 표시 글 대신 이 번호만 돌려준다.
public struct ChoiceOption: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

public struct ChoiceCard: Sendable, Equatable, Codable, Identifiable {
    public enum State: Sendable, Equatable, Codable {
        case waiting, answered, expired, stale
        case unknown(String)

        private var name: String {
            switch self {
            case .waiting: "waiting"
            case .answered: "answered"
            case .expired: "expired"
            case .stale: "stale"
            case .unknown(let name): name
            }
        }

        private static let known: [State] = [.waiting, .answered, .expired, .stale]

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
    public var question: String
    public var summary: String?
    public var options: [ChoiceOption]
    public var state: State
    public var selectedID: String?
    public var createdAt: String
    public var expiresAt: String
    public var resolvedAt: String?

    public init(
        id: String, question: String, summary: String? = nil, options: [ChoiceOption],
        state: State, selectedID: String? = nil, createdAt: String, expiresAt: String, resolvedAt: String? = nil
    ) {
        self.id = id
        self.question = question
        self.summary = summary
        self.options = options
        self.state = state
        self.selectedID = selectedID
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.resolvedAt = resolvedAt
    }

    /// 대기 상태라도 선택지가 모호하거나 시각을 읽지 못하면 누르지 못한다. 현재 시각과의 비교는 화면과 서버가 맡는다.
    public var isActionable: Bool {
        func plain(_ value: String, _ limit: Int) -> Bool {
            value.unicodeScalars.count <= limit && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        }
        guard state == .waiting, selectedID == nil, resolvedAt == nil, !id.isEmpty,
              plain(question, 120), summary.map({ plain($0, 160) }) ?? true,
              (2...5).contains(options.count) || (options.count == 1 && options.first?.id == "close"),
              options.allSatisfy({ $0.id.wholeMatch(of: /[a-z][a-z0-9_]{0,31}/) != nil && plain($0.label, 40) }),
              Set(options.map(\.id)).count == options.count, Set(options.map(\.label)).count == options.count,
              let start = Timestamp.date(from: createdAt), let end = Timestamp.date(from: expiresAt) else { return false }
        return start < end
    }

    enum CodingKeys: String, CodingKey {
        case id, question, summary, options, state
        case selectedID = "selected_id"
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case resolvedAt = "resolved_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(question, forKey: .question)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encode(options, forKey: .options)
        try c.encode(state, forKey: .state)
        try c.encode(selectedID, forKey: .selectedID)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(expiresAt, forKey: .expiresAt)
        try c.encode(resolvedAt, forKey: .resolvedAt)
    }
}

public struct ChoiceCardResult: Sendable, Equatable, Codable {
    public var card: ChoiceCard
    public var topic: Topic

    public init(card: ChoiceCard, topic: Topic) {
        self.card = card
        self.topic = topic
    }
}

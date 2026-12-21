public enum AnswerRating: String, Codable, CaseIterable, Sendable {
    case good, neutral, bad
}

public struct HeadUsage: Sendable, Equatable, Decodable {
    public let recent: Int
    public let unused: Int
    public let archived: Int

    public init(recent: Int, unused: Int, archived: Int) {
        self.recent = recent
        self.unused = unused
        self.archived = archived
    }
}

public struct HeadSkill: Sendable, Equatable, Decodable {
    public let name: String
    public let description: String
    public let isNew: Bool

    public init(name: String, description: String, isNew: Bool) {
        self.name = name
        self.description = description
        self.isNew = isNew
    }

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case isNew = "is_new"
    }
}

public struct RatingAggregate: Sendable, Equatable, Decodable {
    public let count: Int
    public let score: Double?

    public init(count: Int, score: Double?) {
        self.count = count
        self.score = score
    }
}

public struct EmployeeRating: Sendable, Equatable, Decodable {
    public let profile: String
    public let count: Int
    public let score: Double?

    public init(profile: String, count: Int, score: Double?) {
        self.profile = profile
        self.count = count
        self.score = score
    }
}

public struct BadMemory: Sendable, Equatable, Decodable, Identifiable {
    public let id: String
    public let line: String

    public init(id: String, line: String) {
        self.id = id
        self.line = line
    }
}

public struct RatingSummary: Sendable, Equatable, Decodable {
    public let overall: RatingAggregate
    public let employees: [EmployeeRating]
    public let headWithMemory: RatingAggregate
    public let headWithoutMemory: RatingAggregate
    public let badMemories: [BadMemory]

    public init(
        overall: RatingAggregate,
        employees: [EmployeeRating],
        headWithMemory: RatingAggregate,
        headWithoutMemory: RatingAggregate,
        badMemories: [BadMemory]
    ) {
        self.overall = overall
        self.employees = employees
        self.headWithMemory = headWithMemory
        self.headWithoutMemory = headWithoutMemory
        self.badMemories = badMemories
    }

    enum CodingKeys: String, CodingKey {
        case overall
        case employees
        case headWithMemory = "head_with_memory"
        case headWithoutMemory = "head_without_memory"
        case badMemories = "bad_memories"
    }
}

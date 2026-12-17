public struct ClaudeMemoryFolder: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let label: String
    public let enabled: Bool
    public let state: String
    public let count: Int

    public init(
        id: String,
        path: String,
        label: String,
        enabled: Bool,
        state: String,
        count: Int
    ) {
        self.id = id
        self.path = path
        self.label = label
        self.enabled = enabled
        self.state = state
        self.count = count
    }
}

public struct ClaudeMemorySelection: Codable, Equatable, Sendable {
    public let path: String
    public let enabled: Bool

    public init(
        path: String,
        enabled: Bool
    ) {
        self.path = path
        self.enabled = enabled
    }
}

public struct ClaudeMemoryCandidate: Codable, Equatable, Sendable {
    public let path: String
    public let label: String
    public let count: Int

    public init(
        path: String,
        label: String,
        count: Int
    ) {
        self.path = path
        self.label = label
        self.count = count
    }
}

public struct ClaudeMemorySettings: Codable, Equatable, Sendable {
    public let revision: Int
    public let folders: [ClaudeMemoryFolder]
    public let candidates: [ClaudeMemoryCandidate]

    public init(
        revision: Int,
        folders: [ClaudeMemoryFolder],
        candidates: [ClaudeMemoryCandidate]
    ) {
        self.revision = revision
        self.folders = folders
        self.candidates = candidates
    }
}

public struct ClaudeMemoryItem: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let folderID: String
    public let name: String
    public let description: String
    public let type: String
    public let modifiedAt: String?
    public let body: String?

    enum CodingKeys: String, CodingKey {
        case id
        case folderID = "folder_id"
        case name
        case description
        case type
        case modifiedAt = "modified_at"
        case body
    }

    public init(
        id: String,
        folderID: String,
        name: String,
        description: String,
        type: String,
        modifiedAt: String? = nil,
        body: String? = nil
    ) {
        self.id = id
        self.folderID = folderID
        self.name = name
        self.description = description
        self.type = type
        self.modifiedAt = modifiedAt
        self.body = body
    }
}

public struct ClaudeMemoryPage: Codable, Equatable, Sendable {
    public let items: [ClaudeMemoryItem]
    public let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encode(nextCursor, forKey: .nextCursor)
    }

    public init(
        items: [ClaudeMemoryItem],
        nextCursor: String? = nil
    ) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

/// 작업에 쓰지 않는 키는 생략한다. ingest의 data는 표준 base64 문자열이다.
public struct RecallRequest: Sendable, Codable, Equatable {
    public let op: String
    public let revision: Int?
    public let source: String?
    public let kind: String?
    public let device: String?
    public let consent: Bool?
    public let model: Bool?
    public let backup: Bool?
    public let format: String?
    public let data: String?
    public let confirmed: Bool?
    public let query: String?
    public let id: String?
    public let name: String?
    public let confirm: Bool?
    public let offset: Int?
    public let limit: Int?

    public init(
        op: String, revision: Int? = nil, source: String? = nil, kind: String? = nil,
        device: String? = nil, consent: Bool? = nil, model: Bool? = nil, backup: Bool? = nil,
        format: String? = nil, data: String? = nil, confirmed: Bool? = nil,
        query: String? = nil, id: String? = nil, name: String? = nil,
        confirm: Bool? = nil, offset: Int? = nil, limit: Int? = nil
    ) {
        self.op = op
        self.revision = revision
        self.source = source
        self.kind = kind
        self.device = device
        self.consent = consent
        self.model = model
        self.backup = backup
        self.format = format
        self.data = data
        self.confirmed = confirmed
        self.query = query
        self.id = id
        self.name = name
        self.confirm = confirm
        self.offset = offset
        self.limit = limit
    }
}

public struct RecallResponse: Sendable, Codable, Equatable {
    public let revision: Int
    public let storage: String
    public let sources: [RecallSource]
    public let items: [RecallItem]
    public let backups: [String]

    public init(
        revision: Int, storage: String, sources: [RecallSource] = [],
        items: [RecallItem] = [], backups: [String] = []
    ) {
        self.revision = revision
        self.storage = storage
        self.sources = sources
        self.items = items
        self.backups = backups
    }
}

public struct RecallSource: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let kind: String
    public let device: String
    public let state: String
    public let count: Int
    public let lastSuccess: String?
    public let first: String?
    public let last: String?
    public let model: Bool
    public let backup: Bool

    enum CodingKeys: String, CodingKey {
        case id, kind, device, state, count, first, last, model, backup
        case lastSuccess = "last_success"
    }

    public init(
        id: String, kind: String, device: String, state: String, count: Int,
        lastSuccess: String? = nil, first: String? = nil, last: String? = nil,
        model: Bool, backup: Bool
    ) {
        self.id = id
        self.kind = kind
        self.device = device
        self.state = state
        self.count = count
        self.lastSuccess = lastSuccess
        self.first = first
        self.last = last
        self.model = model
        self.backup = backup
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(kind, forKey: .kind)
        try fields.encode(device, forKey: .device)
        try fields.encode(state, forKey: .state)
        try fields.encode(count, forKey: .count)
        try fields.encode(lastSuccess, forKey: .lastSuccess)
        try fields.encode(first, forKey: .first)
        try fields.encode(last, forKey: .last)
        try fields.encode(model, forKey: .model)
        try fields.encode(backup, forKey: .backup)
    }
}

public struct RecallItem: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let source: String
    public let conversation: String
    public let branch: String
    public let role: String
    public let at: String
    public let text: String

    public init(
        id: String, source: String, conversation: String, branch: String,
        role: String, at: String, text: String
    ) {
        self.id = id
        self.source = source
        self.conversation = conversation
        self.branch = branch
        self.role = role
        self.at = at
        self.text = text
    }
}

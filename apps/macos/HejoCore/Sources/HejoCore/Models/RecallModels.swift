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
    public let importSummary: RecallImportSummary?
    public let dataBackup: RecallDataBackup?

    enum CodingKeys: String, CodingKey {
        case revision, storage, sources, items, backups
        case importSummary = "import_summary"
        case dataBackup = "data_backup"
    }

    public init(
        revision: Int, storage: String, sources: [RecallSource] = [],
        items: [RecallItem] = [], backups: [String] = [], importSummary: RecallImportSummary? = nil,
        dataBackup: RecallDataBackup? = nil
    ) {
        self.revision = revision
        self.storage = storage
        self.sources = sources
        self.items = items
        self.backups = backups
        self.importSummary = importSummary
        self.dataBackup = dataBackup
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        revision = try fields.decode(Int.self, forKey: .revision)
        storage = try fields.decode(String.self, forKey: .storage)
        sources = try fields.decode([RecallSource].self, forKey: .sources)
        items = try fields.decode([RecallItem].self, forKey: .items)
        backups = try fields.decode([String].self, forKey: .backups)
        // 이전 서버는 통계 키를 생략한다. 키가 있으면 null도 허용하지 않는다.
        importSummary = fields.contains(.importSummary)
            ? try fields.decode(RecallImportSummary.self, forKey: .importSummary) : nil
        dataBackup = try fields.decodeIfPresent(RecallDataBackup.self, forKey: .dataBackup)
    }
}

/// HEJO 자료 백업의 상태. 백업을 설정한 적이 없는 서버와 이전 서버는 키를 생략한다.
public struct RecallDataBackup: Sendable, Codable, Equatable {
    /// SSD의 가장 새 사본 날짜.
    public let day: String?
    /// iCloud에서 다시 받아 확인한 마지막 날짜.
    public let cloud: String?
    /// 지금 백업하지 못하는 까닭. 서버의 문장을 그대로 보인다.
    public let trouble: String?

    public init(day: String?, cloud: String?, trouble: String?) {
        self.day = day
        self.cloud = cloud
        self.trouble = trouble
    }
}

/// 이번 파일의 처리량이며 출처의 누적 저장량과 구분한다.
public struct RecallImportSummary: Sendable, Codable, Equatable {
    public let conversations: Int
    public let messages: Int
    public let skippedConversations: Int
    public let blankBlocks: Int
    public let unsupportedBlocks: Int

    enum CodingKeys: String, CodingKey {
        case conversations, messages
        case skippedConversations = "skipped_conversations"
        case blankBlocks = "blank_blocks"
        case unsupportedBlocks = "unsupported_blocks"
    }

    public init(
        conversations: Int, messages: Int, skippedConversations: Int,
        blankBlocks: Int, unsupportedBlocks: Int
    ) {
        self.conversations = conversations
        self.messages = messages
        self.skippedConversations = skippedConversations
        self.blankBlocks = blankBlocks
        self.unsupportedBlocks = unsupportedBlocks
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

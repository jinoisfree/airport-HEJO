import Foundation

// 계약 5절 아티팩트 리소스와 6절 **아티팩트**의 요청 모양. 내용은 메모리에만 둔다.

/// 아티팩트 종류. 모르는 값은 `file`이 아니라 `unknown`으로 읽어 열 수 없는 것으로 보인다.
public enum ArtifactKind: String, Sendable, Codable, CaseIterable {
    case document, table, web, image, file, unknown

    public init(from decoder: Decoder) throws {
        self = ArtifactKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// 판이 생긴 까닭.
public enum ArtifactOrigin: String, Sendable, Codable {
    case agent, user, revert, unknown

    public init(from decoder: Decoder) throws {
        self = ArtifactOrigin(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// 직원에게 고치기를 부탁할 수 없는 까닭(`ArtifactDetail.revise_block`).
public enum ArtifactReviseBlock: String, Sendable, Codable {
    case trashed
    case topicDeleted = "topic_deleted"
    case topicArchived = "topic_archived"
    case notMember = "not_member"
    case unknown

    public init(from decoder: Decoder) throws {
        self = ArtifactReviseBlock(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// 파일 종류의 사본 정보.
public struct ArtifactFile: Sendable, Equatable, Codable {
    public var name: String
    public var mime: String
    public var size: Int

    public init(
        name: String, mime: String, size: Int
    ) {
        self.name = name
        self.mime = mime
        self.size = size
    }

    enum CodingKeys: String, CodingKey {
        case name
        case mime
        case size
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(mime, forKey: .mime)
        try c.encode(size, forKey: .size)
    }
}

/// 아티팩트 하나(목록의 한 줄).
public struct Artifact: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// 대화가 지워졌으면 `nil`.
    public var topicID: String?
    public var projectID: String?
    /// 대화가 지워져도 남는 마지막 값.
    public var projectName: String
    public var flightCode: String
    /// 만든 직원.
    public var profile: String
    /// 펜스의 `id`.
    public var slug: String
    public var kind: ArtifactKind
    public var title: String
    /// 최신 판(1부터).
    public var version: Int
    /// 열어 본 판.
    public var openedVersion: Int
    /// 최신 판의 한 줄 설명.
    public var note: String
    /// 최신 내용의 앞부분.
    public var preview: String
    public var file: ArtifactFile?
    /// 검색어가 내용에서 걸렸을 때의 앞뒤 글.
    public var match: String?
    public var pinned: Bool
    /// 개인 기억을 참고한 대화의 것. 다른 대화에서 쓰지 않는다.
    public var protected: Bool
    /// 매일 새로 만들기.
    public var daily: Bool
    public var collectionIDs: [String]
    public var trashedAt: String?
    public var createdAt: String
    public var updatedAt: String

    /// 아직 안 열어 본 판이 있는가.
    public var isUnread: Bool { openedVersion < version }

    public init(
        id: String, topicID: String?, projectID: String?, projectName: String, flightCode: String, profile: String, slug: String, kind: ArtifactKind, title: String, version: Int, openedVersion: Int, note: String = "", preview: String = "", file: ArtifactFile? = nil, match: String? = nil, pinned: Bool = false, protected: Bool = false, daily: Bool = false, collectionIDs: [String] = [], trashedAt: String? = nil, createdAt: String, updatedAt: String
    ) {
        self.id = id
        self.topicID = topicID
        self.projectID = projectID
        self.projectName = projectName
        self.flightCode = flightCode
        self.profile = profile
        self.slug = slug
        self.kind = kind
        self.title = title
        self.version = version
        self.openedVersion = openedVersion
        self.note = note
        self.preview = preview
        self.file = file
        self.match = match
        self.pinned = pinned
        self.protected = protected
        self.daily = daily
        self.collectionIDs = collectionIDs
        self.trashedAt = trashedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case topicID = "topic_id"
        case projectID = "project_id"
        case projectName = "project_name"
        case flightCode = "flight_code"
        case profile
        case slug
        case kind
        case title
        case version
        case openedVersion = "opened_version"
        case note
        case preview
        case file
        case match
        case pinned
        case protected
        case daily
        case collectionIDs = "collection_ids"
        case trashedAt = "trashed_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(flightCode, forKey: .flightCode)
        try c.encode(profile, forKey: .profile)
        try c.encode(slug, forKey: .slug)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encode(version, forKey: .version)
        try c.encode(openedVersion, forKey: .openedVersion)
        try c.encode(note, forKey: .note)
        try c.encode(preview, forKey: .preview)
        try c.encode(file, forKey: .file)
        try c.encode(match, forKey: .match)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(protected, forKey: .protected)
        try c.encode(daily, forKey: .daily)
        try c.encode(collectionIDs, forKey: .collectionIDs)
        try c.encode(trashedAt, forKey: .trashedAt)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// 판 기록 한 줄.
public struct ArtifactVersion: Sendable, Equatable, Codable {
    public var version: Int
    public var origin: ArtifactOrigin
    public var note: String
    /// 그 판이 나온 답.
    public var messageID: String?
    /// 글자 수, 파일은 바이트.
    public var size: Int
    public var createdAt: String

    public init(
        version: Int, origin: ArtifactOrigin, note: String, messageID: String?, size: Int, createdAt: String
    ) {
        self.version = version
        self.origin = origin
        self.note = note
        self.messageID = messageID
        self.size = size
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case version
        case origin
        case note
        case messageID = "message_id"
        case size
        case createdAt = "created_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(origin, forKey: .origin)
        try c.encode(note, forKey: .note)
        try c.encode(messageID, forKey: .messageID)
        try c.encode(size, forKey: .size)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 파일 미리보기. xlsx·csv는 `rows`, docx·txt·md는 `paragraphs`.
public enum ArtifactFilePreview: Sendable, Equatable, Codable {
    case rows([[String]])
    case paragraphs([String])

    enum CodingKeys: String, CodingKey { case rows, paragraphs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let rows = try c.decodeIfPresent([[String]].self, forKey: .rows) {
            self = .rows(rows)
        } else {
            self = .paragraphs(try c.decode([String].self, forKey: .paragraphs))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .rows(let rows): try c.encode(rows, forKey: .rows)
        case .paragraphs(let paragraphs): try c.encode(paragraphs, forKey: .paragraphs)
        }
    }
}

/// 한 판의 내용.
public struct ArtifactContent: Sendable, Equatable, Codable {
    public var artifactID: String
    public var version: Int
    public var kind: ArtifactKind
    /// 원문. 파일은 빈 글.
    public var content: String
    public var file: ArtifactFile?
    /// 읽을 수 없는 파일은 `nil`.
    public var filePreview: ArtifactFilePreview?
    public var origin: ArtifactOrigin
    public var note: String
    public var createdAt: String

    public init(
        artifactID: String, version: Int, kind: ArtifactKind, content: String, file: ArtifactFile? = nil, filePreview: ArtifactFilePreview? = nil, origin: ArtifactOrigin = .agent, note: String = "", createdAt: String
    ) {
        self.artifactID = artifactID
        self.version = version
        self.kind = kind
        self.content = content
        self.file = file
        self.filePreview = filePreview
        self.origin = origin
        self.note = note
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case artifactID = "artifact_id"
        case version
        case kind
        case content
        case file
        case filePreview = "file_preview"
        case origin
        case note
        case createdAt = "created_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artifactID, forKey: .artifactID)
        try c.encode(version, forKey: .version)
        try c.encode(kind, forKey: .kind)
        try c.encode(content, forKey: .content)
        try c.encode(file, forKey: .file)
        try c.encode(filePreview, forKey: .filePreview)
        try c.encode(origin, forKey: .origin)
        try c.encode(note, forKey: .note)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 만들기·고치기 요청 하나.
public struct ArtifactRequest: Sendable, Equatable, Codable, Identifiable {
    public var messageID: String
    public var topicID: String
    public var projectID: String
    public var projectName: String
    public var flightCode: String
    public var profile: String
    /// 다시 시도할 전달.
    public var deliveryID: String
    public var mode: Mode
    public var artifactID: String?
    public var title: String
    public var state: State
    public var error: ItemError?
    public var createdAt: String

    public var id: String { messageID }

    public enum Mode: String, Sendable, Codable { case create, revise }
    /// `empty`는 답은 끝났는데 저장된 것이 없음.
    public enum State: String, Sendable, Codable { case working, failed, empty }

    public init(
        messageID: String, topicID: String, projectID: String, projectName: String, flightCode: String, profile: String, deliveryID: String, mode: Mode, artifactID: String?, title: String, state: State, error: ItemError? = nil, createdAt: String
    ) {
        self.messageID = messageID
        self.topicID = topicID
        self.projectID = projectID
        self.projectName = projectName
        self.flightCode = flightCode
        self.profile = profile
        self.deliveryID = deliveryID
        self.mode = mode
        self.artifactID = artifactID
        self.title = title
        self.state = state
        self.error = error
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case topicID = "topic_id"
        case projectID = "project_id"
        case projectName = "project_name"
        case flightCode = "flight_code"
        case profile
        case deliveryID = "delivery_id"
        case mode
        case artifactID = "artifact_id"
        case title
        case state
        case error
        case createdAt = "created_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(messageID, forKey: .messageID)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(flightCode, forKey: .flightCode)
        try c.encode(profile, forKey: .profile)
        try c.encode(deliveryID, forKey: .deliveryID)
        try c.encode(mode, forKey: .mode)
        try c.encode(artifactID, forKey: .artifactID)
        try c.encode(title, forKey: .title)
        try c.encode(state, forKey: .state)
        try c.encode(error, forKey: .error)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 열어 본 아티팩트 한 건.
public struct ArtifactDetail: Sendable, Equatable, Codable {
    public var artifact: Artifact
    /// 최신이 앞.
    public var versions: [ArtifactVersion]
    public var latest: ArtifactContent
    public var reviseBlock: ArtifactReviseBlock?
    /// 지금 고치는 중인 요청.
    public var working: ArtifactRequest?

    public init(
        artifact: Artifact, versions: [ArtifactVersion], latest: ArtifactContent, reviseBlock: ArtifactReviseBlock? = nil, working: ArtifactRequest? = nil
    ) {
        self.artifact = artifact
        self.versions = versions
        self.latest = latest
        self.reviseBlock = reviseBlock
        self.working = working
    }

    enum CodingKeys: String, CodingKey {
        case artifact
        case versions
        case latest
        case reviseBlock = "revise_block"
        case working
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artifact, forKey: .artifact)
        try c.encode(versions, forKey: .versions)
        try c.encode(latest, forKey: .latest)
        try c.encode(reviseBlock, forKey: .reviseBlock)
        try c.encode(working, forKey: .working)
    }
}

/// 아티팩트 묶음.
public struct ArtifactCollection: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// 지우지 않은 것의 수.
    public var count: Int
    public var createdAt: String

    public init(
        id: String, name: String, count: Int, createdAt: String
    ) {
        self.id = id
        self.name = name
        self.count = count
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case count
        case createdAt = "created_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(count, forKey: .count)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// 그 답에서 저장된 아티팩트(`Message.artifacts`).
public struct MessageArtifact: Sendable, Equatable, Codable {
    public var artifactID: String
    public var version: Int
    /// 펜스의 `id`.
    public var slug: String
    public var kind: ArtifactKind
    public var title: String

    public init(
        artifactID: String, version: Int, slug: String, kind: ArtifactKind, title: String
    ) {
        self.artifactID = artifactID
        self.version = version
        self.slug = slug
        self.kind = kind
        self.title = title
    }

    enum CodingKeys: String, CodingKey {
        case artifactID = "artifact_id"
        case version
        case slug
        case kind
        case title
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artifactID, forKey: .artifactID)
        try c.encode(version, forKey: .version)
        try c.encode(slug, forKey: .slug)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
    }
}

/// 목록의 개수(거르기와 무관한 전체 기준).
public struct ArtifactCounts: Sendable, Equatable, Codable {
    public struct Project: Sendable, Equatable, Codable {
        /// 프로젝트가 지워진 것은 `nil`.
        public var projectID: String?
        public var name: String
        public var count: Int

        public init(projectID: String?, name: String, count: Int) {
            self.projectID = projectID
            self.name = name
            self.count = count
        }

        enum CodingKeys: String, CodingKey {
            case name, count
            case projectID = "project_id"
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(projectID, forKey: .projectID)
            try c.encode(name, forKey: .name)
            try c.encode(count, forKey: .count)
        }
    }

    public var all: Int
    public var unread: Int
    public var pinned: Int
    public var daily: Int
    public var trash: Int
    /// 키는 `ArtifactKind.rawValue`.
    public var kinds: [String: Int]
    public var projects: [Project]

    public init(all: Int = 0, unread: Int = 0, pinned: Int = 0, daily: Int = 0, trash: Int = 0,
                kinds: [String: Int] = [:], projects: [Project] = []) {
        self.all = all
        self.unread = unread
        self.pinned = pinned
        self.daily = daily
        self.trash = trash
        self.kinds = kinds
        self.projects = projects
    }
}

/// `GET /artifacts`의 한 쪽.
public struct ArtifactPage: Sendable, Equatable, Codable {
    public struct Page: Sendable, Equatable, Codable {
        public var limit: Int
        public var after: String?
        public var bytesCapped: Bool

        public init(limit: Int, after: String? = nil, bytesCapped: Bool = false) {
            self.limit = limit
            self.after = after
            self.bytesCapped = bytesCapped
        }

        enum CodingKeys: String, CodingKey {
            case limit, after
            case bytesCapped = "bytes_capped"
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(limit, forKey: .limit)
            try c.encode(after, forKey: .after)
            try c.encode(bytesCapped, forKey: .bytesCapped)
        }
    }

    public var items: [Artifact]
    public var page: Page
    /// 거른 결과 전체 수.
    public var total: Int
    public var counts: ArtifactCounts
    public var collections: [ArtifactCollection]
    public var requests: [ArtifactRequest]

    public init(items: [Artifact], page: Page, total: Int, counts: ArtifactCounts = .init(),
                collections: [ArtifactCollection] = [], requests: [ArtifactRequest] = []) {
        self.items = items
        self.page = page
        self.total = total
        self.counts = counts
        self.collections = collections
        self.requests = requests
    }
}

/// 목록 조건.
public struct ArtifactQuery: Sendable, Equatable {
    public enum Scope: String, Sendable, CaseIterable { case unread, pinned, daily, trash }
    public enum Sort: String, Sendable, CaseIterable { case recent, oldest, title }

    public var projectID: String?
    /// 최대 100개.
    public var topicIDs: [String]
    public var kind: ArtifactKind?
    /// `nil`이면 지우지 않은 전체.
    public var scope: Scope?
    public var collectionID: String?
    public var search: String
    /// `search`와 함께만 보낸다: 이름이 검색어에 걸린 직원.
    public var profiles: [String]
    public var sort: Sort

    public init(projectID: String? = nil, topicIDs: [String] = [], kind: ArtifactKind? = nil, scope: Scope? = nil,
                collectionID: String? = nil, search: String = "", profiles: [String] = [], sort: Sort = .recent) {
        self.projectID = projectID
        self.topicIDs = topicIDs
        self.kind = kind
        self.scope = scope
        self.collectionID = collectionID
        self.search = search
        self.profiles = profiles
        self.sort = sort
    }

    /// 거르기도 검색도 없는 전체 보기인가(정렬은 상관없다).
    public var isUnfiltered: Bool {
        var plain = self
        plain.sort = .recent
        return plain == ArtifactQuery()
    }
}

public enum ArtifactBatchAction: String, Sendable, Codable {
    case open, pin, unpin, trash, restore, collect, uncollect, dismiss
}

/// 메시지 전송·주제 시작의 `artifact_context`.
public enum ArtifactContext: Sendable, Equatable, Encodable {
    case create
    case revise(artifactID: String, version: Int, quote: String?)

    enum CodingKeys: String, CodingKey {
        case mode, version, quote
        case artifactID = "artifact_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .create:
            try c.encode("create", forKey: .mode)
        case .revise(let artifactID, let version, let quote):
            try c.encode("revise", forKey: .mode)
            try c.encode(artifactID, forKey: .artifactID)
            try c.encode(version, forKey: .version)
            try c.encodeIfPresent(quote, forKey: .quote)
        }
    }
}

/// 직접 고치기 또는 되돌리기 한 번.
public enum ArtifactEdit: Sendable, Equatable {
    case content(String)
    case revert(to: Int)
}

/// 아티팩트 경로의 오류 코드(계약 12절). 옛 서버의 404(코드 없음)는 `nil`이다.
public enum ArtifactErrorCode: String, Sendable {
    case notFound = "artifact_not_found"
    case versionNotFound = "artifact_version_not_found"
    case collectionNotFound = "collection_not_found"
    case versionConflict = "artifact_version_conflict"
    case busy = "artifact_busy"
    case unavailable = "artifact_unavailable"
}

extension HejoError {
    public var artifactCode: ArtifactErrorCode? {
        guard case .http(_, let message) = self, let code = message.code else { return nil }
        return ArtifactErrorCode(rawValue: code)
    }
}

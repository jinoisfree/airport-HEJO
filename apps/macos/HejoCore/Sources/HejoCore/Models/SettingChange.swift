import Foundation

/// 헤드가 부탁받아 바꾼 설정 한 줄의 상태(계약 5절 `SettingChange`).
public enum SettingChangeState: String, Sendable, Codable {
    case waiting, sent, applied, denied, expired, stale, failed, unconfirmed, undone
    /// 이 앱이 모르는 상태. 단추 없는 줄로 보인다.
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// 헤드의 답 아래에 붙는 설정 줄. `cardID`가 같고 `waiting`인 줄들이 확인 카드 하나다.
public struct SettingChange: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var cardID: String?
    public var key: String
    public var label: String
    public var targetLabel: String
    public var beforeLabel: String
    public var afterLabel: String
    /// `server` 또는 `app`(맥 앱 설정).
    public var area: String
    public var state: SettingChangeState
    public var canUndo: Bool
    /// 카드를 누른 그 맥에서만 실행하는 줄.
    public var macOnly: Bool
    public var note: String?
    public var createdAt: String
    public var resolvedAt: String?

    public init(
        id: String, cardID: String? = nil, key: String, label: String, targetLabel: String = "",
        beforeLabel: String, afterLabel: String, area: String = "server", state: SettingChangeState,
        canUndo: Bool = false, macOnly: Bool = false, note: String? = nil, createdAt: String, resolvedAt: String? = nil
    ) {
        self.id = id
        self.cardID = cardID
        self.key = key
        self.label = label
        self.targetLabel = targetLabel
        self.beforeLabel = beforeLabel
        self.afterLabel = afterLabel
        self.area = area
        self.state = state
        self.canUndo = canUndo
        self.macOnly = macOnly
        self.note = note
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, key, label, area, state, note
        case cardID = "card_id"
        case targetLabel = "target_label"
        case beforeLabel = "before_label"
        case afterLabel = "after_label"
        case canUndo = "can_undo"
        case macOnly = "mac_only"
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        cardID = try c.decodeIfPresent(String.self, forKey: .cardID)
        key = try c.decode(String.self, forKey: .key)
        label = try c.decode(String.self, forKey: .label)
        targetLabel = try c.decode(String.self, forKey: .targetLabel)
        beforeLabel = try c.decode(String.self, forKey: .beforeLabel)
        afterLabel = try c.decode(String.self, forKey: .afterLabel)
        area = try c.decode(String.self, forKey: .area)
        state = try c.decode(SettingChangeState.self, forKey: .state)
        canUndo = try c.decode(Bool.self, forKey: .canUndo)
        macOnly = try c.decodeIfPresent(Bool.self, forKey: .macOnly) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        resolvedAt = try c.decodeIfPresent(String.self, forKey: .resolvedAt)
    }

    /// 계약 5절: `card_id`·`resolved_at`은 `null`로, `mac_only`·`note`는 있을 때만 싣는다.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(cardID, forKey: .cardID)
        try c.encode(key, forKey: .key)
        try c.encode(label, forKey: .label)
        try c.encode(targetLabel, forKey: .targetLabel)
        try c.encode(beforeLabel, forKey: .beforeLabel)
        try c.encode(afterLabel, forKey: .afterLabel)
        try c.encode(area, forKey: .area)
        try c.encode(state, forKey: .state)
        try c.encode(canUndo, forKey: .canUndo)
        if macOnly { try c.encode(true, forKey: .macOnly) }
        try c.encodeIfPresent(note, forKey: .note)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(resolvedAt, forKey: .resolvedAt)
    }
}

/// 카드 답과 되돌리기의 응답. 주제가 지워졌으면 `topic`은 `nil`.
public struct SettingChangeResult: Sendable, Equatable, Codable {
    public var changes: [SettingChange]
    public var topic: Topic?

    public init(changes: [SettingChange], topic: Topic? = nil) {
        self.changes = changes
        self.topic = topic
    }

    enum CodingKeys: String, CodingKey { case changes, topic }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(changes, forKey: .changes)
        try c.encode(topic, forKey: .topic)
    }
}

public enum SettingCardAction: String, Sendable, Codable { case apply, deny }

/// 이 맥에 바라는 값과 화면 열기 요청(계약 5절 `AppSettings`).
public struct AppSettings: Sendable, Equatable, Codable {
    public struct Wanted: Sendable, Equatable, Codable {
        public var value: JSONValue
        public var revision: Int
        public init(value: JSONValue, revision: Int) { self.value = value; self.revision = revision }
    }

    public struct Open: Sendable, Equatable, Codable {
        public var id: String
        /// `SettingsAnchor`의 이름.
        public var screen: String
        public var expiresAt: String
        public init(id: String, screen: String, expiresAt: String) {
            self.id = id; self.screen = screen; self.expiresAt = expiresAt
        }
        enum CodingKeys: String, CodingKey { case id, screen; case expiresAt = "expires_at" }
    }

    public var revision: Int
    public var values: [String: Wanted]
    public var open: Open?

    public init(revision: Int = 0, values: [String: Wanted] = [:], open: Open? = nil) {
        self.revision = revision
        self.values = values
        self.open = open
    }
}

/// `PUT /app-settings`의 본문: 이 맥의 지금 값과 적용 결과.
public struct AppSettingsReport: Sendable, Equatable, Codable {
    public struct Result: Sendable, Equatable, Codable {
        public var key: String
        public var revision: Int
        public var ok: Bool
        public var reason: String?
        public init(key: String, revision: Int, ok: Bool, reason: String? = nil) {
            self.key = key; self.revision = revision; self.ok = ok; self.reason = reason
        }
    }

    public var deviceID: String
    public var activeAt: String
    public var seenRevision: Int
    public var values: [String: JSONValue]
    public var results: [Result]
    /// 연 화면 요청의 id.
    public var opened: String?

    public init(
        deviceID: String, activeAt: String, seenRevision: Int, values: [String: JSONValue],
        results: [Result] = [], opened: String? = nil
    ) {
        self.deviceID = deviceID
        self.activeAt = activeAt
        self.seenRevision = seenRevision
        self.values = values
        self.results = results
        self.opened = opened
    }

    enum CodingKeys: String, CodingKey {
        case values, results, opened
        case deviceID = "device_id"
        case activeAt = "active_at"
        case seenRevision = "seen_revision"
    }
}

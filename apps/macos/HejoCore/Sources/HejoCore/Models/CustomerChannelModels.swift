import Foundation

// 계약 5절 10단계 리소스: CustomerChannel · TopicOrigin · CustomerCard.
// 출처(`source`)·종류(`kind`)는 문자열로 읽어 모르는 값도 디코드가 깨지지 않는다.
// 카드는 "모르는 type·kind·role·tone·키는 무시, 그릴 수 없으면 markdown으로 대신 보인다"(계약 5절)에 맞춰 관대하게 읽는다.

/// 고객 채널 출처 값(계약 5절 `CustomerChannel.sources`).
public enum CustomerSource {
    public static let instagram = "instagram"
    public static let naverTalk = "naver_talk"
    /// 연결에서 고를 수 있는 출처(계약 순서).
    public static let all = [instagram, naverTalk]

    /// 화면 표시 이름. 모르는 값은 원문 그대로.
    public static func displayName(for source: String) -> String {
        switch source {
        case instagram: return "인스타"
        case naverTalk: return "톡톡"
        default: return source
        }
    }
}

/// 프로젝트의 고객 채널 연결(`Project.customerChannel`, 연결이 없으면 `nil`).
public struct CustomerChannel: Sendable, Equatable, Codable {
    /// 그 프로젝트의 멤버인 직원 프로필(그 직원의 Hermes `state.db`에서 고객 세션을 찾는다).
    public var profile: String
    /// `instagram`·`naver_talk`의 비지 않은 부분집합(모르는 값이 와도 그대로 담는다).
    public var sources: [String]
    /// 연결 시점(계약 5절 `connected_at ts`, 서버가 정한 UTC `YYYY-MM-DDTHH:MM:SSZ`). 읽기 전용 값이며 요청 본문에는 없다.
    /// `connected_at`이 없는 옛 서버 응답도 디코드가 깨지지 않도록 옵셔널이다(없으면 `nil`, 인코드도 키를 생략한다).
    public var connectedAt: String?

    public init(profile: String, sources: [String], connectedAt: String? = nil) {
        self.profile = profile
        self.sources = sources
        self.connectedAt = connectedAt
    }

    enum CodingKeys: String, CodingKey {
        case profile, sources
        case connectedAt = "connected_at"
    }
}

/// 고객 채널에서 만든 주제의 출처(`Topic.origin`).
public struct TopicOrigin: Sendable, Equatable, Codable {
    /// 지금은 `"customer"`뿐. 모르는 값은 출처 표시 없는 일반 주제처럼 다룬다.
    public var kind: String
    /// `instagram`·`naver_talk`. 모르는 값은 글자 그대로 보인다.
    public var source: String
    /// 그 고객의 Hermes 세션 중 압축 계보의 뿌리 세션 id(불투명 문자열).
    public var hermesSessionID: String

    public init(kind: String, source: String, hermesSessionID: String) {
        self.kind = kind
        self.source = source
        self.hermesSessionID = hermesSessionID
    }

    enum CodingKeys: String, CodingKey {
        case kind, source
        case hermesSessionID = "hermes_session_id"
    }

    /// 출처 표시 이름: instagram → "인스타", naver_talk → "톡톡", 그 밖은 원문 값.
    public var sourceDisplayName: String { CustomerSource.displayName(for: source) }

    /// 고객 주제인가(`kind == "customer"`).
    public var isCustomer: Bool { kind == "customer" }
}

// MARK: - 카드

/// 카드 글 항목의 `role`. 모르는 값은 `nil`로 읽는다(화면은 본문처럼 그린다).
public enum CustomerCardTextRole: String, Sendable, Equatable {
    case caption, body, heading
}

/// 글·배지의 `tone`. 모르는 값은 `nil`로 읽는다(톤 없음).
public enum CustomerCardTone: String, Sendable, Equatable {
    case accent, warning, good, bad
}

/// 카드 한 구획(`Section`)의 항목(`Item`). `kind`로 가른다. 모르는 종류·깨진 항목은 `.unknown`(그리지 않는다).
public enum CustomerCardElement: Sendable, Equatable, Codable {
    case text(role: CustomerCardTextRole?, text: String, tone: CustomerCardTone?)
    case badge(text: String, tone: CustomerCardTone?)
    case divider
    /// 모르는 `kind`이거나 필수 값이 없는 항목. 그리지 않고 건너뛴다.
    case unknown

    enum CodingKeys: String, CodingKey { case kind, role, text, tone }

    public init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self),
            let kind = try? c.decode(String.self, forKey: .kind)
        else {
            self = .unknown
            return
        }
        let tone = (try? c.decodeIfPresent(String.self, forKey: .tone)).flatMap { $0 }.flatMap(CustomerCardTone.init(rawValue:))
        switch kind {
        case "text":
            guard let text = try? c.decode(String.self, forKey: .text) else { self = .unknown; return }
            let role = (try? c.decodeIfPresent(String.self, forKey: .role)).flatMap { $0 }.flatMap(CustomerCardTextRole.init(rawValue:))
            self = .text(role: role, text: text, tone: tone)
        case "badge":
            guard let text = try? c.decode(String.self, forKey: .text) else { self = .unknown; return }
            self = .badge(text: text, tone: tone)
        case "divider":
            self = .divider
        default:
            self = .unknown
        }
    }

    /// 모르는 값(`role`·`tone`이 `nil`)은 키를 생략한다. `.unknown`은 `{"kind":"unknown"}`으로 내보낸다(서버로 보내는 값이 아니다).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let role, let text, let tone):
            try c.encode("text", forKey: .kind)
            try c.encodeIfPresent(role?.rawValue, forKey: .role)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(tone?.rawValue, forKey: .tone)
        case .badge(let text, let tone):
            try c.encode("badge", forKey: .kind)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(tone?.rawValue, forKey: .tone)
        case .divider:
            try c.encode("divider", forKey: .kind)
        case .unknown:
            try c.encode("unknown", forKey: .kind)
        }
    }

    /// 그릴 수 있는 항목인가(`.unknown`이 아니다).
    public var isKnown: Bool {
        if case .unknown = self { return false }
        return true
    }
}

/// 카드의 한 구획. `layout`이 `"row"`면 항목을 가로로 늘어놓고 없으면 세로다.
public struct CustomerCardSection: Sendable, Equatable, Codable {
    /// 없거나 `"row"`(모르는 값은 그대로 담고 `isRow`가 아닌 것으로 본다).
    public var layout: String?
    public var items: [CustomerCardElement]

    public init(layout: String? = nil, items: [CustomerCardElement]) {
        self.layout = layout
        self.items = items
    }

    enum CodingKeys: String, CodingKey { case layout, items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layout = (try? c.decodeIfPresent(String.self, forKey: .layout)).flatMap { $0 }
        items = (try? c.decodeIfPresent([CustomerCardElement].self, forKey: .items)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(layout, forKey: .layout)
        try c.encode(items, forKey: .items)
    }

    /// 가로로 늘어놓는 구획인가.
    public var isRow: Bool { layout == "row" }

    /// 그릴 수 있는 항목만(모르는 종류는 뺀다).
    public var knownItems: [CustomerCardElement] { items.filter(\.isKnown) }
}

/// `cards`의 카드 하나. `type`이 `"composed"`가 아니면 `.unknown`.
public enum CustomerCardBlock: Sendable, Equatable, Codable {
    case composed(sections: [CustomerCardSection])
    case unknown

    enum CodingKeys: String, CodingKey { case type, sections }

    public init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self),
            (try? c.decode(String.self, forKey: .type)) == "composed"
        else {
            self = .unknown
            return
        }
        self = .composed(sections: (try? c.decodeIfPresent([CustomerCardSection].self, forKey: .sections)) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .composed(let sections):
            try c.encode("composed", forKey: .type)
            try c.encode(sections, forKey: .sections)
        case .unknown:
            try c.encode("unknown", forKey: .type)
        }
    }

    /// 구획들(`.unknown`이면 빈 배열).
    public var sections: [CustomerCardSection] {
        if case .composed(let sections) = self { return sections }
        return []
    }
}

/// 고객 채널이 붙인 카드 보드 `{cards, next, markdown}`(`Message.card`). 플러그인이 고치지 않고 전달한 값이다.
/// 디코드는 관대하다: 모르는 키는 무시하고, 깨진 `cards` 원소는 `.unknown`, 없는 `next`·`markdown`은 `[]`·`""`.
public struct CustomerCard: Sendable, Equatable, Codable {
    public var cards: [CustomerCardBlock]
    /// 카드 아래 버튼 글자(0개 이상). 버튼을 누르면 그 글자를 그대로 사용자 메시지로 보낸다.
    public var next: [String]
    /// 카드를 그릴 수 없을 때 대신 보이는 글(가져온 메시지의 `text`와 같다).
    public var markdown: String

    public init(cards: [CustomerCardBlock], next: [String] = [], markdown: String = "") {
        self.cards = cards
        self.next = next
        self.markdown = markdown
    }

    enum CodingKeys: String, CodingKey { case cards, next, markdown }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cards = (try? c.decodeIfPresent([CustomerCardBlock].self, forKey: .cards)) ?? []
        // `next`에 문자열이 아닌 원소가 섞여 있으면 그 원소만 버린다.
        if let raw = try? c.decodeIfPresent([JSONValue].self, forKey: .next) {
            next = raw.compactMap(\.stringValue)
        } else {
            next = []
        }
        markdown = (try? c.decodeIfPresent(String.self, forKey: .markdown)) ?? ""
    }

    /// 그릴 수 있는 카드가 하나라도 있는가(`composed`이고 알려진 항목이 있는 구획이 있다).
    /// `false`이면 화면은 `markdown`을 글로 보여 준다.
    public var isDrawable: Bool {
        cards.contains { block in block.sections.contains { !$0.knownItems.isEmpty } }
    }
}

// MARK: - 편의 API(화면이 쓴다)

extension Message {
    /// 고객 채널 카드가 붙은 메시지인가.
    public var isCustomerCard: Bool { card != nil }

    /// 주제 메시지 배열에서 **마지막 메시지가 카드이면 그 카드의 `next`, 아니면 빈 배열**.
    /// 마지막 카드 뒤에 메시지가 생기면 이전 카드의 버튼은 꺼진다(계약 6절). 배열은 `seq` 순서(마지막 원소가 가장 큰 `seq`)로 본다.
    public static func lastCardNextButtons(in messages: [Message]) -> [String] {
        guard let last = messages.max(by: { $0.seq < $1.seq }), let card = last.card else { return [] }
        return card.next
    }
}

extension Topic {
    /// 고객 채널에서 만든 주제인가(`origin.kind == "customer"`). 모르는 `kind`는 일반 주제다.
    public var isCustomer: Bool { origin?.kind == "customer" }
}

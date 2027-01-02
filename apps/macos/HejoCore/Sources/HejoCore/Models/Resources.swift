import Foundation
import os

// 계약 5절 리소스. `Topic.waiting_on`(없으면 키 생략) 말고는 모든 필드가 항상 존재하고 값이 없으면 null이다.
// 그래서 선택 값은 직접 encode해 `null`을 그대로 다시 내보낸다(예시와 같은 JSON을 되돌려 만들 수 있다).
// 디코드 때 모르는 키는 무시한다.

/// 시각은 UTC ISO-8601 문자열이다(`2026-01-01T00:00:00Z`). 왕복 보존을 위해 문자열로 두고 변환 함수를 준다.
public enum Timestamp {
    /// 해석기를 만드는 값이 해석보다 훨씬 비싸 한 번만 만든다. 여러 스레드가 함께 써도 된다는 보장이 문서에 없어 잠그고 쓴다.
    private static let parsers = OSAllocatedUnfairLock(uncheckedState: [
        parser([.withInternetDateTime]), parser([.withInternetDateTime, .withFractionalSeconds]),
    ])

    private static func parser(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }

    public static func date(from string: String) -> Date? {
        parsers.withLockUnchecked { parsers in
            for parser in parsers {
                if let date = parser.date(from: string) { return date }
            }
            return nil
        }
    }
}

// MARK: - Member / Project

public struct Member: Sendable, Equatable, Codable, Identifiable {
    public var profile: String
    public var displayName: String
    public var role: String?
    public var status: MemberStatus
    public var joinedAt: String
    /// 이 프로젝트에서 이 직원이 끝낸 답의 수. 키가 없는 응답(이전 서버)은 0이다.
    public var replyCount: Int

    public var id: String { profile }

    public init(
        profile: String, displayName: String, role: String? = nil, status: MemberStatus, joinedAt: String, replyCount: Int = 0
    ) {
        self.profile = profile
        self.displayName = displayName
        self.role = role
        self.status = status
        self.joinedAt = joinedAt
        self.replyCount = replyCount
    }

    enum CodingKeys: String, CodingKey {
        case profile, role, status
        case displayName = "display_name"
        case joinedAt = "joined_at"
        case replyCount = "reply_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(String.self, forKey: .profile)
        displayName = try c.decode(String.self, forKey: .displayName)
        role = try c.decodeIfPresent(String.self, forKey: .role)
        status = try c.decode(MemberStatus.self, forKey: .status)
        joinedAt = try c.decode(String.self, forKey: .joinedAt)
        replyCount = try c.decodeIfPresent(Int.self, forKey: .replyCount) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(role, forKey: .role)
        try c.encode(status, forKey: .status)
        try c.encode(joinedAt, forKey: .joinedAt)
        try c.encode(replyCount, forKey: .replyCount)
    }
}

/// 프로젝트 종류(`Project.kind`, V7.4). `finance`는 내장 금융 공간, `head`는 관제실(V7.6) 하나뿐이다.
/// 키가 없는 옛 응답과 모르는 값은 `general`로 읽는다.
public enum ProjectKind: String, Sendable, Codable, CaseIterable {
    case general, finance, head

    /// 서버가 만드는 내장 공간(GATES 목록에 나오지 않고 일반 프로젝트 경로로 바꿀 수 없다).
    public var isBuiltIn: Bool { self != .general }

    public init(from decoder: Decoder) throws {
        self = ProjectKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .general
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
    /// 프로젝트 작업 폴더(서버의 절대 경로, `~` 펼친 값). 키가 없는 응답은 `""`.
    public var workspacePath: String
    /// 고객 채널 연결(10단계). 연결이 없거나 키가 없는 응답은 `nil`.
    public var customerChannel: CustomerChannel?
    /// 종류(V7.4). `finance`는 내장 금융 공간이고 일반 프로젝트 목록에 보이지 않는다. 키가 없는 응답은 `general`.
    public var kind: ProjectKind

    public init(
        id: String, name: String, description: String = "", leadProfile: String? = nil,
        status: ProjectStatus, topicCount: Int, members: [Member] = [],
        createdAt: String, updatedAt: String, workspacePath: String = "",
        customerChannel: CustomerChannel? = nil, kind: ProjectKind = .general
    ) {
        self.kind = kind
        self.id = id
        self.name = name
        self.description = description
        self.leadProfile = leadProfile
        self.status = status
        self.topicCount = topicCount
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.workspacePath = workspacePath
        self.customerChannel = customerChannel
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, status, members, kind
        case customerChannel = "customer_channel"
        case leadProfile = "lead_profile"
        case topicCount = "topic_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case workspacePath = "workspace_path"
    }

    /// `workspace_path` 키가 없는 응답(이전 서버)은 `""`로 읽는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decode(String.self, forKey: .description)
        leadProfile = try c.decodeIfPresent(String.self, forKey: .leadProfile)
        status = try c.decode(ProjectStatus.self, forKey: .status)
        topicCount = try c.decode(Int.self, forKey: .topicCount)
        members = try c.decode([Member].self, forKey: .members)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath) ?? ""
        customerChannel = try c.decodeIfPresent(CustomerChannel.self, forKey: .customerChannel)
        kind = try c.decodeIfPresent(ProjectKind.self, forKey: .kind) ?? .general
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
        try c.encode(workspacePath, forKey: .workspacePath)
        try c.encode(customerChannel, forKey: .customerChannel)
        try c.encode(kind, forKey: .kind)
    }
}

/// `GET /fs/complete`의 폴더 하나(이름과 `~`를 펼친 절대 경로).
public struct FSEntry: Sendable, Codable, Equatable {
    public var name: String
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// `GET /fs/complete?path=` 응답: 접두의 부모 폴더 안에서 이름이 접두 끝 부분으로 시작하는 폴더들(최대 20개, 이름순).
public struct FSCompletion: Sendable, Codable, Equatable {
    /// 요청한 값 그대로.
    public var path: String
    public var items: [FSEntry]
    /// 20개를 넘어 잘렸으면 `true`.
    public var truncated: Bool

    public init(path: String, items: [FSEntry] = [], truncated: Bool = false) {
        self.path = path
        self.items = items
        self.truncated = truncated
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
    public var subtasks: TopicSubtasks?
    /// 관제실 후속 주제의 실시간 생성 이벤트에만 오는 이전 주제 ID.
    public var continuedFrom: String?
    public var id: String
    public var projectID: String
    public var title: String
    public var flightNo: Int
    /// 전체 편명(예: `HJ108`). 탑승권 머리와 도움말에는 항상 이 값을 쓴다.
    public var flightCode: String
    public var status: TopicStatus
    public var archived: Bool
    /// 고정한 순서. 고정하지 않았거나 이전 서버이면 키가 없다.
    public var pinOrder: Int?
    /// 주제 묶음의 소속. 묶지 않는 주제(시크릿·고객·금융)이거나 이전 서버이면 키가 없어 `nil`이다.
    public var membership: TopicMembership?
    /// 이 주제에 (주제, 직원) 세션이 있는 프로필(처음 받은 순서).
    public var agents: [String]
    /// 다음 멘션 없는 메시지를 받을 직원('받는 직원 표시').
    public var defaultRecipient: DefaultRecipient?
    /// 이 주제의 대기 중인 허락·질문 수.
    public var pendingCount: Int
    public var createdAt: String
    public var updatedAt: String
    public var lastMessageAt: String?
    /// 고객 채널에서 만든 주제의 출처(10단계). 그 밖의 주제는 `nil`.
    public var origin: TopicOrigin?
    /// 이 헤드 주제와 짝인 AI 개발실 작업. 짝이 없거나, 키가 없는 응답(이전 서버)이거나, 읽지 못하면 `nil`.
    public var devLink: DevLink?
    /// 이 주제에서 헤드가 맡기고 결과를 기다리는 직원(맡긴 순서). 없으면 빈 목록이고, 다시 내보낼 때 키를 생략한다.
    public var waitingOn: [WaitingOn]
    /// 이 주제에 사용자를 기다리는 설정 확인 카드가 있다. 거짓이면 키가 없다.
    public var settingWaiting: Bool
    /// 맥 앱이 `GET /app-settings`를 읽을 일이 있다. 거짓이면 키가 없다.
    public var appRequest: Bool
    /// 이 헤드 대화에 보여 준, 지금 유효한 푸시 승인 기록. 없으면 빈 목록이고, 다시 내보낼 때 키를 생략한다.
    /// 모르는 키가 든 기록은 서버와 같은 지문을 낼 수 없어 싣지 않는다(서명할 수 없다).
    public var offers: [StudioApproval]
    /// 승인 번호마다 그 기록을 보여 준 안내 글의 id. 없거나 읽지 못하면 빈 값이고, 다시 내보낼 때 키를 생략한다.
    public var offerMessages: [String: String]
    /// 이 주제의 글로 지시한 푸시가 서명을 기다린다. 없거나 읽지 못하면 `nil`.
    public var signRequest: StudioSignRequest?
    /// 시크릿 대화(새로 기억하지 않고, 지우면 Hermes 기록까지 지운다). 만든 뒤 바뀌지 않는다. 거짓이면 키가 없다.
    public var secret: Bool

    public init(
        id: String, projectID: String, title: String, flightNo: Int, flightCode: String,
        status: TopicStatus, archived: Bool = false, agents: [String] = [],
        defaultRecipient: DefaultRecipient? = nil, pendingCount: Int = 0,
        createdAt: String, updatedAt: String, lastMessageAt: String? = nil,
        origin: TopicOrigin? = nil, devLink: DevLink? = nil, waitingOn: [WaitingOn] = [],
        settingWaiting: Bool = false, appRequest: Bool = false,
        offers: [StudioApproval] = [], offerMessages: [String: String] = [:], signRequest: StudioSignRequest? = nil,
        secret: Bool = false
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
        self.origin = origin
        self.devLink = devLink
        self.waitingOn = waitingOn
        self.settingWaiting = settingWaiting
        self.appRequest = appRequest
        self.offers = offers
        self.offerMessages = offerMessages
        self.signRequest = signRequest
        self.secret = secret
    }

    /// 글자판 5칸 표시 문자열. `flightNo`가 1보다 작은 비정상 값이면 `FlightNumber.invalidBoardText`.
    public var flightBoardText: String {
        FlightNumber(number: flightNo)?.boardText ?? FlightNumber.invalidBoardText
    }

    enum CodingKeys: String, CodingKey {
        case id, title, status, archived, agents, secret, subtasks
        case continuedFrom = "continued_from"
        case pinOrder = "pin_order"
        case groupID = "group_id"
        case projectID = "project_id"
        case flightNo = "flight_no"
        case flightCode = "flight_code"
        case defaultRecipient = "default_recipient"
        case pendingCount = "pending_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case lastMessageAt = "last_message_at"
        case origin
        case devLink = "dev_link"
        case waitingOn = "waiting_on"
        case settingWaiting = "setting_waiting"
        case appRequest = "app_request"
        case offers
        case offerMessages = "offer_messages"
        case signRequest = "sign_request"
    }

    /// `origin`·`dev_link` 키가 없는 응답(이전 서버)은 `nil`, `waiting_on`이 없으면 빈 목록으로 읽는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tasks = try? c.decode(TopicSubtasks.self, forKey: .subtasks)
        subtasks = tasks?.items.isEmpty == false ? tasks : nil
        continuedFrom = try? c.decode(String.self, forKey: .continuedFrom)
        id = try c.decode(String.self, forKey: .id)
        projectID = try c.decode(String.self, forKey: .projectID)
        title = try c.decode(String.self, forKey: .title)
        flightNo = try c.decode(Int.self, forKey: .flightNo)
        flightCode = try c.decode(String.self, forKey: .flightCode)
        status = try c.decode(TopicStatus.self, forKey: .status)
        archived = try c.decode(Bool.self, forKey: .archived)
        pinOrder = try c.decodeIfPresent(Int.self, forKey: .pinOrder)
        membership = c.contains(.groupID) ? TopicMembership(groupID: try c.decodeIfPresent(String.self, forKey: .groupID)) : nil
        agents = try c.decode([String].self, forKey: .agents)
        defaultRecipient = try c.decodeIfPresent(DefaultRecipient.self, forKey: .defaultRecipient)
        pendingCount = try c.decode(Int.self, forKey: .pendingCount)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        lastMessageAt = try c.decodeIfPresent(String.self, forKey: .lastMessageAt)
        origin = try c.decodeIfPresent(TopicOrigin.self, forKey: .origin)
        // 관대하게 읽는다: 객체를 읽지 못해도 `nil`이고 주제 읽기는 실패하지 않는다.
        devLink = (try? c.decodeIfPresent(DevLink.self, forKey: .devLink)).flatMap { $0 }
        waitingOn = (try? c.decodeIfPresent([Lenient<WaitingOn>].self, forKey: .waitingOn))?.compactMap(\.value) ?? []
        settingWaiting = try c.decodeIfPresent(Bool.self, forKey: .settingWaiting) ?? false
        appRequest = try c.decodeIfPresent(Bool.self, forKey: .appRequest) ?? false
        offers = (try? c.decodeIfPresent([Lenient<StudioApproval>].self, forKey: .offers))?.compactMap(\.value) ?? []
        offerMessages = (try? c.decodeIfPresent([String: String].self, forKey: .offerMessages)).flatMap { $0 } ?? [:]
        signRequest = (try? c.decodeIfPresent(StudioSignRequest.self, forKey: .signRequest)).flatMap { $0 }
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(subtasks, forKey: .subtasks)
        try c.encodeIfPresent(continuedFrom, forKey: .continuedFrom)
        try c.encode(id, forKey: .id)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(title, forKey: .title)
        try c.encode(flightNo, forKey: .flightNo)
        try c.encode(flightCode, forKey: .flightCode)
        try c.encode(status, forKey: .status)
        try c.encode(archived, forKey: .archived)
        try c.encodeIfPresent(pinOrder, forKey: .pinOrder)
        if let membership { try c.encode(membership.groupID, forKey: .groupID) }
        try c.encode(agents, forKey: .agents)
        try c.encode(defaultRecipient, forKey: .defaultRecipient)
        try c.encode(pendingCount, forKey: .pendingCount)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(lastMessageAt, forKey: .lastMessageAt)
        try c.encode(origin, forKey: .origin)
        try c.encode(devLink, forKey: .devLink)
        if !waitingOn.isEmpty { try c.encode(waitingOn, forKey: .waitingOn) }
        if settingWaiting { try c.encode(true, forKey: .settingWaiting) }
        if appRequest { try c.encode(true, forKey: .appRequest) }
        if !offers.isEmpty { try c.encode(offers, forKey: .offers) }
        if !offerMessages.isEmpty { try c.encode(offerMessages, forKey: .offerMessages) }
        try c.encodeIfPresent(signRequest, forKey: .signRequest)
        if secret { try c.encode(true, forKey: .secret) }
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

/// 도구 앞의 표시 전용 글. 본문에 이미 있는 글만 앞에서 한 번 뺀다.
public struct MessagePrelude: Sendable, Equatable, Codable {
    public let index: Int
    public let text: String
    public let inText: Bool

    enum CodingKeys: String, CodingKey {
        case index, text
        case inText = "in_text"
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
    /// 끼워 넣기 전에 이미 공개한 글. 같은 전달의 완료·평가 대상에서 제외한다.
    public var replyPart = false
    public var preludes: [MessagePrelude]?
    public var state: MessageState
    /// 사용자 메시지의 받는 직원들(직원 답이면 `nil`).
    public var recipients: [String]?
    /// 그 답을 만드는 동안 사용자가 허락한 일이 있으면 `true`(CLEARED 도장).
    public var cleared: Bool
    public var error: ItemError?
    public var createdAt: String
    public var completedAt: String?
    /// 직원 답이 한 일(도구·스킬·생각), 시작 시각 순, 최대 `ContractConstants.activitiesMax`개. 직원 답이 아니면 `[]`.
    public var activities: [Activity]
    /// 활동이 50개를 넘어 오래된 것을 버렸으면 `true`.
    public var activitiesTruncated: Bool
    /// 고객 채널이 붙인 카드(10단계). 가져온 직원 메시지 중 카드가 있는 것만 채워지고 나머지는 `nil`(카드를 읽지 못해도 `nil`, `text`가 대신 보인다).
    public var card: CustomerCard?
    /// 사용자 첨부(전송 순서) 또는 완료된 헤드 답의 검색 결과 사진 한 장. 첨부가 없거나 이전 서버 응답이면 nil.
    public var attachments: [Attachment]?
    /// 헤드가 연결한 사용자 글의 연결 표시(V7.5). 그 밖의 메시지와 키가 없는 옛 응답은 `nil`.
    public var route: MessageRoute?
    /// 헤드의 답에 붙는 위임 줄(V7.7). 그 밖의 메시지와 키가 없는 옛 응답은 `nil`.
    public var delegations: [DelegationLink]?
    /// 후속 전달의 직원 답이면 `true`(계약 5절 `follow_up`). 실패해도 '다시 시도'를 보이지 않는다. 키가 없으면 `false`.
    public var followUp: Bool
    /// 음성대화로 보낸 글과 그 답의 표시. 그 밖의 메시지는 `nil`.
    public var voice: MessageVoice?
    /// 그 답에서 저장된 아티팩트(답에 나온 순서). 없거나 키가 없는 옛 응답은 `nil`.
    public var artifacts: [MessageArtifact]?
    /// 예약 결과로 들어온 글의 표시. 그 밖의 메시지는 `nil`.
    public var schedule: MessageSchedule?
    /// 헤드가 이 답에서 바꾸거나 카드로 물은 설정(만든 순서). 없거나 읽지 못하면 `nil`.
    public var settingChanges: [SettingChange]?
    /// 헤드가 이 답에서 만든 문자 확인 카드(만든 순서). 없거나 읽지 못하면 `nil`.
    public var smsCards: [SmsCard]?
    /// 완료된 직원 글에 붙은 고르기 카드. 이전 서버 응답에서는 두 필드를 모두 생략한다.
    public var choiceCards: [ChoiceCard]?
    /// 선택으로 생긴 사용자 글과 그 직원 답. 실패해도 다시 시도할 수 없다.
    public var choiceReply: Bool
    public var rating: AnswerRating? {
        didSet { ratingProvided = true }
    }
    /// 이전 서버·이벤트의 필드 생략과 명시적 미평가(null)를 구분한다.
    public private(set) var ratingProvided: Bool

    public init(
        id: String, topicID: String, seq: Int, authorKind: AuthorKind,
        authorProfile: String? = nil, deliveryID: String? = nil, text: String,
        state: MessageState, recipients: [String]? = nil, cleared: Bool = false,
        error: ItemError? = nil, createdAt: String, completedAt: String? = nil,
        activities: [Activity] = [], activitiesTruncated: Bool = false,
        card: CustomerCard? = nil, attachments: [Attachment]? = nil,
        route: MessageRoute? = nil, delegations: [DelegationLink]? = nil, followUp: Bool = false,
        rating: AnswerRating? = nil, voice: MessageVoice? = nil, artifacts: [MessageArtifact]? = nil,
        schedule: MessageSchedule? = nil, settingChanges: [SettingChange]? = nil, smsCards: [SmsCard]? = nil,
        choiceCards: [ChoiceCard]? = nil, choiceReply: Bool = false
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
        self.activities = activities
        self.activitiesTruncated = activitiesTruncated
        self.card = card
        self.attachments = attachments
        self.route = route
        self.delegations = delegations
        self.followUp = followUp
        self.voice = voice
        self.artifacts = artifacts
        self.schedule = schedule
        self.settingChanges = settingChanges
        self.smsCards = smsCards
        self.choiceCards = choiceCards
        self.choiceReply = choiceReply
        self.rating = rating
        self.ratingProvided = rating != nil
    }

    enum CodingKeys: String, CodingKey {
        case id, seq, text, state, recipients, cleared, error, activities, card, attachments, route, delegations, voice
        case rating, artifacts, schedule, preludes
        case topicID = "topic_id"
        case authorKind = "author_kind"
        case authorProfile = "author_profile"
        case deliveryID = "delivery_id"
        case createdAt = "created_at"
        case completedAt = "completed_at"
        case activitiesTruncated = "activities_truncated"
        case replyPart = "reply_part"
        case followUp = "follow_up"
        case settingChanges = "setting_changes"
        case smsCards = "sms_cards"
        case choiceCards = "choice_cards"
        case choiceReply = "choice_reply"
    }

    /// `activities`·`activities_truncated` 키가 없는 응답(이전 서버)도 `[]`/`false`로 읽는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        topicID = try c.decode(String.self, forKey: .topicID)
        seq = try c.decode(Int.self, forKey: .seq)
        authorKind = try c.decode(AuthorKind.self, forKey: .authorKind)
        authorProfile = try c.decodeIfPresent(String.self, forKey: .authorProfile)
        deliveryID = try c.decodeIfPresent(String.self, forKey: .deliveryID)
        text = try c.decode(String.self, forKey: .text)
        replyPart = try c.decodeIfPresent(Bool.self, forKey: .replyPart) ?? false
        preludes = try? c.decode([MessagePrelude].self, forKey: .preludes)
        state = try c.decode(MessageState.self, forKey: .state)
        recipients = try c.decodeIfPresent([String].self, forKey: .recipients)
        cleared = try c.decode(Bool.self, forKey: .cleared)
        error = try c.decodeIfPresent(ItemError.self, forKey: .error)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        completedAt = try c.decodeIfPresent(String.self, forKey: .completedAt)
        activities = try c.decodeIfPresent([Activity].self, forKey: .activities) ?? []
        activitiesTruncated = try c.decodeIfPresent(Bool.self, forKey: .activitiesTruncated) ?? false
        // 카드는 관대하게 읽는다: `card` 키가 없거나 `null`이면 `nil`, 객체가 아니면 `nil`(그래도 메시지는 `text`로 보인다).
        card = (try? c.decodeIfPresent(CustomerCard.self, forKey: .card)).flatMap { $0 }
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments)
        route = try c.decodeIfPresent(MessageRoute.self, forKey: .route)
        delegations = try c.decodeIfPresent([DelegationLink].self, forKey: .delegations)
        followUp = try c.decodeIfPresent(Bool.self, forKey: .followUp) ?? false
        voice = try c.decodeIfPresent(MessageVoice.self, forKey: .voice)
        artifacts = try c.decodeIfPresent([MessageArtifact].self, forKey: .artifacts)
        schedule = try c.decodeIfPresent(MessageSchedule.self, forKey: .schedule)
        // 설정 줄과 문자 카드는 덧붙임이라 읽지 못해도 메시지는 보인다.
        settingChanges = (try? c.decodeIfPresent([SettingChange].self, forKey: .settingChanges)).flatMap { $0 }
        smsCards = (try? c.decodeIfPresent([SmsCard].self, forKey: .smsCards)).flatMap { $0 }
        // 한 카드가 깨져도 같은 글과 나머지 카드는 읽는다. 번호가 겹치면 선택 대상을 알 수 없다.
        if authorKind == .agent, state == .completed,
           let cards = (try? c.decodeIfPresent([Lenient<ChoiceCard>].self, forKey: .choiceCards))?.compactMap(\.value),
           !cards.isEmpty, Set(cards.map(\.id)).count == cards.count {
            choiceCards = cards
        }
        // 손상된 선택 표시를 일반 답으로 잘못 읽고 재시도를 허용하지 않는다.
        choiceReply = c.contains(.choiceReply) && ((try? c.decode(Bool.self, forKey: .choiceReply)) ?? true)
        rating = try c.decodeIfPresent(AnswerRating.self, forKey: .rating)
        ratingProvided = c.contains(.rating)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(seq, forKey: .seq)
        try c.encode(authorKind, forKey: .authorKind)
        try c.encode(authorProfile, forKey: .authorProfile)
        try c.encode(deliveryID, forKey: .deliveryID)
        if replyPart { try c.encode(true, forKey: .replyPart) }
        try c.encodeIfPresent(preludes, forKey: .preludes)
        try c.encode(text, forKey: .text)
        try c.encode(state, forKey: .state)
        try c.encode(recipients, forKey: .recipients)
        try c.encode(cleared, forKey: .cleared)
        try c.encode(error, forKey: .error)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(completedAt, forKey: .completedAt)
        try c.encode(activities, forKey: .activities)
        try c.encode(activitiesTruncated, forKey: .activitiesTruncated)
        try c.encode(card, forKey: .card)
        if let attachments, !attachments.isEmpty {
            try c.encode(attachments, forKey: .attachments)
        }
        // 연결된 글이 아니면 키를 내지 않는다(계약 5절: `null`로 보내지 않는다).
        try c.encodeIfPresent(route, forKey: .route)
        try c.encodeIfPresent(voice, forKey: .voice)
        if ratingProvided { try c.encode(rating, forKey: .rating) }
        if let delegations, !delegations.isEmpty {
            try c.encode(delegations, forKey: .delegations)
        }
        // 후속 답이 아니면 키를 내지 않는다(계약 5절: `false`·`null`로 보내지 않는다).
        if followUp { try c.encode(true, forKey: .followUp) }
        if let artifacts, !artifacts.isEmpty {
            try c.encode(artifacts, forKey: .artifacts)
        }
        try c.encodeIfPresent(schedule, forKey: .schedule)
        if let settingChanges, !settingChanges.isEmpty { try c.encode(settingChanges, forKey: .settingChanges) }
        if let smsCards, !smsCards.isEmpty { try c.encode(smsCards, forKey: .smsCards) }
        if let choiceCards, !choiceCards.isEmpty { try c.encode(choiceCards, forKey: .choiceCards) }
        if choiceReply { try c.encode(true, forKey: .choiceReply) }
    }
}

/// 메시지의 연결 표시 `route`(V7.5): 헤드가 도구 `connect`로 만든 사용자 글에만 있다.
public struct MessageRoute: Sendable, Equatable, Codable {
    /// 연결한 헤드 프로필.
    public var headProfile: String
    /// 헤드가 답하던 원래 주제와 사용자 글.
    public var originTopicID: String
    public var originMessageID: String
    /// 본문을 누가 썼는가(V7.7). `"head"`면 헤드가 대신 쓴 지시문, 키가 없으면(`nil`) 사용자 원문 그대로.
    public var authored: String?

    /// 헤드가 대신 쓴 지시문인가.
    public var isHeadAuthored: Bool { authored == "head" }

    public init(headProfile: String, originTopicID: String, originMessageID: String, authored: String? = nil) {
        self.headProfile = headProfile
        self.originTopicID = originTopicID
        self.originMessageID = originMessageID
        self.authored = authored
    }

    enum CodingKeys: String, CodingKey {
        case authored
        case headProfile = "head_profile"
        case originTopicID = "origin_topic_id"
        case originMessageID = "origin_message_id"
    }
}

/// 헤드의 답에 붙는 위임 줄 하나(V7.7, 계약 5절 `Message.delegations`).
public struct DelegationLink: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// `"sent"`(그 답의 전달 중에 넘김) 또는 `"report"`(그 답이 이 위임의 보고). 모르는 값은 글자 그대로 둔다.
    public var role: String
    public var profile: String
    public var projectID: String
    public var topicID: String
    public var flightCode: String
    public var title: String
    /// 결제 후 화면 첨부 id(`report` 줄에만, 카드 입력을 허용한 위임에서 찍은 화면이 있을 때만). 사진은 그 답의 주제에서 읽는다.
    public var screenAttachmentID: String?

    public var isReport: Bool { role == "report" }

    public init(id: String, role: String, profile: String, projectID: String, topicID: String, flightCode: String, title: String,
                screenAttachmentID: String? = nil) {
        self.id = id
        self.role = role
        self.profile = profile
        self.projectID = projectID
        self.topicID = topicID
        self.flightCode = flightCode
        self.title = title
        self.screenAttachmentID = screenAttachmentID
    }

    enum CodingKeys: String, CodingKey {
        case id, role, profile, title
        case projectID = "project_id"
        case topicID = "topic_id"
        case flightCode = "flight_code"
        case screenAttachmentID = "screen_attachment_id"
    }
}

/// 대기 항목의 원래 주제(V7.7, 계약 5절 `Pending.origin`): 헤드가 넘긴 글의 전달에서 생긴 대기에만 있다.
public struct PendingOrigin: Sendable, Equatable, Codable {
    public var topicID: String
    public var projectID: String
    public var messageID: String

    public init(topicID: String, projectID: String, messageID: String) {
        self.topicID = topicID
        self.projectID = projectID
        self.messageID = messageID
    }

    enum CodingKeys: String, CodingKey {
        case topicID = "topic_id"
        case projectID = "project_id"
        case messageID = "message_id"
    }
}

// MARK: - 활동 · 첨부 · 중단

public enum ActivityKind: String, Sendable, Codable, Equatable { case tool, skill, thinking }

public enum ActivityState: String, Sendable, Codable, Equatable { case running, done, failed }

/// 직원이 답하는 동안 한 일 하나(도구·스킬·생각). 같은 `id`의 갱신은 같은 활동이다(`ActivityMerge`).
/// 도구 인자 원문은 없다(`context`만, 최대 `ContractConstants.activityContextMax`자).
public struct Activity: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var kind: ActivityKind
    public var name: String
    public var label: String
    public var context: String?
    public var state: ActivityState
    public var startedAt: String
    public var endedAt: String?

    public init(
        id: String, kind: ActivityKind, name: String, label: String, context: String? = nil,
        state: ActivityState, startedAt: String, endedAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.label = label
        self.context = context
        self.state = state
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, name, label, context, state
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }

    /// 모든 키를 항상 낸다(`context`·`ended_at`은 없으면 `null`).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(label, forKey: .label)
        try c.encode(context, forKey: .context)
        try c.encode(state, forKey: .state)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
    }
}

/// 전송 방식. 기본은 `queue`(앞 답이 끝난 뒤 시작), `steer`는 진행 중인 턴에 끼워 넣는다.
public enum SendMode: String, Sendable, Codable, Equatable { case queue, steer }

public enum AttachmentKind: String, Sendable, Codable, Equatable { case image, file }

/// `POST /topics/{id}/attachments`의 응답. 바이트 본문은 담지 않는다.
public struct Attachment: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var mime: String
    /// 디코드한 바이트 수.
    public var size: Int
    public var kind: AttachmentKind

    public init(id: String, name: String, mime: String, size: Int, kind: AttachmentKind) {
        self.id = id
        self.name = name
        self.mime = mime
        self.size = size
        self.kind = kind
    }
}

/// `POST /topics/{id}/interrupt`의 응답: 중단한 전달 id들(대상이 없으면 `[]`).
public struct InterruptResult: Sendable, Codable, Equatable {
    public var interrupted: [String]

    public init(interrupted: [String]) { self.interrupted = interrupted }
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

/// 끼워 넣은 글 때문에 맨 끝으로 옮겨진 답의 새 번호(계약 6절 끼워 넣은 글의 순서). 지금 가진 번호보다 클 때만 반영한다.
public struct MessageMove: Sendable, Equatable, Codable {
    public var messageID: String
    public var seq: Int

    public init(messageID: String, seq: Int) {
        self.messageID = messageID
        self.seq = seq
    }

    enum CodingKeys: String, CodingKey {
        case seq
        case messageID = "message_id"
    }
}

/// `POST /topics/{id}/messages`의 응답: 사용자 메시지 한 줄 + 수신자마다 전달 한 줄.
public struct SendResult: Sendable, Equatable, Codable {
    public var message: Message
    public var deliveries: [Delivery]
    public var recipientRule: RecipientRule
    /// 옮겨진 답들. 없거나 옛 서버면 `nil`.
    public var moved: [MessageMove]?

    public init(message: Message, deliveries: [Delivery], recipientRule: RecipientRule, moved: [MessageMove]? = nil) {
        self.message = message
        self.deliveries = deliveries
        self.recipientRule = recipientRule
        self.moved = moved
    }

    enum CodingKeys: String, CodingKey {
        case message, deliveries, moved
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
    /// 헤드가 넘긴 글에서 생긴 대기면 원래 주제(V7.7). 그 밖과 옛 응답은 `nil`.
    public var origin: PendingOrigin? = nil
    /// 이 직원에게 계속 허용할 수 있는 연결 도구(계약 6절 **직원 단위 허용**). 줄 수 없는 요청과 옛 응답은 `nil`.
    public var agentGrant: AgentGrantOffer? = nil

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
        case id, kind, state, profile, command, description, choices, origin
        case projectID = "project_id"
        case topicID = "topic_id"
        case flightCode = "flight_code"
        case deliveryID = "delivery_id"
        case toolName = "tool_name"
        case patternKey = "pattern_key"
        case createdAt = "created_at"
        case agentGrant = "agent_grant"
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
        origin = try c.decodeIfPresent(PendingOrigin.self, forKey: .origin)
        agentGrant = try c.decodeIfPresent(AgentGrantOffer.self, forKey: .agentGrant)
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
        try c.encodeIfPresent(origin, forKey: .origin)
        try c.encodeIfPresent(agentGrant, forKey: .agentGrant)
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
    /// 헤드가 넘긴 글에서 생긴 대기면 원래 주제(V7.7). 그 밖과 옛 응답은 `nil`.
    public var origin: PendingOrigin? = nil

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
        case id, kind, state, profile, questions, origin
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
        origin = try c.decodeIfPresent(PendingOrigin.self, forKey: .origin)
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
        try c.encodeIfPresent(origin, forKey: .origin)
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
    /// 헤드가 넘긴 글에서 생긴 대기면 원래 주제(V7.7).
    public var origin: PendingOrigin? {
        switch self {
        case .approval(let p): return p.origin
        case .question(let p): return p.origin
        }
    }
    /// 답할 주제(계약 5절 `origin`): 원래 주제가 있으면 그 주제, 없으면 이 대기의 주제.
    public var answerTopicID: String { origin?.topicID ?? topicID }
    /// 답할 주제의 프로젝트.
    public var answerProjectID: String { origin?.projectID ?? projectID }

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

/// `GET /pending`의 `card_topics` 한 줄: 보관되지 않은 고객 카드 대기 주제(계약 6절, hejo-v1-4) 또는 개발 결정 대기 주제.
public struct CardTopic: Sendable, Equatable, Codable {
    public var projectID: String
    public var topicID: String
    /// 그 **주제**의 `created_at`(카드 메시지의 시각이 아니다). 계약의 ts 문자열 그대로라 글자 순서가 시간 순서다.
    public var createdAt: String

    public init(projectID: String, topicID: String, createdAt: String) {
        self.projectID = projectID
        self.topicID = topicID
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case topicID = "topic_id"
        case createdAt = "created_at"
    }
}

/// `GET /pending`의 응답. `items`는 오래된 것부터 최대 `PENDING_MAX_ITEMS`개.
public struct PendingList: Sendable, Equatable, Codable {
    public var items: [Pending]
    public var count: Int
    public var truncated: Bool
    /// 고객 카드·개발 결정 대기 주제(주제 `created_at`, `topic_id` 오름차순). 키가 없는 응답(옛 플러그인)은 `[]`.
    public var cardTopics: [CardTopic]

    public init(items: [Pending], count: Int? = nil, truncated: Bool = false, cardTopics: [CardTopic] = []) {
        self.items = items
        self.count = count ?? items.count
        self.truncated = truncated
        self.cardTopics = cardTopics
    }

    enum CodingKeys: String, CodingKey {
        case items, count, truncated
        case cardTopics = "card_topics"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Pending].self, forKey: .items)
        count = try c.decode(Int.self, forKey: .count)
        truncated = try c.decode(Bool.self, forKey: .truncated)
        cardTopics = try c.decodeIfPresent([CardTopic].self, forKey: .cardTopics) ?? []
    }
}

/// `POST /pending/{id}/respond`의 응답. 허락이면 `choice`, 질문이면 `answers`만 있다(다른 쪽 키는 없다).
public struct PendingResolution: Sendable, Equatable, Codable {
    public var id: String
    public var kind: PendingKind
    public var state: PendingState
    public var choice: ApprovalChoice?
    /// 직원 단위로 허용했으면 `.agent`. 그 밖과 옛 응답은 `nil`.
    public var scope: ApprovalScope?
    public var answers: [String: String?]?
    public var resolvedBy: ResolvedBy
    public var resolvedAt: String

    public init(
        id: String, kind: PendingKind, state: PendingState = .resolved,
        choice: ApprovalChoice? = nil, scope: ApprovalScope? = nil, answers: [String: String?]? = nil,
        resolvedBy: ResolvedBy, resolvedAt: String
    ) {
        self.id = id
        self.kind = kind
        self.state = state
        self.choice = choice
        self.scope = scope
        self.answers = answers
        self.resolvedBy = resolvedBy
        self.resolvedAt = resolvedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, state, choice, scope, answers
        case resolvedBy = "resolved_by"
        case resolvedAt = "resolved_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(choice, forKey: .choice)
        try c.encodeIfPresent(scope, forKey: .scope)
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

/// 목록 응답 공통 모양. `counts`는 주제 목록, `deliveryQueue`는 대기열을 요청한 최신 메시지 목록에 쓰인다.
public struct Page<Item: Sendable>: Sendable {
    public var items: [Item]
    public var page: PageInfo
    public var counts: TopicCounts?
    /// 빈 배열은 대기열이 비었음을, nil은 서버가 대기열을 싣지 않았음을 뜻한다.
    public var deliveryQueue: [Delivery]?

    public init(items: [Item], page: PageInfo, counts: TopicCounts? = nil, deliveryQueue: [Delivery]? = nil) {
        self.items = items
        self.page = page
        self.counts = counts
        self.deliveryQueue = deliveryQueue
    }

    enum CodingKeys: String, CodingKey {
        case items, page, counts
        case deliveryQueue = "delivery_queue"
    }
}

extension Page: Equatable where Item: Equatable {}

extension Page: Codable where Item: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Item].self, forKey: .items)
        page = try c.decode(PageInfo.self, forKey: .page)
        counts = try c.decodeIfPresent(TopicCounts.self, forKey: .counts)
        deliveryQueue = try c.decodeIfPresent([Delivery].self, forKey: .deliveryQueue)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(page, forKey: .page)
        try c.encodeIfPresent(counts, forKey: .counts)
        try c.encodeIfPresent(deliveryQueue, forKey: .deliveryQueue)
    }
}

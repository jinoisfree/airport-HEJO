import Foundation

/// 헤드 주제와 짝인 AI 개발실 작업(계약 5절 `Topic.dev_link`). 값은 서버가 계산하고 앱은 글자와 색으로 옮기기만 한다.
public struct DevLink: Sendable, Equatable, Codable {
    public let jobID: String
    /// AI 개발실 쪽 팀장 대화 주제(이 값을 실은 헤드 주제가 아니다).
    public let topicID: String
    /// 팀장 대화 주제의 전체 편명.
    public let flight: String
    public let title: String
    /// 팀장 프로필 이름.
    public let lead: String
    /// 사용자의 결정을 기다리는 일. 없으면(키 없음·`null`) `nil`.
    public let attention: DevAttention?
    /// 멈춤 사유 코드(글자 그대로). 없으면(키 없음·`null`) `nil`.
    public let hold: String?
    /// 일지에서는 이전 서버의 누락과 실제 접수를 구분한다. 탑승권은 기존 기본값을 유지한다.
    public let reportedStage: DevStage?
    public var stage: DevStage { reportedStage ?? .intake }
    public let status: DevStatus

    public init(
        jobID: String, topicID: String, flight: String, title: String, lead: String,
        attention: DevAttention? = nil, hold: String? = nil,
        stage: DevStage? = nil, status: DevStatus = .boarding
    ) {
        self.jobID = jobID
        self.topicID = topicID
        self.flight = flight
        self.title = title
        self.lead = lead
        self.attention = attention
        self.hold = hold
        self.reportedStage = stage
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case flight, title, lead, attention, hold, stage, status
        case jobID = "job_id"
        case topicID = "topic_id"
    }

    /// 모르는 `attention`은 `.other`, 모르거나 없는 `stage`·`status`는 `.intake`·`.boarding`으로 읽는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decode(String.self, forKey: .jobID)
        topicID = try c.decode(String.self, forKey: .topicID)
        flight = try c.decode(String.self, forKey: .flight)
        title = try c.decode(String.self, forKey: .title)
        lead = try c.decode(String.self, forKey: .lead)
        attention = try c.decodeIfPresent(String.self, forKey: .attention).map(DevAttention.init(code:))
        hold = try c.decodeIfPresent(String.self, forKey: .hold)
        reportedStage = try c.decodeIfPresent(String.self, forKey: .stage).flatMap(DevStage.init(rawValue:))
        status = try c.decodeIfPresent(String.self, forKey: .status).flatMap(DevStatus.init(rawValue:)) ?? .boarding
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(jobID, forKey: .jobID)
        try c.encode(topicID, forKey: .topicID)
        try c.encode(flight, forKey: .flight)
        try c.encode(title, forKey: .title)
        try c.encode(lead, forKey: .lead)
        try c.encode(attention?.code, forKey: .attention)
        try c.encode(hold, forKey: .hold)
        try c.encodeIfPresent(reportedStage?.rawValue, forKey: .stage)
        try c.encode(status.rawValue, forKey: .status)
    }
}

/// 개발 작업이 기다리는 사용자의 결정. 모르는 값은 `other`이고 이것도 결정 대기로 센다.
public enum DevAttention: Sendable, Equatable {
    case start, question, review, push, other

    init(code: String) {
        switch code {
        case "start": self = .start
        case "question": self = .question
        case "review": self = .review
        case "push": self = .push
        default: self = .other
        }
    }

    /// 다시 내보내는 글자. `other`는 원래 글자를 갖지 않으므로 `"other"`로 내고, 읽으면 다시 `other`다.
    var code: String {
        switch self {
        case .start: return "start"
        case .question: return "question"
        case .review: return "review"
        case .push: return "push"
        case .other: return "other"
        }
    }
}

/// 개발 진행 단계(진행 순서대로). `done`은 푸시할 것 없이 끝난 작업이다.
public enum DevStage: String, Sendable, CaseIterable {
    case intake, plan, build, review, push, landed, done

    /// 진행 순서의 여섯 칸. `done`은 이 순서의 한 칸이 아니라서 넣지 않는다.
    public static let allCases: [DevStage] = [.intake, .plan, .build, .review, .push, .landed]
}

/// 개발 작업의 상태. 화면의 상태 단어는 이 값의 대문자다.
public enum DevStatus: String, Sendable {
    case boarding, paging, departed, delayed
}

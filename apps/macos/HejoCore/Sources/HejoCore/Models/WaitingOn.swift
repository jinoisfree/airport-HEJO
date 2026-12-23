import Foundation

/// 헤드가 맡기고 결과를 기다리는 직원 한 명(계약 5절 `Topic.waiting_on`).
public struct WaitingOn: Sendable, Equatable, Codable {
    public let delegationID: String
    /// 맡은 직원의 프로필 이름.
    public let profile: String
    /// 그 직원이 일하는 대상 주제(이 값을 실은 원래 주제가 아니다).
    public let topicID: String
    public let state: WaitingState

    public init(delegationID: String, profile: String, topicID: String, state: WaitingState) {
        self.delegationID = delegationID
        self.profile = profile
        self.topicID = topicID
        self.state = state
    }

    enum CodingKeys: String, CodingKey {
        case profile, state
        case delegationID = "delegation_id"
        case topicID = "topic_id"
    }

    /// 모르는 `state`는 `.working`으로 읽는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        delegationID = try c.decode(String.self, forKey: .delegationID)
        profile = try c.decode(String.self, forKey: .profile)
        topicID = try c.decode(String.self, forKey: .topicID)
        state = WaitingState(rawValue: try c.decode(String.self, forKey: .state)) ?? .working
    }
}

public enum WaitingState: String, Sendable, Codable, CaseIterable {
    /// 맡은 직원이 일하는 중.
    case working
    /// 직원의 일이 끝나 헤드가 결과를 정리하는 중.
    case reporting
    /// 직원의 일이 오류로 끝나 헤드가 그 사실을 알리는 중.
    case failed
}

/// 목록에서 읽지 못한 항목 하나가 목록 전체의 읽기를 실패시키지 않게 한다.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension Topic {
    /// 맡긴 일이 남아 있는가(보관 여부를 보지 않는다. 서버의 ACTIVE 필터·개수와 같은 규칙).
    public var hasOpenWork: Bool {
        !waitingOn.isEmpty || (devLink != nil && devLink?.status != .departed)
    }

    /// 맡긴 일을 기다리는 중으로 보일 주제인가(보관된 주제는 아니다).
    public var isDelegating: Bool { !archived && hasOpenWork }

    /// 주제 목록에 보일 상태(계약 8절 **맡긴 일이 있는 주제의 상태 단어**).
    /// 보고가 도는 동안 서버의 `status`는 `BOARDING`이라 실패를 그보다 먼저 본다.
    public var boardStatus: TopicStatus {
        if archived { return status }
        if devLink?.attention != nil { return .paging }
        if status.needsUserAnswer { return status }
        if waitingOn.contains(where: { $0.state == .failed }) || devLink?.status == .delayed { return .delayed }
        return isDelegating ? .boarding : status
    }
}

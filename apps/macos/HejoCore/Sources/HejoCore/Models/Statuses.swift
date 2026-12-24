import Foundation

// 계약 8절 상태 단어. 단어는 시안 v23과 같다.

/// 주제 상태(`Topic.status`). HOLDING = 허락 대기, PAGING = 직원 질문, BOARDING = 작업 중,
/// DEPARTED = 끝남, DELAYED = 오류.
public enum TopicStatus: String, Sendable, Codable, CaseIterable {
    case holding = "HOLDING"
    case paging = "PAGING"
    case boarding = "BOARDING"
    case departed = "DEPARTED"
    case delayed = "DELAYED"

    /// '내 답 필요'에 세는 상태(HOLDING 또는 PAGING).
    public var needsUserAnswer: Bool { self == .holding || self == .paging }

    /// 출발 안내판 ACTIVE 필터에 속하는 상태(HOLDING·PAGING·BOARDING·DELAYED).
    public var isActive: Bool { self != .departed }
}

/// 직원 상태(`Member.status`, `agent.status`).
public enum MemberStatus: String, Sendable, Codable, CaseIterable {
    case holding = "HOLDING"
    case paging = "PAGING"
    case boarding = "BOARDING"
    case delayed = "DELAYED"
    case standby = "STANDBY"
}

/// 프로젝트 요약 상태(`Project.status`). 주제가 하나도 없으면 OPEN.
public enum ProjectStatus: String, Sendable, Codable, CaseIterable {
    case open = "OPEN"
    case holding = "HOLDING"
    case paging = "PAGING"
    case delayed = "DELAYED"
    case boarding = "BOARDING"
    case departed = "DEPARTED"

    /// 계약 8절: 보관되지 않은 주제들의 상태 중 가장 높은 것
    /// (HOLDING > PAGING > DELAYED > BOARDING > DEPARTED). 주제가 없으면 OPEN.
    public static func summarize(_ topicStatuses: [TopicStatus]) -> ProjectStatus {
        let order: [(TopicStatus, ProjectStatus)] = [
            (.holding, .holding), (.paging, .paging), (.delayed, .delayed),
            (.boarding, .boarding), (.departed, .departed),
        ]
        for (topic, project) in order where topicStatuses.contains(topic) {
            return project
        }
        return .open
    }
}

/// 주제 목록 필터(`filter` 쿼리). `done`은 DEPARTED.
public enum TopicFilter: String, Sendable, CaseIterable {
    case all
    case active
    case done

    public func includes(_ status: TopicStatus) -> Bool {
        switch self {
        case .all: return true
        case .active: return status.isActive
        case .done: return status == .departed
        }
    }

    /// 맡긴 일까지 본 판정(서버의 필터·개수와 같은 규칙). 기다리는 직원이나 반영 전인 개발 짝이 있으면 주제 자신이 DEPARTED여도 ACTIVE다.
    /// 보관 여부는 보지 않는다. 보관된 주제를 목록과 개수에서 빼는 일은 부르는 쪽이 한다.
    public func includes(_ topic: Topic) -> Bool {
        switch self {
        case .all: return true
        case .active: return topic.status.isActive || topic.hasOpenWork
        case .done: return topic.status == .departed && !topic.hasOpenWork
        }
    }
}

public enum AuthorKind: String, Sendable, Codable {
    case user
    case agent
}

public enum MessageState: String, Sendable, Codable {
    case completed
    case streaming
    case failed
    case cancelled
}

public enum DeliveryState: String, Sendable, Codable {
    case queued
    case running
    case done
    case failed
}

public enum PendingKind: String, Sendable, Codable {
    case approval
    case question
}

public enum PendingState: String, Sendable, Codable {
    case pending
    case resolved
}

/// 허락 응답 선택(계약 6절).
public enum ApprovalChoice: String, Sendable, Codable, CaseIterable {
    case allowOnce = "allow_once"
    case allowAlwaysTopic = "allow_always_topic"
    case deny

    /// 사용자가 허락한 일이면 직원 답에 CLEARED 도장이 붙는다.
    public var isAllowance: Bool { self != .deny }
}

public enum ResolvedBy: String, Sendable, Codable {
    case user
    case auto
    case timeout
}

public enum RecipientRule: String, Sendable, Codable {
    case mention
    case lastResponder = "last_responder"
    case lead
    /// 실패한 전달 다시 시도(`POST /deliveries/{id}/retry`). 새 사용자 메시지는 만들어지지 않는다.
    case retry
}

/// `Topic.default_recipient.reason`.
public enum DefaultRecipientReason: String, Sendable, Codable {
    case lastResponder = "last_responder"
    case lead
}

public enum TopicUpdateReason: String, Sendable, Codable {
    case created
    case archived
    case status
    case responder
    /// 제목 바꾸기(`PATCH /topics/{id}`). `previous_status`는 현재 상태 그대로, `takeoff`는 `false`.
    case renamed
    /// 보관 해제(`POST /topics/{id}/unarchive`).
    case unarchived
}

/// 추론 능력(계약 6절 설정). 값은 대문자로 시작하는 표시 문자열이 그대로 전송 값이다.
public enum ReasoningLevel: String, Sendable, Codable, CaseIterable {
    case low = "Low"
    case medium = "Medium"
    case high = "High"
    case max = "Max"
}

/// 허용 정도. 기본은 Ask. Accept edits·Plan은 Hermes가 지원하지 않아 `applied: false`로 올 수 있다([미확인] U1).
public enum PermissionMode: String, Sendable, Codable, CaseIterable {
    case ask = "Ask"
    case acceptEdits = "Accept edits"
    case plan = "Plan"
    case bypass = "Bypass"
}

public enum ContextSource: String, Sendable, Codable {
    case hermesUsage = "hermes_usage"
    case modelInfo = "model_info"
}

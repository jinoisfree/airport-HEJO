import Foundation

// 직원 단위 허용(계약 6절): 신뢰하지 않는 연결 서버의 도구 하나를 그 직원에게 계속 허용한다.
// 서버와 도구의 이름만 있고 인자·명령·대화는 없다.

/// 허락 대기의 `agent_grant`: '이 직원은 항상'으로 허용할 수 있는 도구. 없으면 그 버튼을 보이지 않는다.
public struct AgentGrantOffer: Sendable, Codable, Equatable, Hashable {
    public var server: String
    public var tool: String

    public init(server: String, tool: String) {
        self.server = server
        self.tool = tool
    }
}

/// 허락 응답의 범위(`scope`). 이 주제에서만이면 보내지 않는다.
public enum ApprovalScope: String, Sendable, Codable, Equatable {
    case agent
}

/// 직원에게 준 허용 하나.
public struct AgentGrant: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var id: String
    public var server: String
    public var tool: String
    public var createdAt: String

    public init(id: String, server: String, tool: String, createdAt: String) {
        self.id = id
        self.server = server
        self.tool = tool
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, server, tool
        case createdAt = "created_at"
    }
}

/// `GET /agents/{profile}/grants`와 취소의 응답. `items`는 최근 것부터.
public struct AgentGrantList: Sendable, Codable, Equatable {
    public var items: [AgentGrant]

    public init(items: [AgentGrant] = []) {
        self.items = items
    }
}

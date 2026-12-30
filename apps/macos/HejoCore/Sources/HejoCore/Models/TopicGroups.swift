import Foundation

// 주제 묶음(계약 6절 **주제 묶음**).

/// `Topic.group_id`가 있는 주제의 소속. 키가 없으면(묶지 않는 주제, 예전 서버) `Topic.membership`이 `nil`이다.
public enum TopicMembership: Sendable, Hashable {
    /// `null`: 미분류.
    case ungrouped
    case group(String)

    public init(groupID: String?) { self = groupID.map(Self.group) ?? .ungrouped }

    public var groupID: String? {
        if case .group(let id) = self { return id }
        return nil
    }
}

public struct TopicGroup: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// 만들 때 정해지고 바뀌지 않는 색 이름. 모르는 값은 중립 색으로 보인다.
    public var colorKey: String
    public var position: Int
    /// 보관하지 않은 주제 수.
    public var count: Int

    public init(id: String, name: String, colorKey: String, position: Int, count: Int) {
        self.id = id
        self.name = name
        self.colorKey = colorKey
        self.position = position
        self.count = count
    }

    enum CodingKeys: String, CodingKey {
        case id, name, position, count
        case colorKey = "color_key"
    }
}

/// 지난 주제 분류의 진행. `state`는 `running`·`done`·`stopped`다.
public struct TopicGroupJob: Sendable, Equatable, Codable {
    public var requestID: String
    public var state: String
    public var total: Int
    public var processed: Int
    public var assigned: Int
    public var failed: Int

    public init(requestID: String, state: String, total: Int, processed: Int, assigned: Int, failed: Int) {
        self.requestID = requestID
        self.state = state
        self.total = total
        self.processed = processed
        self.assigned = assigned
        self.failed = failed
    }

    public var isRunning: Bool { state == "running" }

    enum CodingKeys: String, CodingKey {
        case state, total, processed, assigned, failed
        case requestID = "request_id"
    }
}

/// `GET·POST /projects/{project_id}/topic-groups`의 응답.
public struct TopicGroupOverview: Sendable, Equatable, Codable {
    /// 묶음·소속·분류 진행이 바뀔 때마다 1씩 커진다(처음 0).
    public var revision: Int
    /// `position` 오름차순.
    public var groups: [TopicGroup]
    public var ungroupedCount: Int
    /// 지금 지난 주제 분류를 시작하면 제목을 물을 주제 수.
    public var eligibleCount: Int
    /// 가장 최근의 지난 주제 분류. 한 번도 하지 않았으면 없다.
    public var job: TopicGroupJob?

    public init(revision: Int, groups: [TopicGroup], ungroupedCount: Int, eligibleCount: Int, job: TopicGroupJob? = nil) {
        self.revision = revision
        self.groups = groups
        self.ungroupedCount = ungroupedCount
        self.eligibleCount = eligibleCount
        self.job = job
    }

    enum CodingKeys: String, CodingKey {
        case revision, groups, job
        case ungroupedCount = "ungrouped_count"
        case eligibleCount = "eligible_count"
    }
}

/// `POST /projects/{project_id}/topic-groups`의 바꾸기 하나.
public enum TopicGroupChange: Sendable, Equatable {
    /// 맨 뒤에 더한다.
    case create(name: String)
    case rename(groupID: String, name: String)
    /// 그 프로젝트의 묶음 전부를 새 순서로.
    case reorder(groupIDs: [String])
    /// `groupID`가 `nil`이면 미분류로 옮긴다.
    case move(topicIDs: [String], groupID: String?)
}

/// `topic_groups.updated`: 아는 판보다 클 때만 묶음과 주제 목록을 다시 읽는다.
public struct TopicGroupsUpdatedData: Sendable, Equatable, Codable {
    public var projectID: String
    public var revision: Int

    public init(projectID: String, revision: Int) {
        self.projectID = projectID
        self.revision = revision
    }

    enum CodingKeys: String, CodingKey {
        case revision
        case projectID = "project_id"
    }
}

struct TopicGroupChangeBody: Encodable {
    let revision: Int
    let change: TopicGroupChange

    enum CodingKeys: String, CodingKey {
        case revision, op, name
        case groupID = "group_id"
        case groupIDs = "group_ids"
        case topicIDs = "topic_ids"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(revision, forKey: .revision)
        switch change {
        case .create(let name):
            try c.encode("create", forKey: .op)
            try c.encode(name, forKey: .name)
        case .rename(let id, let name):
            try c.encode("rename", forKey: .op)
            try c.encode(id, forKey: .groupID)
            try c.encode(name, forKey: .name)
        case .reorder(let ids):
            try c.encode("reorder", forKey: .op)
            try c.encode(ids, forKey: .groupIDs)
        case .move(let topics, let id):
            try c.encode("move", forKey: .op)
            try c.encode(topics, forKey: .topicIDs)
            try c.encode(id, forKey: .groupID)  // 미분류는 `null`로 보낸다
        }
    }
}

import Foundation

/// 프로젝트의 토큰 사용량(계약 5절 `ProjectUsage`). 근사치다(늘어난 양만 세고 모르는 턴은 세지 않는다, 계약 2절 '턴 토큰 측정').
public struct ProjectUsage: Sendable, Equatable, Codable {
    public var projectID: String
    /// 요청의 `since`를 서버가 UTC로 바꾼 값(`YYYY-MM-DDTHH:MM:SSZ`).
    public var since: String
    /// `since` 이후(같은 시각 포함)에 끝난 전달의 토큰 합. 모르는 전달은 0으로 센다.
    public var totalTokens: Int
    /// 그 끝난 전달 수.
    public var turns: Int

    public init(projectID: String, since: String, totalTokens: Int, turns: Int) {
        self.projectID = projectID
        self.since = since
        self.totalTokens = totalTokens
        self.turns = turns
    }

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case since
        case totalTokens = "total_tokens"
        case turns
    }
}

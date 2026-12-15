import Foundation

/// 그 서버의 개발팀장 조회 결과. 첫 배정의 후보다.
enum StudioLeadCandidate: Equatable, Sendable {
    /// 아직 조회 중이다. 이때는 다른 직원으로 먼저 배정하지 않는다.
    case unknown
    /// 팀장이 없거나, 조회가 실패했거나, 이전 서버다(지금 규칙대로 관리 화면 선택을 쓴다).
    case none
    case profile(String)
}

/// 한 서버(서버 세대)의 팀장 조회 결과.
struct StudioLeadLookup: Equatable, Sendable {
    let server: UUID
    let candidate: StudioLeadCandidate
}

/// 첫 배정은 그 서버의 개발팀장(직원 목록에 있을 때), 없으면 관리 화면의 선택이다. 교체가 확정된 뒤에만 assign을 호출한다.
struct StudioAssignment {
    private(set) var profile: String?
    private(set) var generation = UUID()

    private var serverID: String?
    private var available: Set<String> = []
    private var allowsInitialSelection = true
    /// 앱 실행 뒤·서버 전환 뒤 아직 아무도 배정하지 않았다. 이때 팀장이 있으면 팀장을 배정한다.
    private var allowsLeadSelection = true

    /// lead를 주지 않는 호출(기존 호출)은 팀장이 없는 것으로 보고 지금 규칙 그대로다.
    mutating func reconcile(serverID: String?, profiles: [String], preferred: String?, lead: StudioLeadCandidate = .none) {
        let serverChanged = self.serverID != nil && self.serverID != serverID
        self.serverID = serverID
        available = serverID == nil ? [] : Set(profiles.filter { !$0.isEmpty })

        if serverChanged || (profile.map { !available.contains($0) } ?? false) {
            allowsInitialSelection = false
            // 서버가 바뀐 뒤의 첫 배정은 다시 팀장이 후보다. 지워진 담당은 사용자가 직접 다시 고른다.
            allowsLeadSelection = serverChanged
            profile = nil
            generation = UUID()
        }
        guard profile == nil, allowsLeadSelection, !available.isEmpty else { return }
        switch lead {
        case .unknown:
            return
        case .profile(let lead) where available.contains(lead):
            assign(lead)
        default:
            if allowsInitialSelection, let preferred { assign(preferred) }
        }
    }

    mutating func assign(_ profile: String) {
        guard available.contains(profile), self.profile != profile else { return }
        allowsInitialSelection = false
        allowsLeadSelection = false
        self.profile = profile
        generation = UUID()
    }
}

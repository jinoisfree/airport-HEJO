import Foundation

/// 관리 화면의 선택은 최초 배정에만 사용한다. 교체가 확정된 뒤에만 assign을 호출한다.
struct StudioAssignment {
    private(set) var profile: String?
    private(set) var generation = UUID()

    private var serverID: String?
    private var available: Set<String> = []
    private var allowsInitialSelection = true

    mutating func reconcile(serverID: String?, profiles: [String], preferred: String?) {
        let serverChanged = self.serverID != nil && self.serverID != serverID
        self.serverID = serverID
        available = serverID == nil ? [] : Set(profiles.filter { !$0.isEmpty })

        if serverChanged || (profile.map { !available.contains($0) } ?? false) {
            allowsInitialSelection = false
            profile = nil
            generation = UUID()
        } else if allowsInitialSelection, let preferred {
            assign(preferred)
        }
    }

    mutating func assign(_ profile: String) {
        guard available.contains(profile), self.profile != profile else { return }
        allowsInitialSelection = false
        self.profile = profile
        generation = UUID()
    }
}

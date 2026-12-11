// HEJO v1 10단계 추가 4(갈래 D, C1). 직원 입장·퇴장 팝오버의 문구와 퇴장 확인 문장.
import HejoCore

enum CrewManagerText {
    static let title = "직원 입장·퇴장"
    static let plusAccessibilityName = "직원 입장·퇴장"
    static let enterTitle = "입장"
    static let leaveTitle = "퇴장"
    static let confirmLeaveTitle = "퇴장 확인"
    static let cancelTitle = "취소"
    static let leadBadge = "담당"
    static let presentLabel = "프로젝트에 있음"
    static let absentLabel = "프로젝트에 없음"
    static let hireLinkTitle = "새 직원 고용은 설정 › 직원에서"
    static let loading = "직원 목록을 불러오는 중…"
    static let empty = "Hermes에 직원이 아직 없어요."
    /// 설정 창 '직원' 탭을 여는 탭 이름(`TerminalModel.onOpenSettings`의 인자).
    static let agentsSettingsTab = "agents"
    /// 409 member_busy.
    static let memberBusy = "지금 일하는 중이라 뺄 수 없어요(답이 끝나면 다시)"

    /// 퇴장 확인 문장. 담당이면 담당이 비게 되고, 고객 채널이 연결된 직원이면 고객 채널도 꺼진다는 것을 덧붙인다.
    static func leaveConfirmMessage(name: String, isLead: Bool, hasCustomerChannel: Bool) -> String {
        var text = "\(name) 님을 이 프로젝트에서 빼요. 직원 자체는 지워지지 않아요."
        if isLead { text += " 담당이 비게 돼요." }
        if hasCustomerChannel { text += " 고객 채널도 꺼져요." }
        return text
    }

    static func leaveConfirmMessage(profile: String, name: String, in project: Project?) -> String {
        leaveConfirmMessage(
            name: name, isLead: project?.leadProfile == profile, hasCustomerChannel: project?.customerChannel?.profile == profile)
    }
}

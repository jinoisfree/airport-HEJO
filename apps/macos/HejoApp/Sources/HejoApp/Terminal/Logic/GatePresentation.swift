import HejoCore

/// GATES 프로젝트 박스의 상태 글자판 표시(색은 화면 쪽 확장이 정한다).
/// 쉬는 상태(DEPARTED·OPEN)에 안 읽은 답이 있으면 글자판이 ARRIVED가 되고,
/// 그 밖의 상태는 더 급한 정보라 서버 상태 단어를 그대로 두고 옆에 점만 더한다.
struct GatePresentation: Equatable {
    let status: ProjectStatus
    let hasUnread: Bool

    static let arrivedWord = "ARRIVED"

    init(status: ProjectStatus, hasUnread: Bool) {
        self.status = status
        self.hasUnread = hasUnread
    }

    /// 쉬는 상태에서 안 읽음이 있으면 ARRIVED로 바뀐다.
    var isArrived: Bool {
        guard hasUnread else { return false }
        switch status {
        case .departed, .open: return true
        case .holding, .paging, .boarding, .delayed: return false
        }
    }

    var word: String { isArrived ? Self.arrivedWord : status.rawValue }

    /// ARRIVED와 같은 뜻의 표시를 겹쳐 두지 않는다.
    var showsUnreadDot: Bool { hasUnread && !isArrived }
}

import HejoCore

/// 주제 행에서만 쓰는 표시 단어. 필터와 집계는 서버의 TopicStatus를 그대로 쓴다.
enum BoardDisplayKind: String, CaseIterable, Sendable {
    case paging = "PAGING"
    case arrived = "ARRIVED"
    case boarding = "BOARDING"
    case error = "ERROR"
    case departed = "DEPARTED"
}

struct BoardPresentation: Equatable {
    let kind: BoardDisplayKind
    let alert: String

    init(status: TopicStatus, hasUnreadReply: Bool, isInstagramUnread: Bool) {
        switch status {
        case .holding, .paging:
            kind = .paging
            alert = "내 응답 필요"
        case .delayed:
            kind = .error
            alert = "오류 발생"
        case .boarding:
            kind = .boarding
            alert = "작업 중"
        case .departed where hasUnreadReply:
            kind = .arrived
            alert = "답변 도착"
        case .departed where isInstagramUnread:
            kind = .arrived
            alert = "새 메시지"
        case .departed:
            kind = .departed
            alert = "완료"
        }
    }
}

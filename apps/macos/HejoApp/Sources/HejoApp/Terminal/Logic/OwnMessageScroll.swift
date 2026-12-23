// 방금 보낸 내 글을 화면에 보이게 하는 스크롤 판정. 순수 함수라 시험한다.
import Foundation
import HejoCore

enum OwnMessageScroll {
    /// 가장 최근 내 글의 화면용 id.
    static func newestOwnRowID(_ rows: [ChatRow]) -> String? { rows.last { $0.message.authorKind == .user }?.id }

    /// 맨 아래로 간 뒤 그 글이 화면 위로 벗어났는가(그러면 그 글을 화면 위쪽에 맞춘다).
    static func showsRowTop(rowID: String, rows: [ChatRow], firstVisibleID: String?) -> Bool { false }

    /// 보이는 높이가 바뀌어 맨 아래를 다시 맞춰야 하는가.
    static func followsHeightChange(previous: CGFloat?, current: CGFloat, pinnedToBottom: Bool) -> Bool { false }
}

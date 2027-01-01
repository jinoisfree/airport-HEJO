// 방금 보낸 내 글을 화면에 보이게 하는 스크롤 판정. 순수 함수라 시험한다.
import Foundation
import HejoCore

enum OwnMessageScroll {
    /// 가장 최근 내 글의 화면용 id. 끼어든 글은 답 앞에 있어 마지막 행이 아닐 수 있다.
    /// 아직 서버 목록에 없는 글이 늘 더 최근이다(대기 글이 끼어든 글보다 아래에 있을 수 있다).
    static func newestOwnRowID(_ rows: [ChatRow]) -> String? {
        let own = rows.filter { $0.message.authorKind == .user }
        return (own.last { $0.isLocal } ?? own.last)?.id
    }

    /// 옛 서버의 moved가 오면 내 글의 화면 id는 그대로이고 앞에 있던 답만 뒤로 간다.
    struct Position: Equatable {
        let id: String
        let writingBefore: Set<String>
    }

    static func position(_ rows: [ChatRow]) -> Position? {
        guard let id = newestOwnRowID(rows) else { return nil }
        let before = rows.prefix { $0.id != id }
        return Position(id: id, writingBefore: Set(before.lazy.filter { $0.message.state == .streaming }.map(\.id)))
    }

    /// 보이는 높이가 바뀌어 맨 아래를 다시 맞춰야 하는가: 맨 아래에 고정된 동안만. 처음 잰 값과 반올림 차이는 바뀐 것이 아니다.
    static func followsHeightChange(previous: CGFloat?, current: CGFloat, pinnedToBottom: Bool) -> Bool {
        guard pinnedToBottom, let previous else { return false }
        return abs(current - previous) > MessageScrollPolicy.alreadyAtBottomEpsilon
    }
}

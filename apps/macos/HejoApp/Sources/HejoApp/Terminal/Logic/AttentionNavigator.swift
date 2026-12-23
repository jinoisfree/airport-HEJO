// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// '내 답 필요 N' 이동 대상 하나(HOLDING·PAGING 주제).
struct AttentionTarget: Equatable {
    let projectID: String
    let topicID: String
}

/// '내 답 필요' 버튼의 이동 규칙. 목록 창 없이 답이 필요한 주제로 차례로 이동하고 끝에서 처음으로 돌아온다.
enum AttentionNavigator {
    /// 이동 대상. 순서·개수는 `PendingBoard.topicIDsNeedingAnswer`와 같다(대기 항목의 답할 주제들 다음에 카드 대기 주제들).
    /// 헤드가 넘긴 일의 대기는 직원 주제가 아니라 원래 주제와 그 프로젝트가 대상이다. 카드 대기뿐인 주제는 `CardTopic.projectID`를 쓴다.
    static func targets(from board: PendingBoard) -> [AttentionTarget] {
        board.topicIDsNeedingAnswer.compactMap { topicID in
            board.projectID(forTopic: topicID).map { AttentionTarget(projectID: $0, topicID: topicID) }
        }
    }

    /// 지금 보는 주제 다음 대상. 지금 주제가 목록에 없으면(또는 `nil`) 첫 번째, 마지막이면 첫 번째로 돌아간다. 목록이 비면 `nil`.
    static func next(after currentTopicID: String?, in targets: [AttentionTarget]) -> AttentionTarget? {
        guard !targets.isEmpty else { return nil }
        guard let currentTopicID, let index = targets.firstIndex(where: { $0.topicID == currentTopicID }) else {
            return targets[0]
        }
        return targets[(index + 1) % targets.count]
    }
}

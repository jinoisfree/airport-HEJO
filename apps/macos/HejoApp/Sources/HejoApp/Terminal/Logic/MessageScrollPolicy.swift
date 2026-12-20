// HEJO v1 10단계 보완 2(갈래 D, S16). 주제를 열 때 메시지 목록이 맨 아래(최신)에서 시작하게 하는 규칙. 순수 함수라 시험한다.
//
// 원인 1(D6): 주제를 열면 스크롤 뷰가 먼저 빈 채로 맨 위에서 만들어지고, 첫 페이지가 오면 맨 위 행들이 먼저 나타난다.
// 그 행들의 '나타남'이 위쪽(과거) 페이지 미리 받기를 부르고, 앞에 붙은 뒤 '보던 자리 지키기'(옛 첫 행을 맨 위로)가 목록을 위쪽에 묶어 두었다.
// 고침: 첫 페이지가 오면 먼저 맨 아래로 내린 뒤에야(정착) 행 나타남을 불러오기에 알리고, 정착 전에는 '보던 자리 지키기'를 하지 않는다.
//
// 원인 2(D7, 실제 앱 AX 스모크로 확인): 스크롤 뷰에 `.defaultScrollAnchor(.bottom)`을 걸면, 빈 목록(맨 아래 표식만 보이는 상태)에
// 첫 페이지(30개)가 한꺼번에 들어올 때 게으른 목록이 내용 높이를 짧게 잡는 경우가 있었다(실패 1453pt, 정상 1573pt 이상).
// 스크롤은 그 짧은 끝(스크롤 막대 값 1)에 머물고, 마지막 세 행(seq 103 사용자, 104 실패 답, 105 사용자)과 맨 아래 표식은
// 끝내 만들어지지 않아 실패 답 아래 '다시 시도'(message.retry)가 AX 트리에 없었다(화면에도 'seq 102'가 마지막으로 보임).
// 고침: 기본 고정점을 쓰지 않고 `ScrollViewReader`로만 맨 아래로 내린다. 맨 아래 표식이 실제로 나타날 때까지 몇 번 다시 내리고,
// 진행 중 답이 길어질 때의 따라가기(예전에 기본 고정점이 하던 일)는 맨 아래 표식이 보이는 동안에만 한다.
import Foundation
import HejoCore

enum MessageScrollPolicy {
    enum Destination: Equatable {
        case latest
        case row(ChatReadingPosition.Row)
        case olderPage(firstID: String)
        case reloadLatest
    }

    /// 명시적으로 누른 대기·최신 이동을 우선한다. 읽던 글이 이전 페이지에 있으면
    /// 기존 로더로 그 페이지까지 읽고, 삭제되거나 숨겨진 글은 가장 가까운 순번으로 복원한다.
    static func destination(
        state: ListState<Message>, saved: ChatReadingPosition.Row?, pendingIDs: [String],
        focusPending: Bool, latest: Bool
    ) -> Destination {
        if focusPending, let id = pendingIDs.first {
            return .row(.init(id: id, seq: nil, fraction: 0))
        }
        if !latest, !focusPending, let saved {
            if let seq = saved.seq {
                if let first = state.items.first, state.hasMoreAbove && first.seq > seq {
                    return .olderPage(firstID: first.id)
                }
                let visible = SilentReply.visibleMessages(state.items)
                if visible.contains(where: { $0.id == saved.id }) { return .row(saved) }
                if let nearest = visible.min(by: { abs($0.seq - seq) < abs($1.seq - seq) }) {
                    return .row(.init(id: nearest.id, seq: nearest.seq, fraction: 0))
                }
            } else if pendingIDs.contains(saved.id) {
                return .row(saved)
            }
        }
        return state.hasMoreBelow ? .reloadLatest : .latest
    }

    /// LazyVStack이 미리 만든 행을 제외하고 실제 보이는 영역과 겹치는 행만 사용한다.
    static func visibleFraction(height: CGFloat, viewport: CGRect?) -> CGFloat? {
        guard let viewport, viewport.height > 0, height > 0,
              viewport.minY < height, viewport.maxY > 0 else { return nil }
        return max(0, viewport.minY / height)
    }

    /// 이 주제의 목록이 맨 아래로 내려가 정착했는가(`settledTopicID`는 화면이 기억하는 마지막 정착 주제).
    static func isSettled(topicID: String, settledTopicID: String?) -> Bool { settledTopicID == topicID }

    /// 맨 아래로 내려 정착시킬 때인가: 아직 정착 전이고 첫 페이지를 받았다(빈 주제도 정착한다).
    static func shouldSettle(topicID: String, settledTopicID: String?, hasLoadedInitialPage: Bool) -> Bool {
        !isSettled(topicID: topicID, settledTopicID: settledTopicID) && hasLoadedInitialPage
    }

    /// 행이 나타났음을 불러오기(미리 받기)에 알릴까: 정착 뒤에만. 정착 전 맨 위 행들이 과거 페이지를 부르지 않게 한다.
    static func forwardsRowAppearance(topicID: String, settledTopicID: String?) -> Bool {
        isSettled(topicID: topicID, settledTopicID: settledTopicID)
    }

    /// 앞에 과거 페이지가 붙었을 때 보던 자리(옛 첫 행)를 지킬까: 정착 뒤 사용자가 위로 올려 받은 경우만.
    static func keepsPositionOnPrepend(topicID: String, settledTopicID: String?, previousFirstID: String?) -> Bool {
        previousFirstID != nil && isSettled(topicID: topicID, settledTopicID: settledTopicID)
    }

    /// 정착 중 맨 아래로 한 번 더 내릴까(`attempt`는 이미 내린 보정 횟수, 1부터): 맨 아래 표식이 아직 나타나지 않았고 횟수가 남았다.
    /// 보정은 표식과 상관없이 적어도 한 번 한다(빈 목록에서 보이던 표식이 첫 페이지가 오며 사라졌다 다시 나타나는 중일 수 있다).
    static func shouldRetrySettle(attempt: Int, bottomVisible: Bool) -> Bool {
        !bottomVisible && attempt < settleAttempts
    }

    /// 마지막 메시지가 길어지거나(진행 중 답) 상태가 바뀌었을 때 맨 아래를 따라갈까: 정착 뒤 맨 아래 표식이 보이는 동안만.
    /// 사용자가 위로 올려 읽는 중(표식이 안 보임)이면 자리를 빼앗지 않는다.
    static func followsGrowth(topicID: String, settledTopicID: String?, bottomVisible: Bool) -> Bool {
        isSettled(topicID: topicID, settledTopicID: settledTopicID) && bottomVisible
    }

    /// 마지막 메시지 높이를 바꿀 수 있는 값을 묶은 표식(바뀌면 따라가기 판단).
    static func growthSignature(lastID: String?, textLength: Int, state: String, activityCount: Int) -> String {
        "\(lastID ?? "-")|\(textLength)|\(state)|\(activityCount)"
    }

    /// 게으른 목록은 처음엔 행 높이를 어림하므로, 맨 아래로 내린 뒤 행이 실제로 그려지면 다시 내린다(그 사이 간격).
    static let settleCorrectionDelay: Duration = .milliseconds(60)
    /// 정착 때 맨 아래로 내리는 최대 횟수(첫 번 포함).
    static let settleAttempts = 6
}

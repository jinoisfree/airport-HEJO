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
// 진행 중 답이 길어질 때의 따라가기(예전에 기본 고정점이 하던 일)는 맨 아래에 붙어 있는 동안에만 한다.
//
// 되돌아감(작업 cf0ac8ba, REQ-05): 이미 맨 아래인데 애니메이션 없이 부른 `scrollTo("bottom")`은 처리되지 않은 목표로 남았다가,
// 목록이 다음에 갱신될 때(사용자 스크롤 포함) 한 번 적용돼 위로 올린 목록을 맨 아래로 되돌렸다(정착 재시도, 높이 변화 없는 따라가기).
// 고침: 애니메이션 없이 맨 아래로 내리는 호출은 다음 런루프에서 실제 거리를 읽어 이미 맨 아래(거리 ≤ 1pt)면 부르지 않는다.
// 거리 = 기준선(맨 아래 표식의 아래 끝) − 보이는 영역 아래 끝. 목록 하단 여백은 넣지 않는다(코드가 내린 직후 0, 문서 끝 −12).
//
// 맨 아래 고정(REQ-01~03): '맨 아래에 붙어 있는가'는 표식 가시성이 아니라 실제 스크롤 위치로 정하고, 내용이 길어진 것만으로는 풀리지 않는다.
//
// 따라가기 멈춤(작업 30166788, 7절): 맨 아래로 내린 직후에는 게으른 목록의 어림 높이 때문에 거리가 잠시 수백 pt로 읽힌다. 앱이 바빠
// 맞추기가 그때 깨어나면 하단 표식만 보고 끝났고, 바로 뒤의 고정 판정이 그 거리로 고정을 풀어 이후 조각을 모두 놓쳤다.
// 고침: 따라갈 증가가 남았음을 기억하고, 실제 거리가 허용값 안에 들어온 뒤에만 맞추기를 끝낸다.
//
// 맨 아래인데 빈 화면(작업 a5bd90f3): 게으른 목록이 제 높이를 실제 글보다 길게 어림하면 화면에 걸친 끝부분에 글이 하나도 없다. 하단 표식이나
// 흐르는 답이 보인다고 괜찮다고 보면 놓친다. 개발실 창처럼 목록 끝을 차지하는 것이 있으면 특히 잘 드러난다.
// 고침: 지난 글 자리가 보이는데 글이 없으면(`ChatViewport.isBlank`) 받아 둔 글을 모두 게으른 목록 밖에서 그린다(`MessageTail.takeOlder`).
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

    /// 지금 그 이동을 시작할 수 있는가. 다른 페이지를 받는 중에는 최신 다시 읽기를 부탁해도 무시되므로, 끝난 뒤에 시작한다.
    static func canStart(_ target: Destination, phase: PageLoadPhase) -> Bool {
        target != .reloadLatest || (phase != .loadingAbove && phase != .loadingBelow)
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

    /// 읽던 글에 닿았는가: 그 글이 맨 위에 보이거나, 다른 글과 함께 맨 아래가 보여 더 올릴 수 없다.
    /// 글 없이 맨 아래 표식만 보이면(빈 목록 때의 값이 남았거나 목록 끝의 개발실 창만 보일 때) 닿은 것이 아니다.
    static func reachedRow(rowID: String, firstID: String?, bottomVisible: Bool) -> Bool {
        firstID == rowID || (firstID != nil && bottomVisible)
    }

    /// 읽던 글로 한 번 더 옮길까: 아직 닿지 않았고 횟수가 남았다.
    static func shouldRetryRow(attempt: Int, rowID: String, firstID: String?, bottomVisible: Bool) -> Bool {
        !reachedRow(rowID: rowID, firstID: firstID, bottomVisible: bottomVisible) && attempt < settleAttempts
    }

    /// 마지막 메시지가 길어지거나(진행 중 답) 상태가 바뀌었을 때 맨 아래를 따라갈까: 정착 뒤 맨 아래에 고정된 동안만.
    /// 사용자가 위로 올려 읽는 중(고정 풀림)이면 자리를 빼앗지 않는다.
    static func followsGrowth(topicID: String, settledTopicID: String?, pinnedToBottom: Bool) -> Bool {
        isSettled(topicID: topicID, settledTopicID: settledTopicID) && pinnedToBottom
    }

    /// 이번 증가를 '따라갈 것 남음'으로 기억할까: 고정된 동안이거나, 이미 최신으로 맞추는 도중일 때. 맞추는 도중에는 고정이 어림 거리로
    /// 잠시 풀려 있을 수 있어 고정을 보지 않는다.
    static func remembersGrowth(topicID: String, settledTopicID: String?, pinnedToBottom: Bool, latestRequested: Bool) -> Bool {
        followsGrowth(topicID: topicID, settledTopicID: settledTopicID, pinnedToBottom: pinnedToBottom || latestRequested)
    }

    /// 최신으로 맞추기를 끝내지 않고 이어서 맞출까: 따라갈 증가가 남았는데 실제 거리가 아직 `bottomTolerance`를 넘을 때만.
    /// `attempt`는 마지막 증가 뒤의 보정 횟수다. 새 증가가 없으면 `settleAttempts`에서 멈춰 끝없이 되풀이하지 않는다.
    static func continuesFollowing(followPending: Bool, attempt: Int, distance: CGFloat?) -> Bool {
        staysPending(followPending: followPending, distance: distance) && attempt < settleAttempts
    }

    /// 맞추기를 끝낼 때 '따라갈 것 남음'을 그대로 둘까: 아직 맨 아래에 닿지 않았을 때만. 높이가 그대로인 증가(1자 조각 등)도 여기서 지워져,
    /// 나중에 사용자가 활동 단계를 펼칠 때 목록을 끌어내리지 않는다.
    static func staysPending(followPending: Bool, distance: CGFloat?) -> Bool {
        guard followPending, let distance else { return false }
        return distance > bottomTolerance
    }

    /// 맨 아래를 잃었는가: 맨 아래에 고정돼 있는데 지난 글 자리가 비었다(`ChatViewport.isBlank`). 끝까지 내린 직후 게으른 목록이 전체 높이를
    /// 크게 잘못 어림하면 빈 자리만 남는다. 지난 글이 보이면(활동 단계를 펼친 때 등) 끌어내리지 않는다.
    static func lostBottom(pinnedToBottom: Bool, isBlank: Bool) -> Bool { pinnedToBottom && isBlank }

    /// '따라갈 것 남음'이 켜진 동안 스크롤 위치나 내용 높이가 바뀌었을 때 할 일.
    enum FollowStep: Equatable {
        /// 그대로 둔다(맞추기가 진행 중이면 그쪽이 끝낸다).
        case wait
        /// 표시를 지우고 진행 중인 맞추기도 그만둔다.
        case stop
        /// 맞추기를 다시 시작한다.
        case resume
    }

    /// 따라가는 동안 사용자가 위로 올렸는가: 위쪽 좌표가 줄고 맨 아래에서 벗어났다. 코드 스크롤은 아래로만 움직이고,
    /// 내용이 줄어 당겨질 때는 거리가 허용값 안이다.
    static func userScrolledUp(previousTop: CGFloat?, top: CGFloat?, distance: CGFloat?) -> Bool {
        guard let previousTop, let top, let distance else { return false }
        return top < previousTop && distance > bottomTolerance
    }

    /// 사용자가 위로 올렸거나 이미 맨 아래에 닿았으면 그만두고, 맞추기가 끝난 뒤 위쪽은 그대로인데 늦은 배치로 높이만 늘었으면 다시 맞춘다.
    static func followStep(latestRequested: Bool, pinnedToBottom: Bool, previousTop: CGFloat?, top: CGFloat, distance: CGFloat) -> FollowStep {
        if distance <= bottomTolerance { return latestRequested ? .wait : .stop }
        if userScrolledUp(previousTop: previousTop, top: top, distance: distance) { return .stop }
        return !latestRequested && pinnedToBottom && previousTop == top ? .resume : .wait
    }

    /// 목록 끝에 새 마지막 메시지가 붙었을 때 맨 아래로 갈까: 정착 뒤, 맨 아래에 고정 중이거나 사용자 자신이 보낸 메시지일 때만.
    /// 위로 올려 읽는 중 직원의 새 메시지가 와도 자리를 지킨다(REQ-03).
    static func scrollsToNewLastMessage(topicID: String, settledTopicID: String?, pinnedToBottom: Bool, author: AuthorKind?) -> Bool {
        isSettled(topicID: topicID, settledTopicID: settledTopicID) && (pinnedToBottom || author == .user)
    }

    /// 맨 아래 고정을 새로 정한다(REQ-02.AC-03). 보이는 영역 위쪽이 움직였으면(사용자 스크롤이든 코드 스크롤이든) `거리 ≤ bottomTolerance`로
    /// 다시 정하고(음수 = 문서 끝·넘겨 튕기는 중도 참), 움직이지 않고 내용 높이만 바뀌었으면 직전 값을 유지한다.
    static func pinnedToBottom(previous: Bool, viewportMoved: Bool, distance: CGFloat) -> Bool {
        viewportMoved ? distance <= bottomTolerance : previous
    }

    /// 애니메이션 없이 맨 아래로 내리는 `scrollTo`를 실제로 부를까(REQ-05.AC-03): 이미 맨 아래(거리 ≤ 1pt, 음수 포함)면 부르지 않는다.
    /// 거리를 아직 모르면(목록이 배치 전) 부른다.
    static func needsScrollToBottom(distance: CGFloat?) -> Bool {
        guard let distance else { return true }
        return distance > alreadyAtBottomEpsilon
    }

    /// 하단 표식까지 함께 보고 정한다. 표식이 없으면(게으른 목록이 내용 높이를 짧게 잡은 경우) 거리와 상관없이 부른다. 증가를 따라가는 중에
    /// 표식이 보이면 부르지 않는다: 이미 맨 아래이고 큰 거리는 어림이라, 부르면 처리되지 않은 목표로 남아 사용자가 올린 목록을 되돌린다.
    static func needsScrollToBottom(bottomVisible: Bool, followPending: Bool, distance: CGFloat?) -> Bool {
        guard bottomVisible else { return true }
        return !followPending && needsScrollToBottom(distance: distance)
    }

    /// 맨 아래에 붙어 있다고 보는 거리(pt). 목록 행 간격(`BubbleEntrance.rowSpacing`)과 같다: 행 하나도 올리지 않은 범위.
    static let bottomTolerance: CGFloat = 8
    /// 이미 맨 아래라고 보는 거리(pt). 화면 반올림 오차.
    static let alreadyAtBottomEpsilon: CGFloat = 1

    /// 마지막 메시지 높이를 바꿀 수 있는 값을 묶은 표식(바뀌면 따라가기 판단).
    static func growthSignature(lastID: String?, textLength: Int, state: String, activityCount: Int) -> String {
        "\(lastID ?? "-")|\(textLength)|\(state)|\(activityCount)"
    }

    /// 게으른 목록은 처음엔 행 높이를 어림하므로, 맨 아래로 내린 뒤 행이 실제로 그려지면 다시 내린다(그 사이 간격).
    static let settleCorrectionDelay: Duration = .milliseconds(60)
    /// 정착 때 맨 아래로 내리는 최대 횟수(첫 번 포함). 이어 맞추기는 마지막 증가부터 다시 센다.
    static let settleAttempts = 6
}

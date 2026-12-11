// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import CoreGraphics
import Foundation

/// 채팅 말풍선·카드의 최대 폭(REQ-HV11-04). 순수 계산이라 시험한다.
/// 기준은 **메시지 행 내용 폭**(메시지 목록 폭 − 좌우 여백 20씩)이다. 사용자·직원 말풍선, 작업 줄, 사용 목록은 `bubbleMaxWidth`,
/// 대기(허락·질문)·고객 카드는 `cardMaxWidth`를 쓴다. 둘 다 행 내용 폭을 넘지 않는다.
enum BubbleMetrics {
    /// 메시지 목록의 좌우 여백(한쪽).
    static let listHorizontalPadding: CGFloat = 20
    /// 말풍선 최대 폭의 하한.
    static let minimumBubbleWidth: CGFloat = 300
    /// 행 내용 폭에 곱하는 비율.
    static let bubbleRatio: CGFloat = 0.74
    /// 말풍선 최대 폭의 상한.
    static let maximumBubbleWidth: CGFloat = 860
    /// 카드 최대 폭의 하한.
    static let minimumCardWidth: CGFloat = 360

    /// 메시지 목록 폭에서 좌우 여백을 뺀 행 내용 폭(음수가 되지 않는다).
    static func rowContentWidth(listWidth: CGFloat) -> CGFloat {
        max(0, listWidth - listHorizontalPadding * 2)
    }

    /// 말풍선 최대 폭 = `min(max(300, 내림(행 내용 폭 × 0.74)), 860)`, 행 내용 폭 이하.
    static func bubbleMaxWidth(rowContentWidth width: CGFloat) -> CGFloat {
        let row = max(0, width)
        // 부동소수 오차(예: 500 × 0.74 = 369.999…)로 1pt 모자라지 않게 아주 작은 값을 더해 내린다.
        let scaled = (row * bubbleRatio + 1e-9).rounded(.down)
        return min(min(max(minimumBubbleWidth, scaled), maximumBubbleWidth), row)
    }

    /// 대기·고객 카드 최대 폭 = `max(360, 말풍선 최대 폭)`, 행 내용 폭 이하.
    static func cardMaxWidth(rowContentWidth width: CGFloat) -> CGFloat {
        let row = max(0, width)
        return min(max(minimumCardWidth, bubbleMaxWidth(rowContentWidth: row)), row)
    }
}

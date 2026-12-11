// HEJO v1 10단계 추가(갈래 D). 채팅 머리(보딩패스)의 높이 한도와 메시지 목록이 쓰는 높이 계산. 순수 값이라 시험한다.
import CoreGraphics

enum ChatHeaderLayout {
    /// 채팅 머리(탑승권)가 가질 수 있는 가장 큰 높이(pt). 바깥 여백 포함(`BoardingPassMetrics.maxHeaderHeight`와 같다).
    static let maxHeight: CGFloat = 80
    /// 창 높이 700에서 채팅 영역 높이 중 메시지 목록이 차지해야 하는 최소 비율(10단계 보완 2에서 계획 담당이 0.70 → 0.60으로 바꿨다).
    /// 머리와 목록은 겹치지 않는다(머리 아래에 목록이 따로 놓인다).
    static let minMessageListRatio: Double = 0.60

    /// 채팅 카드 안에서 메시지 목록이 쓰는 높이: 머리·안내 줄·입력창을 뺀 나머지 전부.
    static func messageListHeight(chatHeight: CGFloat, header: CGFloat, notice: CGFloat = 0, composer: CGFloat) -> CGFloat {
        max(0, chatHeight - header - notice - composer)
    }

    static func messageListRatio(chatHeight: CGFloat, header: CGFloat, notice: CGFloat = 0, composer: CGFloat) -> Double {
        guard chatHeight > 0 else { return 0 }
        return Double(messageListHeight(chatHeight: chatHeight, header: header, notice: notice, composer: composer) / chatHeight)
    }
}

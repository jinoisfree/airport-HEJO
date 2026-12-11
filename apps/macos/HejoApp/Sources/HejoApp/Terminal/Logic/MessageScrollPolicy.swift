// HEJO v1 10단계 보완 2(갈래 D, S16). 주제를 열 때 메시지 목록이 맨 아래(최신)에서 시작하게 하는 규칙. 순수 함수라 시험한다.
//
// 원인(AX 스모크 S16 실패): 주제를 열면 스크롤 뷰가 먼저 빈 채로 맨 위에서 만들어지고, 첫 페이지가 오면 맨 위 행들이 먼저 나타난다.
// 그 행들의 '나타남'이 위쪽(과거) 페이지 미리 받기를 부르고, 앞에 붙은 뒤 '보던 자리 지키기'(옛 첫 행을 맨 위로)가 목록을 위쪽에 묶어 두어
// 맨 아래 근처의 실패 답과 그 '다시 시도' 버튼(게으른 목록이라 화면 밖 행은 만들어지지 않는다)이 보이지 않았다.
// 고침: 첫 페이지가 오면 먼저 맨 아래로 내린 뒤에야(정착) 행 나타남을 불러오기에 알리고, 정착 전에는 '보던 자리 지키기'를 하지 않는다.
import Foundation

enum MessageScrollPolicy {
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

    /// 게으른 목록은 처음엔 행 높이를 어림하므로, 맨 아래로 한 번 내린 뒤 행이 실제로 그려지면 한 번 더 내린다(그 사이 간격).
    static let settleCorrectionDelay: Duration = .milliseconds(60)
}

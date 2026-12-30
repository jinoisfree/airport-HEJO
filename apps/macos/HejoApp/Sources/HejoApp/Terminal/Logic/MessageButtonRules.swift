// HEJO v1 7단계(갈래 D). S16 메시지 버튼 노출 규칙. 순수 함수라 시험한다.
// 10단계 추가: 메시지 아래 '복사' 버튼은 없앴다(복사는 우클릭 메뉴 H6와 채팅 머리의 대화 복사 H9). 남은 메시지 버튼은 '다시 시도'뿐이다.
import Foundation
import HejoCore

enum MessageButtonRules {
    /// 이 메시지에 둘 수 있는 버튼(설정과 무관).
    /// - 다시 시도: 실패한 직원 답에 전달 id가 있을 때(H7).
    ///   후속 답과 고르기 답은 서버가 새 전달을 거절하므로 실패해도 두지 않는다.
    /// '되돌리기 요청'(H8)은 메시지 버튼이 아니라 중지 뒤 조치라 이 규칙 밖이다.
    static func available(for message: Message) -> [ChatMessageButton] {
        message.authorKind == .agent && message.state == .failed && message.deliveryID != nil
            && !message.followUp && !message.choiceReply ? [.retry] : []
    }

    /// 설정(S16)을 입힌 보일 버튼. 끄면 '다시 시도'가 숨는다.
    static func visible(for message: Message, preferences: ChatPreferences) -> [ChatMessageButton] {
        preferences.visibleButtons(available(for: message))
    }
}

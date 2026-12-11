// HEJO v1 7단계(갈래 D). S16 메시지 버튼(복사·다시 시도) 노출 규칙. 순수 함수라 시험한다.
import Foundation
import HejoCore

enum MessageButtonRules {
    /// 이 메시지에 둘 수 있는 버튼(설정과 무관). 순서는 복사, 다시 시도.
    /// - 복사: 진행 중이 아니고 본문이 있는 메시지(사용자·직원 모두).
    /// - 다시 시도: 실패한 직원 답에 전달 id가 있을 때(H7).
    static func available(for message: Message) -> [ChatMessageButton] {
        var buttons: [ChatMessageButton] = []
        if message.state != .streaming, !message.text.isEmpty { buttons.append(.copy) }
        if message.authorKind == .agent, message.state == .failed, message.deliveryID != nil { buttons.append(.retry) }
        return buttons
    }

    /// 설정(S16)을 입힌 보일 버튼. 끄면 둘 다 숨긴다(복사는 우클릭 메뉴에 그대로 있다).
    static func visible(for message: Message, preferences: ChatPreferences) -> [ChatMessageButton] {
        preferences.visibleButtons(available(for: message))
    }
}

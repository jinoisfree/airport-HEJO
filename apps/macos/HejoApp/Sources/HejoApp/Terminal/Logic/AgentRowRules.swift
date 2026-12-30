// 채팅 직원 메시지 행의 순수 규칙(hejo-v1-3): 머리줄 치수, 글 말풍선을 그릴지, 말풍선 안 상태 글.
import CoreGraphics
import Foundation
import HejoCore

enum AgentRowRules {
    /// 머리줄 사진 지름(앱의 `AvatarView` 기본 크기와 같다).
    static let avatarSize: CGFloat = 22
    /// 머리줄 직원 이름 글자 크기(세미볼드).
    static let nameFontSize: CGFloat = 12
    /// 머리줄 시각(` · 17:29`) 글자 크기.
    static let timeFontSize: CGFloat = 11

    /// 직원 메시지의 글 말풍선을 그릴지. 답 글이 오기 전(streaming이고 보일 글이 빈) 동안만 그리지 않는다.
    /// 끝난·실패한·중단된 답은 글이 비어도 그린다(상태 글이 말풍선 안에 보인다).
    static func showsTextBubble(for message: Message) -> Bool {
        message.preludes?.isEmpty == false || !(message.state == .streaming && CustomerCardRules.fallbackText(for: message).isEmpty)
    }

    /// 머리줄에 답 복사 아이콘을 보일지. 직원 답이고 본문 글이 공백·줄바꿈만이 아닐 때만 보인다(상태·평가 가능 여부와 무관).
    static func showsCopyButton(for message: Message) -> Bool {
        message.authorKind == .agent && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 말풍선 안 상태 글. 진행 중에는 작업 줄(WorkLine)이 진행 상태를 보여 주므로 없다.
    static func stateLine(for message: Message) -> String? {
        if message.choiceReply && (message.state == .failed || message.state == .cancelled) {
            return "결과 확인 필요"
        }
        switch message.state {
        case .completed: return nil
        case .streaming: return nil
        case .failed: return "답하지 못했어요" + (message.error.map { " · " + $0.message } ?? "")
        case .cancelled: return "중단됨"
        }
    }
}

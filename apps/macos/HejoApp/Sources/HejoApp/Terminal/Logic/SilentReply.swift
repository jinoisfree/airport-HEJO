import Foundation
import HejoCore

/// 조용한 답(Hermes의 '답하지 않음' 표시) 판정. 계약의 클라이언트 규칙 하나를 여기서만 정한다.
/// 직원 메시지의 `text`가 앞뒤 공백·줄바꿈을 뺀 뒤 표시와 정확히 같으면(대소문자 무시) 말풍선을 그리지 않고 알림·새 답에도 세지 않는다.
/// 표시 뒤에 다른 글이 이어지거나, 사용자 메시지이거나, 카드가 붙은 메시지는 평소대로 다룬다.
/// 쓰는 중인 답도 지금까지의 글로 같은 판정을 한다(글이 더 붙으면 그때부터 보인다).
enum SilentReply {
    /// 소문자로 맞춘 표시 목록.
    private static let markers: Set<String> = ["[silent]", "silent", "no_reply", "no reply"]
    /// 표시와 앞뒤 공백을 넉넉히 담는 길이. 이보다 긴 글은 판정하지 않고 보이는 글로 본다.
    private static let maxMarkerBytes = 64

    static func isSilent(authorKind: AuthorKind, text: String, hasCard: Bool) -> Bool {
        // 긴 글은 표시일 수 없다. 목록을 그릴 때마다 모든 메시지에 불리므로 긴 본문을 다듬거나 소문자로 바꾸지 않는다.
        guard authorKind == .agent, !hasCard, text.utf8.count <= maxMarkerBytes else { return false }
        return markers.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// 실패한 답은 글이 표시와 같아도 숨기지 않는다(오류 문구와 '다시 시도'가 보여야 한다).
    static func isSilent(_ message: Message) -> Bool {
        isMarkerOnly(message) && message.settingChanges?.isEmpty != false && message.smsCards?.isEmpty != false
            && message.choiceCards?.isEmpty != false
    }

    /// 글이 표시뿐인 답. 설정 줄이나 문자 카드가 붙어 행을 보일 때도 이 글자는 그리지 않는다.
    static func isMarkerOnly(_ message: Message) -> Bool {
        message.state != .failed && isSilent(authorKind: message.authorKind, text: message.text, hasCard: message.card != nil)
    }

    /// 채팅 목록에 행으로 그릴 메시지(조용한 답을 뺀 나머지, 순서 유지).
    static func visibleMessages(_ messages: [Message]) -> [Message] {
        messages.filter { !isSilent($0) }
    }
}

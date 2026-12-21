// 직원 답 머리줄의 복사 아이콘(글자 없음). 모양은 `AnswerRatingView`의 버튼과 같다.
import HejoCore
import SwiftUI

struct MessageCopyButton: View {
    let message: Message
    let model: TerminalModel
    let feedback: MessageCopyFeedback
    @Environment(\.palette) private var palette

    var body: some View {
        let icon = Self.icon(copied: feedback.copied)
        Button {
            Task { await feedback.copy(message, in: model) }
        } label: {
            Image(systemName: icon.symbol)
                .font(.system(size: 12))
                .frame(width: 22, height: 22)
                .foregroundStyle(feedback.copied ? palette.ticketNumber : palette.cardSubtle)
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(icon.label)
        .accessibilityIdentifier("message.copy")
        .help(icon.help)
    }

    static func icon(copied: Bool) -> (symbol: String, label: String, help: String) {
        copied ? ("checkmark", "답 복사", "복사했어요") : ("doc.on.doc", "답 복사", "복사")
    }
}

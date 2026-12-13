import SwiftUI

/// 개인 대화 대신 고정 예문을 사용한다.
struct ChatPreviewView: View {
    @ObservedObject var store: SettingsStore
    @Environment(\.palette) private var palette

    var body: some View {
        Text("오늘 회의 내용을 정리했어요.")
            .font(.system(size: CGFloat(store.bodyTextSize.rawValue)))
            .foregroundStyle(palette.cardInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.agentBubbleBorder))
            .accessibilityIdentifier("settings.chat.preview")
    }
}

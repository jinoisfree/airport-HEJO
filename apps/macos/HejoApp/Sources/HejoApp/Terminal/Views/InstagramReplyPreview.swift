import SwiftUI

@MainActor
@Observable
final class InstagramReplyPreviewState {
    private(set) var isPresented = false

    func open() { isPresented = true }
    func close() { isPresented = false }

    func copy(_ text: String, to clipboard: any Clipboard) {
        clipboard.copy(text)
    }
}

/// 카드에서 검증한 답장 원문만 받아 표시와 복사에 함께 쓴다.
struct InstagramReplyPreview: View {
    let text: String
    let clipboard: any Clipboard
    @Local private var preview = InstagramReplyPreviewState()
    @Environment(\.palette) private var palette

    var body: some View {
        Button { preview.open() } label: {
            Label("DM 미리보기", systemImage: "iphone")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.ticketNumber)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .accessibilityLabel("인스타그램 DM 답장 미리보기")
        .accessibilityIdentifier("customer.card.replyPreview")
        .popover(isPresented: Binding(
            get: { preview.isPresented },
            set: { if !$0 { preview.close() } }
        )) {
            VStack(alignment: .leading, spacing: 12) {
                Text("인스타그램 DM 미리보기")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    Text(verbatim: text)
                        .font(.system(size: 15))
                        .foregroundStyle(palette.userBubbleInk)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 18))
                        .frame(maxWidth: 288, alignment: .trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("customer.card.replyPreview.text")
                }
                .frame(height: 320)
                Text("기기와 글자 크기에 따라 실제 줄바꿈은 달라질 수 있어요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("답장 복사") { preview.copy(text, to: clipboard) }
                        .accessibilityIdentifier("customer.card.replyPreview.copy")
                    Spacer()
                    Button("닫기") { preview.close() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("customer.card.replyPreview.close")
                }
            }
            .frame(width: 340)
            .padding(16)
        }
    }
}

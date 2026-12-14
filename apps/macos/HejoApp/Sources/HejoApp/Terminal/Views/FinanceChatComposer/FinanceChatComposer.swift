import SwiftUI

struct FinanceChatComposer: View {
    @Binding var text: String
    let name: String
    let busy: Bool
    let send: () -> Void
    let stop: () -> Void
    @Environment(\.palette) private var palette

    private var canSend: Bool {
        !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        if canSend { send() }
    }

    var input: ComposerTextView {
        ComposerTextView(
            text: text, isEditable: true, keyContext: ComposerKeyContext(running: busy),
            preferences: nil, caretRequest: CaretRequest(), textColor: NSColor(palette.composerInk),
            onTextChange: { value, _ in text = value },
            onCaretChange: { _ in },
            onKeyAction: { action in
                switch action {
                case .send: submit()
                case .stop where busy: stop()
                default: break
                }
            },
            accessibilityLabel: "\(name)에게 보낼 메시지",
            accessibilityIdentifier: "finance.composer.input")
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            input
                .frame(minHeight: ComposerTextView.minimumHeight)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("\(name)에게 질문하기")
                            .font(.system(size: 14)).foregroundStyle(palette.composerDim)
                            .lineLimit(1).padding(.top, ComposerTextView.verticalInset)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            Button(action: busy ? stop : submit) {
                Image(systemName: busy ? "stop.fill" : "arrow.up")
                    .font(.system(size: busy ? 12 : 14, weight: .bold))
                    .foregroundStyle(busy || canSend ? TerminalPalette.amberInk : palette.composerDim)
                    .frame(width: 32, height: 32)
                    .background(busy || canSend ? Color(hex: 0xF2A900) : palette.composerVoice, in: Circle())
            }
            .buttonStyle(.hejo).disabled(!busy && !canSend)
            .help(busy ? "답 멈추기 (Esc)" : "Return 로컬 집계로 질문 · Shift+Return 줄바꿈")
            .accessibilityLabel(busy ? "정지" : "로컬 집계로 질문")
            .accessibilityIdentifier(busy ? "finance.composer.stop" : "finance.composer.send")
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 12))
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(palette.composerBorder))
    }
}

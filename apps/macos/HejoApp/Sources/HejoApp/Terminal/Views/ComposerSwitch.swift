import AppKit
import HejoCore
import SwiftUI

enum ComposerSide {
    case newTopic, chat

    var name: String { self == .newTopic ? "New topic" : "Chat" }
    var fill: Color { self == .newTopic ? .white : Color(hex: 0xFFC53D) }
    var ink: Color { self == .newTopic ? Color(hex: 0x0A0D12) : TerminalPalette.amberInk }
    var rim: Color { self == .newTopic ? Color(hex: 0xD4D6DC) : fill }
}

/// 선택한 주제와 답은 그대로 두고 아래 편집기만 교체한다.
struct ChatComposer: View {
    let model: TerminalModel
    let topic: Topic
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion
    @Local private var focusChat = false

    var body: some View {
        let available = model.offersComposerSwitch
        let writing = available && model.writingNewTopic
        VStack(alignment: .leading, spacing: 8) {
            if available {
                HStack(spacing: 0) {
                    button(.newTopic, selected: writing, saved: model.hasNewTopicDraft)
                    button(.chat, selected: !writing, saved: !model.draft.text.isEmpty || !model.draft.attachments.isEmpty)
                }
                .frame(width: 202, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.composerBorder))
                .padding(.leading, 16)
                .disabled(model.recallChat != nil)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("입력창 전환")
            }
            if writing {
                TopicStartCardView(model: model, inline: true)
                    .transition(turn(-85))
            } else {
                ComposerView(model: model, topic: topic, focusOnAppear: focusChat)
                    .transition(turn(85))
            }
        }
        .onChange(of: available ? topic.id : nil, initial: true) { _, shown in
            if shown != nil { model.uncoverComposer() } else { model.coverComposer() }
        }
    }

    private func turn(_ degrees: Double) -> AnyTransition {
        .asymmetric(insertion: .modifier(active: ComposerTurn(degrees: degrees), identity: ComposerTurn(degrees: 0)),
                    removal: .identity)
    }

    private func button(_ side: ComposerSide, selected: Bool, saved: Bool) -> some View {
        let label = side == .newTopic ? "New topic, 새 주제 시작" : "Chat, 현재 주제에 이어 쓰기"
        return Button {
            guard !selected, model.selectedTopicID == topic.id else { return }
            if let field = NSApp.keyWindow?.firstResponder as? ComposerNSTextView, field.hasMarkedText() { return }
            focusChat = side == .chat
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                model.switchComposer(toNew: side == .newTopic)
            }
        } label: {
            Text(verbatim: side.name).font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(selected ? side.ink : palette.composerInk)
                .background(selected ? side.fill : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label + (!selected && saved ? ", 초안 있음" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(side == .newTopic ? "composer.newTopic" : "composer.chat")
    }
}

private struct ComposerTurn: ViewModifier {
    let degrees: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(degrees), axis: (1, 0, 0), perspective: 0.35)
    }
}

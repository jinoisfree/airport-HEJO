import AppKit
import HejoCore
import SwiftUI

enum ComposerSide {
    case newTopic, chat

    var name: String { self == .newTopic ? "New topic" : "이어서" }
    var fill: Color { self == .newTopic ? .white : Color(hex: 0xFFC53D) }
    var ink: Color { self == .newTopic ? Color(hex: 0x0A0D12) : TerminalPalette.amberInk }
    var rim: Color { self == .newTopic ? Color(hex: 0xD4D6DC) : fill }
}

struct ComposerPrefix: View {
    let side: ComposerSide
    let saved: Bool
    let toggle: () -> Void
    @Environment(\.palette) private var palette
    @ScaledMetric private var size: CGFloat = 12

    static func color(_ side: ComposerSide, _ palette: TerminalPalette) -> Color {
        if side == .newTopic { return palette.isDark ? .white : palette.composerInk }
        return palette.isDark ? side.fill : Color(hex: 0x905900)
    }

    var body: some View {
        let label = side == .chat ? "이어서 쓰는 중, 누르면 새 주제" : "새 주제 쓰는 중, 누르면 이어서"
        Button(action: toggle) {
            Text(verbatim: side.name).font(.system(size: size, weight: .semibold))
                .foregroundStyle(Self.color(side, palette))
                .padding(.horizontal, 6).frame(minHeight: 26)
                .background(palette.composerHover, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel(label + (saved ? ", 다른 쪽에 초안 있음" : ""))
        .accessibilityIdentifier("composer.prefix")
        .help("누르거나 빈 입력칸에서 Tab을 눌러 전환해요")
    }
}

/// 선택한 주제와 답은 그대로 두고 아래 편집기만 교체한다.
struct ChatComposer: View {
    let model: TerminalModel
    let topic: Topic
    @EffectiveReduceMotion private var reduceMotion
    // 전환 도중 바로 돌아와도 사라지는 편집기를 재사용하지 않고 새 칸에 커서를 둔다.
    @Local private var switchRevision = 0

    var body: some View {
        let available = model.offersComposerSwitch
        let writing = available && model.writingNewTopic
        let saved = writing ? !model.draft.text.isEmpty || !model.draft.attachments.isEmpty : model.hasNewTopicDraft
        let prefix = ComposerPrefix(side: writing ? .newTopic : .chat, saved: saved) {
            guard model.selectedTopicID == topic.id, model.writingNewTopic == writing,
                  model.offersComposerSwitch, model.recallChat == nil else { return }
            if let field = NSApp.keyWindow?.firstResponder as? ComposerNSTextView, field.hasMarkedText() { return }
            switchRevision += 1
            model.switchComposer(toNew: !writing)
        }
        ZStack(alignment: .bottom) {
            if writing {
                TopicStartCardView(model: model, inline: true, prefix: prefix)
                    .id(switchRevision)
                    .transition(.opacity)
            } else {
                ComposerView(model: model, topic: topic, focusOnAppear: switchRevision > 0, prefix: available ? prefix : nil)
                    .id(switchRevision)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: writing)
        .onChange(of: available ? topic.id : nil, initial: true) { _, shown in
            if shown != nil { model.uncoverComposer() } else { model.coverComposer() }
        }
    }
}

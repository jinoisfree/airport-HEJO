// 둘러보기 목록의 한 줄. 줄 전체는 고르기, 오른쪽 버튼은 설치이며 서로 겹치지 않는다.
import SwiftUI

struct SkillBrowseRow: View {
    let item: SkillItem
    let language: SkillLanguage
    let select: () -> Void
    let install: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.skillSelectedRow) private var selectedID

    var body: some View {
        let korean = language == .korean
        // 이름과 설명을 함께 받아야 `자동 번역` 표시를 한 번만 두고 VoiceOver 이름에도 번역을 넣을 수 있다.
        SkillTranslated(text: SkillNameTranslation.source(item.name) ?? item.name, enabled: korean && item.translatesName) { name in
            SkillTranslated(text: item.summary, enabled: korean && item.needsTranslation) { summary in
                row(SkillBrowseRules.text(item, name: name, summary: summary))
            }
        }
    }

    private func row(_ text: SkillRowText) -> some View {
        let trailing = SkillBrowseRules.trailing(item.mark)
        let selected = item.id == selectedID
        return Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    titleLine(text).frame(height: 20)
                    summaryLine(text).frame(height: 18)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                switch trailing {
                // 줄 버튼 위에 얹는 진짜 설치 버튼의 자리만 잡는다.
                case .install: installFace.hidden()
                case let .status(text, tone, busy): status(text, tone: tone, busy: busy)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(minHeight: 56)
            .background(selected ? palette.accent.opacity(0.12) : .clear)
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel(SkillBrowseRules.rowLabel(item, text: text))
        .accessibilityHint("누르면 자세한 설명을 보여요")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("skill.row.\(item.id)")
        .overlay(alignment: .trailing) {
            if trailing == .install {
                Button(action: install) { installFace }
                    .buttonStyle(.hejo)
                    .help("고른 직원에게 설치해요")
                    .accessibilityLabel("\(text.title) 설치")
                    .accessibilityIdentifier("skill.install.\(item.id)")
                    .padding(.trailing, 10)
            }
        }
    }

    private func titleLine(_ text: SkillRowText) -> some View {
        HStack(spacing: 7) {
            Text(text.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.ink)
                .lineLimit(1).layoutPriority(2)
            if let name = text.name {
                Text(name).font(.mono(11.5, .medium)).foregroundStyle(palette.dim).lineLimit(1).truncationMode(.middle)
            }
            if let source = item.sourceLabel, !source.isEmpty {
                // 이름이 같은 스킬을 가르는 표시라 이름이 길어도 줄이지 않는다.
                Text(source).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.ink).lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(palette.ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 5))
            }
            if text.tag == .title { SkillAutoTranslatedTag() }
        }
    }

    private func summaryLine(_ text: SkillRowText) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text.summary).font(.system(size: 12.5)).foregroundStyle(palette.dim).lineLimit(1)
            if text.tag == .summary { SkillAutoTranslatedTag() }
        }
    }

    private var installFace: some View {
        Text("설치").font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink)
            .padding(.horizontal, 13).frame(height: 28)
            .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
            .contentShape(Capsule())
    }

    private func status(_ text: String, tone: SkillRowTrailing.Tone, busy: Bool) -> some View {
        let color: Color = switch tone {
        case .ok: palette.ok
        case .dim: palette.dim
        case .bad: TerminalPalette.error
        case .warn: SkillBrowseColors.accentInk(palette)
        }
        return HStack(spacing: 5) {
            // 그림은 VoiceOver에서 뺀다. 체크 그림은 줄을 `선택됨`으로, 도는 그림은 줄을 버튼이 아닌 것으로 읽게 만든다.
            if busy {
                ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 14, height: 14).accessibilityHidden(true)
            } else if item.mark == .installed {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
            }
            Text(text).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(color)
        .fixedSize()
    }
}

/// 시안에만 있고 공용 색표에는 없는 색.
enum SkillBrowseColors {
    /// 강조 글자(밝은 화면에서는 호박색이 옅어 더 짙은 색을 쓴다).
    static func accentInk(_ palette: TerminalPalette) -> Color { palette.isDark ? palette.accent : Color(hex: 0x8A5C00) }
    /// 위에 붙는 묶음 제목의 바탕. 아래 줄이 비치지 않게 불투명하다.
    static func groupHeader(_ palette: TerminalPalette) -> Color { Color(hex: palette.isDark ? 0x111D2E : 0xF8F4EB) }
}

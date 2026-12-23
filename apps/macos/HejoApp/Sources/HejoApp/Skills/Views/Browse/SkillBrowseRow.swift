// 둘러보기 목록의 한 줄. 줄 전체는 고르기, 오른쪽 버튼은 설치이며 서로 겹치지 않는다.
import SwiftUI

struct SkillBrowseRow: View {
    let item: SkillItem
    let selected: Bool
    let language: SkillLanguage
    let select: () -> Void
    let install: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        let trailing = SkillBrowseRules.trailing(item.mark)
        Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    titleLine.frame(height: 20)
                    summary.frame(height: 18)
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
        .accessibilityLabel(SkillBrowseRules.rowLabel(item))
        .accessibilityHint("누르면 자세한 설명을 보여요")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("skill.row.\(item.id)")
        .overlay(alignment: .trailing) {
            if trailing == .install {
                Button(action: install) { installFace }
                    .buttonStyle(.hejo)
                    .help("고른 직원에게 설치해요")
                    .accessibilityLabel(SkillBrowseRules.installLabel(item))
                    .accessibilityIdentifier("skill.install.\(item.id)")
                    .padding(.trailing, 10)
            }
        }
    }

    private var titleLine: some View {
        HStack(spacing: 7) {
            Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.ink)
                .lineLimit(1).layoutPriority(2)
            if SkillBrowseRules.showsName(item) {
                Text(item.name).font(.mono(11.5, .medium)).foregroundStyle(palette.dim).lineLimit(1).truncationMode(.middle)
            }
            if let source = item.sourceLabel, !source.isEmpty {
                Text(source).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.ink).lineLimit(1)
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(palette.ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 5))
                    .layoutPriority(1)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if item.needsTranslation && language == .korean {
            SkillTranslatedText(text: item.summary, enabled: true, lineLimit: 1, showsTag: true)
                .font(.system(size: 12.5)).foregroundStyle(palette.dim)
        } else {
            Text(item.summary).font(.system(size: 12.5)).foregroundStyle(palette.dim).lineLimit(1)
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
            if busy {
                ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 14, height: 14)
            } else if item.mark == .installed {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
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
    static func popup(_ palette: TerminalPalette) -> Color { Color(hex: palette.isDark ? 0x1B2A40 : 0xFFFDF8) }
}

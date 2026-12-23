// 설치됨 화면과 창이 함께 쓰는 작은 부품: 색, 알약 버튼, 이름표, 목록 줄, 스위치.
import SwiftUI

enum SkillLibraryStyle {
    /// 시안의 `--accink`: 밝은 화면에서는 노란 바탕 위 글자가 읽히게 더 어두운 색을 쓴다.
    static func accentInk(_ palette: TerminalPalette) -> Color {
        palette.isDark ? palette.accent : palette.ticketNumber
    }

    /// 시안의 `--gh`: 위에 붙는 묶음 제목은 아래 줄이 비치지 않게 불투명하다.
    static func groupHeader(_ palette: TerminalPalette) -> Color {
        palette.isDark ? Color(hex: 0x111D2E) : Color(hex: 0xF8F4EB)
    }

    static func error(_ palette: TerminalPalette) -> Color {
        palette.isDark ? TerminalPalette.error : Color(hex: 0xC9372C)
    }
}

/// 테두리만 있는 알약 버튼의 겉모양(시안의 `.get`).
struct SkillLibraryPill: View {
    let title: String
    var symbol: String?
    var busy = false
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 5) {
            if busy {
                ProgressView().controlSize(.mini)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            }
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(isEnabled ? palette.ink : palette.dim)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(palette.room, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
        .opacity(isEnabled ? 1 : 0.6)
        .fixedSize()
    }
}

/// 줄 안의 작은 이름표(시안의 `.tag`). `strong`이면 강조색.
struct SkillLibraryTag: View {
    let text: String
    var symbol: String?
    var strong = false
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold)) }
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(strong ? SkillLibraryStyle.accentInk(palette) : palette.ink)
        .padding(.horizontal, 6)
        .frame(height: 17)
        .background((strong ? palette.accent.opacity(0.2) : palette.ink.opacity(0.11)), in: RoundedRectangle(cornerRadius: 5))
        .fixedSize()
    }
}

/// 켜기·끄기 스위치(시안의 `.tg`, 38×22). 진행 중에는 누를 수 없다.
struct SkillLibrarySwitch: View {
    let item: SkillItem
    let isOn: Bool
    let send: SkillSend
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        Button {
            // 진행 중인 요청이 끝나기 전에는 다시 보내지 않는다(REQ-SM-02 AC-03).
            guard !item.toggling else { return }
            send(.setEnabled(itemID: item.id, !isOn))
        } label: {
            Capsule()
                .fill(isOn ? palette.ok : palette.line)
                .frame(width: 38, height: 22)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18).padding(2)
                        .overlay { if item.toggling { ProgressView().controlSize(.mini) } }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isOn)
                .padding(.vertical, 6)
                .padding(.leading, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .disabled(item.toggling)
        .opacity(item.toggling ? 0.6 : 1)
        .help(item.toggling ? "바꾸는 중이에요. 잠시만 기다려 주세요" : (isOn ? "끄면 직원이 이 스킬을 쓰지 않아요" : "켜면 직원이 새 대화부터 써요"))
        .accessibilityLabel("\(item.title) 사용")
        .accessibilityValue(item.toggling ? "바꾸는 중" : (isOn ? "켜짐" : "꺼짐"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("skill.library.toggle.\(item.id)")
    }
}

/// 목록 줄 하나(시안의 `.it`). 줄 전체가 열기 버튼이고 스위치는 그 위에 따로 놓여 서로 겹쳐 눌리지 않는다.
struct SkillLibraryRow: View {
    let item: SkillItem
    let selected: Bool
    /// 한국어 보기일 때만 영어 설명을 기기 번역으로 바꾼다.
    let translates: Bool
    let send: SkillSend
    @Environment(\.palette) private var palette

    private var isOff: Bool { item.enabled == false }

    var body: some View {
        Button { send(.select(itemID: item.id)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isOff ? palette.dim : palette.ink)
                        .lineLimit(1)
                        .layoutPriority(2)
                    if item.name != item.title {
                        Text(item.name).font(.mono(11.5, .medium)).foregroundStyle(palette.dim).lineLimit(1).truncationMode(.middle)
                    }
                    if let source = item.sourceLabel, !source.isEmpty { SkillLibraryTag(text: source) }
                    if item.hasUpdate { SkillLibraryTag(text: "새 판", strong: true).layoutPriority(1) }
                    if item.locked { SkillLibraryTag(text: "보관", symbol: "lock.fill").layoutPriority(1) }
                    if isOff { SkillLibraryTag(text: "꺼짐").layoutPriority(1) }
                }
                .frame(height: 20)
                summary
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.dim)
                    .frame(height: 18, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            // 스위치가 놓일 자리.
            .padding(.trailing, item.enabled == nil ? 10 : 62)
            .frame(minHeight: 56)
            .background(selected ? palette.accent.opacity(0.12) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel(accessibilityName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("skill.library.row.\(item.id)")
        .overlay(alignment: .trailing) {
            if let enabled = item.enabled {
                SkillLibrarySwitch(item: item, isOn: enabled, send: send).padding(.trailing, 10)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if item.needsTranslation {
            SkillTranslatedText(text: item.summary, enabled: translates, lineLimit: 1, showsTag: true)
        } else {
            Text(item.summary).lineLimit(1)
        }
    }

    private var accessibilityName: String {
        var parts = [item.title]
        if item.name != item.title { parts.append(item.name) }
        if item.hasUpdate { parts.append("새 판 있음") }
        if item.locked { parts.append("계속 보관") }
        if !item.summary.isEmpty { parts.append(item.summary) }
        return parts.joined(separator: ", ")
    }
}

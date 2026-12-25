// 예약 화면의 공용 부품: 알약 단추, 고르기 단추, 스위치, 결과 표시, 안내 자리.
import HejoCore
import SwiftUI

extension ScheduleMark {
    func color(_ palette: TerminalPalette) -> Color {
        switch self {
        case .failed, .undelivered: palette.skillRed
        case .missed, .needsAnswer, .sending: SkillBrowseColors.accentInk(palette)
        case .running, .ok: palette.ok
        case .next, .stopped, .unknown: palette.cardSubtle
        }
    }
}

/// 테두리만 있는 작은 단추. `prominent`면 호박색으로 채운다.
struct SchedulePill: View {
    let title: String
    var symbol: String?
    var prominent = false
    var destructive = false
    var id = ""
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(prominent ? TerminalPalette.amberInk : destructive ? palette.skillRed : palette.ink)
            .padding(.horizontal, 12).frame(height: 28)
            .background(prominent ? palette.accent : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(prominent ? .clear : palette.line))
            .contentShape(Capsule())
        }
        .buttonStyle(.hejo)
        .opacity(isEnabled ? 1 : 0.45)
        .fixedSize()
        .accessibilityIdentifier(id)
    }
}

/// 여럿 가운데 고르는 단추. 고르면 VoiceOver에 `선택됨`으로 읽힌다.
struct ScheduleChoice<Label: View>: View {
    let selected: Bool
    var id = ""
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            label
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? SkillBrowseColors.accentInk(palette) : palette.cardInk)
                .padding(.horizontal, 11).frame(minHeight: 28)
                .background(selected ? palette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? palette.accent : palette.composerBorder))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.hejo)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

extension ScheduleChoice where Label == Text {
    init(_ title: String, selected: Bool, id: String = "", action: @escaping () -> Void) {
        self.init(selected: selected, id: id, action: action) { Text(title) }
    }
}

/// 예약을 켜고 끄는 스위치.
struct ScheduleSwitch: View {
    let name: String
    let isOn: Bool
    var id = ""
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) { Text("\(name) 켜기") }
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
            .accessibilityLabel("\(name) 켜기")
            .accessibilityIdentifier(id)
    }
}

/// 결과의 그림과 말.
struct ScheduleMarkLabel: View {
    let mark: ScheduleMark
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            if mark == .running {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: mark.symbol).font(.system(size: 11, weight: .semibold))
            }
            Text(mark.label)
        }
        .foregroundStyle(mark.color(palette))
        .accessibilityElement(children: .combine)
    }
}

/// 자료 대신 보이는 안내(비어 있음, 실패, 연결 전).
struct ScheduleNoticePane<Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder let actions: Actions
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(message).foregroundStyle(palette.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 8) { actions }.padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 오른쪽 392pt 카드의 바탕.
struct ScheduleCard: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .foregroundStyle(palette.cardInk)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder))
    }
}

extension View {
    func scheduleCard() -> some View { modifier(ScheduleCard()) }
}

/// 예약 결과로 들어온 글의 `예약 · 이름`. 누르면 그 예약이 열린다.
struct ScheduleMessageMark: View {
    let schedule: MessageSchedule
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: open) {
            HStack(spacing: 4) {
                Image(systemName: schedule.ok ? "clock" : "exclamationmark.triangle").font(.system(size: 10, weight: .semibold))
                Text("예약 · \(schedule.name)").lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(schedule.ok ? palette.cardSubtle : palette.skillRed)
        }
        .buttonStyle(.hejo)
        .help("예약 화면에서 보기")
        .accessibilityLabel(schedule.ok ? "예약 결과, \(schedule.name)" : "마치지 못한 예약, \(schedule.name)")
        .accessibilityHint("예약 화면에서 보기")
        .accessibilityIdentifier("message.schedule")
    }
}

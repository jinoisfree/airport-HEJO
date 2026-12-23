// 상세 화면의 작은 부품: 버튼, 스위치, 상자, 탑승권 머리.
import SwiftUI

extension TerminalPalette {
    /// 상세 카드 안 상자(시안의 `--box`, `--boxb`, `--hov`, `--red`).
    var skillBox: Color { agentBubble }
    var skillBoxBorder: Color { agentBubbleBorder }
    var skillHover: Color { composerHover }
    var skillRed: Color { isDark ? TerminalPalette.error : Color(hex: 0xC9372C) }

    func skillTone(_ tone: SkillDetailTone) -> Color {
        switch tone {
        case .plain: cardSubtle
        case .ok: ok
        case .caution: ticketNumber
        case .bad: skillRed
        }
    }
}

/// 상세의 모든 버튼이 지나는 길. 누를 수 없으면 꺼지고 이유를 도움말로 보인다.
struct SkillDetailPress<Label: View>: View {
    let control: SkillDetailControl
    let send: SkillSend
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button { SkillDetailPlan.press(control, send) } label: { label() }
            .buttonStyle(.hejo)
            .disabled(control.action == nil)
            .help(control.reason ?? "")
            .accessibilityLabel(control.title)
            .accessibilityHint(control.reason ?? "")
            .accessibilityIdentifier(control.id)
    }
}

enum SkillDetailFace {
    case go, outline, danger, pill
}

/// 글자 버튼. `go`는 아래 큰 버튼, `outline`·`danger`는 옆 버튼, `pill`은 상자 안 작은 버튼.
struct SkillDetailButton: View {
    let control: SkillDetailControl
    var face: SkillDetailFace = .outline
    var fills = false
    let send: SkillSend
    @Environment(\.palette) private var palette

    var body: some View {
        SkillDetailPress(control: control, send: send) {
            HStack(spacing: 7) {
                if control.busy { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Text(control.title)
                    .font(.system(size: face == .go ? 14 : 13, weight: face == .go ? .bold : .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(face == .go ? 3 : 1)
                    .fixedSize(horizontal: face != .go, vertical: true)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, face == .pill ? 13 : 14)
            .padding(.vertical, face == .go ? 6 : 0)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: face == .pill ? 28 : 38)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
        }
    }

    private var enabled: Bool { control.action != nil }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: face == .pill ? 14 : 11) }

    private var ink: Color {
        switch face {
        case .go: enabled ? TerminalPalette.amberInk : palette.cardSubtle
        case .danger: enabled ? palette.skillRed : palette.cardSubtle
        case .outline, .pill: enabled ? palette.cardInk : palette.cardSubtle
        }
    }

    private var fill: Color {
        guard face == .go else { return .clear }
        return enabled ? Color(hex: 0xF2B01E) : palette.skillHover
    }

    private var border: Color { face == .go ? .clear : palette.skillBoxBorder }
}

/// 켜기·끄기 한 줄: 왼쪽에 이름과 설명, 오른쪽에 스위치.
struct SkillDetailSwitchRow: View {
    let plan: SkillDetailPlan.Switch
    let send: SkillSend
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.control.title).font(.system(size: 13, weight: .semibold))
                if let note = plan.control.reason ?? plan.note {
                    Text(note).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SkillDetailPress(control: plan.control, send: send) {
                Capsule().fill(plan.isOn ? palette.ok : palette.cardInk.opacity(0.22))
                    .frame(width: 38, height: 22)
                    .overlay(alignment: plan.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 18, height: 18).padding(2)
                    }
                    .opacity(plan.control.action == nil ? 0.45 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: plan.isOn)
            }
            .accessibilityValue(plan.isOn ? "켜짐" : "꺼짐")
            .accessibilityAddTraits(.isToggle)
        }
    }
}

struct SkillDetailBox: ViewModifier {
    @Environment(\.palette) private var palette
    var border: Color?
    var radius: CGFloat = 11

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.skillBox, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(border ?? palette.skillBoxBorder, lineWidth: 1))
    }
}

extension View {
    func skillDetailBox(border: Color? = nil, radius: CGFloat = 11) -> some View {
        modifier(SkillDetailBox(border: border, radius: radius))
    }
}

/// 작은 이름표(설정됨, 필요, AI가 쓴 설명 등).
struct SkillDetailTag: View {
    let text: String
    var tone: SkillDetailTone = .plain
    @Environment(\.palette) private var palette

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tone == .plain ? palette.cardSubtle : palette.skillTone(tone))
            .lineLimit(1)
            .padding(.horizontal, 6).frame(height: 17)
            .background((tone == .plain ? palette.cardInk : palette.skillTone(tone)).opacity(tone == .plain ? 0.08 : 0.16),
                        in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }
}

struct SkillDetailHeading: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}

/// 탑승권 머리(시안의 `.pass`): 식별자, 스킬 → 직원, 오른쪽 보안 칸, 설치됨 도장.
struct SkillDetailPass: View {
    let state: SkillDetailState
    @Environment(\.palette) private var palette

    var body: some View {
        let stub = SkillDetailPlan.stub(state)
        let installed = SkillDetailPlan.isInstalled(state.item)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(SkillDetailPlan.code(state.item))
                    .font(.mono(10, .medium)).kerning(0.4).foregroundStyle(palette.cardSubtle)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text(state.item.title).lineLimit(1).layoutPriority(1)
                    Image(systemName: "airplane").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    AvatarView(profile: state.staff.profile, name: state.staff.name, size: 18)
                    // 스킬 이름이 길어도 누구에게 가는지는 보여야 한다.
                    Text(state.staff.name).lineLimit(1).frame(maxWidth: 110, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                }
                .font(.system(size: 14.5, weight: .bold)).foregroundStyle(palette.ticketInk)
            }
            .padding(.vertical, 10).padding(.leading, 14).padding(.trailing, installed ? 88 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(state.item.title), \(state.staff.name)에게, \(SkillDetailPlan.code(state.item))")
            .accessibilityIdentifier("skill.detail.pass")

            VStack(spacing: 1) {
                Text(stub.label).font(.system(size: 10, weight: .medium)).foregroundStyle(palette.cardSubtle)
                Text(stub.word).font(.system(size: 14, weight: .bold))
                    .foregroundStyle(stub.tone == .plain ? palette.ticketNumber : palette.skillTone(stub.tone))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: 64).frame(maxHeight: .infinity)
            .background(palette.ticketStub)
            .overlay(alignment: .leading) {
                SkillDetailPerforation().stroke(palette.cardInk.opacity(0.2), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .frame(width: 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(stub.label) \(stub.word)")
            .accessibilityIdentifier("skill.detail.stub")
        }
        .frame(height: 64)
        .background(palette.ticket)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.cardInk.opacity(0.12), lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if installed {
                Text("설치됨")
                    .font(.system(size: 15, weight: .heavy)).foregroundStyle(palette.stamp)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(palette.ticket.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.stamp, lineWidth: 2.5))
                    .opacity(0.78)
                    .rotationEffect(.degrees(-9))
                    .padding(.trailing, 76).padding(.top, 15)
                    .accessibilityLabel("설치됨 도장")
                    .accessibilityIdentifier("skill.detail.stamp")
            }
        }
    }
}

private struct SkillDetailPerforation: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

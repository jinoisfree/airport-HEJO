// '맨 아래로 가기' 버튼(시안 A2: 글자 알약). 자리와 표시 조건은 목록이 정하고, 여기서는 모양만 그린다.
import SwiftUI

struct LatestMessageButton: View {
    let newReplies: Int
    let visible: Bool
    let enabled: Bool
    let action: () -> Void

    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        // 움직임을 이 상자 안에만 건다. 밖에서 걸면 대화 목록까지 함께 움직인다.
        // 뺀 뷰는 마지막 글자를 그대로 지니므로, 사라지는 동안 '새 답'이 '맨 아래'로 바뀌어 보이지 않는다.
        ZStack(alignment: .bottomTrailing) {
            if visible {
                pill.transition(appearance)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: LatestMessageMetrics.duration), value: visible)
    }

    private var appearance: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .modifier(active: LatestMessageAppearance(hidden: true), identity: LatestMessageAppearance(hidden: false))
    }

    private var pill: some View {
        let look = LatestMessageLook.make(isDark: palette.isDark, hasNew: newReplies > 0)
        return Button { action() } label: {
            HStack(spacing: 4) {
                Text(LatestMessageRules.title(newReplies: newReplies)).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(look.ink)
            .fixedSize()
            .padding(.leading, 12).padding(.trailing, 9)
            .frame(height: LatestMessageMetrics.height)
            .background { Capsule().fill(look.fill) }
            .overlay { Capsule().strokeBorder(look.line, lineWidth: 1) }
        }
        .buttonStyle(.hejo)
        .disabled(!enabled)
        .help("맨 아래로 가기")
        .accessibilityLabel(LatestMessageRules.accessibilityLabel(newReplies: newReplies))
        .accessibilityIdentifier("chat.latest")
        // 공용 버튼은 쉬는 동안 조금 비친다. 뒤 글자가 보이지 않게 같은 색을 한 겹 더 깐다.
        // 누르면 버튼이 줄어들므로 가장자리로 삐져나오지 않을 만큼 안으로 들인다. 그림자도 이 겹에 두어야 바탕색에 섞여 어두워지지 않는다.
        .background {
            Capsule().fill(look.fill).padding(2)
                .shadow(color: look.shadow, radius: look.shadowRadius, y: look.shadowY)
                .accessibilityHidden(true)
        }
        // 글자 수가 바뀔 때 폭이 움직이면 글자가 잘리거나 겹쳐 보이므로 한 번에 바꾼다.
        .transaction(value: newReplies) { $0.animation = nil }
    }
}

private enum LatestMessageMetrics {
    static let height: CGFloat = 30
    static let duration: Double = 0.18
    static let rise: CGFloat = 8
}

/// 나타나고 사라지는 모습. 사라지기 시작하면 다 사라지기 전에도 눌리지 않는다.
private struct LatestMessageAppearance: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden ? LatestMessageMetrics.rise : 0)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}

/// 버튼의 색과 그림자. 채팅 바탕 위에 떠 보여야 해서 말풍선 색과 따로 둔다.
private struct LatestMessageLook {
    let fill: Color
    let ink: Color
    let line: Color
    let shadow: Color
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    private static let darkFill = Color(hex: 0x4A4E59)
    private static let darkLine = Color(hex: 0x686D7A)
    private static let lightInk = Color(hex: 0x171717)
    private static let lightLine = Color(hex: 0x171717, opacity: 0.2)
    private static let newInk = Color(hex: 0x0A1A2B)
    private static let darkShadow = Color.black.opacity(0.45)
    private static let lightShadow = Color(hex: 0x171E2D, opacity: 0.24)

    static func make(isDark: Bool, hasNew: Bool) -> LatestMessageLook {
        LatestMessageLook(
            fill: hasNew ? TerminalPalette.boardBlue : isDark ? darkFill : .white,
            ink: hasNew ? newInk : isDark ? .white : lightInk,
            line: hasNew ? TerminalPalette.boardBlue : isDark ? darkLine : lightLine,
            shadow: isDark ? darkShadow : lightShadow,
            shadowRadius: isDark ? 7 : 6, shadowY: isDark ? 4 : 3)
    }
}

/// 버튼을 눌렀을 때의 밀어 올리기를 보는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
@MainActor final class LatestGlideProbe {
    /// 떠 있는 목록의 밀어 올리기 값.
    weak var push: ListPush?
    /// 버튼 때문에 시작한 밀기의 거리.
    private(set) var glides: [CGFloat] = []

    func record(_ distance: CGFloat) { glides.append(distance) }
}

private struct LatestGlideProbeKey: EnvironmentKey {
    static let defaultValue: LatestGlideProbe? = nil
}

extension EnvironmentValues {
    var latestGlideProbe: LatestGlideProbe? {
        get { self[LatestGlideProbeKey.self] }
        set { self[LatestGlideProbeKey.self] = newValue }
    }
}

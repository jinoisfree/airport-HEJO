// 통화 버튼과 통화 줄이 함께 쓰는 작은 부품. 색은 모두 기존 테마(`TerminalPalette`)와 앱에서 이미 쓰는 값이다.
import SwiftUI

extension TerminalPalette {
    /// 위쪽 막대와 통화 줄의 상태 색.
    func voiceTone(_ tone: VoiceTone, onBar: Bool = false) -> Color {
        switch tone {
        case .ok: ok
        case .quiet: onBar ? dim : cardSubtle
        case .accent: accent
        // 안내판의 파랑은 밝은 바탕에서 흐려 밝은 테마에서는 링크 색을 쓴다.
        case .speaking: isDark ? Self.boardBlue : Color(hex: MarkdownTheme.light.linkInk)
        case .error: Self.error
        }
    }
}

/// 소리 물결 다섯 줄. 장식이라 읽어 주지 않는다. '동작 줄이기'에서는 멈춘 모양으로 그린다.
struct VoiceWave: View {
    @EffectiveReduceMotion private var reduceMotion
    let wave: VoiceBarContent.Wave
    let color: Color
    var animates = true

    static let size = CGSize(width: 25, height: 20)
    private static let still: CGFloat = 5
    private static let resting: [CGFloat] = [8, 14, 10, 16, 9]
    /// 줄마다 시작을 어긋나게 해 나란히 움직이지 않게 한다(시안의 animation-delay).
    private static let delays = [0, 0.5, 0.25, 0.7, 0.1]

    var body: some View {
        Group {
            if animates, !reduceMotion, wave != .still {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { timeline in
                    bars(at: timeline.date.timeIntervalSinceReferenceDate)
                }
            } else {
                bars(at: nil)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }

    private func bars(at time: TimeInterval?) -> some View {
        Canvas { context, size in
            for index in 0..<5 {
                var height = wave == .moving ? Self.resting[index] : Self.still
                var opacity = 1.0
                if let time {
                    // 0…1을 오가는 값. 움직임은 1.8초, 기다림은 1.1초에 한 번 돌아온다.
                    let period = wave == .moving ? 1.8 : 1.1
                    let phase = (1 - cos((time + (wave == .moving ? Self.delays[index] : 0)) / period * 2 * .pi)) / 2
                    if wave == .moving { height = 4 + 15 * phase } else { opacity = 0.25 + 0.75 * phase }
                }
                let bar = CGRect(x: CGFloat(index) * 5.5, y: (size.height - height) / 2, width: 3, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(color.opacity(opacity)))
            }
        }
    }
}

/// 통화 시간. 연결 전이면 아무것도 그리지 않는다.
struct VoiceElapsed: View {
    let startedAt: Date?
    let color: Color

    var body: some View {
        if let startedAt {
            TimelineView(.periodic(from: startedAt, by: 1)) { timeline in
                let time = VoiceCallText.clock(from: startedAt, to: timeline.date)
                Text(time)
                    .font(.mono(11.5, .medium)).foregroundStyle(color).lineLimit(1).fixedSize()
                    .accessibilityLabel("통화 시간 \(time)")
            }
        }
    }
}

/// 둥근 그림 버튼(음소거·끊기·닫기).
struct VoiceIconButton: View {
    /// `bare`는 바탕 없이 그림만 둔다.
    enum Look { case plain, bare, on, end }

    @Environment(\.palette) private var palette
    let symbol: String
    let label: String
    var look: Look = .plain
    var size: CGFloat = 32
    /// 위쪽 막대 위에 놓이는가(채팅 카드와 바탕 색이 다르다).
    var onBar = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 28 ? 14 : 11, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .contentShape(.focusEffect, Circle())
        }
        .buttonStyle(.hejo)
        .help(label)
        .accessibilityLabel(label)
    }

    private var ink: Color {
        switch look {
        case .plain, .bare: onBar ? palette.ink : palette.composerInk
        case .on: onBar ? palette.background : palette.cardBackground
        case .end: .white
        }
    }

    private var fill: Color {
        switch look {
        case .plain: palette.composerHover
        case .bare: .clear
        case .on: onBar ? palette.ink : palette.cardInk
        case .end: .red
        }
    }
}

/// 음소거 버튼. 켜짐을 색·그림·읽기 값으로 함께 알린다.
struct VoiceMuteButton: View {
    let calling: any VoiceCalling
    var size: CGFloat = 32
    var onBar = false

    var body: some View {
        VoiceIconButton(symbol: calling.muted ? "mic.slash" : "mic", label: "음소거",
                        look: calling.muted ? .on : .plain, size: size, onBar: onBar) { calling.toggleMute() }
            .help(calling.muted ? "음소거 해제" : "음소거")
            .accessibilityValue(calling.muted ? "켬" : "끔")
            .accessibilityAddTraits(.isToggle)
            .accessibilityIdentifier("voice.mute")
    }
}

/// 글자 버튼(시안의 `.txt`·`.lv`).
struct VoiceTextButton: View {
    enum Look {
        /// 테두리만.
        case outline
        /// 옅은 바탕(켜고 끄는 버튼의 꺼짐).
        case soft
        /// 노란 바탕(켜짐·가장 중요한 동작).
        case filled
    }

    @Environment(\.palette) private var palette
    let title: String
    var look: Look = .outline
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(look == .filled ? TerminalPalette.amberInk : palette.composerInk)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(fill, in: Capsule())
                .overlay(Capsule().strokeBorder(look == .outline ? palette.composerBorder : .clear, lineWidth: 1))
                .contentShape(.focusEffect, Capsule())
        }
        .buttonStyle(.hejo)
    }

    private var fill: Color {
        switch look {
        case .outline: .clear
        case .soft: palette.composerHover
        case .filled: Color(hex: 0xF2A900)
        }
    }
}

// 위쪽 막대의 '헤드 통화'('내 답 필요' 왼쪽). 통화가 시작되면 같은 자리에서 통화 표시로 바뀐다.
import SwiftUI

struct VoiceCallButton: View {
    let calling: any VoiceCalling
    /// 라이트 창: 자리가 모자라면 시간, 글자 순으로 줄인다.
    let compact: Bool
    /// 음성 주제가 화면에 없어 통화 줄이 보이지 않을 때 음소거·끊기를 함께 둔다(시안의 '다른 주제'·'설정').
    var showsControls = false
    @Environment(\.palette) private var palette

    var body: some View {
        if let pill = VoiceCallText.pill(phase: calling.phase, muted: calling.muted, hasTopic: calling.topicID != nil) {
            let controls = showsControls && calling.phase.isInCall
            fitted {
                callPill(pill, title: true, time: true, controls: controls)
            } narrow: {
                if controls { callPill(pill, title: false, time: true, controls: true) }
                callPill(pill, title: false, time: true, controls: false)
                callPill(pill, title: false, time: false, controls: false)
            }
        } else {
            fitted { startButton(title: true) } narrow: { startButton(title: false) }
        }
    }

    /// 넓은 창에서는 줄지 않아 주제 이름이 먼저 줄어든다. 라이트 창에서는 남은 폭에 드는 가장 큰 모양을 쓴다.
    @ViewBuilder private func fitted(
        @ViewBuilder full: () -> some View, @ViewBuilder narrow: () -> some View
    ) -> some View {
        if compact {
            ViewThatFits(in: .horizontal) {
                full()
                narrow()
            }
            .layoutPriority(1)
        } else {
            full().fixedSize()
        }
    }

    private func startButton(title: Bool) -> some View {
        Button { calling.start() } label: {
            HStack(spacing: 6) {
                Image(systemName: "phone").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.ok)
                if title {
                    Text(VoiceCallText.start)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1).fixedSize()
                }
            }
            .padding(.leading, title ? 10 : 9).padding(.trailing, title ? 12 : 9)
            .frame(height: 30)
            .background(palette.room, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
            .contentShape(.focusEffect, Capsule())
        }
        .buttonStyle(.hejo)
        .disabled(calling.enabling)
        .help("헤드와 통화")
        .accessibilityLabel("헤드와 통화")
        .accessibilityIdentifier("voice.start")
    }

    private func callPill(_ pill: VoiceCallText.Pill, title: Bool, time: Bool, controls: Bool) -> some View {
        let tone = palette.voiceTone(pill.tone, onBar: true)
        return HStack(spacing: 4) {
            Button { calling.openTopic() } label: {
                HStack(spacing: 8) {
                    // 움직이는 물결은 통화 줄 한 곳에만 둔다.
                    VoiceWave(wave: pill.wave, color: tone, animates: false)
                    if title {
                        Text(pill.title)
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1).fixedSize()
                    }
                    if time, calling.phase.isInCall { VoiceElapsed(startedAt: calling.startedAt, color: palette.dim) }
                }
                .padding(.leading, title ? 11 : 8).padding(.trailing, controls ? 4 : title ? 11 : 8)
                .frame(height: 30)
                .contentShape(.focusEffect, Capsule())
            }
            .buttonStyle(.hejo)
            .help("음성대화로 돌아가기")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label(pill))
            .accessibilityHint("음성대화 주제를 열어요")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("voice.open")
            if controls {
                VoiceMuteButton(calling: calling, size: 24, onBar: true)
                VoiceIconButton(symbol: "phone.down.fill", label: "통화 끊기", look: .end, size: 24, onBar: true) {
                    calling.hangUp()
                }
                .accessibilityIdentifier("voice.hangUp")
            }
        }
        .padding(.trailing, controls ? 3 : 0)
        .background(palette.room, in: Capsule())
        .overlay(Capsule().strokeBorder(pill.tone == .error ? tone : palette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(calling.phase.isInCall ? "진행 중인 통화" : "음성 통화")
    }

    /// 막대에는 '통화 중'만 보여도 읽을 때는 지금 상태까지 알린다.
    private func label(_ pill: VoiceCallText.Pill) -> String {
        guard calling.phase.isInCall, calling.phase != .connecting,
              let state = VoiceCallText.bar(phase: calling.phase, muted: calling.muted)?.title, state != pill.title
        else { return pill.title }
        return "\(pill.title), \(state)"
    }
}

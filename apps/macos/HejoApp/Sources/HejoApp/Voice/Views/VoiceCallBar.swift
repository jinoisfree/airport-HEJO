// 채팅 입력칸 위의 통화 줄. 통화 중 상태와 버튼, 설정 필요 안내, 실패 이유를 같은 자리에 보인다.
// 문구와 버튼은 `VoiceCallText.bar`가 정하고 여기서는 그리기만 한다. 바깥 여백(좌우 12, 아래 8)을 스스로 갖는다.
import SwiftUI

struct VoiceCallBar: View {
    let calling: any VoiceCalling
    /// 헤드를 정하는 설정 화면을 연다. 없으면 그 자리에 '다시 확인'을 둔다.
    var openHeadSettings: (() -> Void)?
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    /// 시스템 설정 › 개인정보 보호 및 보안 › 마이크.
    static let microphoneSettings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone")!

    var body: some View {
        if let content = VoiceCallText.bar(
            phase: calling.phase, muted: calling.muted, deepNext: calling.deepNext, caption: calling.caption,
            settings: calling.settings, canOpenHeadSettings: openHeadSettings != nil) {
            Group {
                if case .needsSetup = calling.phase { setup(content) } else { call(content) }
            }
            .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(
                content.tone == .error ? TerminalPalette.error : palette.composerBorder, lineWidth: 1))
            .padding(.horizontal, 12).padding(.bottom, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("음성 통화")
            // 창이 낮으면 대화 목록이 먼저 줄어든다.
            .layoutPriority(1)
        }
    }

    // MARK: 통화 중·실패

    private func call(_ content: VoiceBarContent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                line(content, wave: true, time: true)
                line(content, wave: true, time: false)
                line(content, wave: false, time: false)
            }
            .frame(height: 32)
            detail(content)
        }
        .padding(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 9))
    }

    private func line(_ content: VoiceBarContent, wave: Bool, time: Bool) -> some View {
        HStack(spacing: 8) {
            if wave { VoiceWave(wave: content.wave, color: palette.voiceTone(content.tone)) }
            Text(content.title)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.cardInk).lineLimit(1).fixedSize()
                .accessibilityAddTraits(.updatesFrequently)
            if content.showsDeepBadge { deepBadge }
            if time, calling.phase.isInCall { VoiceElapsed(startedAt: calling.startedAt, color: palette.cardSubtle) }
            Spacer(minLength: 0)
            ForEach(content.actions, id: \.self) { button($0, content) }
        }
    }

    private var deepBadge: some View {
        Text(VoiceCallText.deep)
            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(palette.ticketNumber)
            .padding(.horizontal, 5).frame(height: 18)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(palette.accent.opacity(0.6), lineWidth: 1))
            .accessibilityLabel("고급 모델의 답")
    }

    @ViewBuilder private func detail(_ content: VoiceBarContent) -> some View {
        if content.isCaption {
            // 자막은 말하는 동안 계속 길어지므로 한 줄에서 앞을 줄이고 방금 한 말을 보인다.
            Text(content.detail)
                .font(.system(size: 13)).foregroundStyle(palette.cardInk)
                .lineLimit(1).truncationMode(.head)
                .padding(.trailing, 6)
                .accessibilityLabel("자막, \(content.detail)")
        } else {
            Text(content.detail)
                .font(.system(size: 13)).foregroundStyle(palette.composerInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 6)
        }
    }

    // MARK: 설정 필요

    private func setup(_ content: VoiceBarContent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(content.title)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.cardInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if content.actions.contains(.dismiss) { button(.dismiss, content, inTitle: true) }
            }
            if content.points.isEmpty {
                detail(content)
            } else {
                // 낮은 창에서도 버튼은 늘 보이고 안내만 스크롤된다.
                ViewThatFits(in: .vertical) {
                    points(content.points)
                    ScrollView { points(content.points) }
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(content.actions.filter { $0 != .dismiss }, id: \.self) { button($0, content) }
            }
        }
        .padding(EdgeInsets(top: 9, leading: 14, bottom: 10, trailing: 10))
        .disabled(calling.enabling)
    }

    private func points(_ points: [VoiceBarContent.Point]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(points, id: \.text) { point in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("·").accessibilityHidden(true)
                    Text(point.text)
                        .fontWeight(point.important ? .semibold : .regular)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                .foregroundStyle(point.important ? palette.cardInk : palette.composerInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 버튼

    @ViewBuilder private func button(_ action: VoiceBarAction, _ content: VoiceBarContent, inTitle: Bool = false) -> some View {
        switch action {
        case .deep:
            VoiceTextButton(title: VoiceCallText.deep, look: calling.deepNext ? .filled : .soft) { calling.toggleDeepNext() }
                .help("다음 요청 한 번만 고급 모델로")
                .accessibilityLabel("다음 요청은 고급 모델로")
                .accessibilityValue(calling.deepNext ? "켬" : "끔")
                .accessibilityAddTraits(.isToggle)
                .accessibilityIdentifier("voice.deep")
        case .cancelTurn:
            VoiceTextButton(title: "취소") { calling.cancelTurn() }
                .help("이 답을 취소하고 다시 듣기")
                .accessibilityLabel("답 취소").accessibilityIdentifier("voice.cancelTurn")
        case .stopSpeaking:
            VoiceTextButton(title: "멈추기") { calling.stopSpeaking() }
                .help("읽기를 멈추고 다시 듣기")
                .accessibilityLabel("말 멈추기").accessibilityIdentifier("voice.stopSpeaking")
        case .mute:
            VoiceMuteButton(calling: calling)
        case .hangUp:
            VoiceIconButton(symbol: "phone.down.fill", label: "통화 끊기", look: .end) { calling.hangUp() }
                .accessibilityIdentifier("voice.hangUp")
        case .retry:
            VoiceTextButton(title: content.retryTitle) { calling.start() }.accessibilityIdentifier("voice.retry")
        case .enable:
            VoiceTextButton(title: calling.enabling ? VoiceCallText.enabling : VoiceCallText.enable,
                            look: calling.enabling ? .soft : .filled) {
                // 요청이 가는 동안 한 번 더 눌려도 두 번 켜지 않는다.
                if !calling.enabling { calling.enable() }
            }
            .accessibilityIdentifier("voice.enable")
        case .openMicrophoneSettings:
            VoiceTextButton(title: "마이크 설정 열기") { openURL(Self.microphoneSettings) }
                .accessibilityIdentifier("voice.microphoneSettings")
        case .openHeadSettings:
            VoiceTextButton(title: "설정 열기") { openHeadSettings?() }.accessibilityIdentifier("voice.headSettings")
        case .dismiss:
            VoiceIconButton(symbol: "xmark", label: "닫기", look: inTitle ? .bare : .plain, size: inTitle ? 24 : 32) { calling.dismiss() }
                .accessibilityIdentifier("voice.dismiss")
        }
    }
}

/// 주제 맨 아래의 '통화 종료 · 3분 12초'와 '다시 통화'. 통화 중에는 버튼을 감춘다.
struct VoiceEndedRow: View {
    let record: VoiceEndedRecord
    let calling: any VoiceCalling
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "phone").font(.system(size: 11)).accessibilityHidden(true)
                    Text(VoiceCallText.ended(record)).lineLimit(1).fixedSize()
                }
                .accessibilityElement(children: .combine)
                if !calling.phase.isInCall {
                    Button { calling.start() } label: {
                        Text(VoiceCallText.callAgain)
                            .fontWeight(.semibold).foregroundStyle(palette.cardInk).lineLimit(1).fixedSize()
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(palette.composerHover, in: Capsule())
                            .contentShape(.focusEffect, Capsule())
                    }
                    .buttonStyle(.hejo)
                    .disabled(calling.enabling)
                    .help("헤드와 다시 통화")
                    .accessibilityIdentifier("voice.callAgain")
                }
            }
            if let reason = VoiceCallText.endReason(record.reason) {
                Text(reason).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.cardSubtle)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

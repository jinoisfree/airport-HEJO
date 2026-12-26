// 헤드가 보내려는 문자의 확인 카드(계약 5절 `SmsCard`, 6절 **헤드 문자**). 문구는 웹앱의 `smscards.js`와 같다.
import HejoCore
import SwiftUI

enum SmsCardText {
    static let sendTitle = "보내기"
    static let denyTitle = "취소"

    /// 이름 옆의 번호(단체면 "n명"). 이름이 곧 번호면 한 번만 보인다.
    static func handle(_ card: SmsCard) -> String? { card.handle == card.name ? nil : card.handle }

    /// 상태 글. 기다리는 카드에는 단추가 있고, 이 앱이 모르는 상태는 글도 단추도 없다.
    /// `answering`은 눌러서 결과를 기다리는 단추다. 취소는 '보내는 중'으로 읽히지 않게 글을 바꾸지 않는다.
    static func state(_ card: SmsCard, answering: SmsCardAction? = nil) -> String? {
        switch card.state {
        case _ where answering == .send: "보내는 중"
        case .sending: "보내는 중"
        case .sent: "보냄"
        case .denied: "취소함"
        case .expired: "시간이 지나 취소됨"
        case .stale: "새 카드로 바뀜"
        case .failed: "보내지 못함"
        case .unconfirmed: "보냈는지 확인하지 못함. 메시지 앱에서 확인해 주세요"
        case .waiting, .unknown: nil
        }
    }
}

/// 설정 확인 카드(`SettingChangeCard`)와 같은 모양이다. 보낼 글은 줄이거나 접지 않고, 서식으로 해석하지 않는다.
struct SmsCardView: View {
    let card: SmsCard
    let message: Message
    /// 답한 직원의 표시 이름.
    let name: String
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        let answering = model.answeringSmsCards[card.id]
        let state = SmsCardText.state(card, answering: answering)
        let isWaiting = card.state == .waiting
        VStack(alignment: .leading, spacing: 8) {
            Text("CLEARANCE REQUEST · \(name)").font(.mono(10, .semibold)).tracking(1).foregroundStyle(palette.ticketNumber)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: card.name).font(.system(size: 13, weight: .bold)).foregroundStyle(palette.cardInk)
                if let handle = SmsCardText.handle(card) {
                    Text(verbatim: handle).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                }
            }
            Text(verbatim: card.text).font(.system(size: 13)).foregroundStyle(palette.cardInk)
                .accessibilityIdentifier("chat.sms.text")
            if let note = card.note, !note.isEmpty {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.isDark ? palette.accent : palette.ticketNumber)
            }
            if isWaiting || state != nil {
                HStack(spacing: 6) {
                    if isWaiting {
                        button(SmsCardText.sendTitle, action: .send, enabled: answering == nil)
                        button(SmsCardText.denyTitle, action: .deny, enabled: answering == nil)
                    }
                    if let state {
                        Text(state).font(.system(size: 12)).foregroundStyle(stateColor).accessibilityIdentifier("chat.sms.state")
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isWaiting ? Color(hex: 0xF2A900) : palette.agentBubbleBorder, lineWidth: isWaiting ? 1.5 : 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("문자 확인 카드")
        .accessibilityIdentifier("chat.sms.card")
    }

    private var stateColor: Color {
        switch card.state {
        case .sent: palette.ok
        case .failed, .unconfirmed: TerminalPalette.error
        default: palette.cardSubtle
        }
    }

    /// 문자는 되돌릴 수 없으므로 키보드 단축키를 걸지 않는다.
    private func button(_ title: String, action: SmsCardAction, enabled: Bool) -> some View {
        let sends = action == .send
        return Button { Task { await model.answerSmsCard(card, in: message, action: action) } } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(minHeight: 28)
                .foregroundStyle(sends ? TerminalPalette.amberInk : palette.cardInk)
                .background(sends ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(sends ? .clear : palette.cardInk.opacity(0.14), lineWidth: 1))
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.hejo).disabled(!enabled)
        .accessibilityIdentifier(sends ? "chat.sms.send" : "chat.sms.deny")
    }
}

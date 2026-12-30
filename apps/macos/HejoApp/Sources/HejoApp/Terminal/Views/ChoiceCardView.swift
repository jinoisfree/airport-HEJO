import HejoCore
import SwiftUI

/// 모든 직원이 쓰는 단일 선택 카드. 질문·요약·단추는 평문이며 서버에 선택지 id만 보낸다.
struct ChoiceCardView: View {
    let card: ChoiceCard
    let message: Message
    let name: String
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        if card.isActionable, let deadline = Timestamp.date(from: card.expiresAt) {
            // 대화를 열어 둔 채로 기한을 넘겨도 단추가 남지 않는다.
            TimelineView(.explicit([Date.distantPast, deadline])) { context in content(waiting: context.date < deadline) }
        } else {
            content(waiting: false)
        }
    }

    private func content(waiting: Bool) -> some View {
        let busy = model.answeringChoiceCards.contains(card.id)
        let unconfirmed = card.state == .waiting && model.unconfirmedChoices.contains(card.id)
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "고르기 · \(name) · \(date(card.createdAt))")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.ticketNumber)
            if let summary = card.summary, !summary.isEmpty {
                Text(verbatim: summary).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
            }
            Text(verbatim: card.question).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.cardInk)
            if unconfirmed {
                status(busy ? "결과 확인 중" : "결과 확인 필요")
                Button("결과 다시 확인") { Task { await model.checkChoiceCard(card, in: message) } }
                    .disabled(busy).accessibilityIdentifier("chat.choice.check")
            } else if waiting && !model.canAnswerChoice(in: message) {
                status("이 대화에서는 선택할 수 없어요")
            } else if waiting {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 164), spacing: 6)], spacing: 6) {
                    ForEach(card.options) { option in
                        button(option).disabled(busy).opacity(busy ? 0.45 : 1)
                    }
                }
                .frame(maxWidth: 480)
                status(busy ? "답을 보내는 중" : "\(date(card.expiresAt))까지")
            } else {
                status(result)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(waiting ? Color(hex: 0xF2A900) : palette.agentBubbleBorder, lineWidth: waiting ? 1.5 : 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("고르기 카드")
        .accessibilityIdentifier("chat.choice.card")
    }

    private func button(_ option: ChoiceOption) -> some View {
        let label = [name, card.summary, card.question, option.label].compactMap { $0 }.joined(separator: " · ")
        return Button {
            Task { await model.answerChoiceCard(card, in: message, optionID: option.id) }
        } label: {
            Text(verbatim: option.label)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.cardInk)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 32)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.2)))
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier("chat.choice.option")
    }

    private func status(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
            .accessibilityIdentifier("chat.choice.state")
    }

    private func date(_ iso: String) -> String {
        Timestamp.date(from: iso)?.formatted(date: .abbreviated, time: .shortened) ?? ""
    }

    private var result: String {
        switch card.state {
        case .answered:
            guard let option = card.options.first(where: { $0.id == card.selectedID }), let resolved = card.resolvedAt
            else { return "결과 확인 필요" }
            return "\(option.label) 선택 · 직원에게 접수됨 · \(date(resolved))"
        case .stale: return "새 카드로 대체됨"
        case .expired: return "기한 지남"
        case .waiting: return card.isActionable ? "기한 지남" : "선택할 수 없는 카드"
        case .unknown: return "선택할 수 없는 카드"
        }
    }
}

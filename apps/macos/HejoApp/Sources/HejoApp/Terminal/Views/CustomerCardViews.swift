// HEJO v1 10단계(갈래 D). 고객 채널 카드, 카드 아래 `next` 버튼, 출처 뱃지.
// 색·글꼴은 `TerminalPalette`만 쓴다(시안 v23 팔레트). 그릴 요소의 결정은 `CustomerCardLayout`(Logic)이 한다.
import HejoCore
import SwiftUI

// MARK: 출처 뱃지

/// 고객 주제의 출처와 시크릿 대화 뱃지(`인스타`·`톡톡`·`시크릿`). 접근성은 그 뱃지가 놓인 행·머리의 라벨이 맡는다.
struct OriginBadge: View {
    let text: String
    /// 검은 출발 안내판 위에서는 안내판 호박색, 채팅 머리에서는 팔레트 강조색을 쓴다.
    var onBoard = false
    @Environment(\.palette) private var palette

    var body: some View {
        let tint = onBoard ? TerminalPalette.boardAmber : palette.ticketNumber
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.4), lineWidth: 1))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

// MARK: 카드

/// 직원 메시지 자리에 그리는 고객 카드: 요소를 위에서 아래로, 길면 접고, 아래에 `next` 버튼.
struct CustomerCardBubble: View {
    let message: Message
    let layout: CustomerCardLayout
    let model: TerminalModel
    let buttons: [String]
    var replyPreviewText: String? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        let foldable = layout.needsFolding
        let expanded = model.expandedCards.contains(message.id)
        let folded = foldable && !expanded
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                cardBody(folded: folded)
                if foldable { foldButton(expanded: expanded) }
                if let replyPreviewText {
                    InstagramReplyPreview(text: replyPreviewText, clipboard: model.clipboard)
                        .id(message.id)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)   // 폭은 부르는 쪽의 카드 최대 폭(BubbleMetrics)을 채운다
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12)
                    .fill(palette.ticketNumber).frame(width: 3)
            }
            if !buttons.isEmpty { nextButtons }
        }
    }

    private func cardBody(folded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(layout.sections.enumerated()), id: \.offset) { _, section in
                sectionView(section)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxHeight: folded ? CGFloat(CustomerCardLayout.foldedHeight) : nil, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) {
            if folded {
                LinearGradient(colors: [palette.agentBubble.opacity(0), palette.agentBubble], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36).allowsHitTesting(false)
            }
        }
        .padding(.bottom, folded ? 4 : 0)
        // 카드 전체: 읽기 쉬운 라벨(첫 제목·항목 요약)과 전체 글(값). 안쪽 글은 마우스로 선택해 복사할 수 있다.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(layout.accessibilitySummary)
        .accessibilityValue(layout.plainText)
        .accessibilityIdentifier("customer.card")
    }

    @ViewBuilder private func sectionView(_ section: CustomerCardLayout.Section) -> some View {
        if section.isRow {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ForEach(Array(section.elements.enumerated()), id: \.offset) { _, element in elementView(element) }
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(section.elements.enumerated()), id: \.offset) { _, element in elementView(element) }
            }
        }
    }

    @ViewBuilder private func elementView(_ element: CustomerCardLayout.Element) -> some View {
        switch element {
        case .text(let role, let text, let tone):
            Text(text)
                .font(font(for: role))
                .foregroundStyle(color(role: role, tone: tone))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .badge(let text, let tone):
            let tint = toneColor(tone) ?? palette.cardSubtle
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(tint.opacity(0.16), in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(0.4), lineWidth: 1))
                .textSelection(.enabled)
        case .divider:
            Rectangle().fill(palette.cardInk.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
        }
    }

    private func font(for role: CustomerCardTextRole) -> Font {
        switch role {
        case .caption: return .system(size: 11)
        case .body: return .system(size: 13)
        case .heading: return .system(size: 14, weight: .bold)
        }
    }

    private func color(role: CustomerCardTextRole, tone: CustomerCardTone?) -> Color {
        if let tint = toneColor(tone) { return tint }
        return role == .caption ? palette.cardSubtle : palette.cardInk
    }

    private func toneColor(_ tone: CustomerCardTone?) -> Color? {
        switch tone {
        case .accent: return palette.ticketNumber
        case .warning: return Color(hex: 0xF2A900)
        case .good: return palette.stamp
        case .bad: return TerminalPalette.error
        case nil: return nil
        }
    }

    private func foldButton(expanded: Bool) -> some View {
        Button { model.submit(.toggleCardExpansion(messageID: message.id)) } label: {
            HStack(spacing: 4) {
                Text(CustomerCardRules.foldTitle(expanded: expanded)).font(.system(size: 11, weight: .medium))
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(palette.ticketNumber)
            .padding(.top, 4).frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(CustomerCardRules.foldAccessibilityName(expanded: expanded))
        .accessibilityIdentifier("customer.card.fold")
    }

    /// 카드 아래 `next` 버튼. 누르면 그 글자를 그대로 사용자 메시지로 보낸다. 보내는 동안·보관된 주제에서는 꺼진다.
    private var nextButtons: some View {
        let enabled = model.canPressCardButton
        return HStack(spacing: 6) {
            ForEach(buttons, id: \.self) { label in
                Button { model.submit(.sendCardButton(messageID: message.id, label: label)) } label: {
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 28)
                        .foregroundStyle(enabled ? palette.cardInk : palette.cardSubtle)
                        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.2), lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.hejo)
                .disabled(!enabled)
                .accessibilityLabel(CustomerCardRules.buttonAccessibilityName(label))
                .accessibilityIdentifier("customer.card.button")
            }
        }
    }
}

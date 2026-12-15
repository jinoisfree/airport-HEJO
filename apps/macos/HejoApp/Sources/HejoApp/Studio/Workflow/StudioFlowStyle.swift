import SwiftUI

// 개발 흐름 카드의 공통 부품. 플러그인 usePickerOptions의 선택 칩·번호 상자·주 버튼을 개발실 색으로 그린다.

/// 채팅 칸 안의 카드 바탕(개발실 말풍선 색, 모서리 10).
struct StudioFlowBox<Content: View>: View {
    @Environment(\.palette) private var palette
    let identifier: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .font(.caption)
            .foregroundStyle(palette.cardInk)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(palette.agentBubbleBorder) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
    }
}

/// 고르는 칩. 골랐으면 채우고 앞에 ✓를 붙인다(플러그인 option).
struct StudioFlowChip: View {
    @Environment(\.palette) private var palette
    let label: String
    var on = false
    var disabled = false
    var identifier = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: (on ? "✓ " : "") + label)
                .font(.caption)
                .foregroundStyle(on ? TerminalPalette.amberInk : (disabled ? palette.cardSubtle : palette.cardInk))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(on ? palette.accent : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(on ? palette.accent : palette.cardBorder) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// 주 버튼. 누를 수 있으면 채우고, 아니면 테두리만(플러그인 action).
struct StudioFlowPrimary: View {
    @Environment(\.palette) private var palette
    let label: String
    let disabled: Bool
    var identifier = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: label).font(.caption.bold())
                .foregroundStyle(disabled ? palette.cardSubtle : TerminalPalette.amberInk)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(disabled ? Color.clear : palette.accent, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(disabled ? palette.cardBorder : palette.accent) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier(identifier)
    }
}

/// 번호 상자. 테두리와 상태 글자가 골랐는지 보인다(플러그인 zone).
struct StudioFlowZone<Content: View>: View {
    @Environment(\.palette) private var palette
    let number: Int
    let title: String
    let done: Bool
    let status: String
    var identifier = ""
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "\(number).").font(.system(size: 15, weight: .bold))
                Text(verbatim: title).font(.caption.bold())
                Spacer(minLength: 4)
                Text(verbatim: status).font(.caption2).foregroundStyle(done ? palette.ok : palette.accent)
            }
            content
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(done ? palette.ok.opacity(0.7) : palette.accent.opacity(0.7)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

/// 앞에 흐린 이름이 붙은 칩 줄(플러그인 line).
struct StudioFlowLine<Content: View>: View {
    @Environment(\.palette) private var palette
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label).foregroundStyle(palette.cardSubtle).frame(minWidth: 30, alignment: .leading)
            StudioFlowWrap { content }
        }
    }
}

/// 칩을 줄바꿈하며 늘어놓는다.
struct StudioFlowWrap: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let next = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty && next > width {
                rows.append(row); row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

/// 흐린 안내 한 줄(여러 줄 허용).
struct StudioFlowNote: View {
    @Environment(\.palette) private var palette
    let text: String
    var warning = false
    var identifier = ""

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(warning ? palette.accent : palette.cardSubtle)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityIdentifier(identifier)
    }
}

import SwiftUI

/// 채팅 표 배치. 칸은 머리줄부터 줄 순서로 한 줄로 펼쳐 넣는다.
/// `Grid`는 가로 스크롤 안에서 줄 높이를 줄바꿈 전 글로 재어, 여러 줄 칸이 위아래 칸을 덮으므로 쓰지 않는다.
struct MarkdownTableLayout: Layout {
    let columns: Int
    /// 열 너비 상한(칸 여백 포함).
    let maxColumnWidth: CGFloat

    struct Cache {
        var columnWidths: [CGFloat] = []
        var rowHeights: [CGFloat] = []
    }

    /// 올림·반올림하지 않는다(한 줄짜리 표의 크기가 `Grid`로 그릴 때와 같아야 한다).
    func makeCache(subviews: Subviews) -> Cache {
        guard columns > 0, !subviews.isEmpty else { return Cache() }
        var widths = [CGFloat](repeating: 0, count: columns)
        for (index, cell) in subviews.enumerated() {
            let ideal = min(cell.sizeThatFits(.unspecified).width, maxColumnWidth)
            widths[index % columns] = max(widths[index % columns], ideal)
        }
        var heights = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (index, cell) in subviews.enumerated() {
            let height = cell.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil)).height
            heights[index / columns] = max(heights[index / columns], height)
        }
        return Cache(columnWidths: widths, rowHeights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.columnWidths.reduce(0, +), height: cache.rowHeights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var index = 0
        var y = bounds.minY
        for height in cache.rowHeights {
            var x = bounds.minX
            for width in cache.columnWidths where index < subviews.count {
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: width, height: height))
                x += width
                index += 1
            }
            y += height
        }
    }
}

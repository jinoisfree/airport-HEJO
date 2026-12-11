// HEJO v1 10단계 추가 4(갈래 D). 직원 줄 배치: 직원 카드가 3칸 폭으로 이어지고 ＋(입장·퇴장)가 그 흐름의 마지막 칸이다.
// 마지막 카드 바로 오른쪽에 붙고, 줄이 차면 다음 줄로 넘어간다. 순수 계산이라 시험한다.
import CoreGraphics

enum CrewFlowLayout {
    /// 카드 폭 기준 열 수(카드 폭 = (줄 너비 − 간격 둘) ÷ 3).
    static let columns = 3
    static let spacing: CGFloat = 8
    static let cardHeight: CGFloat = 48
    /// ＋ 칸: 높이는 카드와 같고 너비는 44.
    static let plusWidth: CGFloat = 44

    struct Result: Equatable {
        /// 직원 카드 칸(직원 순서대로).
        var cards: [CGRect]
        /// ＋ 칸(마지막 칸).
        var plus: CGRect
        /// 전체 크기(줄 수에 따라 높이가 달라진다).
        var size: CGSize
    }

    static func cardWidth(in width: CGFloat) -> CGFloat {
        max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    /// 카드 `cardCount`장과 ＋를 `width` 너비 줄에 흐르게 놓는다. 다음 칸이 줄 끝을 넘으면 다음 줄 처음으로 간다.
    static func frames(cardCount: Int, width: CGFloat) -> Result {
        let cardWidth = cardWidth(in: width)
        var x: CGFloat = 0
        var y: CGFloat = 0
        func place(_ itemWidth: CGFloat) -> CGRect {
            if x > 0, x + itemWidth > width + 0.001 {
                x = 0
                y += cardHeight + spacing
            }
            let frame = CGRect(x: x, y: y, width: itemWidth, height: cardHeight)
            x += itemWidth + spacing
            return frame
        }
        let cards = (0..<max(0, cardCount)).map { _ in place(cardWidth) }
        let plus = place(plusWidth)
        return Result(cards: cards, plus: plus, size: CGSize(width: width, height: plus.maxY))
    }
}

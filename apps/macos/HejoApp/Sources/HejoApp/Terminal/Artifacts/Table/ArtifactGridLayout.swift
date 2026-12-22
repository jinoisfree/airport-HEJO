import AppKit

/// 확대 비율을 입힌 글자 크기와 간격(시안의 `.sheet table`과 `.grid0`).
struct ArtifactGridStyle: Equatable {
    var sheet: Bool
    var zoom: Int

    var scale: CGFloat { CGFloat(zoom) / 100 }
    var fontSize: CGFloat { (sheet ? 13.5 : 14) * scale }
    var lineHeight: CGFloat { (fontSize * 1.7).rounded() }
    var horizontal: CGFloat { 10 * scale }
    var vertical: CGFloat { (sheet ? 7 : 9) * scale }
    /// 종이 가장자리에서 표까지.
    var padding: CGFloat { sheet ? 0 : ArtifactPaper.padding * scale }
    /// 엑셀 모양의 열 글자 줄 높이.
    var lettersHeight: CGFloat { sheet ? lineHeight + 10 * scale : 0 }
    var minimumColumn: CGFloat { (sheet ? 72 : 56) * scale }
    /// 좁을 때 줄을 바꿔 가며 줄일 수 있는 한계와, 가로로 넘길 때의 최대 폭.
    var wrappedColumn: CGFloat { 120 * scale }
    var maximumColumn: CGFloat { 260 * scale }

    var font: NSFont { .monospacedDigitSystemFont(ofSize: fontSize, weight: .regular) }
    var headerFont: NSFont { .monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold) }

    func font(row: Int) -> NSFont { row == 0 && !sheet ? headerFont : font }
}

/// 글자 폭을 한 번만 재 두고 줄을 나눈다. 높이 계산과 그리기가 같은 결과를 쓴다.
@MainActor
final class ArtifactTextRuler {
    let font: NSFont
    private var widths: [Character: CGFloat] = [:]

    init(_ font: NSFont) { self.font = font }

    private func width(_ character: Character) -> CGFloat {
        if let width = widths[character] { return width }
        let width = NSAttributedString(string: String(character), attributes: [.font: font]).size().width
        widths[character] = width
        return width
    }

    func width(_ text: Substring) -> CGFloat { text.reduce(0) { $0 + width($1) } }

    func lines(_ text: String, width limit: CGFloat) -> [Substring] {
        var result: [Substring] = []
        for paragraph in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var start = paragraph.startIndex
            var gap: Substring.Index?
            var used: CGFloat = 0
            for index in paragraph.indices {
                let character = paragraph[index]
                let advance = width(character)
                // 줄 끝의 띄어쓰기는 넘쳐도 다음 줄로 보내지 않는다.
                while used + advance > limit, index > start, character != " " {
                    let cut = gap ?? index
                    result.append(paragraph[start..<cut])
                    start = cut
                    gap = nil
                    used = width(paragraph[start..<index])
                }
                used += advance
                if character == " " { gap = paragraph.index(after: index) }
            }
            result.append(paragraph[start...])
        }
        return result
    }
}

/// 칸마다 잰 폭. 창 폭이 바뀌어도 다시 재지 않는다.
@MainActor
final class ArtifactGridMeasure {
    let table: ArtifactTable
    let style: ArtifactGridStyle
    let body: ArtifactTextRuler
    let header: ArtifactTextRuler
    let numeric: [Bool]
    /// 줄바꿈이 있으면 `infinity`(한 줄에 들어가지 않는다).
    private var cells: [[CGFloat]] = []
    private var natural: [CGFloat]
    let gutter: CGFloat

    init(_ table: ArtifactTable, style: ArtifactGridStyle) {
        self.table = table
        self.style = style
        body = ArtifactTextRuler(style.font)
        header = ArtifactTextRuler(style.headerFont)
        numeric = table.numericColumns
        natural = Array(repeating: style.minimumColumn, count: table.columnCount)
        gutter = style.sheet
            ? max(38 * style.scale, body.width(Substring(String(table.rows.count))) + 14 * style.scale) : 0
        cells.reserveCapacity(table.rows.count)
        for (row, values) in table.rows.enumerated() {
            let ruler = ruler(row: row)
            var widths: [CGFloat] = []
            widths.reserveCapacity(values.count)
            for (column, value) in values.enumerated() {
                let isMultiline = value.contains(where: \.isNewline)
                let width = isMultiline
                    ? value.split(whereSeparator: \.isNewline).map { ruler.width($0) }.max() ?? 0
                    : ruler.width(Substring(value))
                widths.append(isMultiline ? .infinity : width)
                natural[column] = max(natural[column], (width + style.horizontal * 2 + 1).rounded(.up))
            }
            cells.append(widths)
        }
    }

    func ruler(row: Int) -> ArtifactTextRuler { row == 0 && !style.sheet ? header : body }

    func lines(_ cell: ArtifactCell, columnWidth: CGFloat) -> [Substring] {
        ruler(row: cell.row).lines(table[cell], width: columnWidth - style.horizontal * 2)
    }

    /// `width`는 스크롤 보기의 폭이다. 종이 폭은 배율과 상관없이 정하고 확대하면 그만큼 커진다(문서 보기와 같다).
    func layout(width: CGFloat) -> ArtifactGridLayout {
        let margin = ArtifactGridLayout.margin
        let paper = min(ArtifactPaper.width, max(240, width - margin * 2)) * style.scale
        let columns = columnWidths(fitting: paper - style.padding * 2 - gutter)
        var edges: [CGFloat] = [0]
        for width in columns { edges.append(edges[edges.count - 1] + width) }
        var tops: [CGFloat] = [0]
        tops.reserveCapacity(cells.count + 1)
        for (row, widths) in cells.enumerated() {
            var count = 1
            for (column, width) in widths.enumerated() where width > columns[column] - style.horizontal * 2 {
                count = max(count, lines(ArtifactCell(row: row, column: column), columnWidth: columns[column]).count)
            }
            tops.append(tops[row] + (CGFloat(count) * style.lineHeight + style.vertical * 2).rounded())
        }
        let paperWidth = max(paper, edges[edges.count - 1] + gutter + style.padding * 2)
        let height = tops[tops.count - 1] + style.lettersHeight + style.padding * 2
        let left = max(margin, ((width - paperWidth) / 2).rounded())
        return ArtifactGridLayout(
            paper: CGRect(x: left, y: margin, width: paperWidth, height: height),
            origin: CGPoint(x: left + style.padding + gutter, y: margin + style.padding + style.lettersHeight),
            columns: edges, rows: tops, gutter: gutter, letters: style.lettersHeight)
    }

    /// 남으면 나눠 주고, 모자라면 긴 글의 열부터 줄이고, 그래도 모자라면 가로로 넘긴다.
    private func columnWidths(fitting width: CGFloat) -> [CGFloat] {
        guard !natural.isEmpty else { return [] }
        let total = natural.reduce(0, +)
        if total <= width { return natural.map { ($0 + (width - total) * $0 / total).rounded(.down) } }
        let least = natural.map { min($0, style.wrappedColumn) }
        let leastTotal = least.reduce(0, +)
        guard leastTotal <= width else { return natural.map { min($0, style.maximumColumn) } }
        return zip(least, natural).map { ($0 + (width - leastTotal) * ($1 - $0) / (total - leastTotal)).rounded(.down) }
    }
}

/// 칸의 자리. `columns`와 `rows`는 `origin`에서 잰 경계선이다(칸 수보다 하나 많다).
struct ArtifactGridLayout: Equatable {
    /// 종이 둘레의 빈 곳(시안의 `.view` 안쪽 간격).
    static let margin: CGFloat = 24

    var paper: CGRect
    var origin: CGPoint
    var columns: [CGFloat]
    var rows: [CGFloat]
    var gutter: CGFloat
    var letters: CGFloat

    var rowCount: Int { rows.count - 1 }
    var columnCount: Int { columns.count - 1 }
    var isEmpty: Bool { rowCount == 0 || columnCount == 0 }
    var size: CGSize { CGSize(width: paper.maxX + Self.margin, height: paper.maxY + Self.margin) }

    func rect(_ range: ArtifactCellRange) -> CGRect {
        let columnRange = range.columns.clamped(to: 0...max(columnCount - 1, 0))
        let rowRange = range.rows.clamped(to: 0...max(rowCount - 1, 0))
        guard !isEmpty else { return CGRect(origin: origin, size: .zero) }
        return CGRect(
            x: origin.x + columns[columnRange.lowerBound], y: origin.y + rows[rowRange.lowerBound],
            width: columns[columnRange.upperBound + 1] - columns[columnRange.lowerBound],
            height: rows[rowRange.upperBound + 1] - rows[rowRange.lowerBound])
    }

    func rect(_ cell: ArtifactCell) -> CGRect { rect(ArtifactCellRange(cell)) }

    /// 표 안이면 그 칸, 밖이면 `nil`.
    func cell(at point: CGPoint) -> ArtifactCell? {
        guard !isEmpty, point.x >= origin.x, point.y >= origin.y,
              point.x < origin.x + columns[columnCount], point.y < origin.y + rows[rowCount] else { return nil }
        return nearest(point)
    }

    /// 끌다가 표 밖으로 나가면 가장 가까운 칸.
    func nearest(_ point: CGPoint) -> ArtifactCell {
        ArtifactCell(row: Self.index(of: point.y - origin.y, in: rows), column: Self.index(of: point.x - origin.x, in: columns))
    }

    func visibleRows(_ rect: CGRect) -> Range<Int> { Self.span(rect.minY - origin.y, rect.maxY - origin.y, in: rows) }
    func visibleColumns(_ rect: CGRect) -> Range<Int> { Self.span(rect.minX - origin.x, rect.maxX - origin.x, in: columns) }

    private static func span(_ from: CGFloat, _ to: CGFloat, in edges: [CGFloat]) -> Range<Int> {
        guard edges.count > 1, to > 0, from < edges[edges.count - 1] else { return 0..<0 }
        return index(of: from, in: edges)..<(index(of: to, in: edges) + 1)
    }

    /// `value`가 든 칸 번호(이분 탐색). 밖이면 첫 칸이나 끝 칸.
    private static func index(of value: CGFloat, in edges: [CGFloat]) -> Int {
        var low = 0, high = max(edges.count - 2, 0)
        while low < high {
            let middle = (low + high + 1) / 2
            if edges[middle] <= value { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

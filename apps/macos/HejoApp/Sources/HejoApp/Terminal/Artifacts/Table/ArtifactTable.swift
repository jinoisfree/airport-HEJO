import Foundation

/// CSV 표(RFC 4180). 첫 줄이 머리다. 줄마다 칸 수가 달라도 그대로 둔다.
struct ArtifactTable: Equatable, Sendable {
    var rows: [[String]]

    init(rows: [[String]]) { self.rows = rows }

    init(csv: String) { rows = ArtifactTableSource(csv).values }

    /// 필요한 칸만 따옴표로 감싸고 줄은 LF로 나눈다.
    var csv: String {
        var lines = rows.map { row in row.map { ArtifactTableSource.encode($0) }.joined(separator: ",") }
        // 빈 칸 하나뿐인 마지막 줄은 그냥 쓰면 끝 줄바꿈과 구별되지 않는다.
        if lines.last == "" { lines[lines.count - 1] = "\"\"" }
        return lines.joined(separator: "\n")
    }

    var columnCount: Int { rows.map(\.count).max() ?? 0 }

    /// 없는 칸은 빈 글이다.
    subscript(cell: ArtifactCell) -> String {
        guard rows.indices.contains(cell.row), rows[cell.row].indices.contains(cell.column) else { return "" }
        return rows[cell.row][cell.column]
    }
}

struct ArtifactCell: Hashable, Sendable {
    var row: Int
    var column: Int
}

/// 고른 네모. `anchor`에서 시작해 `focus`까지다.
struct ArtifactCellRange: Equatable, Sendable {
    var anchor: ArtifactCell
    var focus: ArtifactCell

    init(_ anchor: ArtifactCell, _ focus: ArtifactCell? = nil) {
        self.anchor = anchor
        self.focus = focus ?? anchor
    }

    var rows: ClosedRange<Int> { min(anchor.row, focus.row)...max(anchor.row, focus.row) }
    var columns: ClosedRange<Int> { min(anchor.column, focus.column)...max(anchor.column, focus.column) }
    var isSingle: Bool { anchor == focus }

    func contains(_ cell: ArtifactCell) -> Bool { rows.contains(cell.row) && columns.contains(cell.column) }
}

import Foundation

/// CSV 표의 비교. 먼저 머리로 열을 맞추고, 그 열들로 줄을 맞춘 뒤, 남은 줄에서 바뀐 칸을 찾는다.
/// 넣거나 뺀 줄과 열은 하나로, 바뀐 칸은 칸마다 센다.
struct ArtifactTableDiff: Equatable, Sendable {
    /// 열 또는 줄. 한쪽 판에만 있으면 다른 쪽이 `nil`이다.
    struct Line: Equatable, Sendable {
        var old: Int?
        var new: Int?

        var change: ArtifactDiffChange { old == nil ? .added : new == nil ? .removed : .same }
    }

    enum Cell: Equatable, Sendable {
        case text(String)
        /// 비어 있던 칸이면 `old`가, 비운 칸이면 `new`가 빈 글이다.
        case changed(old: String, new: String)
    }

    /// 화면에 칸으로 그릴 수 있는 열 수. 넘으면 CSV 줄로 견준다.
    static let columnLimit = 200

    private let old: ArtifactTable
    private let new: ArtifactTable
    let columns: [Line]
    /// 첫 줄이 머리다.
    let rows: [Line]

    /// 열이 너무 많으면 `nil`.
    init?(old: String, new: String) {
        let old = ArtifactTable(csv: ArtifactDiff.normalized(old))
        let new = ArtifactTable(csv: ArtifactDiff.normalized(new))
        let columns = Self.columns(old, new)
        guard columns.count <= Self.columnLimit else { return nil }
        self.old = old
        self.new = new
        self.columns = columns
        rows = Self.rows(old, new, shared: columns.compactMap { line in line.old.flatMap { o in line.new.map { (o, $0) } } })
    }

    func cell(_ row: Line, _ column: Line) -> Cell {
        let before = row.old.flatMap { r in column.old.map { Self.value(old, r, $0) } }
        let after = row.new.flatMap { r in column.new.map { Self.value(new, r, $0) } }
        guard row.change == .same, column.change == .same, let before, let after, before != after else {
            return .text(after ?? before ?? "")
        }
        return .changed(old: before, new: after)
    }

    var count: ArtifactDiffCount {
        var count = ArtifactDiffCount(changes: (columns + rows).map(\.change))
        for row in rows where row.change == .same {
            for column in columns {
                guard case .changed(let old, let new) = cell(row, column) else { continue }
                if !old.isEmpty { count.removed += 1 }
                if !new.isEmpty { count.added += 1 }
            }
        }
        return count
    }

    /// 줄마다 칸 수가 다를 수 있다. 없는 칸은 빈 글이다.
    private static func value(_ table: ArtifactTable, _ row: Int, _ column: Int) -> String {
        guard row < table.rows.count, column < table.rows[row].count else { return "" }
        return table.rows[row][column]
    }

    // MARK: 열 맞추기

    private static func columns(_ old: ArtifactTable, _ new: ArtifactTable) -> [Line] {
        let oldHeader = (0..<old.columnCount).map { value(old, 0, $0) }
        let newHeader = (0..<new.columnCount).map { value(new, 0, $0) }
        var columns: [Line] = []
        for step in ArtifactSequenceDiff.steps(oldHeader, newHeader) {
            switch step {
            case .same(let o, let n): columns.append(Line(old: o, new: n))
            // 같은 자리에서 수가 같으면 이름만 바뀐 열이다.
            case .gap(let o, let n) where o.count == n.count: columns += zip(o, n).map { Line(old: $0, new: $1) }
            case .gap(let o, let n): columns += o.map { Line(old: $0) } + n.map { Line(new: $0) }
            }
        }
        return columns
    }

    // MARK: 줄 맞추기

    private static func rows(_ old: ArtifactTable, _ new: ArtifactTable, shared: [(Int, Int)]) -> [Line] {
        var rows = [Line(old: 0, new: 0)]
        let oldBody = Array(old.rows.indices.dropFirst())
        let newBody = Array(new.rows.indices.dropFirst())
        let oldKeys = oldBody.map { row in shared.map { value(old, row, $0.0) } }
        let newKeys = newBody.map { row in shared.map { value(new, row, $0.1) } }
        for step in ArtifactSequenceDiff.steps(oldKeys, newKeys) {
            switch step {
            case .same(let o, let n): rows.append(Line(old: oldBody[o], new: newBody[n]))
            case .gap(let o, let n):
                // 다른 칸이 바뀌어도 첫 칸(이름, 날짜)이 같으면 같은 줄이다. 빈 첫 칸은 서로 다른 것으로 본다.
                let names = o.map { [oldKeys[$0].first ?? "", oldKeys[$0].first?.isEmpty == false ? "" : "old \($0)"] }
                let others = n.map { [newKeys[$0].first ?? "", newKeys[$0].first?.isEmpty == false ? "" : "new \($0)"] }
                for inner in ArtifactSequenceDiff.steps(names, others) {
                    switch inner {
                    case .same(let i, let j):
                        rows.append(Line(old: oldBody[o.lowerBound + i], new: newBody[n.lowerBound + j]))
                    case .gap(let i, let j):
                        let pairs = pair(oldKeys[(o.lowerBound + i.lowerBound)..<(o.lowerBound + i.upperBound)],
                                         newKeys[(n.lowerBound + j.lowerBound)..<(n.lowerBound + j.upperBound)])
                        rows += pairs.map { Line(old: $0.old.map { oldBody[$0] }, new: $0.new.map { newBody[$0] }) }
                    }
                }
            }
        }
        return rows
    }

    /// 첫 칸까지 바뀐 줄의 짝을 찾는다. 수가 같으면 같은 자리끼리, 다르면 칸이 절반 넘게 같은 것끼리 짝짓는다.
    private static func pair(_ old: ArraySlice<[String]>, _ new: ArraySlice<[String]>) -> [Line] {
        let alike = { (o: Int, n: Int) in zip(old[o], new[n]).filter { $0 == $1 && !$0.isEmpty }.count }
        if old.count == new.count {
            return zip(old.indices, new.indices).flatMap { o, n in
                old[o].count == 1 || alike(o, n) > 0 ? [Line(old: o, new: n)] : [Line(old: o), Line(new: n)]
            }
        }
        var lines: [Line] = []
        var next = new.startIndex
        for o in old.indices {
            // 멀리까지 찾지 않는다(아주 긴 표에서 줄 수의 제곱이 되지 않게).
            let match = (next..<min(next + 50, new.endIndex)).first { alike(o, $0) * 2 >= max(1, old[o].count) }
            if let match {
                lines += (next..<match).map { Line(new: $0) } + [Line(old: o, new: match)]
                next = match + 1
            } else {
                lines.append(Line(old: o))
            }
        }
        return lines + (next..<new.endIndex).map { Line(new: $0) }
    }
}

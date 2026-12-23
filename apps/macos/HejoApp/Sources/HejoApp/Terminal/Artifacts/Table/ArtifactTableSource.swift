import Foundation

/// CSV 원문과 칸마다의 원문 자리. 고칠 때는 그 자리만 바꿔 끼워 나머지(따옴표 방식, 줄바꿈 종류, BOM)를 한 글자도 바꾸지 않는다.
struct ArtifactTableSource: Sendable {
    struct Cell: Sendable {
        /// 원문의 바이트 자리(따옴표 포함).
        var range: Range<Int>
        var value: String
        var quoted: Bool
    }

    struct Row: Sendable {
        var cells: [Cell]
        /// 줄바꿈을 뺀 자리.
        var range: Range<Int>
        /// 줄바꿈까지 지난 자리. 마지막 줄에 줄바꿈이 없으면 `range.upperBound`와 같다.
        var next: Int
    }

    private static let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), lf = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r")
    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    private let bytes: [UInt8]
    let rows: [Row]
    /// 따옴표로 시작했지만 닫히지 않은 칸(많아야 하나). 따옴표도 글자로 읽는다.
    private let unclosed: Range<Int>?

    init(_ text: String, separator: Character = ",") {
        self.init(bytes: Array(text.utf8), separator: separator.asciiValue ?? Self.comma)
    }

    private init(bytes: [UInt8], separator: UInt8) {
        let count = bytes.count
        // 복사한 글(탭)은 꼭 필요할 때만 감싸여 온다. `"안녕" 하고`처럼 글에 있던 따옴표는 벗기지 않는다.
        let isTabbed = separator == UInt8(ascii: "\t")
        var rows: [Row] = []
        var unclosed: Range<Int>?
        var index = bytes.starts(with: Self.bom) ? Self.bom.count : 0

        func endOfPlain(_ from: Int) -> Int {
            var end = from
            while end < count, bytes[end] != separator, bytes[end] != Self.lf, bytes[end] != Self.cr { end += 1 }
            return end
        }

        func readCell(_ start: Int) -> Cell {
            if start < count, bytes[start] == Self.quote {
                var value: [UInt8] = []
                var at = start + 1
                while at < count {
                    if bytes[at] != Self.quote {
                        value.append(bytes[at])
                        at += 1
                    } else if at + 1 < count, bytes[at + 1] == Self.quote {
                        value.append(Self.quote)
                        at += 2
                    } else {
                        // 닫는 따옴표 뒤에 남은 글자도 버리지 않고 붙인다.
                        let end = endOfPlain(at + 1)
                        if isTabbed, end > at + 1 || !value.contains(where: { $0 == separator || $0 == Self.lf || $0 == Self.cr || $0 == Self.quote }) { break }
                        value += bytes[(at + 1)..<end]
                        return Cell(range: start..<end, value: String(decoding: value, as: UTF8.self), quoted: true)
                    }
                }
                if !isTabbed { unclosed = start..<endOfPlain(start) }
            }
            let end = endOfPlain(start)
            return Cell(range: start..<end, value: String(decoding: bytes[start..<end], as: UTF8.self), quoted: false)
        }

        while index < count {
            let start = index
            var cells = [readCell(index)]
            index = cells[0].range.upperBound
            while index < count, bytes[index] == separator {
                let cell = readCell(index + 1)
                cells.append(cell)
                index = cell.range.upperBound
            }
            let end = index
            if index < count { index += bytes[index] == Self.cr && index + 1 < count && bytes[index + 1] == Self.lf ? 2 : 1 }
            rows.append(Row(cells: cells, range: start..<end, next: index))
        }
        self.bytes = bytes
        self.rows = rows
        self.unclosed = unclosed
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }
    var values: [[String]] { rows.map { $0.cells.map(\.value) } }
    var columnCount: Int { rows.map(\.cells.count).max() ?? 0 }

    /// 칸 하나의 원문. `quoted`면 필요 없어도 감싼다.
    static func encode(_ value: String, quoted: Bool = false) -> String {
        guard quoted || value.utf8.contains(where: { $0 == quote || $0 == comma || $0 == lf || $0 == cr }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }

    // MARK: 고치기(모두 새 원문을 돌려준다)

    /// 칸을 바꾼다. 표 밖의 칸이면 줄과 칸을 늘린다. 값이 그대로인 칸은 건드리지 않는다.
    func setting(_ values: [ArtifactCell: String]) -> String {
        var edits: [Edit] = []
        var added: [Int: [Int: String]] = [:]
        for (row, cells) in Dictionary(grouping: values, by: { $0.key.row }) {
            let new = Dictionary(uniqueKeysWithValues: cells.map { ($0.key.column, $0.value) })
            guard rows.indices.contains(row) else { added[row] = new; continue }
            let old = rows[row]
            for (column, value) in new where old.cells.indices.contains(column) {
                let cell = old.cells[column]
                guard !cell.value.utf8.elementsEqual(value.utf8) else { continue }
                // 한 칸짜리 줄이 비면 빈 줄이 되고, 마지막이면 줄이 사라지므로 따옴표를 남긴다.
                let quoted = cell.quoted || (value.isEmpty && old.cells.count == 1)
                edits.append(Edit(cell.range, Self.encode(value, quoted: quoted)))
            }
            // 짧은 줄의 없는 칸은 채울 글이 있을 때만 만든다.
            if let last = new.filter({ $0.key >= old.cells.count && !$0.value.isEmpty }).keys.max() {
                let tail = (old.cells.count...last).map { "," + Self.encode(new[$0] ?? "") }.joined()
                edits.append(Edit(old.range.upperBound..<old.range.upperBound, tail))
            }
        }
        if let last = added.keys.max() {
            let width = max(columnCount, (added.values.flatMap(\.keys).max() ?? 0) + 1)
            let lines = (rows.count...last).map { row in Self.line((0..<width).map { added[row]?[$0] ?? "" }) }
            edits.append(appending(lines))
        }
        return applying(edits)
    }

    func insertingRow(at index: Int) -> String {
        let line = Self.line(Array(repeating: "", count: max(columnCount, 1)))
        guard rows.indices.contains(index) else { return applying([appending([line])]) }
        let start = rows[index].range.lowerBound
        return applying([Edit(start..<start, line + newline)])
    }

    /// 모든 줄을 지울 수는 없다(그대로 돌려준다).
    func deletingRows(_ range: ClosedRange<Int>) -> String {
        let range = range.clamped(to: 0...max(rows.count - 1, 0))
        guard range.count < rows.count else { return text }
        var start = rows[range.lowerBound].range.lowerBound
        // 끝 줄바꿈이 없던 글이면 지운 뒤에도 없게 한다. 앞줄이 빈 줄이면 그 줄이 사라지지 않게 남긴다.
        if range.upperBound == rows.count - 1, !endsWithNewline, !rows[range.lowerBound - 1].range.isEmpty {
            start = rows[range.lowerBound - 1].range.upperBound
        }
        return applying([Edit(start..<rows[range.upperBound].next, "")])
    }

    func insertingColumn(at index: Int) -> String {
        guard !rows.isEmpty else { return applying([appending([","])]) }
        let width = columnCount
        return applying(rows.compactMap { row in
            if row.cells.indices.contains(index) {
                let start = row.cells[index].range.lowerBound
                return Edit(start..<start, ",")
            }
            // 짧은 줄은 그 자리에 이미 칸이 없으므로 둔다.
            guard row.cells.count == width else { return nil }
            return Edit(row.range.upperBound..<row.range.upperBound, ",")
        })
    }

    /// 모든 열을 지울 수는 없다(그대로 돌려준다).
    func deletingColumns(_ range: ClosedRange<Int>) -> String {
        let range = range.clamped(to: 0...max(columnCount - 1, 0))
        guard range.count < columnCount else { return text }
        return applying(rows.compactMap { row in
            let cells = row.cells, count = cells.count
            guard range.lowerBound < count, !row.range.isEmpty else { return nil }
            let end = min(range.upperBound, count - 1)
            let left = count - (end - range.lowerBound + 1)
            if left == 0 { return Edit(row.range, "\"\"") }
            let removed = end + 1 < count
                ? cells[range.lowerBound].range.lowerBound..<cells[end + 1].range.lowerBound
                : cells[range.lowerBound - 1].range.upperBound..<cells[end].range.upperBound
            // 빈 칸 하나만 남으면 줄이 사라지지 않게 따옴표를 남긴다.
            let onlyEmpty = left == 1 && row.range.count == removed.count
            return Edit(removed, onlyEmpty ? "\"\"" : "")
        })
    }

    // MARK: 원문 바꿔 끼우기

    private struct Edit {
        var range: Range<Int>
        var text: String

        init(_ range: Range<Int>, _ text: String) {
            self.range = range
            self.text = text
        }
    }

    private var endsWithNewline: Bool { rows.last.map { $0.next > $0.range.upperBound } ?? false }

    /// 원문이 쓰는 줄바꿈.
    private var newline: String {
        guard let first = rows.first, first.next > first.range.upperBound else { return "\n" }
        return String(decoding: bytes[first.range.upperBound..<first.next], as: UTF8.self)
    }

    private static func line(_ values: [String]) -> String {
        values == [""] ? "\"\"" : values.map { encode($0) }.joined(separator: ",")
    }

    private func appending(_ lines: [String]) -> Edit {
        let body = lines.joined(separator: newline)
        let end = bytes.count..<bytes.count
        if rows.isEmpty { return Edit(end, body) }
        return Edit(end, endsWithNewline ? body + newline : newline + body)
    }

    private func applying(_ edits: [Edit]) -> String {
        var edits = edits
        // 닫히지 않은 따옴표 뒤에 새 따옴표가 들어가면 그 사이가 한 칸으로 합쳐진다. 이때만 그 칸을 바르게 감싼다.
        if let unclosed, !edits.contains(where: { $0.range.overlaps(unclosed) || $0.range == unclosed }),
           edits.contains(where: { $0.range.lowerBound >= unclosed.upperBound && $0.text.utf8.contains(Self.quote) }) {
            edits.append(Edit(unclosed, Self.encode(String(decoding: bytes[unclosed], as: UTF8.self))))
        }
        // 빈 칸을 채우면서 그 뒤에 칸을 더하면 두 자리가 같으므로 넣은 순서도 지킨다.
        let ordered = edits.enumerated().sorted {
            ($0.element.range.lowerBound, $0.element.range.upperBound, $0.offset)
                < ($1.element.range.lowerBound, $1.element.range.upperBound, $1.offset)
        }
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + 64)
        var at = 0
        for (_, edit) in ordered {
            result += bytes[at..<edit.range.lowerBound]
            result += Array(edit.text.utf8)
            at = edit.range.upperBound
        }
        result += bytes[at...]
        return String(decoding: result, as: UTF8.self)
    }
}

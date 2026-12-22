import Foundation

/// 마크다운 문서의 비교. 문단·제목·목록 줄을 하나씩, 머리가 같은 표는 줄마다 견준다.
enum ArtifactDocumentDiff {
    struct Unit: Equatable, Sendable {
        enum Kind: Hashable, Sendable {
            case heading, block, item, rule
            /// 머리 칸들. 머리가 같아야 같은 표로 보고 줄을 견준다.
            case table([String])
        }

        var kind: Kind
        /// 원문의 줄들.
        var source: [String]
        /// 같은지 견주는 글. 목록 번호와 표의 칸 여백처럼 뜻이 없는 차이는 뺐다.
        var key: String
    }

    struct Row: Equatable, Sendable {
        var source: String
        var change: ArtifactDiffChange
    }

    enum Piece: Equatable, Sendable {
        case unit(Unit, ArtifactDiffChange)
        /// 일부 줄만 바뀐 표. `head`는 머리 줄과 구분 줄이다.
        case table(head: [String], rows: [Row])
    }

    static func make(old: String, new: String) -> [Piece] {
        let old = units(old)
        let new = units(new)
        var pieces: [Piece] = []
        for step in ArtifactSequenceDiff.steps(old.map(\.key), new.map(\.key)) {
            switch step {
            case .same(_, let n): pieces.append(.unit(new[n], .same))
            case .gap(let o, let n): pieces += changed(Array(old[o]), Array(new[n]))
            }
        }
        return pieces
    }

    static func count(_ pieces: [Piece]) -> ArtifactDiffCount {
        var count = ArtifactDiffCount()
        for piece in pieces {
            switch piece {
            case .unit(_, let change): count.add(change)
            case .table(_, let rows): rows.forEach { count.add($0.change) }
            }
        }
        return count
    }

    /// 종류가 같은 것끼리 짝지어 옛것 바로 뒤에 새것을 둔다. 목록이나 표가 다른 문단에 끊기지 않는다.
    private static func changed(_ old: [Unit], _ new: [Unit]) -> [Piece] {
        var pieces: [Piece] = []
        for step in ArtifactSequenceDiff.steps(old.map(\.kind), new.map(\.kind)) {
            switch step {
            case .same(let o, let n):
                if case .table = new[n].kind {
                    pieces.append(.table(head: Array(new[n].source.prefix(2)), rows: rows(old[o], new[n])))
                } else {
                    pieces += [.unit(old[o], .removed), .unit(new[n], .added)]
                }
            case .gap(let o, let n):
                pieces += old[o].map { .unit($0, .removed) }
                pieces += new[n].map { .unit($0, .added) }
            }
        }
        return pieces
    }

    private static func rows(_ old: Unit, _ new: Unit) -> [Row] {
        guard case .table(let header) = new.kind else { return [] }
        let old = Array(old.source.dropFirst(2))
        let new = Array(new.source.dropFirst(2))
        let key = { (line: String) in cells(line, count: header.count) }
        var rows: [Row] = []
        for step in ArtifactSequenceDiff.steps(old.map(key), new.map(key)) {
            switch step {
            case .same(_, let n): rows.append(Row(source: new[n], change: .same))
            case .gap(let o, let n):
                for index in 0..<max(o.count, n.count) {
                    if index < o.count { rows.append(Row(source: old[o.lowerBound + index], change: .removed)) }
                    if index < n.count { rows.append(Row(source: new[n.lowerBound + index], change: .added)) }
                }
            }
        }
        return rows
    }

    // MARK: 나누기

    /// `MarkdownParser`와 같은 경계로 나눈다. 다르면 조각을 따로 그렸을 때 모양이 달라진다.
    static func units(_ markdown: String) -> [Unit] {
        let lines = ArtifactDiff.lines(markdown)
        var units: [Unit] = []
        var i = 0

        /// `start`부터 `i` 앞까지를 한 덩이로 넣는다.
        func add(_ kind: Unit.Kind, from start: Int, key: String? = nil) {
            let source = Array(lines[start..<i])
            units.append(Unit(kind: kind, source: source, key: key ?? source.map(trimmedEnd).joined(separator: "\n")))
        }

        while i < lines.count {
            let start = i
            let line = lines[i]
            i += 1
            if isBlank(line) { continue }
            if isFence(line) {
                i = lines[i...].firstIndex(where: isFenceEnd).map { $0 + 1 } ?? lines.count
                add(.block, from: start)
            } else if let header = tableHeader(lines, at: start) {
                i += 1
                while i < lines.count, lines[i].contains("|"), !isBlank(lines[i]) { i += 1 }
                let rows = [header] + lines[(start + 2)..<i].map { cells($0, count: header.count) }
                add(.table(header), from: start, key: "|" + rows.map { $0.joined(separator: "\u{1F}") }.joined(separator: "\u{1E}"))
            } else if isHeading(line) {
                add(.heading, from: start)
            } else if isRule(line) {
                add(.rule, from: start, key: "---")
            } else if isQuote(line) {
                while i < lines.count, isQuote(lines[i]) { i += 1 }
                add(.block, from: start)
            } else if let item = MarkdownParser.ListLine(line) {
                while i < lines.count, lines[i].first?.isWhitespace == true, !isBlank(lines[i]), MarkdownParser.ListLine(lines[i]) == nil,
                      !isFence(lines[i]), !isHeading(lines[i]), !isQuote(lines[i]) { i += 1 }
                let mark = switch item.marker {
                case .bullet: "-"
                case .number: "1."
                case .check(let done): done ? "[x]" : "[ ]"
                }
                let rest = lines[(start + 1)..<i].map { $0.trimmingCharacters(in: .whitespaces) }
                add(.item, from: start, key: ([String(repeating: " ", count: item.indent) + mark + " " + item.text] + rest).joined(separator: "\n"))
            } else {
                while i < lines.count, !isBlank(lines[i]), !startsBlock(lines, at: i) { i += 1 }
                add(.block, from: start)
            }
        }
        return units
    }

    private static func startsBlock(_ lines: [String], at i: Int) -> Bool {
        isFence(lines[i]) || isHeading(lines[i]) || isRule(lines[i]) || isQuote(lines[i])
            || MarkdownParser.ListLine(lines[i]) != nil || tableHeader(lines, at: i) != nil
    }

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    private static func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("```") }

    private static func isFenceEnd(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("```") && trimmed.allSatisfy { $0 == "`" }
    }

    private static func isHeading(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let rest = trimmed.drop { $0 == "#" }
        return (1...6).contains(trimmed.count - rest.count) && (rest.first == " " || rest.first == "\t")
    }

    private static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first) else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private static func isQuote(_ line: String) -> Bool { line.drop { $0 == " " }.hasPrefix(">") }

    private static func tableHeader(_ lines: [String], at i: Int) -> [String]? {
        guard i + 1 < lines.count, lines[i].contains("|"), lines[i + 1].contains("-") else { return nil }
        let header = MarkdownParser.splitCells(lines[i])
        let marks = MarkdownParser.splitCells(lines[i + 1])
        guard !header.isEmpty, marks.count == header.count else { return nil }
        let isMark = { (cell: String) in
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
        return marks.allSatisfy(isMark) ? header : nil
    }

    /// 파서처럼 머리의 칸 수에 맞춘다.
    private static func cells(_ line: String, count: Int) -> [String] {
        let cells = MarkdownParser.splitCells(line).prefix(count)
        return cells + Array(repeating: "", count: count - cells.count)
    }

    private static func trimmedEnd(_ line: String) -> String {
        guard line.last?.isWhitespace == true else { return line }
        return String(line.reversed().drop { $0.isWhitespace }.reversed())
    }
}

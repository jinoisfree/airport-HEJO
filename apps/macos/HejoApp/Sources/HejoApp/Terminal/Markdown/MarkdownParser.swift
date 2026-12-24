// 부분 이식: 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: app/Sources/MessageFormat.swift)
// 이식한 것: 줄 단위 파싱(제목 `#{1,3}`·체크 `[ ]`/`[x]`·코드 펜스 토글)과 `[ ]`→☐·`[x]`→☑ 규칙.
// 바꾼 점: 한 줄 NSAttributedString 대신 블록 모델(`MarkdownBlock`)로 풀어 표·인용·안내 상자·목록 깊이를 더했고,
// 닫히지 않은 코드 펜스는 스트리밍 중에만 끝까지 코드, 아니면 원문 글자로 둔다(원본은 항상 끝까지 코드).
import Foundation

/// 마크다운 → 블록 모델. 순수 함수이고 시험 가능하다.
enum MarkdownParser {
    /// 여는 줄이 `opened`인 코드 블록을 이 줄이 닫는가. 여는 백틱 수 이상이어야 닫힌다.
    static func closesFence(_ line: String, opened: String) -> Bool {
        let ticks = opened.trimmingCharacters(in: .whitespaces).prefix { $0 == "`" }
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.hasPrefix(ticks) && line.allSatisfy { $0 == "`" }
    }

    /// 이 글자 수 이상이면 서식 없이 일반 글로 그린다(성능).
    static let plainTextLimit = 20_000

    static func parse(_ source: String, streaming: Bool = false) -> [MarkdownBlock] {
        if source.count >= plainTextLimit { return [.plain(source)] }
        let text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = text.components(separatedBy: "\n")
        // 써지는 중인 마지막 줄. 무엇이 될지 아직 모르면 그 줄을 빼고 그린다.
        var openLine = -1
        if streaming {
            let kept = settledCount(lines)
            if kept == lines.count { openLine = kept - 1 } else { lines.removeLast(lines.count - kept) }
        }
        var blocks: [MarkdownBlock] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            if trimmed.hasPrefix("```") {
                // 여는 백틱 수 이상이어야 닫힌다(더 긴 펜스 안의 ``` 줄은 내용이다).
                let ticks = String(trimmed.prefix(while: { $0 == "`" }))
                let language = trimmed.dropFirst(ticks.count).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                var j = i + 1
                var closed = false
                while j < lines.count {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(ticks), t.drop(while: { $0 == "`" }).isEmpty { closed = true; break }
                    body.append(lines[j]); j += 1
                }
                if closed || streaming {
                    let lang = language.split(separator: " ").first.map(String.init)
                    blocks.append(.code(language: lang?.isEmpty == false ? lang : nil, text: body.joined(separator: "\n"), closed: closed))
                    i = closed ? j + 1 : lines.count
                } else {
                    // 닫히지 않은 펜스(스트리밍 아님): 원문 글자 그대로.
                    blocks.append(.paragraph([MarkdownInline(text: lines[i...].joined(separator: "\n"))]))
                    i = lines.count
                }
                continue
            }
            if let table = parseTable(lines, at: i, openLine: openLine) {
                blocks.append(.table(table.table)); i = table.next; continue
            }
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, content: MarkdownInlineParser.parse(heading.text, growing: i == openLine))); i += 1; continue
            }
            if isRule(trimmed) { blocks.append(.rule); i += 1; continue }
            if isQuoteLine(line) {
                let result = parseQuote(lines, at: i, openLine: openLine)
                blocks.append(result.block); i = result.next; continue
            }
            if ListLine(line) != nil {
                let result = parseList(lines, at: i, openLine: openLine)
                blocks.append(.list(result.items)); i = result.next; continue
            }
            var body: [String] = [line]
            var j = i + 1
            while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).isEmpty, !startsBlock(lines, at: j) {
                body.append(lines[j]); j += 1
            }
            blocks.append(.paragraph(MarkdownInlineParser.parse(body.joined(separator: "\n"), growing: j - 1 == openLine)))
            i = j
        }
        return blocks
    }

    // MARK: 써지는 중인 끝

    /// 무엇이 될지 정해진 줄의 수. 기호만 온 마지막 줄과, 구분 줄이 아직 오지 않은 표 머리는 뺀다.
    private static func settledCount(_ lines: [String]) -> Int {
        var fence: String?
        for line in lines {
            if let opened = fence {
                if closesFence(line, opened: opened) { fence = nil }
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                fence = line
            }
        }
        guard fence == nil, let last = lines.last?.trimmingCharacters(in: .whitespaces) else { return lines.count }
        func isRow(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
        let end = last.isEmpty ? lines.count - 1 : lines.count
        var start = end
        while start > 0, isRow(lines[start - 1]) { start -= 1 }
        if end - start == 1 { return start }
        if end - start == 2, !last.isEmpty, last.allSatisfy({ "|-: ".contains($0) }), parseTable(lines, at: start) == nil { return start }
        return last.range(of: onlyMarker, options: .regularExpression) == nil ? lines.count : lines.count - 1
    }

    /// 제목·목록·번호·체크 상자·인용·안내 상자·구분선·서식이 될 수 있는 기호만 있는 줄.
    private static let onlyMarker =
        #"^(#{1,6}|[-*_~`+•]+|[0-9]{1,9}[.)]?|(([-*+•]|[0-9]{1,9}[.)])\s+)?\[[ xX]?\]?|>\s*(\[!?\w*\]?)?)$"#

    // MARK: 블록 시작 판정

    private static func startsBlock(_ lines: [String], at i: Int) -> Bool {
        let line = lines[i]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("```") || parseHeading(trimmed) != nil || isRule(trimmed) || isQuoteLine(line)
            || ListLine(line) != nil || parseTable(lines, at: i) != nil
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard hashes >= 1, hashes <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (min(hashes, 3), text)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first) else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private static func isQuoteLine(_ line: String) -> Bool {
        line.drop(while: { $0 == " " }).hasPrefix(">")
    }

    // MARK: 목록

    struct ListLine {
        var indent: Int
        var marker: MarkdownListMarker
        var text: String

        init?(_ line: String) {
            var indent = 0
            var rest = Substring(line)
            while let c = rest.first, c == " " || c == "\t" { indent += c == "\t" ? 4 : 1; rest = rest.dropFirst() }
            guard let first = rest.first else { return nil }
            var marker: MarkdownListMarker
            var body: Substring
            if "-*+•".contains(first), rest.dropFirst().first == " " || rest.dropFirst().first == "\t" {
                marker = .bullet
                body = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
            } else if first.isASCII, first.isNumber {
                let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
                let after = rest.dropFirst(digits.count)
                guard digits.count <= 9, let delimiter = after.first, delimiter == "." || delimiter == ")",
                      after.dropFirst().first == " " || after.dropFirst().first == "\t", let number = Int(digits) else { return nil }
                marker = .number(number)
                body = after.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
            } else if first == "[" {
                marker = .bullet
                body = rest
            } else {
                return nil
            }
            // 체크 상자 `[ ] 글`·`[x] 글`(글머리 없이도 목록 줄로 본다).
            if body.hasPrefix("["), body.count >= 4 {
                let mark = body[body.index(body.startIndex, offsetBy: 1)]
                let close = body[body.index(body.startIndex, offsetBy: 2)]
                let space = body[body.index(body.startIndex, offsetBy: 3)]
                if close == "]", space == " " || space == "\t", mark == " " || mark == "x" || mark == "X" {
                    let text = body.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { return nil }
                    self.indent = indent; self.marker = .check(mark != " "); self.text = text
                    return
                }
            }
            if first == "[" { return nil }
            let text = body.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            self.indent = indent; self.marker = marker; self.text = text
        }
    }

    private static func parseList(_ lines: [String], at start: Int, openLine: Int) -> (items: [(MarkdownListItem)], next: Int) {
        struct Pending { var marker: MarkdownListMarker; var depth: Int; var text: String }
        var pending: [Pending] = []
        var stack: [Int] = []
        var i = start
        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // 빈 줄 뒤에 목록 줄이 이어지면 같은 목록.
                var k = i + 1
                while k < lines.count, lines[k].trimmingCharacters(in: .whitespaces).isEmpty { k += 1 }
                if k < lines.count, ListLine(lines[k]) != nil { i = k; continue }
                break
            }
            if let item = ListLine(line) {
                while let last = stack.last, last > item.indent { stack.removeLast() }
                if stack.last != item.indent { stack.append(item.indent) }
                pending.append(Pending(marker: item.marker, depth: min(stack.count - 1, 2), text: item.text))
                i += 1
                continue
            }
            // 들여쓴 줄은 앞 항목의 이어지는 줄.
            if line.first == " " || line.first == "\t", !pending.isEmpty, !startsBlockNonList(lines, at: i) {
                pending[pending.count - 1].text += "\n" + line.trimmingCharacters(in: .whitespaces)
                i += 1
                continue
            }
            break
        }
        let items = pending.enumerated().map { index, item in
            MarkdownListItem(
                marker: item.marker, depth: item.depth,
                content: MarkdownInlineParser.parse(item.text, growing: i - 1 == openLine && index == pending.count - 1))
        }
        return (items, i)
    }

    private static func startsBlockNonList(_ lines: [String], at i: Int) -> Bool {
        let line = lines[i]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("```") || parseHeading(trimmed) != nil || isQuoteLine(line)
    }

    // MARK: 인용·안내 상자

    private static func parseQuote(_ lines: [String], at start: Int, openLine: Int) -> (block: MarkdownBlock, next: Int) {
        var stripped: [String] = []
        var i = start
        while i < lines.count, isQuoteLine(lines[i]) {
            var text = Substring(lines[i].drop(while: { $0 == " " }).dropFirst())
            if text.first == " " { text = text.dropFirst() }
            stripped.append(String(text))
            i += 1
        }
        /// 줄마다 푼다. 써지는 중인 줄은 마지막 줄뿐이다.
        func inlines(_ texts: [String]) -> [[MarkdownInline]] {
            texts.enumerated().map { MarkdownInlineParser.parse($1, growing: i - 1 == openLine && $0 == texts.count - 1) }
        }
        if let first = stripped.first {
            for kind in [MarkdownCalloutKind.caution, .note, .done] {
                let tag = "[!\(kind.rawValue)]"
                if first.trimmingCharacters(in: .whitespaces).hasPrefix(tag) {
                    var bodyLines = stripped
                    bodyLines[0] = String(first.trimmingCharacters(in: .whitespaces).dropFirst(tag.count)).trimmingCharacters(in: .whitespaces)
                    if bodyLines[0].isEmpty { bodyLines.removeFirst() }
                    return (.callout(kind, lines: inlines(bodyLines)), i)
                }
            }
        }
        // 끝의 빈 인용 줄은 버린다.
        while let last = stripped.last, last.trimmingCharacters(in: .whitespaces).isEmpty { stripped.removeLast() }
        var meta: [MarkdownInline]?
        if let firstIndex = stripped.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), firstIndex == 0,
           let split = splitQuoteMeta(stripped[0]) {
            meta = MarkdownInlineParser.parse(split.meta)
            if split.rest.isEmpty { stripped.removeFirst() } else { stripped[0] = split.rest }
        }
        return (.quote(meta: meta, lines: inlines(stripped)), i)
    }

    /// 첫 줄이 `누가 · 언제:`(또는 `누가 (언제):`) 꼴이면 머리 줄과 나머지로 가른다.
    static func splitQuoteMeta(_ line: String) -> (meta: String, rest: String)? {
        // 괄호 밖에서 뒤가 공백·줄 끝인 첫 `:`(시각 `08:17`의 `:`는 건너뛴다).
        var depth = 0
        var colonIndex: String.Index?
        for index in line.indices {
            let c = line[index]
            if c == "(" { depth += 1 } else if c == ")" { depth = max(0, depth - 1) } else if c == ":", depth == 0, line.index(after: index) == line.endIndex || line[line.index(after: index)].isWhitespace { colonIndex = index; break }
        }
        guard let colon = colonIndex else { return nil }
        let prefix = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        guard (1...40).contains(prefix.count), !prefix.contains("http"), !prefix.contains("`"), !prefix.contains("*") else { return nil }
        let dotted = prefix.contains(" · ")
        let timed = prefix.hasSuffix(")") && prefix.contains("(") && prefix.contains(where: { $0.isNumber })
        guard dotted || timed else { return nil }
        let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        return (prefix + ":", rest)
    }

    // MARK: 표

    private static func parseTable(_ lines: [String], at i: Int, openLine: Int = -1) -> (table: MarkdownTable, next: Int)? {
        guard i + 1 < lines.count, lines[i].contains("|") else { return nil }
        let header = splitCells(lines[i])
        guard header.count >= 1, let alignments = separator(lines[i + 1]), alignments.count == header.count else { return nil }
        var rows: [[[MarkdownInline]]] = []
        var j = i + 2
        while j < lines.count, lines[j].contains("|"), !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
            var cells = splitCells(lines[j])
            if cells.count > header.count { cells = Array(cells.prefix(header.count)) }
            let openCell = j == openLine && !lines[j].hasSuffix("|") ? cells.count - 1 : -1
            while cells.count < header.count { cells.append("") }
            rows.append(cells.enumerated().map { MarkdownInlineParser.parse($1, growing: $0 == openCell) })
            j += 1
        }
        return (MarkdownTable(header: header.map { MarkdownInlineParser.parse($0) }, alignments: alignments, rows: rows), j)
    }

    private static func separator(_ line: String) -> [MarkdownColumnAlignment]? {
        let cells = splitCells(line)
        guard !cells.isEmpty else { return nil }
        var result: [MarkdownColumnAlignment] = []
        for cell in cells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            let core = c.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            switch (c.hasPrefix(":"), c.hasSuffix(":")) {
            case (true, true): result.append(.center)
            case (_, true): result.append(.trailing)
            default: result.append(.leading)
            }
        }
        return result
    }

    /// `|`로 칸을 가른다. 앞뒤 `|`는 비고, `\|`와 백틱 안의 `|`는 칸 경계가 아니다.
    static func splitCells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var inCode = false
        let chars = Array(line.trimmingCharacters(in: .whitespaces))
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, chars[i + 1] == "|" { current.append("|"); i += 2; continue }
            if c == "`" { inCode.toggle() }
            if c == "|", !inCode { cells.append(current); current = "" } else { current.append(c) }
            i += 1
        }
        cells.append(current)
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if line.trimmingCharacters(in: .whitespaces).hasSuffix("|"), !cells.isEmpty, cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

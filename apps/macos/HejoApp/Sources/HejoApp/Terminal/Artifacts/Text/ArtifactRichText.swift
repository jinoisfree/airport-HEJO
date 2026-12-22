import AppKit

/// 비교 색.
enum ArtifactTextMark: Equatable, Sendable { case added, removed }

/// 마크다운 문서를 글자 하나짜리 서식 글로 바꾼다. 열어 보기·비교·PDF·Word·인쇄가 모두 이것을 쓴다.
/// 색은 밝은 종이 기준으로 고정한다. 모든 문단이 줄바꿈으로 끝나므로 결과를 그대로 이어 붙일 수 있다(빈 글은 빈 결과).
enum ArtifactRichText {
    static func make(_ markdown: String, mark: ArtifactTextMark? = nil) -> NSAttributedString {
        var writer = ArtifactRichTextWriter(mark: mark)
        for block in ArtifactMarkdownReader.blocks(markdown) { writer.add(block) }
        return writer.out
    }

    /// 복사할 보통 글. 표는 다른 앱의 표에 바로 붙도록 칸을 탭으로 가른다.
    static func plainText(_ text: NSAttributedString, in range: NSRange) -> String {
        var result = ""
        text.enumerateAttribute(.paragraphStyle, in: range) { value, part, _ in
            let piece = (text.string as NSString).substring(with: part)
            if let cell = (value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock,
               cell.startingColumn < cell.table.numberOfColumns - 1 {
                result += piece.replacingOccurrences(of: "\n", with: "\t")
            } else {
                result += piece
            }
        }
        return result
    }
}

extension NSColor {
    /// `0xRRGGBB`로 만든 고정 색(화면 테마를 따르지 않는다).
    convenience init(paper hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: 긴 글 읽기

/// `MarkdownParser`는 `plainTextLimit`부터 서식을 포기한다. 문서는 그보다 길 수 있어, 덩이 경계에서 나눠 읽고 잇는다.
enum ArtifactMarkdownReader {
    static func blocks(_ markdown: String, limit: Int = MarkdownParser.plainTextLimit) -> [MarkdownBlock] {
        // 글자 수는 UTF-16 길이를 넘지 않으므로 이 값으로 재면 한도를 넘지 않는다.
        guard markdown.utf16.count >= limit else { return MarkdownParser.parse(markdown) }
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [MarkdownBlock] = []
        var chunk: [String] = []
        var size = 0
        var tableHead: [String]?
        var continuesTable = false

        func flush() {
            append(MarkdownParser.parse(chunk.joined(separator: "\n")), to: &result, continuesTable: continuesTable)
            chunk = []
            size = 0
            continuesTable = false
        }

        var i = 0
        while i < lines.count {
            var step = [lines[i]]
            var isRow = false
            if isFence(lines[i]) {
                guard let close = lines[(i + 1)...].firstIndex(where: isFenceEnd) else {
                    // 닫히지 않은 코드 블록은 파서처럼 원문 글자로 둔다.
                    flush()
                    result.append(.paragraph([MarkdownInline(text: lines[i...].joined(separator: "\n"))]))
                    return result
                }
                step = Array(lines[i...close])
                tableHead = nil
            } else if lines[i].contains("|") {
                if tableHead != nil {
                    isRow = true
                } else if i + 1 < lines.count, lines[i + 1].contains("-"), case .table? = MarkdownParser.parse(lines[i] + "\n" + lines[i + 1]).first {
                    step = [lines[i], lines[i + 1]]
                    tableHead = step
                }
            } else {
                tableHead = nil
            }

            let length = step.reduce(0) { $0 + $1.utf16.count + 1 }
            // 되도록 빈 줄 뒤의 들여쓰지 않은 줄에서 나눈다(목록의 깊이와 문단이 끊기지 않게).
            let clean = chunk.last?.allSatisfy(\.isWhitespace) == true && step[0].first?.isWhitespace == false
            if !chunk.isEmpty, size + length >= limit || (size >= limit * 3 / 4 && clean) {
                flush()
                if isRow, let tableHead {
                    chunk = tableHead
                    size = tableHead.reduce(0) { $0 + $1.utf16.count + 1 }
                    continuesTable = true
                }
            }
            if length >= limit, step.count > 2, isFence(step[0]) {
                let language = step[0].trimmingCharacters(in: .whitespaces).drop { $0 == "`" }.split(separator: " ").first.map(String.init)
                result.append(.code(language: language, text: step.dropFirst().dropLast().joined(separator: "\n"), closed: true))
            } else {
                chunk += step
                size += length
            }
            i += step.count
        }
        flush()
        return result
    }

    /// 나눈 자리에서 끊긴 표와 목록을 하나로 잇는다.
    private static func append(_ blocks: [MarkdownBlock], to result: inout [MarkdownBlock], continuesTable: Bool) {
        var blocks = blocks[...]
        if continuesTable, case .table(var table)? = result.last, case .table(let rest)? = blocks.first {
            table.rows += rest.rows
            result[result.count - 1] = .table(table)
            blocks = blocks.dropFirst()
        } else if case .list(let items)? = result.last, case .list(let rest)? = blocks.first {
            result[result.count - 1] = .list(items + rest)
            blocks = blocks.dropFirst()
        }
        result += blocks
    }

    private static func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("```") }

    private static func isFenceEnd(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("```") && trimmed.allSatisfy { $0 == "`" }
    }
}

// MARK: 쓰기

/// 블록을 차례로 서식 글에 붙인다. 글자 크기와 간격은 시안의 `.sheet` 값이다.
private struct ArtifactRichTextWriter {
    /// 한 줄에 걸리는 기본 서식.
    private struct Base {
        var size: CGFloat = 15
        var bold = false
        var mono = false
        /// 숫자 열은 자릿수 폭을 맞춘다.
        var digits = false
        var ink = ArtifactPaper.ink
        var kern: CGFloat = 0
    }

    private struct FontKey: Hashable {
        var size: CGFloat, bold: Bool, italic: Bool, mono: Bool, digits: Bool
    }

    let mark: ArtifactTextMark?
    let out = NSMutableAttributedString()
    private var fonts: [FontKey: NSFont] = [:]
    /// 앞 블록이 아래에 남긴 간격.
    private var gap: CGFloat = 0
    private let theme = MarkdownTheme.light
    private let tints: [MarkdownColorName: UInt32]

    init(mark: ArtifactTextMark?) {
        self.mark = mark
        // 글자 색이 놓일 수 있는 모든 바탕에서 읽히게 맞춘다.
        let grounds = [ArtifactPaper.background, ArtifactPaper.headerFill, ArtifactPaper.addedFill, ArtifactPaper.removedFill,
                       theme.cautionBackground, theme.noteBackground, theme.doneBackground]
        tints = MarkdownTheme.baseColors.mapValues { MarkdownContrast.adjust($0, against: grounds, toward: 0x000000) }
    }

    private var fill: UInt32? {
        switch mark {
        case .added: ArtifactPaper.addedFill
        case .removed: ArtifactPaper.removedFill
        case nil: nil
        }
    }

    mutating func add(_ block: MarkdownBlock) {
        switch block {
        case .heading(let level, let content): heading(level, content)
        case .paragraph(let content): paragraph(content)
        case .plain(let text): paragraph([MarkdownInline(text: text)])
        case .list(let items): list(items)
        case .quote(let meta, let lines): quote(meta: meta, lines: lines)
        case .callout(let kind, let lines): callout(kind, lines: lines)
        case .code(_, let text, _): code(text)
        case .table(let table): self.table(table)
        case .rule: rule()
        }
    }

    // MARK: 블록

    private mutating func heading(_ level: Int, _ content: [MarkdownInline]) {
        let (size, top, bottom): (CGFloat, CGFloat, CGFloat) = switch level {
        case 1: (28, 26, 6)
        case 2: (17, 26, 6)
        default: (15, 20, 4)
        }
        let style = paragraphStyle(size: size, lineHeight: level == 1 ? 1.3 : 1.7, top: top, bottom: bottom)
        style.headerLevel = level
        write(content, Base(size: size, bold: true, kern: level == 1 ? -0.28 : 0), style)
    }

    private mutating func paragraph(_ content: [MarkdownInline]) {
        let lines = Self.lines(content)
        for (index, line) in lines.enumerated() {
            write(line, Base(), paragraphStyle(size: 15, top: 0, bottom: index == lines.count - 1 ? 10 : 0))
        }
    }

    private mutating func list(_ items: [MarkdownListItem]) {
        // 가장 긴 번호에 맞춰 글이 시작하는 자리를 정한다.
        let digits = items.map { if case .number(let n) = $0.marker { String(n).count } else { 1 } }.max() ?? 1
        let markerWidth = 20 + CGFloat(max(0, digits - 1)) * 9
        for (index, item) in items.enumerated() {
            let last = index == items.count - 1
            let start = CGFloat(item.depth) * 22
            var base = Base()
            let marker: String
            switch item.marker {
            case .bullet: marker = ["•", "◦", "▪"][min(item.depth, 2)]
            case .number(let number): marker = "\(number)."
            case .check(let done):
                marker = done ? "☑" : "☐"
                if done { base.ink = ArtifactPaper.dim }
            }
            let lines = Self.lines(item.content)
            for (number, line) in lines.enumerated() {
                let ends = last && number == lines.count - 1
                let style = paragraphStyle(size: 15, top: index == 0 && number == 0 ? 2 : 0, bottom: ends ? 10 : 2)
                style.firstLineHeadIndent = number == 0 ? start : start + markerWidth
                style.headIndent = start + markerWidth
                style.tabStops = [NSTextTab(textAlignment: .left, location: start + markerWidth)]
                let head = number == 0 ? [MarkdownInline(text: marker + "\t")] : []
                write(head + line, base, style)
            }
        }
    }

    private mutating func quote(meta: [MarkdownInline]?, lines: [[MarkdownInline]]) {
        var rows: [([MarkdownInline], Base)] = lines.map { ($0, Base(ink: ArtifactPaper.dim)) }
        if let meta { rows.insert((meta, Base(size: 13, bold: true, ink: ArtifactPaper.dim)), at: 0) }
        box(rows, padding: 2, ground: nil) { block, _, _ in
            block.setBorderColor(NSColor(paper: ArtifactPaper.rule))
            block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        }
    }

    private mutating func callout(_ kind: MarkdownCalloutKind, lines: [[MarkdownInline]]) {
        let (ground, border, title) = switch kind {
        case .caution: (theme.cautionBackground, theme.cautionBorder, theme.cautionTitle)
        case .note: (theme.noteBackground, theme.noteBorder, theme.noteTitle)
        case .done: (theme.doneBackground, theme.doneBorder, theme.doneTitle)
        }
        box([([MarkdownInline(text: kind.title)], Base(size: 14, bold: true, ink: title))] + lines.map { ($0, Base()) }, padding: 10, ground: ground) { block, first, last in
            block.setBorderColor(NSColor(paper: border))
            var edges: [NSRectEdge] = [.minX, .maxX]
            if first { edges.append(.minY) }
            if last { edges.append(.maxY) }
            for edge in edges { block.setWidth(1, type: .absoluteValueType, for: .border, edge: edge) }
        }
    }

    private mutating func code(_ text: String) {
        box(text.components(separatedBy: "\n").map { ([MarkdownInline(text: $0)], Base(size: 13, mono: true)) }, padding: 12, ground: ArtifactPaper.headerFill)
    }

    private mutating func rule() {
        box([([], Base(size: 2))], padding: 0, ground: nil) { block, _, _ in
            block.setBorderColor(NSColor(paper: ArtifactPaper.rule))
            block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
        }
    }

    /// 배치 계산이 칸마다 표 전체를 다시 훑으므로, 긴 표와 상자는 이만큼씩 나눈 것을 틈 없이 이어 붙인다.
    private static let rowsPerTable = 40

    private mutating func table(_ table: MarkdownTable) {
        let rows = [table.header] + table.rows
        let widths = rows.count > Self.rowsPerTable ? Self.columnShares(rows) : nil
        var grid = NSTextTable()
        for (row, cells) in rows.enumerated() {
            if row % Self.rowsPerTable == 0 { grid = Self.grid(columns: table.header.count, fixed: widths != nil) }
            for (column, content) in cells.enumerated() {
                let cell = NSTextTableBlock(table: grid, startingRow: row % Self.rowsPerTable, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.verticalAlignment = .topAlignment
                if let widths { cell.setContentWidth(widths[column], type: .percentageValueType) }
                if row == 0 { cell.setWidth(max(0, 6 - gap), type: .absoluteValueType, for: .margin, edge: .minY) }
                if row == rows.count - 1 { cell.setWidth(14, type: .absoluteValueType, for: .margin, edge: .maxY) }
                cell.setWidth(row == 0 ? 7 : 8, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(row == 0 ? 7 : 8, type: .absoluteValueType, for: .padding, edge: .maxY)
                cell.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
                cell.setWidth(10, type: .absoluteValueType, for: .padding, edge: .maxX)
                cell.setWidth(row == 0 ? 2 : 1, type: .absoluteValueType, for: .border, edge: .maxY)
                cell.setBorderColor(NSColor(paper: row == 0 ? ArtifactPaper.ink : ArtifactPaper.rule))
                if let ground = fill ?? (row == 0 ? ArtifactPaper.headerFill : nil) { cell.backgroundColor = NSColor(paper: ground) }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [cell]
                // 한글만 있는 칸과 영문이 섞인 칸의 글줄 높이를 맞춘다.
                style.minimumLineHeight = 20
                style.maximumLineHeight = 20
                let alignment = table.alignments[column]
                style.alignment = switch alignment {
                case .leading: .left
                case .center: .center
                case .trailing: .right
                }
                write(content, Base(size: 14, bold: row == 0, digits: alignment == .trailing, ink: row == 0 ? ArtifactPaper.dim : ArtifactPaper.ink), style)
            }
        }
        gap = 14
    }

    private static func grid(columns: Int, fixed: Bool) -> NSTextTable {
        let grid = NSTextTable()
        grid.numberOfColumns = columns
        grid.layoutAlgorithm = fixed ? .fixedLayoutAlgorithm : .automaticLayoutAlgorithm
        grid.hidesEmptyCells = false
        grid.setContentWidth(100, type: .percentageValueType)
        return grid
    }

    /// 나눈 표들의 열이 어긋나지 않게 정하는 열 폭(%). 가장 긴 칸의 글자 수로 어림한다.
    private static func columnShares(_ rows: [[[MarkdownInline]]]) -> [CGFloat] {
        let lengths = rows[0].indices.map { column in
            let longest = rows.reduce(0) { most, cells in
                max(most, cells[column].reduce(0) { $0 + $1.text.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 6 : 10) } })
            }
            return CGFloat(min(max(longest, 40), 300) + 20)
        }
        let total = lengths.reduce(0, +)
        return lengths.map { $0 / total * 100 }
    }

    // MARK: 상자

    /// 여러 줄을 칸 하나짜리 표에 넣는다(칸 없는 `NSTextBlock`은 바탕과 테두리가 그려지지 않는다).
    private mutating func box(_ rows: [([MarkdownInline], Base)], padding: CGFloat, ground: UInt32?,
                              border: (_ block: NSTextTableBlock, _ first: Bool, _ last: Bool) -> Void = { _, _, _ in }) {
        for start in stride(from: 0, to: rows.count, by: Self.rowsPerTable) {
            let end = min(start + Self.rowsPerTable, rows.count)
            let (first, last) = (start == 0, end == rows.count)
            let block = NSTextTableBlock(table: Self.grid(columns: 1, fixed: false), startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)
            for edge in [NSRectEdge.minX, .maxX] { block.setWidth(14, type: .absoluteValueType, for: .padding, edge: edge) }
            block.setWidth(first ? padding : 0, type: .absoluteValueType, for: .padding, edge: .minY)
            block.setWidth(last ? padding : 0, type: .absoluteValueType, for: .padding, edge: .maxY)
            if first { block.setWidth(max(0, 12 - gap), type: .absoluteValueType, for: .margin, edge: .minY) }
            if last { block.setWidth(12, type: .absoluteValueType, for: .margin, edge: .maxY) }
            if let ground = fill ?? ground { block.backgroundColor = NSColor(paper: ground) }
            border(block, first, last)
            for (content, base) in rows[start..<end] {
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineSpacing = base.size * 0.35
                write(content, base, style)
            }
        }
        gap = 12
    }

    // MARK: 줄

    private mutating func paragraphStyle(size: CGFloat, lineHeight: CGFloat = 1.7, top: CGFloat, bottom: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        // 글꼴의 줄 높이(약 1.2배)를 뺀 나머지를 줄 사이에 둔다.
        style.lineSpacing = size * (lineHeight - 1.2)
        // 이웃 블록 사이는 둘 중 큰 간격(CSS의 여백 겹침).
        style.paragraphSpacingBefore = max(0, top - gap)
        style.paragraphSpacing = bottom
        gap = bottom
        return style
    }

    private static func lines(_ content: [MarkdownInline]) -> [[MarkdownInline]] {
        var lines: [[MarkdownInline]] = [[]]
        for run in content {
            for (index, text) in run.text.components(separatedBy: "\n").enumerated() {
                if index > 0 { lines.append([]) }
                guard !text.isEmpty else { continue }
                var piece = run
                piece.text = text
                lines[lines.count - 1].append(piece)
            }
        }
        return lines
    }

    // MARK: 글자

    private mutating func write(_ content: [MarkdownInline], _ base: Base, _ style: NSParagraphStyle) {
        for run in content { write(run, base, style) }
        out.append(NSAttributedString(string: "\n", attributes: [.font: font(base, bold: base.bold, italic: false, mono: base.mono), .paragraphStyle: style]))
    }

    private mutating func write(_ run: MarkdownInline, _ base: Base, _ style: NSParagraphStyle) {
        guard !run.text.isEmpty else { return }
        var base = base
        if run.code { base.size = (base.size * 0.92).rounded() }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(base, bold: base.bold || run.bold, italic: run.italic, mono: base.mono || run.code),
            .paragraphStyle: style,
        ]
        var ink = base.ink
        if let color = run.color, let tint = tints[color] { ink = tint }
        if run.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link {
            ink = ArtifactPaper.link
            attributes[.link] = link
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        attributes[.foregroundColor] = NSColor(paper: ink)
        if base.kern != 0 { attributes[.kern] = base.kern }
        if run.strike || mark == .removed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let ground = fill ?? (run.code ? ArtifactPaper.headerFill : nil) { attributes[.backgroundColor] = NSColor(paper: ground) }
        let piece = NSMutableAttributedString(string: run.text, attributes: attributes)
        if run.italic { Self.slant(piece) }
        out.append(piece)
    }

    /// 한글 글꼴에는 기울임꼴이 없어 글자를 직접 기울인다.
    private static func slant(_ text: NSMutableAttributedString) {
        let string = text.string
        var start: String.Index?
        func close(at end: String.Index) {
            if let from = start { text.addAttribute(.obliqueness, value: 0.18, range: NSRange(from..<end, in: string)) }
            start = nil
        }
        for index in string.indices {
            if string[index].unicodeScalars.first.map({ $0.value >= 0x1100 && $0.properties.isAlphabetic }) == true {
                if start == nil { start = index }
            } else {
                close(at: index)
            }
        }
        close(at: string.endIndex)
    }

    private mutating func font(_ base: Base, bold: Bool, italic: Bool, mono: Bool) -> NSFont {
        let key = FontKey(size: base.size, bold: bold, italic: italic, mono: mono, digits: base.digits)
        if let font = fonts[key] { return font }
        let weight: NSFont.Weight = bold ? .bold : .regular
        var font = mono ? NSFont.monospacedSystemFont(ofSize: base.size, weight: weight)
            : base.digits ? NSFont.monospacedDigitSystemFont(ofSize: base.size, weight: weight)
            : NSFont.systemFont(ofSize: base.size, weight: weight)
        if italic {
            let traits = font.fontDescriptor.symbolicTraits.union(.italic)
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: base.size) ?? font
        }
        fonts[key] = font
        return font
    }
}

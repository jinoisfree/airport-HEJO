import AppKit

/// 문서 비교 조각을 종이에 올릴 서식 글 하나로 잇는다. 바뀐 조각마다 앞에 '+'나 '−'를 하나씩 붙인다(색을 못 보거나 듣는 사람도 구분하게).
enum ArtifactDiffText {
    static let addedSign = "+ "
    static let removedSign = "− "

    static func make(_ pieces: [ArtifactDocumentDiff.Piece]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        // 지금 목록에서 앞에 나온 들여쓰기들. 목록이 아니면 빈다.
        var indents: [Int] = []
        var i = 0
        while i < pieces.count {
            switch pieces[i] {
            case .table(let head, let rows):
                append(table(head, rows), to: text)
                indents = []
                i += 1
            case .unit(let first, let change):
                var units = [first]
                i += 1
                // 안 바뀐 이웃은 한 번에 그려 원래 간격을 지킨다.
                while change == .same, i < pieces.count, case .unit(let next, .same) = pieces[i],
                      (next.kind == .item) == (first.kind == .item) {
                    units.append(next)
                    i += 1
                }
                if first.kind == .item {
                    var followed = false
                    if i < pieces.count, case .unit(let next, _) = pieces[i] { followed = next.kind == .item }
                    append(items(units, change, indents: &indents, followed: followed), to: text)
                } else {
                    append(blocks(units, change), to: text)
                    indents = []
                }
            }
        }
        return text
    }

    // MARK: 문단과 목록

    private static func blocks(_ units: [ArtifactDocumentDiff.Unit], _ change: ArtifactDiffChange) -> NSAttributedString {
        // 선은 색을 칠할 글자가 없어 말로 보인다.
        if change != .same, units[0].kind == .rule { return signed(render("구분선", change), change) }
        return signed(render(units.map { $0.source.joined(separator: "\n") }.joined(separator: "\n\n"), change), change)
    }

    /// 목록의 일부만 따로 그리면 깊이와 앞뒤 간격이 달라진다. 윗줄과 아랫줄을 흉내 낸 줄을 함께 그린 뒤 잘라 낸다.
    private static func items(_ units: [ArtifactDocumentDiff.Unit], _ change: ArtifactDiffChange,
                              indents: inout [Int], followed: Bool) -> NSAttributedString {
        func stand(_ indent: Int) -> String { String(repeating: " ", count: indent) + "- x" }
        let own = units.map { unit in unit.source.first.flatMap { MarkdownParser.ListLine($0)?.indent } ?? 0 }
        let isFirst = indents.isEmpty
        var above: [Int] = []
        for (index, indent) in own.enumerated() {
            while let last = indents.last, last > indent { indents.removeLast() }
            if indents.last != indent { indents.append(indent) }
            if index == 0 { above = Array(indents.dropLast()) }
        }
        if above.isEmpty, !isFirst { above = [own[0]] }

        let source = units.flatMap(\.source)
        let below = followed ? [stand(own[own.count - 1])] : []
        let whole = render((above.map(stand) + source + below).joined(separator: "\n"), change)
        let string = whole.string as NSString
        var start = 0
        for _ in above { start = NSMaxRange(string.lineRange(for: NSRange(location: start, length: 0))) }
        var end = string.length
        if followed, end > 0 { end = string.lineRange(for: NSRange(location: end - 1, length: 0)).location }
        guard start < end else { return signed(render(source.joined(separator: "\n"), change), change) }
        return signed(whole.attributedSubstring(from: NSRange(location: start, length: end - start)), change)
    }

    // MARK: 표

    /// 표를 한 번에 그린 뒤 바뀐 줄의 칸만 칠한다.
    private static func table(_ head: [String], _ rows: [ArtifactDocumentDiff.Row]) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: render((head + rows.map(\.source)).joined(separator: "\n"), .same))
        let ranges = rowRanges(text)
        guard ranges.count == rows.count + 1 else {
            // 표의 줄을 찾지 못하면 줄마다 따로 그린다. 센 수와 보이는 수는 여전히 같다.
            let lines = NSMutableAttributedString(attributedString: render(head.joined(separator: "\n"), .same))
            for row in rows { append(signed(render(row.source, row.change), row.change), to: lines) }
            return lines
        }
        // 기호를 넣으면 뒤가 밀리므로 아래부터 칠한다.
        for (row, range) in zip(rows, ranges.dropFirst()).reversed() where row.change != .same {
            let ground = NSColor(srgbHex: row.change == .added ? ArtifactPaper.addedFill : ArtifactPaper.removedFill)
            text.addAttribute(.backgroundColor, value: ground, range: range)
            if row.change == .removed {
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            text.enumerateAttribute(.paragraphStyle, in: range) { value, _, _ in
                (value as? NSParagraphStyle)?.textBlocks.forEach { $0.backgroundColor = ground }
            }
            insertSign(row.change, into: text, at: range.location)
        }
        return text
    }

    /// 표의 줄마다 글이 놓인 자리.
    private static func rowRanges(_ text: NSAttributedString) -> [NSRange] {
        var ranges: [NSRange] = []
        var last = -1
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let cell = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock else { return }
            if cell.startingRow == last {
                ranges[ranges.count - 1] = NSUnionRange(ranges[ranges.count - 1], range)
            } else {
                ranges.append(range)
                last = cell.startingRow
            }
        }
        return ranges
    }

    // MARK: 기호와 잇기

    private static func render(_ markdown: String, _ change: ArtifactDiffChange) -> NSAttributedString {
        let mark: ArtifactTextMark? = switch change {
        case .same: nil
        case .added: .added
        case .removed: .removed
        }
        return ArtifactRichText.make(markdown, mark: mark)
    }

    private static func signed(_ text: NSAttributedString, _ change: ArtifactDiffChange) -> NSAttributedString {
        guard change != .same else { return text }
        let text = NSMutableAttributedString(attributedString: text)
        // 목록은 글머리와 탭 뒤, 글이 시작하는 자리에 넣어야 줄이 맞는다.
        let line = (text.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        let tab = (text.string as NSString).range(of: "\t", range: NSRange(location: 0, length: min(line.length, 12)))
        insertSign(change, into: text, at: tab.location == NSNotFound ? 0 : NSMaxRange(tab))
        return text
    }

    private static func insertSign(_ change: ArtifactDiffChange, into text: NSMutableAttributedString, at location: Int) {
        var attributes = location < text.length ? text.attributes(at: location, effectiveRange: nil) : [:]
        attributes[.attachment] = nil
        attributes[.link] = nil
        attributes[.underlineStyle] = nil
        attributes[.strikethroughStyle] = nil
        attributes[.foregroundColor] = NSColor(srgbHex: ArtifactPaper.ink)
        attributes[.backgroundColor] = NSColor(srgbHex: change == .added ? ArtifactPaper.addedFill : ArtifactPaper.removedFill)
        text.insert(NSAttributedString(string: change == .added ? addedSign : removedSign, attributes: attributes), at: location)
    }

    private static func append(_ piece: NSAttributedString, to text: NSMutableAttributedString) {
        if text.length > 0, text.mutableString.character(at: text.length - 1) != 0x0A {
            text.append(NSAttributedString(string: "\n", attributes: text.attributes(at: text.length - 1, effectiveRange: nil)))
        }
        text.append(piece)
    }
}

private extension NSColor {
    convenience init(srgbHex hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

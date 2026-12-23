import AppKit

/// 결과물을 A4 쪽(PDF)과 PNG로 그린다. 저장과 인쇄가 같은 쪽을 쓴다.
@MainActor
enum ArtifactPages {
    static let paper = CGSize(width: 595, height: 842)
    static let margin: CGFloat = 48
    /// PNG 한 장의 최대 화소. 아주 큰 그림이 메모리를 다 쓰지 않게 한다.
    static let maxPixels: CGFloat = 40_000_000
    static let maxSide: CGFloat = 30_000

    // MARK: 문서

    /// 화면의 종이 폭 그대로 줄을 나누고 A4에 맞게 줄여 그린다.
    static func document(_ text: NSAttributedString, title: String) throws -> Data {
        let width = ArtifactPaper.width - ArtifactPaper.padding * 2
        let scale = (paper.width - margin * 2) / width
        let height = (paper.height - margin * 2) / scale

        // 쪽마다 칸을 따로 두면 한 쪽보다 긴 표 칸의 글이 사라진다. 한 줄로 길게 놓고 줄 사이에서 자른다.
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        var lines: [(glyphs: NSRange, rect: CGRect)] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            lines.append((glyphs, rect))
        }
        var solid = lines.map(\.rect)
        // 작은 상자와 표의 줄은 쪽 사이에서 갈라지지 않게 한다.
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            for block in (value as? NSParagraphStyle)?.textBlocks ?? [] {
                let rect = layout.boundsRect(for: block, glyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil))
                if rect.height > 0, rect.height <= height / 2 { solid.append(rect) }
            }
        }

        let tops = pageTops(solid, total: layout.usedRect(for: container).maxY, height: height)
        return try render(paper, title: title, pages: tops.count) { page, context in
            let top = page == 0 ? -CGFloat.infinity : tops[page]
            let bottom = page + 1 < tops.count ? tops[page + 1] : .infinity
            let own = lines.filter { $0.rect.minY >= top && $0.rect.minY < bottom }
            guard let first = own.first else { return }
            let origin = CGPoint(x: 0, y: -tops[page])
            context.translateBy(x: margin, y: paper.height - margin)
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.saveGState()
            context.clip(to: CGRect(x: -margin, y: 0, width: width + margin * 2, height: min(bottom - tops[page], height)))
            layout.drawBackground(forGlyphRange: own.reduce(first.glyphs) { NSUnionRange($0, $1.glyphs) }, at: origin)
            context.restoreGState()
            for line in own { layout.drawGlyphs(forGlyphRange: line.glyphs, at: origin) }
        }
    }

    /// 쪽이 시작하는 자리들. `solid`(줄, 작은 상자)를 가로지르지 않는 가장 아래에서 자른다.
    static func pageTops(_ solid: [CGRect], total: CGFloat, height: CGFloat) -> [CGFloat] {
        var tops: [CGFloat] = [0]
        while let top = tops.last, total - top > height {
            var cut = top + height
            while let start = solid.lazy.filter({ $0.minY < cut - 0.01 && $0.maxY > cut + 0.01 }).map(\.minY).min() {
                // 자를 틈이 없다. 걸친 줄은 시작한 쪽에 통째로 그려진다(아래 여백을 쓴다).
                guard start > top else { cut = top + height; break }
                cut = start
            }
            tops.append(cut)
        }
        return tops
    }

    // MARK: 표

    private struct RowPiece {
        var row: Int
        var lines: Range<Int>
        var y: CGFloat
    }

    /// 세로 종이에 안 들어가면 가로로 눕힌다. 머리 줄은 쪽마다 다시 나온다.
    static func table(_ table: ArtifactTable, title: String) throws -> Data {
        let columns = max(table.columnCount, 1)
        let lineHeight: CGFloat = 14, inset: CGFloat = 5, narrowest: CGFloat = 40
        let fonts = (head: NSFont.boldSystemFont(ofSize: 10), body: NSFont.systemFont(ofSize: 10))

        var widths = [CGFloat](repeating: narrowest, count: columns)
        for (row, cells) in table.rows.enumerated() {
            for (column, cell) in cells.enumerated() where widths[column] < 240 {
                let lines = wrap(cell, font: row == 0 ? fonts.head : fonts.body, width: .greatestFiniteMagnitude)
                let widest = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
                widths[column] = min(max(widths[column], ceil(widest) + inset * 2 + 1), 240)
            }
        }
        let size = widths.reduce(0, +) > paper.width - margin * 2 ? CGSize(width: paper.height, height: paper.width) : paper
        widths = fit(widths, to: max(size.width - margin * 2, narrowest * CGFloat(columns)))
        let total = widths.reduce(0, +)
        // 열이 아주 많으면 통째로 줄인다.
        let scale = min(1, (size.width - margin * 2) / total)
        let height = (size.height - margin * 2) / scale

        let rows = table.rows.enumerated().map { row, cells in
            cells.enumerated().map { wrap($1, font: row == 0 ? fonts.head : fonts.body, width: widths[$0] - inset * 2) }
        }
        let pages = split(rows.map { max($0.map(\.count).max() ?? 1, 1) }, lineHeight: lineHeight, inset: inset, height: height)

        return try render(size, title: title, pages: pages.count) { page, context in
            context.translateBy(x: margin, y: size.height - margin)
            context.scaleBy(x: scale, y: scale)
            context.textMatrix = .identity
            context.setLineWidth(0.5)
            context.setStrokeColor(color(ArtifactPaper.rule))
            context.setFillColor(color(ArtifactPaper.headerFill))
            for piece in pages[page] {
                let tall = CGFloat(piece.lines.count) * lineHeight + inset * 2
                if piece.row == 0 { context.fill(CGRect(x: 0, y: -piece.y - tall, width: total, height: tall)) }
                var x: CGFloat = 0
                for column in 0..<columns {
                    context.stroke(CGRect(x: x, y: -piece.y - tall, width: widths[column], height: tall))
                    let cell = rows[piece.row].indices.contains(column) ? rows[piece.row][column] : []
                    for (index, line) in cell.enumerated() where piece.lines.contains(index) {
                        context.textPosition = CGPoint(x: x + inset, y: -piece.y - inset - CGFloat(index - piece.lines.lowerBound + 1) * lineHeight + 4)
                        CTLineDraw(line, context)
                    }
                    x += widths[column]
                }
            }
        }
    }

    /// 넓은 열부터 줄여 전체 폭에 맞춘다. 좁은 열은 그대로 둔다.
    static func fit(_ widths: [CGFloat], to available: CGFloat) -> [CGFloat] {
        guard widths.reduce(0, +) > available else { return widths }
        var rest = available
        for (index, width) in widths.sorted().enumerated() {
            let share = rest / CGFloat(widths.count - index)
            if width > share { return widths.map { min($0, share) } }
            rest -= width
        }
        return widths
    }

    /// 줄 높이로 쪽을 나눈다. 한 쪽보다 긴 줄만 중간에서 갈라진다.
    private static func split(_ counts: [Int], lineHeight: CGFloat, inset: CGFloat, height: CGFloat) -> [[RowPiece]] {
        func tall(_ count: Int) -> CGFloat { CGFloat(count) * lineHeight + inset * 2 }
        let repeatsHead = counts.count > 1 && tall(counts[0]) <= height / 3
        var pages: [[RowPiece]] = []
        var page: [RowPiece] = []
        var y: CGFloat = 0
        var start: CGFloat = 0

        func turn(_ row: Int) {
            pages.append(page)
            page = []
            y = 0
            if repeatsHead, row > 0 {
                page = [RowPiece(row: 0, lines: 0..<counts[0], y: 0)]
                y = tall(counts[0])
            }
            start = y
        }

        for (row, count) in counts.enumerated() {
            if y > start, y + tall(count) > height, tall(count) <= height - start { turn(row) }
            var first = 0
            while first < count {
                var room = Int((height - y - inset * 2) / lineHeight)
                if room < 1, y > start {
                    turn(row)
                    continue
                }
                room = max(room, 1)
                let last = min(first + room, count)
                page.append(RowPiece(row: row, lines: first..<last, y: y))
                y += tall(last - first)
                first = last
                if first < count { turn(row) }
            }
        }
        pages.append(page)
        return pages
    }

    private static func wrap(_ text: String, font: NSFont, width: CGFloat) -> [CTLine] {
        let ink = color(ArtifactPaper.ink)
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).flatMap { part -> [CTLine] in
            let line = NSAttributedString(string: String(part), attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink])
            let setter = CTTypesetterCreateWithAttributedString(line)
            guard line.length > 0, width < .greatestFiniteMagnitude else { return [CTTypesetterCreateLine(setter, CFRange(location: 0, length: 0))] }
            var lines: [CTLine] = []
            var start = 0
            while start < line.length {
                let word = CTTypesetterSuggestLineBreak(setter, start, Double(width))
                let count = max(word > 0 ? word : CTTypesetterSuggestClusterBreak(setter, start, Double(width)), 1)
                lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
                start += count
            }
            return lines
        }
    }

    // MARK: 그림

    /// 한 쪽에 들어가게 줄인다. 넓은 그림은 종이를 눕힌다.
    static func image(_ image: NSImage, title: String) throws -> Data {
        guard isDrawable(image.size) else { throw ArtifactExportError.badImage }
        let size = image.size.width > image.size.height ? CGSize(width: paper.height, height: paper.width) : paper
        let scale = min(1, (size.width - margin * 2) / image.size.width, (size.height - margin * 2) / image.size.height)
        let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return try render(size, title: title, pages: 1) { _, context in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: size.height - margin - drawn.height, width: drawn.width, height: drawn.height))
        }
    }

    /// 긴 웹페이지 그림을 폭에 맞추고 여러 쪽으로 나눈다.
    static func longImage(_ image: NSImage, title: String) throws -> Data {
        guard isDrawable(image.size), let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw ArtifactExportError.badImage }
        let area = CGSize(width: paper.width - margin * 2, height: paper.height - margin * 2)
        let scale = area.width / CGFloat(pixels.width)
        let slice = max(Int(area.height / scale), 1)
        return try render(paper, title: title, pages: (pixels.height + slice - 1) / slice) { page, context in
            let height = min(slice, pixels.height - page * slice)
            guard let part = pixels.cropping(to: CGRect(x: 0, y: page * slice, width: pixels.width, height: height)) else { return }
            context.draw(part, in: CGRect(x: margin, y: paper.height - margin - CGFloat(height) * scale, width: area.width, height: CGFloat(height) * scale))
        }
    }

    static func png(_ image: NSImage, scale: CGFloat) throws -> Data {
        let size = image.size
        guard isDrawable(size) else { throw ArtifactExportError.badImage }
        let scale = min(scale, maxSide / max(size.width, size.height), (maxPixels / size.width / size.height).squareRoot())
        let width = max(Int(size.width * scale), 1), height = max(Int(size.height * scale), 1)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw ArtifactExportError.badImage }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ArtifactExportError.badImage }
        return data
    }

    private static func isDrawable(_ size: CGSize) -> Bool {
        size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite
    }

    // MARK: 공통

    private static func render(_ size: CGSize, title: String, pages: Int, draw: (Int, CGContext) -> Void) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else {
            throw ArtifactExportError.unreadable
        }
        for page in 0..<pages {
            context.beginPDFPage(nil)
            context.saveGState()
            draw(page, context)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

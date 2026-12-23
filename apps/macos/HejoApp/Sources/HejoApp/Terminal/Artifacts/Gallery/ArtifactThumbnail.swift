import AppKit
import HejoCore
import SwiftUI

/// 카드와 가방의 작은 종이. 문서와 표는 목록에 딸려 온 앞부분으로 바로 그리고,
/// 그림과 웹페이지는 보이는 동안에만 내용을 읽는다. 웹 보기를 직접 넣지 않는다.
struct ArtifactThumbnail: View {
    let artifact: Artifact
    let model: any ArtifactScreenModel
    @Local private var loaded: (key: String, image: NSImage)?

    private struct Load: Equatable {
        var key: String
        /// 다시 연결되면 못 읽은 것을 다시 읽는다.
        var online: Bool
    }

    private var key: String { "\(artifact.id)@\(artifact.version)" }
    /// 새 판이 오면 옛 판의 그림은 쓰지 않는다.
    private var picture: NSImage? { loaded?.key == key ? loaded?.image : nil }

    var body: some View {
        Color(hex: ArtifactPaper.background)
            .overlay(alignment: .top) { face }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: Load(key: key, online: model.phase != .offline)) { await load() }
            // 지나간 카드의 그림을 쥐고 있지 않는다. 다시 보이면 메모리에 있는 것을 받는다.
            .onDisappear { loaded = nil }
    }

    @ViewBuilder private var face: some View {
        switch artifact.kind {
        case .document, .table:
            let blocks = ArtifactSketch.blocks(artifact)
            if blocks.isEmpty { glyph(artifact.kind.symbol) } else { ArtifactSketchView(blocks: blocks) }
        case .image:
            if let picture {
                Image(nsImage: picture).resizable().scaledToFit().padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                glyph(artifact.kind.symbol)
            }
        case .web:
            if let picture {
                Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                glyph(artifact.kind.symbol)
            }
        case .file, .unknown:
            glyph(artifact.kind.symbol, name: artifact.file?.formatName)
        }
    }

    private func glyph(_ symbol: String, name: String? = nil) -> some View {
        GeometryReader { proxy in
            VStack(spacing: proxy.size.height * 0.06) {
                Image(systemName: symbol).font(.system(size: proxy.size.height * 0.24))
                if let name {
                    Text(name).font(.system(size: max(11, proxy.size.height * 0.1), weight: .semibold)).lineLimit(1)
                }
            }
            .foregroundStyle(Color(hex: ArtifactPaper.dim))
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func load() async {
        let key = self.key
        guard picture == nil, artifact.kind == .image || artifact.kind == .web,
              let content = try? await model.content(artifact.id, version: artifact.version), !Task.isCancelled else { return }
        let queue = ArtifactWebSnapshot.queue
        var image: NSImage?, clears: Int
        repeat {
            clears = queue.clears
            image = artifact.kind == .image
                ? await ArtifactWebSnapshot.drawing(
                    content.content, key: key, width: ArtifactWebSnapshot.thumbnailWidth, background: ArtifactPaper.background, in: queue)
                : await ArtifactWebSnapshot.thumbnail(key: key, html: content.content)
        } while image == nil && clears != queue.clears && !Task.isCancelled
        guard !Task.isCancelled, let image, image.size.width > 0, image.size.height > 0 else { return }
        loaded = (key, image)
    }
}

// MARK: 종이에 그리는 앞부분

/// 미리보기에 그릴 덩어리. 읽으라고 있는 것이 아니라 생김새를 알아보게 하는 것이라 서식은 대강만 가린다.
enum ArtifactSketch {
    enum Block: Equatable {
        case heading(Int, String)
        case item(marker: String, String)
        case paragraph(String)
        case rule
        /// 첫 줄이 머리다.
        case table([[String]])
    }

    static func blocks(_ artifact: Artifact) -> [Block] {
        guard artifact.kind == .table else { return blocks(markdown: artifact.preview) }
        let rows = ArtifactTable(csv: artifact.preview).rows
        return rows.isEmpty ? [] : [.table(rows)]
    }

    static func blocks(markdown: String) -> [Block] {
        var blocks: [Block] = []
        var table: [[String]] = []
        func closeTable() {
            if !table.isEmpty { blocks.append(.table(table)) }
            table = []
        }
        for raw in markdown.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                    .map { plain($0.trimmingCharacters(in: .whitespaces)) }
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { table.append(cells) }
                continue
            }
            closeTable()
            if line.isEmpty || line.hasPrefix("```") { continue }
            blocks.append(block(line))
        }
        closeTable()
        return blocks
    }

    private static func block(_ line: String) -> Block {
        let level = line.prefix { $0 == "#" }.count
        if (1...6).contains(level), line.dropFirst(level).first == " " {
            return .heading(level, plain(String(line.dropFirst(level + 1))))
        }
        if line.count >= 3, let mark = line.first, "-*_".contains(mark), line.allSatisfy({ $0 == mark }) { return .rule }
        for (prefix, marker) in [("- [ ] ", "☐"), ("- [x] ", "☑"), ("- [X] ", "☑"), ("- ", "•"), ("* ", "•"), ("+ ", "•")]
        where line.hasPrefix(prefix) {
            return .item(marker: marker, plain(String(line.dropFirst(prefix.count))))
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") {
            return .item(marker: "\(digits).", plain(String(line.dropFirst(digits.count + 2))))
        }
        if line.hasPrefix(">") { return .paragraph(plain(String(line.drop { $0 == ">" || $0 == " " }))) }
        return .paragraph(plain(line))
    }

    /// 글자 서식 표시를 뗀다.
    private static func plain(_ text: String) -> String {
        var text = text.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.1) }
        text = text.replacing(/<\/?(u|span)[^>]*>/, with: "")
        for mark in ["**", "__", "~~", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        return text
    }

    // MARK: 그리기

    /// 폭 720의 종이 좌표에 위에서부터 그리고, 보이는 높이를 넘으면 멈춘다.
    static func draw(_ blocks: [Block], in context: inout GraphicsContext, height: CGFloat) {
        let left: CGFloat = 52, width = ArtifactPaper.width - 104
        let ink = Color(hex: ArtifactPaper.ink)
        var y: CGFloat = 44
        for block in blocks {
            if y > height { return }
            switch block {
            case .heading(let level, let text):
                if level > 1, y > 44 { y += 14 }
                y += put(Text(text).font(.system(size: level == 1 ? 28 : level == 2 ? 20 : 17, weight: .bold)).foregroundColor(ink),
                         in: context, at: CGPoint(x: left, y: y), width: width) + 8
            case .item(let marker, let text):
                _ = put(Text(marker).font(.system(size: 15)).foregroundColor(ink), in: context, at: CGPoint(x: left + 4, y: y), width: 28)
                y += put(Text(text).font(.system(size: 15)).foregroundColor(ink),
                         in: context, at: CGPoint(x: left + 30, y: y), width: width - 30) + 7
            case .paragraph(let text):
                y += put(Text(text).font(.system(size: 15)).foregroundColor(ink), in: context, at: CGPoint(x: left, y: y), width: width) + 10
            case .rule:
                line(in: context, from: left, width: width, y: y + 6, color: Color(hex: ArtifactPaper.rule), thickness: 1.5)
                y += 16
            case .table(let rows):
                y = drawTable(rows, in: context, left: left, width: width, top: y, height: height) + 14
            }
        }
    }

    private static func drawTable(_ rows: [[String]], in context: GraphicsContext, left: CGFloat, width: CGFloat, top: CGFloat,
                                  height: CGFloat) -> CGFloat {
        let columns = min(rows.map(\.count).max() ?? 0, 6)
        guard columns > 0 else { return top }
        let cell = width / CGFloat(columns)
        var y = top
        for (index, row) in rows.enumerated() {
            if y > height { return y }
            for (column, text) in row.prefix(columns).enumerated() {
                let words = Text(text).font(.system(size: 14, weight: index == 0 ? .semibold : .regular))
                    .foregroundColor(Color(hex: index == 0 ? ArtifactPaper.dim : ArtifactPaper.ink))
                // 한 줄만 보인다. 넘치는 글은 줄임표가 된다.
                context.draw(context.resolve(words), in: CGRect(x: left + cell * CGFloat(column) + 8, y: y + 9, width: cell - 14, height: 18))
            }
            y += 36
            line(in: context, from: left, width: width, y: y, color: Color(hex: index == 0 ? ArtifactPaper.ink : ArtifactPaper.rule),
                 thickness: index == 0 ? 2 : 1)
        }
        return y
    }

    private static func put(_ text: Text, in context: GraphicsContext, at point: CGPoint, width: CGFloat) -> CGFloat {
        let words = context.resolve(text)
        let size = words.measure(in: CGSize(width: width, height: 2_000))
        context.draw(words, in: CGRect(origin: point, size: CGSize(width: width, height: size.height)))
        return size.height
    }

    private static func line(in context: GraphicsContext, from x: CGFloat, width: CGFloat, y: CGFloat, color: Color, thickness: CGFloat) {
        context.fill(Path(CGRect(x: x, y: y, width: width, height: thickness)), with: .color(color))
    }
}

private struct ArtifactSketchView: View {
    let blocks: [ArtifactSketch.Block]

    var body: some View {
        Canvas { context, size in
            guard size.width > 0 else { return }
            let scale = size.width / ArtifactPaper.width
            context.scaleBy(x: scale, y: scale)
            ArtifactSketch.draw(blocks, in: &context, height: size.height / scale)
        }
    }
}

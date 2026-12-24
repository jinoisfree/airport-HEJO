// 부분 이식: 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: app/Sources/MessageFormat.swift)
// 이식한 것: 5색 원색 값, `Style`(크기·굵게·기울임·밑줄·취소선·코드) 개념, 코드는 고정폭 글꼴·본문보다 1pt 작게(chatSized).
// 바꾼 점: NSFont·NSColor 대신 SwiftUI `Font`·`Color`를 쓰고, 시험이 값을 읽을 수 있게 같은 값을 사용자 지정 속성
// (`MarkdownSpanSpec`)으로도 실어 둔다. 제목 크기는 24·20·18 대신 18·15.5·14(시안), 색은 다크·라이트 대비 4.5:1로 보정한다.
import SwiftUI

/// 글자 조각의 서식 값. 시험이 `AttributedString`에서 글꼴·크기·굵기·색을 읽을 수 있게 속성으로도 싣는다.
struct MarkdownSpanSpec: Hashable, Sendable {
    var size: Double
    var bold: Bool
    var italic: Bool
    var mono: Bool
    var foreground: UInt32
    var background: UInt32?
}

enum MarkdownSpanSpecKey: AttributedStringKey {
    typealias Value = MarkdownSpanSpec
    static let name = "hejo.markdown.span"
}

/// 글줄의 역할. 역할마다 기본 크기·굵기·색이 다르다.
enum MarkdownTextRole: Hashable, Sendable {
    case body
    case heading(Int)
    /// 인용 머리 줄(누가 · 언제), 언어 표시 등 작은 보조 글.
    case meta
    case quote
    case tableHeader
    case tableCell
    case callout(MarkdownCalloutKind)
}

/// 크기·간격 수치(시안 markdown-mock.html, 기준 본문 13.5pt). 본문 크기가 바뀌면 같은 비율로 변한다.
struct MarkdownMetrics: Sendable {
    static let referenceBodySize: CGFloat = 13.5
    let bodySize: CGFloat

    private var scale: CGFloat { bodySize / Self.referenceBodySize }

    func headingSize(_ level: Int) -> CGFloat {
        let sizes: [CGFloat] = [18, 15.5, 14]
        return sizes[min(max(level, 1), 3) - 1] * scale
    }
    var inlineCodeSize: CGFloat { 12.3 * scale }
    var codeBlockSize: CGFloat { 12 * scale }
    var metaSize: CGFloat { 12 * scale }
    var languageSize: CGFloat { 10 * scale }
    var tableSize: CGFloat { 12.5 * scale }
    /// 시안 줄 높이 1.55 중 글꼴 기본 줄 높이를 뺀 여분.
    var lineSpacing: CGFloat { bodySize * 0.3 }
    var listIndent: CGFloat { 18 * scale }
    var markerWidth: CGFloat { 16 * scale }

    /// 블록 위·아래 바깥 여백(시안 CSS margin). 이웃 블록 사이는 둘 중 큰 값(CSS 여백 겹침).
    static func margins(_ block: MarkdownBlock) -> (top: CGFloat, bottom: CGFloat) {
        switch block {
        case .heading(let level, _):
            switch level {
            case 1: return (2, 10)
            case 2: return (14, 6)
            default: return (12, 4)
            }
        case .paragraph, .plain: return (0, 9)
        case .list: return (2, 10)
        case .quote, .callout, .code, .table: return (6, 10)
        case .rule: return (12, 12)
        }
    }

    static func gap(before previous: MarkdownBlock, after next: MarkdownBlock) -> CGFloat {
        max(margins(previous).bottom, margins(next).top)
    }
}

enum MarkdownStyler {
    /// 한 줄(조각 목록)을 속성 문자열로 만든다.
    static func attributed(_ runs: [MarkdownInline], role: MarkdownTextRole = .body, bodySize: CGFloat, theme: MarkdownTheme) -> AttributedString {
        var result = AttributedString()
        for run in runs { result.append(piece(run, role: role, bodySize: bodySize, theme: theme)) }
        return result
    }

    static func piece(_ run: MarkdownInline, role: MarkdownTextRole, bodySize: CGFloat, theme: MarkdownTheme) -> AttributedString {
        let metrics = MarkdownMetrics(bodySize: bodySize)
        var size = Double(bodySize)
        var bold = run.bold
        var foreground = theme.ink
        switch role {
        case .body: break
        case .heading(let level):
            size = Double(metrics.headingSize(level)); bold = true
            foreground = level == 3 ? theme.subheadingInk : theme.headingInk
        case .meta: size = Double(metrics.metaSize); foreground = theme.meta
        case .quote: foreground = theme.quoteInk
        case .tableHeader: size = Double(metrics.tableSize); bold = true; foreground = theme.headingInk
        case .tableCell: size = Double(metrics.tableSize)
        case .callout: break
        }
        var background: UInt32?
        var text = run.text
        if run.code {
            size = Double(metrics.inlineCodeSize) * size / Double(bodySize)
            foreground = theme.inlineCodeInk
            background = theme.inlineCodeBackground
        }
        if let color = run.color { foreground = theme.color(color) }
        var underline = run.underline
        var link: URL?
        if let url = run.link {
            foreground = theme.linkInk; underline = true; link = url
        }
        if let chip = run.chip {
            foreground = theme.chipInk; background = theme.chipBackground; link = MarkdownLinkRouter.url(for: chip)
            text = chip.label
        }
        let spec = MarkdownSpanSpec(size: size, bold: bold, italic: run.italic, mono: run.code, foreground: foreground, background: background)
        var piece = AttributedString(text)
        piece.font = font(spec)
        // 밑줄·취소선은 색을 따로 주지 않아 글자색(투명도 포함)을 따른다.
        piece.foregroundColor = Color(hex: foreground, opacity: run.alpha)
        if let background { piece.backgroundColor = Color(hex: background, opacity: run.alpha) }
        if underline { piece.underlineStyle = .single }
        if run.strike { piece.strikethroughStyle = .single }
        // 나타나는 중인 글자는 아직 누를 수 없다.
        if let link, run.alpha >= 1 { piece.link = link }
        piece[MarkdownSpanSpecKey.self] = spec
        return piece
    }

    static func font(_ spec: MarkdownSpanSpec) -> Font {
        var font = Font.system(size: CGFloat(spec.size), weight: spec.bold ? .bold : .regular, design: spec.mono ? .monospaced : .default)
        if spec.italic { font = font.italic() }
        return font
    }

    /// 서식 없는 글(고정 글꼴·색)을 속성 문자열로. `tail`은 끝 글자들의 투명도(`RevealedBlock.tail`).
    static func plain(_ text: String, bodySize: CGFloat, theme: MarkdownTheme, tail: [Double] = []) -> AttributedString {
        attributed(fadedRuns(text, tail: tail), bodySize: bodySize, theme: theme)
    }

    /// 코드 블록 본문. `tail`은 끝 글자들의 투명도(`RevealedBlock.tail`).
    static func code(_ text: String, bodySize: CGFloat, theme: MarkdownTheme, tail: [Double] = []) -> AttributedString {
        let metrics = MarkdownMetrics(bodySize: bodySize)
        let spec = MarkdownSpanSpec(size: Double(metrics.codeBlockSize), bold: false, italic: false, mono: true, foreground: theme.codeBlockInk, background: nil)
        var result = AttributedString()
        for run in fadedRuns(text, tail: tail) {
            var piece = AttributedString(run.text)
            piece.font = font(spec)
            piece.foregroundColor = Color(hex: theme.codeBlockInk, opacity: run.alpha)
            piece[MarkdownSpanSpecKey.self] = spec
            result.append(piece)
        }
        return result
    }

    /// 글의 마지막 `tail.count` 글자에 투명도를 하나씩 주고, 이웃한 같은 값은 한 조각으로 합친다.
    /// 글이 `tail`보다 짧으면 끝을 맞춘다(빈 코드 블록도 한 글자로 센다).
    static func fadedRuns(_ text: String, tail: [Double]) -> [MarkdownInline] {
        let faded = text.suffix(tail.count)
        var runs: [MarkdownInline] = []
        if faded.startIndex > text.startIndex { runs.append(MarkdownInline(text: String(text[..<faded.startIndex]))) }
        for (character, alpha) in zip(faded, tail.suffix(faded.count)) {
            if runs.last?.alpha == alpha {
                runs[runs.count - 1].text.append(character)
            } else {
                runs.append(MarkdownInline(text: String(character), alpha: alpha))
            }
        }
        return runs
    }

    /// 글줄에 딸린 장식(목록 기호, 제목 1의 밑줄)의 투명도 = 그 줄 첫 조각의 투명도.
    static func leadAlpha(_ runs: [MarkdownInline]) -> Double { runs.first?.alpha ?? 1 }

    // MARK: 시험용 속성 목록

    /// 조각마다 한 줄: `글자|크기|b|i|m|#색|bg=#색|u|s|link=…`. 시안 원문 스냅숏 비교에 쓴다.
    static func describe(_ text: AttributedString) -> [String] {
        text.runs.map { run in
            let slice = text[run.range]
            var parts = [String(slice.characters).replacingOccurrences(of: "\n", with: "⏎")]
            if let spec = run[MarkdownSpanSpecKey.self] {
                parts.append(spec.size == spec.size.rounded() ? String(Int(spec.size)) : String(format: "%.1f", spec.size))
                if spec.bold { parts.append("b") }
                if spec.italic { parts.append("i") }
                if spec.mono { parts.append("m") }
                parts.append(MarkdownContrast.hexString(spec.foreground))
                if let background = spec.background { parts.append("bg=" + MarkdownContrast.hexString(background)) }
            }
            if run.underlineStyle != nil { parts.append("u") }
            if run.strikethroughStyle != nil { parts.append("s") }
            if let link = run.link { parts.append("link=" + link.absoluteString) }
            return parts.joined(separator: "|")
        }
    }
}

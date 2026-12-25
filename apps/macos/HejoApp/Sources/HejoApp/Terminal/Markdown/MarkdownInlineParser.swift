// 부분 이식: 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: app/Sources/MessageFormat.swift)
// 이식한 것: 허용 서식 태그(`<u>`·`<span>`)만 해석하고 나머지는 글자로 둔다, 여는 태그에 짝이 없으면 원문 글자로 둔다,
// 코드 스팬 안은 해석하지 않는다, `***굵은기울임***`. 바꾼 점: 정규식·NSAttributedString 대신 글자 배열 스캐너로 새 모델
// (`MarkdownInline`)을 만든다(AppKit 비의존·시험 가능), `<span style=…>`·`font-size`를 버리고 `<span color="빨강">` 5색만 받는다,
// 링크는 http(s)만, `@직원`·`HJ001` 칩을 더했다, 밑줄 이탤릭 `_x_`는 단어 안(snake_case)에서 해석하지 않는다.
import Foundation

/// 한 줄 글을 서식 조각으로 푸는 순수 함수. 잘못 닫힌 서식·허용되지 않은 태그는 원문 글자로 남긴다.
struct MarkdownInlineParser {
    private struct Style: Hashable {
        var bold = false, italic = false, strike = false, underline = false
        var color: MarkdownColorName?
        var link: URL?
    }

    private let chars: [Character]
    /// 글 끝이 아직 써지는 중이다. 마지막 줄의 닫히지 않은 서식은 곧 닫힐 것으로 보고 서식을 입히고,
    /// 무엇이 될지 모르는 끝의 기호는 숨긴다(기호가 나타났다 사라지지 않게).
    private let growing: Bool

    private init(_ text: String, growing: Bool) { chars = Array(text); self.growing = growing }

    static func parse(_ text: String, growing: Bool = false) -> [MarkdownInline] {
        let parser = MarkdownInlineParser(text, growing: growing)
        return merge(parser.parse(0..<parser.chars.count, Style(), inLink: false))
    }

    /// 표의 칸을 나눌 때도 인라인 코드와 같은 길이의 백틱 쌍만 인정한다.
    static func splitCells(_ line: String) -> [String] {
        let parser = MarkdownInlineParser(line.trimmingCharacters(in: .whitespaces), growing: false)
        let chars = parser.chars
        var cells: [String] = []
        var current = ""
        var codeEnd = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, chars[i + 1] == "|" { current.append("|"); i += 2; continue }
            if c == "`", i >= codeEnd {
                let count = parser.runLength(of: c, at: i, end: chars.count)
                if let close = parser.findBacktickRun(count, from: i + count, end: chars.count) { codeEnd = close + count }
                current.append(contentsOf: chars[i..<(i + count)])
                i += count
                continue
            }
            if c == "|", i >= codeEnd { cells.append(current); current = "" } else { current.append(c) }
            i += 1
        }
        cells.append(current)
        if chars.first == "|" { cells.removeFirst() }
        if chars.last == "|", cells.last?.isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func merge(_ runs: [MarkdownInline]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        for run in runs where !run.text.isEmpty {
            if run.chip == nil, var last = result.last, last.chip == nil {
                var probe = run
                probe.text = last.text
                if probe == last {
                    last.text += run.text
                    result[result.count - 1] = last
                    continue
                }
            }
            result.append(run)
        }
        return result
    }

    // MARK: 본 스캔

    private func parse(_ range: Range<Int>, _ style: Style, inLink: Bool) -> [MarkdownInline] {
        var out: [MarkdownInline] = []
        var buffer = ""
        let end = range.upperBound
        var i = range.lowerBound

        func run(_ text: String, _ s: Style) -> MarkdownInline {
            MarkdownInline(text: text, bold: s.bold, italic: s.italic, strike: s.strike, underline: s.underline,
                           code: false, color: s.color, link: s.link, chip: nil)
        }
        func flush() {
            if !buffer.isEmpty { out.append(run(buffer, style)); buffer = "" }
        }

        while i < end {
            let c = chars[i]
            if growing, end == chars.count, let tail = openTail(at: i, inLink: inLink) {
                flush()
                var inner = style
                switch tail {
                case .hidden: break
                case .code(let content):
                    var piece = run(String(chars[content]), style)
                    piece.code = true
                    out.append(piece)
                case .label(let content): out += parse(content, style, inLink: true)
                case .tag(let color, let content):
                    if let color { inner.color = color } else { inner.underline = true }
                    out += parse(content, inner, inLink: inLink)
                case .marked(let bold, let italic, let strike, let content):
                    if bold { inner.bold = true }
                    if italic { inner.italic = true }
                    if strike { inner.strike = true }
                    out += parse(content, inner, inLink: inLink)
                }
                return out
            }
            switch c {
            case "\\":
                if i + 1 < end, Self.escapable.contains(chars[i + 1]) { buffer.append(chars[i + 1]); i += 2 } else { buffer.append(c); i += 1 }
            case "`":
                let n = runLength(of: "`", at: i, end: end)
                if let close = findBacktickRun(n, from: i + n, end: end), close > i + n,
                   !String(chars[(i + n)..<close]).trimmingCharacters(in: .whitespaces).isEmpty {
                    flush()
                    var content = String(chars[(i + n)..<close])
                    if content.count > 2, content.hasPrefix(" "), content.hasSuffix(" ") { content = String(content.dropFirst().dropLast()) }
                    var piece = run(content, style)
                    piece.code = true
                    out.append(piece)
                    i = close + n
                } else {
                    buffer += String(repeating: "`", count: n); i += n
                }
            case "<":
                if let open = openTag(at: i, end: end), let close = findCloseTag(open.name, from: open.next, end: end) {
                    flush()
                    var inner = style
                    if open.name == "u" { inner.underline = true }
                    if let color = open.color { inner.color = color }
                    out += parse(open.next..<close.start, inner, inLink: inLink)
                    i = close.next
                } else {
                    buffer.append(c); i += 1
                }
            case "*", "_":
                if let (content, next, add) = emphasis(at: i, end: end) {
                    flush()
                    var inner = style
                    if add.bold { inner.bold = true }
                    if add.italic { inner.italic = true }
                    out += parse(content, inner, inLink: inLink)
                    i = next
                } else {
                    let n = runLength(of: c, at: i, end: end)
                    buffer += String(repeating: c, count: n); i += n
                }
            case "~":
                if i + 1 < end, chars[i + 1] == "~", i + 2 < end, !chars[i + 2].isWhitespace,
                   let close = findClosing("~", count: 2, from: i + 2, end: end, underscore: false), close > i + 2 {
                    flush()
                    var inner = style
                    inner.strike = true
                    out += parse((i + 2)..<close, inner, inLink: inLink)
                    i = close + 2
                } else {
                    buffer.append(c); i += 1
                }
            case "[":
                if !inLink, let link = linkAt(i, end: end) {
                    flush()
                    switch link.url {
                    case .some(let url):
                        var inner = style
                        inner.link = url
                        let label = link.label.isEmpty ? [run(url.absoluteString, inner)] : parse(link.label, inner, inLink: true)
                        out += label
                    case .none:
                        out.append(run(String(chars[i..<link.next]), style))
                    }
                    i = link.next
                } else {
                    buffer.append(c); i += 1
                }
            case "h":
                if !inLink, boundaryBefore(i, range.lowerBound), let url = bareURL(at: i, end: end) {
                    flush()
                    var inner = style
                    inner.link = url.url
                    out.append(run(String(chars[i..<url.next]), inner))
                    i = url.next
                } else {
                    buffer.append(c); i += 1
                }
            case "@":
                if !inLink, boundaryBefore(i, range.lowerBound) {
                    var j = i + 1
                    while j < end, Self.isNameChar(chars[j]) { j += 1 }
                    if j > i + 1 {
                        flush()
                        let name = String(chars[(i + 1)..<j])
                        var piece = run("@" + name, style)
                        piece.chip = .mention(name)
                        out.append(piece)
                        i = j
                        continue
                    }
                }
                buffer.append(c); i += 1
            case "H":
                if !inLink, boundaryBefore(i, range.lowerBound), let end2 = flightEnd(at: i, end: end) {
                    flush()
                    let code = String(chars[i..<end2])
                    var piece = run(code, style)
                    piece.chip = .flight(code)
                    out.append(piece)
                    i = end2
                } else {
                    buffer.append(c); i += 1
                }
            default:
                buffer.append(c); i += 1
            }
        }
        flush()
        return out
    }

    // MARK: 써지는 중인 끝

    private enum OpenTail {
        case hidden
        case code(Range<Int>)
        case label(Range<Int>)
        case tag(MarkdownColorName?, Range<Int>)
        case marked(bold: Bool, italic: Bool, strike: Bool, Range<Int>)
    }

    /// 이보다 긴 `[`는 링크가 아닌 글로 본다.
    private static let longestLabel = 80

    /// `i`의 기호가 글 끝까지 닫히지 않았으면 나머지를 어떻게 보일까. 닫혔거나 기호가 아니면 `nil`이고 본 스캔이 처리한다.
    private func openTail(at i: Int, inLink: Bool) -> OpenTail? {
        let end = chars.count, c = chars[i]
        guard "\\`<*_~[".contains(c), !chars[i...].contains("\n") else { return nil }
        let count = runLength(of: c, at: i, end: end)
        let next = i + count
        switch c {
        case "\\":
            return next == end && count % 2 == 1 ? .hidden : nil
        case "`":
            if findBacktickRun(count, from: next, end: end) != nil { return nil }
            var last = end
            if count > 1 { while last > next, chars[last - 1] == "`" { last -= 1 } }   // 덜 온 닫는 기호
            return chars[next..<last].allSatisfy(\.isWhitespace) ? .hidden : .code(next..<last)
        case "<":
            if let open = openTag(at: i, end: end) {
                return findCloseTag(open.name, from: open.next, end: end) == nil ? .tag(open.color, open.next..<end) : nil
            }
            let rest = String(chars[i...]).lowercased()
            let isPartial = ["<u>", "</u>", "</span>", "<span color="].contains { $0.hasPrefix(rest) } || rest.hasPrefix("<span color=")
            return isPartial && rest.count < 40 && !rest.contains(">") ? .hidden : nil
        case "[":
            return inLink ? nil : openLink(at: i)
        default:
            let before = i > 0 ? chars[i - 1] : " "
            if next == end { return .hidden }
            if c == "_", Self.isWord(before) { return nil }
            if chars[next].isWhitespace || (c == "~" && count < 2) { return nil }
            // `2**10`처럼 붙여 쓴 글은 서식이 아니다.
            if before.isASCII, Self.isWord(before), chars[next].isASCII, Self.isWord(chars[next]) { return nil }
            let length = min(count, c == "*" ? 3 : 2)
            if c == "~" {
                if findClosing("~", count: 2, from: i + 2, end: end, underscore: false) != nil { return nil }
            } else if let closed = emphasis(at: i, end: end), closed.content.lowerBound - i == length {
                return nil   // `**굵게*`처럼 닫는 기호가 덜 온 것은 여기에 들지 않는다.
            }
            return .marked(bold: c != "~" && length >= 2, italic: c != "~" && length != 2, strike: c == "~", (i + length)..<end)
        }
    }

    /// `[`부터 끝까지가 링크의 앞부분일 때. 주소가 오는 동안에는 이름만 보인다.
    private func openLink(at i: Int) -> OpenTail? {
        let end = chars.count
        var depth = 0
        var j = i
        while j < end {
            if chars[j] == "\\" { j += 2; continue }
            if chars[j] == "[" { depth += 1 } else if chars[j] == "]" {
                depth -= 1
                if depth == 0 { break }
            }
            j += 1
        }
        if j + 1 >= end { return end - i <= Self.longestLabel ? .hidden : nil }
        return chars[j + 1] == "(" && linkAt(i, end: end) == nil ? .label((i + 1)..<j) : nil
    }

    // MARK: 도우미

    private static let escapable: Set<Character> = ["\\", "`", "*", "_", "~", "[", "]", "(", ")", "<", ">", "@", "#", "|", "!"]

    private static func isNameChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" }
    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    private func runLength(of c: Character, at i: Int, end: Int) -> Int {
        var j = i
        while j < end, chars[j] == c { j += 1 }
        return j - i
    }

    /// 같은 줄 안에서 정확히 `n`개인 백틱 줄을 찾는다.
    private func findBacktickRun(_ n: Int, from start: Int, end: Int) -> Int? {
        var j = start
        while j < end {
            if chars[j] == "\n" { return nil }
            if chars[j] == "`" {
                let r = runLength(of: "`", at: j, end: end)
                if r == n { return j }
                j += r
            } else { j += 1 }
        }
        return nil
    }

    /// 앞이 글자·숫자가 아니면 칩·링크가 시작될 수 있다(이메일 `user@example.com`, `xHJ001`은 제외).
    private func boundaryBefore(_ i: Int, _ lower: Int) -> Bool {
        guard i > 0 else { return true }
        let previous = chars[i - 1]
        return !(Self.isWord(previous) || previous == "_" || previous == "@")
    }

    private func flightEnd(at i: Int, end: Int) -> Int? {
        guard i + 1 < end, chars[i + 1] == "J" else { return nil }
        var j = i + 2
        while j < end, chars[j].isASCII, chars[j].isNumber { j += 1 }
        guard j - (i + 2) >= 3 else { return nil }
        if j < end, Self.isWord(chars[j]) || chars[j] == "_" { return nil }
        return j
    }

    // MARK: 굵게·기울임

    private func emphasis(at i: Int, end: Int) -> (content: Range<Int>, next: Int, add: (bold: Bool, italic: Bool))? {
        let d = chars[i]
        let underscore = d == "_"
        let run = runLength(of: d, at: i, end: end)
        if underscore, i > 0, Self.isWord(chars[i - 1]) { return nil }
        var length = min(run, 3)
        if underscore { length = min(length, 2) }
        while length >= 1 {
            let after = i + length
            if after < end, !chars[after].isWhitespace, let close = findClosing(d, count: length, from: after, end: end, underscore: underscore), close > after {
                let add: (Bool, Bool) = length == 1 ? (false, true) : (length == 2 ? (true, false) : (true, true))
                return (after..<close, close + length, add)
            }
            length -= 1
        }
        return nil
    }

    /// `count`개 짜리 닫는 구분자 위치. 코드 스팬 안과 이스케이프는 건너뛰고, 닫는 자리 앞은 공백이 아니어야 한다.
    private func findClosing(_ d: Character, count: Int, from start: Int, end: Int, underscore: Bool) -> Int? {
        var j = start
        while j < end {
            let c = chars[j]
            if c == "\\" { j += 2; continue }
            if c == "`" {
                let n = runLength(of: "`", at: j, end: end)
                if let close = findBacktickRun(n, from: j + n, end: end) { j = close + n } else { j += n }
                continue
            }
            if c == d {
                let r = runLength(of: d, at: j, end: end)
                if r == count, j > start, !chars[j - 1].isWhitespace {
                    if underscore {
                        let next = j + r
                        if next >= end || !Self.isWord(chars[next]) { return j }
                    } else { return j }
                }
                j += r
                continue
            }
            j += 1
        }
        return nil
    }

    // MARK: 허용 태그

    private func openTag(at i: Int, end: Int) -> (name: String, color: MarkdownColorName?, next: Int)? {
        var j = i + 1
        var raw = ""
        while j < end, chars[j] != ">", chars[j] != "<", chars[j] != "\n", raw.count < 40 { raw.append(chars[j]); j += 1 }
        guard j < end, chars[j] == ">" else { return nil }
        let lower = raw.lowercased()
        if lower == "u" { return ("u", nil, j + 1) }
        guard lower.hasPrefix("span"), lower.count > 4, lower.dropFirst(4).first?.isWhitespace == true else { return nil }
        var rest = Substring(lower.dropFirst(4)).drop(while: { $0.isWhitespace })
        guard rest.hasPrefix("color") else { return nil }
        rest = rest.dropFirst(5).drop(while: { $0.isWhitespace })
        guard rest.hasPrefix("=") else { return nil }
        rest = rest.dropFirst().drop(while: { $0.isWhitespace })
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        rest = rest.dropFirst()
        guard let closeQuote = rest.firstIndex(of: quote) else { return nil }
        let value = String(rest[rest.startIndex..<closeQuote])
        guard rest[rest.index(after: closeQuote)...].allSatisfy({ $0.isWhitespace }),
              let color = MarkdownColorName(rawValue: value) else { return nil }
        return ("span", color, j + 1)
    }

    /// 같은 이름 태그의 깊이를 세어 짝이 되는 닫는 태그를 찾는다.
    private func findCloseTag(_ name: String, from start: Int, end: Int) -> (start: Int, next: Int)? {
        var depth = 1
        var j = start
        let closing = Array("</\(name)>")
        while j < end {
            let c = chars[j]
            if c == "`" {
                let n = runLength(of: "`", at: j, end: end)
                if let close = findBacktickRun(n, from: j + n, end: end) { j = close + n } else { j += n }
                continue
            }
            if c == "<" {
                if j + closing.count <= end, Array(chars[j..<(j + closing.count)]).map({ Character($0.lowercased()) }) == closing {
                    depth -= 1
                    if depth == 0 { return (j, j + closing.count) }
                    j += closing.count
                    continue
                }
                if let open = openTag(at: j, end: end), open.name == name { depth += 1; j = open.next; continue }
            }
            j += 1
        }
        return nil
    }

    // MARK: 링크

    private func linkAt(_ i: Int, end: Int) -> (label: Range<Int>, url: URL?, next: Int)? {
        var depth = 0
        var j = i
        var closeBracket: Int?
        while j < end {
            let c = chars[j]
            if c == "\n" { return nil }
            if c == "\\" { j += 2; continue }
            if c == "[" { depth += 1 } else if c == "]" {
                depth -= 1
                if depth == 0 { closeBracket = j; break }
            }
            j += 1
        }
        guard let cb = closeBracket, cb + 1 < end, chars[cb + 1] == "(" else { return nil }
        var parens = 0
        var k = cb + 1
        var closeParen: Int?
        while k < end {
            let c = chars[k]
            if c == "\n" { return nil }
            if c == "(" { parens += 1 } else if c == ")" {
                parens -= 1
                if parens == 0 { closeParen = k; break }
            }
            k += 1
        }
        guard let cp = closeParen else { return nil }
        var target = String(chars[(cb + 2)..<cp]).trimmingCharacters(in: .whitespaces)
        if target.hasPrefix("<"), let gt = target.firstIndex(of: ">") { target = String(target[target.index(after: target.startIndex)..<gt]) }
        else if let space = target.firstIndex(where: { $0.isWhitespace }) { target = String(target[..<space]) }
        return ((i + 1)..<cb, Self.webURL(target), cp + 1)
    }

    /// http(s)이고 호스트가 있는 주소만 링크로 허용한다.
    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private func bareURL(at i: Int, end: Int) -> (url: URL, next: Int)? {
        func has(_ prefix: String) -> Bool {
            let p = Array(prefix)
            return i + p.count <= end && Array(chars[i..<(i + p.count)]) == p
        }
        guard has("http://") || has("https://") else { return nil }
        var j = i
        while j < end, !chars[j].isWhitespace, !"<>\"`".contains(chars[j]) { j += 1 }
        while j > i {
            let last = chars[j - 1]
            if ".,;:!?'*_~".contains(last) { j -= 1; continue }
            if last == ")" || last == "]" {
                let open: Character = last == ")" ? "(" : "["
                let text = chars[i..<j]
                if text.filter({ $0 == open }).count < text.filter({ $0 == last }).count { j -= 1; continue }
            }
            break
        }
        guard j > i, let url = Self.webURL(String(chars[i..<j])) else { return nil }
        return (url, j)
    }
}

// 스킬 원문(마크다운)을 번역할 글과 그대로 둘 글로 나눈다. 순수 함수이고 시험 가능하다.
// 코드 묶음·인라인 코드·주소는 번역기로 보내지 않고 `⟦n⟧` 자리표로 가렸다가 원래 글자로 되돌린다.
import Foundation

/// 번역 단위(문단·제목·목록 한 줄·표 한 칸).
struct SkillDocumentUnit: Equatable, Sendable {
    /// 번역기로 보내는 글. 코드·주소는 자리표로 가려져 있다.
    let masked: String
    /// 자리표 `⟦n⟧`의 원래 글자(n은 1부터).
    let protected: [String]
    /// 화면에 그릴 원문.
    let original: String
    let translatable: Bool
}

enum SkillDocumentSegment: Equatable, Sendable {
    case fixed(String)
    case unit(SkillDocumentUnit)
}

struct SkillDocumentPlan: Equatable, Sendable {
    /// 줄마다 조각 목록.
    let lines: [[SkillDocumentSegment]]

    /// 화면에 그릴 원문 마크다운(줄바꿈으로 끊긴 문단은 이어 붙이고 제목은 시안 크기로 맞춘 것).
    var original: String { markdown { _ in nil }.text }

    /// 번역기로 보낼 글(겹치지 않게, 문서 순서).
    var sources: [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for case .unit(let unit) in lines.joined() where unit.translatable && seen.insert(unit.masked).inserted {
            out.append(unit.masked)
        }
        return out
    }

    /// 번역을 끼운 마크다운. 번역이 없거나 자리표가 어긋난 단위는 원문으로 둔다.
    func markdown(_ lookup: (String) -> String?) -> (text: String, translated: Int) {
        var translated = 0
        let text = lines.map { line in
            line.map { segment -> String in
                switch segment {
                case .fixed(let text): return text
                case .unit(let unit):
                    guard unit.translatable, let candidate = lookup(unit.masked),
                          let filled = Self.fill(candidate, unit) else { return unit.original }
                    translated += 1
                    return filled
                }
            }.joined()
        }.joined(separator: "\n")
        return (text, translated)
    }

    // MARK: 만들기

    static func make(_ markdown: String) -> SkillDocumentPlan {
        let source = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let input = source.components(separatedBy: "\n")
        var out: [[SkillDocumentSegment]] = []
        var pending: (prefix: String, raw: String)?
        var fence: Character?
        var inList = false
        var index = 0

        func flush() {
            guard let open = pending else { return }
            pending = nil
            out.append((open.prefix.isEmpty ? [] : [.fixed(open.prefix)]) + [.unit(unit(open.raw))])
        }
        func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }

        // 맨 앞 설정 묶음(`---` 사이)은 글이 아니라 값이다. 코드처럼 그대로 보인다.
        if let first = input.first, trimmed(first) == "---",
           let close = input.dropFirst().prefix(200).firstIndex(where: { trimmed($0) == "---" }) {
            out.append([.fixed("```yaml")])
            input[1..<close].forEach { out.append([.fixed($0)]) }
            out.append([.fixed("```")])
            index = close + 1
        }

        while index < input.count {
            let line = input[index]
            let text = trimmed(line)
            index += 1

            if let mark = fence {
                if text.count >= 3, text.allSatisfy({ $0 == mark }) {
                    out.append([.fixed("```")])
                    fence = nil
                } else {
                    out.append([.fixed(line)])
                }
                continue
            }
            if text.hasPrefix("```") || text.hasPrefix("~~~") {
                flush()
                inList = false
                let mark = text.first ?? "`"
                fence = mark
                out.append([.fixed("```" + trimmed(String(text.drop(while: { $0 == mark }))))])
                continue
            }
            if text.isEmpty {
                flush()
                out.append([.fixed("")])
                continue
            }
            // 네 칸 들여쓴 줄은 코드일 수 있어 번역하지 않는다(목록 안의 이어지는 줄은 제외).
            if pending == nil, !inList, line.hasPrefix("    ") || line.hasPrefix("\t") {
                out.append([.fixed(line)])
                continue
            }
            if text.hasPrefix("|") {
                flush()
                inList = false
                out.append(tableRow(text))
                continue
            }
            if let heading = match(headingPattern, text), !heading[2].isEmpty {
                flush()
                inList = false
                // 시안은 제목을 모두 같은 크기(13)로 그린다.
                out.append([.fixed("### "), .unit(unit(heading[2]))])
                continue
            }
            if text.count >= 3, let first = text.first, "-*_".contains(first), text.allSatisfy({ $0 == first }) {
                flush()
                inList = false
                out.append([.fixed("---")])
                continue
            }
            if let quote = match(quotePattern, line) {
                flush()
                inList = false
                let rest = trimmed(quote[2])
                out.append(rest.isEmpty ? [.fixed(line)] : [.fixed(quote[1]), .unit(unit(rest))])
                continue
            }
            if let item = match(listPattern, line), !trimmed(item[2]).isEmpty {
                flush()
                inList = true
                pending = (item[1], trimmed(item[2]))
                continue
            }
            if let open = pending {
                // 원문이 80자쯤에서 끊어 쓴 줄은 한 문장이므로 이어서 번역한다.
                // 중국어·일본어는 낱말 사이를 띄우지 않으므로 빈칸 없이 잇는다.
                let unspaced = SkillScript.isUnspaced(open.raw.unicodeScalars.last) && SkillScript.isUnspaced(text.unicodeScalars.first)
                pending = (open.prefix, open.raw + (unspaced ? "" : " ") + text)
            } else {
                inList = false
                pending = ("", text)
            }
        }
        flush()
        // 닫히지 않은 코드 묶음은 끝까지 코드로 둔다.
        if fence != nil { out.append([.fixed("```")]) }
        return SkillDocumentPlan(lines: out)
    }

    /// 긴 문서를 서식 한도(20,000자) 아래 조각으로 나눈다. 빈 줄에서만, 코드 묶음 밖에서만 끊는다.
    static func chunks(_ markdown: String, limit: Int = 12_000) -> [String] {
        guard markdown.count > limit else { return [markdown] }
        var chunks: [String] = []
        var current: [String] = []
        var size = 0
        var inFence = false
        for line in markdown.components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") { inFence.toggle() }
            if text.isEmpty, !inFence, size >= limit {
                chunks.append(current.joined(separator: "\n"))
                current = []
                size = 0
                continue
            }
            current.append(line)
            size += line.count + 1
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }

    // MARK: 가리기와 되돌리기

    private static let headingPattern = regex(#"^(#{1,6})[ \t]+(.*?)[ \t#]*$"#)
    private static let quotePattern = regex(#"^([ \t]*(?:>[ \t]?)+)(.*)$"#)
    private static let listPattern = regex(#"^([ \t]*(?:[-*+•]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)(.*)$"#)
    private static let separatorPattern = regex(#"^\|?[ \t:|-]*-[ \t:|-]*$"#)
    private static let tokenPattern = regex(#"⟦\s*(\d+)\s*⟧"#)
    private static let protectedPattern = protectedRegex(addressStops: "")
    /// 중국어·일본어 글은 주소 뒤에 빈칸 없이 이어지므로(`打开https://…，然后`) 그 글자에서 맨 주소를 끝낸다.
    private static let unspacedProtectedPattern = protectedRegex(addressStops: #"\u3000-\u30FF\u3400-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF"#)

    /// 순서대로: 인라인 코드, 그림, 링크 주소, `<주소>`, 맨 주소, `@이름`.
    private static func protectedRegex(addressStops: String) -> NSRegularExpression {
        regex(
            #"(`+).+?\1"#
                + #"|!\[([^\]]*)\]\([^)]*\)"#
                + #"|(?<=\])\((?:[^()\s]|\([^()\s]*\))+(?:\s+"[^"]*")?\)"#
                + #"|<https?://[^>\s]+>"#
                + #"|https?://[^\s<>"`"# + addressStops + "]+"
                + #"|(?<![A-Za-z0-9_.\\])@[A-Za-z0-9_][A-Za-z0-9_-]*"#
        )
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // 고정된 식이라 실패하지 않는다.
        (try? NSRegularExpression(pattern: pattern)) ?? NSRegularExpression()
    }

    /// 전체가 맞으면 묶음 글자들(0은 전체)을 준다.
    private static func match(_ pattern: NSRegularExpression, _ text: String) -> [String]? {
        let whole = text as NSString
        guard let result = pattern.firstMatch(in: text, range: NSRange(location: 0, length: whole.length)) else { return nil }
        return (0..<result.numberOfRanges).map { index in
            let range = result.range(at: index)
            return range.location == NSNotFound ? "" : whole.substring(with: range)
        }
    }

    private static func tableRow(_ text: String) -> [SkillDocumentSegment] {
        if match(separatorPattern, text) != nil { return [.fixed(text)] }
        let cells = text.components(separatedBy: "|")
        // 칸 안에 `|`가 든 코드나 `\|`가 있으면 칸을 잘못 가를 수 있어 줄을 그대로 둔다.
        if text.contains("\\|") || cells.contains(where: { $0.filter { $0 == "`" }.count % 2 == 1 }) { return [.fixed(text)] }
        var out: [SkillDocumentSegment] = []
        for (index, cell) in cells.enumerated() {
            if index > 0 { out.append(.fixed("|")) }
            let content = cell.trimmingCharacters(in: .whitespaces)
            if content.isEmpty {
                out.append(.fixed(cell))
            } else {
                out += [.fixed(" "), .unit(unit(content)), .fixed(" ")]
            }
        }
        return out
    }

    /// 한 단위의 코드·주소를 자리표로 가린다.
    static func unit(_ raw: String) -> SkillDocumentUnit {
        // 원문에 자리표 글자가 이미 있으면 되돌릴 때 헷갈리므로 번역하지 않는다.
        if raw.contains("⟦") || raw.contains("⟧") {
            return SkillDocumentUnit(masked: raw, protected: [], original: raw, translatable: false)
        }
        let whole = raw as NSString
        var masked = ""
        var original = ""
        var protected: [String] = []
        var cursor = 0
        func protect(_ value: String) {
            protected.append(value)
            masked += "⟦\(protected.count)⟧"
            original += value
        }
        let language = SkillSourceLanguage.of(raw)
        let pattern = language == .chinese || language == .japanese ? unspacedProtectedPattern : protectedPattern
        for result in pattern.matches(in: raw, range: NSRange(location: 0, length: whole.length)) {
            let between = whole.substring(with: NSRange(location: cursor, length: result.range.location - cursor))
            masked += between
            original += between
            cursor = result.range.location + result.range.length
            let found = whole.substring(with: result.range)
            if found.hasPrefix("![") {
                // 그림은 외부에서 불러오지 않는다. 설명 글자만 남긴다.
                let altRange = result.range(at: 2)
                let alt = altRange.location == NSNotFound ? "" : whole.substring(with: altRange).trimmingCharacters(in: .whitespaces)
                let label = alt.isEmpty ? "그림" : alt
                masked += label
                original += label
            } else if found.hasPrefix("@") {
                // 채팅의 직원 칩으로 바뀌지 않게 글자로 둔다.
                protect("\\" + found)
            } else if found.hasPrefix("http") {
                var address = found
                var tail = ""
                while let last = address.last, ".,;:!?'*_~".contains(last) || (last == ")" && !address.contains("(")) {
                    tail = String(last) + tail
                    address.removeLast()
                }
                // 번역문에서는 주소 뒤에 조사가 바로 붙는다(`…/start을`). 조사가 주소에 섞이지 않게 링크 꼴로 감싼다.
                protect(address.contains(where: { "()[]".contains($0) }) ? address : "[\(address)](\(address))")
                masked += tail
                original += tail
            } else {
                protect(found)
            }
        }
        let rest = whole.substring(from: cursor)
        masked += rest
        original += rest
        let visible = tokenPattern.stringByReplacingMatches(in: masked, range: NSRange(location: 0, length: (masked as NSString).length), withTemplate: " ")
        return SkillDocumentUnit(masked: masked, protected: protected, original: original, translatable: SkillTranslatable.check(visible))
    }

    /// 번역문의 자리표를 원래 글자로 되돌린다. 자리표가 하나라도 없어지거나 늘었으면 `nil`(원문을 쓴다).
    static func fill(_ translated: String, _ unit: SkillDocumentUnit) -> String? {
        var text = translated.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        // 굵게 표시가 짝이 맞지 않게 돌아오면 별표가 글자로 보이므로 뺀다.
        if text.components(separatedBy: "**").count != unit.masked.components(separatedBy: "**").count {
            text = text.replacingOccurrences(of: "**", with: "")
        }
        let whole = text as NSString
        let results = tokenPattern.matches(in: text, range: NSRange(location: 0, length: whole.length))
        guard results.count == unit.protected.count else { return nil }
        var used: Set<Int> = []
        var out = ""
        var cursor = 0
        for result in results {
            guard let number = Int(whole.substring(with: result.range(at: 1))), unit.protected.indices.contains(number - 1),
                  used.insert(number).inserted else { return nil }
            var between = whole.substring(with: NSRange(location: cursor, length: result.range.location - cursor))
            let value = unit.protected[number - 1]
            // 링크 주소는 `]` 바로 뒤에 붙어야 링크로 읽힌다.
            if value.hasPrefix("(") {
                let tight = between.trimmingCharacters(in: .whitespaces)
                if (out + tight).hasSuffix("]") { between = String(between.reversed().drop(while: { $0 == " " }).reversed()) }
            }
            out += between + value
            cursor = result.range.location + result.range.length
        }
        out += whole.substring(from: cursor)
        let leftover = tokenPattern.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: whole.length), withTemplate: "")
        guard !leftover.contains("⟦"), !leftover.contains("⟧") else { return nil }
        return out
    }
}

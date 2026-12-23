import CryptoKit
import Foundation
import HejoCore

/// 직원 답에서 찾은 결과물 하나(규칙은 계약 6절, 사례는 `docs/artifact-fence-cases.json`).
struct ArtifactFenceBlock: Equatable, Sendable {
    var slug: String
    var kind: ArtifactKind
    var title: String
    var note: String
    var content: String
    /// `file`만.
    var path: String?
    /// 펜스 줄을 포함한 원문.
    var raw: String
    /// 표시 없는 HTML·SVG에서 찾았는가.
    var detected: Bool
}

enum ArtifactFenceSegment: Equatable, Sendable {
    case text(String)
    case artifact(ArtifactFenceBlock)
    /// 아직 닫히지 않은 결과물(답이 오는 중).
    case pending(title: String, kind: ArtifactKind)
}

/// 채팅에 그릴 조각.
enum ArtifactChatPiece: Equatable, Sendable {
    case markdown(String)
    case chip(ArtifactChipModel)
}

struct ArtifactChipModel: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case saved(artifactID: String, version: Int)
        case making
        /// 파일 사본을 만들지 못했다.
        case fileMissing
    }

    var title: String
    var kind: ArtifactKind
    var state: State
}

/// 플러그인의 `artifacts/fence.py`와 같은 규칙이다. 한쪽을 고치면 다른 쪽도 고친다.
enum ArtifactFence {
    /// 답에 나온 순서. `.text`와 `raw`를 이으면 원문이 된다(닫히지 않은 결과물만 제목으로 바뀐다).
    static func segments(_ text: String) -> [ArtifactFenceSegment] {
        let scan = Scan(text)
        var out: [ArtifactFenceSegment] = []
        var position = 0
        func add(textUpTo end: Int) {
            if end > position { out.append(.text(scan.string(position..<end))) }
        }
        for item in scan.found {
            add(textUpTo: item.range.lowerBound)
            out.append(.artifact(item.block))
            position = item.range.upperBound
        }
        if let pending = scan.pending {
            add(textUpTo: pending.start)
            out.append(.pending(title: pending.title, kind: pending.kind))
        } else {
            add(textUpTo: scan.count)
        }
        return out
    }

    /// 직원 답 하나를 채팅 조각으로. 저장되지 않은 것은 원문 코드로 남긴다.
    static func pieces(_ text: String, artifacts: [MessageArtifact], streaming: Bool) -> [ArtifactChatPiece] {
        let scan = Scan(text)
        var chips: [(range: Range<Int>, chip: ArtifactChipModel)] = []
        var saved = artifacts
        for (block, range) in scan.found {
            if streaming {
                // 표시 없는 것은 저장될지 아직 모르므로 코드로 둔다.
                if !block.detected { chips.append((range, ArtifactChipModel(title: block.title, kind: block.kind, state: .making))) }
            } else if let index = saved.firstIndex(where: { $0.slug == block.slug }) {
                let item = saved.remove(at: index)
                chips.append((range, ArtifactChipModel(
                    title: item.title, kind: item.kind, state: .saved(artifactID: item.artifactID, version: item.version))))
            } else if block.kind == .file {
                chips.append((range, ArtifactChipModel(title: block.title, kind: .file, state: .fileMissing)))
            }
        }
        if streaming, let pending = scan.pending {
            let title = pending.title.isEmpty ? "새 결과물" : pending.title
            chips.append((pending.start..<scan.count, ArtifactChipModel(title: title, kind: pending.kind, state: .making)))
        }

        var out: [ArtifactChatPiece] = []
        func add(_ markdown: String) {
            if markdown.unicodeScalars.contains(where: { !isSpace($0) }) { out.append(.markdown(markdown)) }
        }
        guard !chips.isEmpty else {
            add(text)
            return out
        }
        var position = 0
        for (range, chip) in chips {
            add(scan.string(position..<range.lowerBound).trimmingCharacters(in: .newlines))
            out.append(.chip(chip))
            position = range.upperBound
        }
        add(scan.string(position..<scan.count).trimmingCharacters(in: .newlines))
        return out
    }

    /// 결과물을 뺀 글(긴 글 판정, 펫 미리보기). 펜스는 줄째로 뺀다.
    static func plainText(_ text: String) -> String {
        let scan = Scan(text)
        guard let last = scan.found.last else { return text }
        var out = ""
        var position = 0
        for item in scan.found {
            // 앞 펜스의 닫는 줄에 딸린 줄바꿈도 그 줄과 함께 뺀다.
            out += withoutFirstBreak(scan.string(position..<item.range.lowerBound), when: position > 0)
            position = item.range.upperBound
        }
        out += withoutFirstBreak(scan.string(position..<scan.count), when: true)
        // 펜스가 마지막 줄이면 그 앞의 줄바꿈이 남는다.
        if last.range.upperBound == scan.count, out.unicodeScalars.last == "\n" {
            out.unicodeScalars.removeLast()
            if out.unicodeScalars.last == "\r" { out.unicodeScalars.removeLast() }
        }
        return out
    }

    /// 결과물을 뺀 글이 서식 없이 그릴 만큼 긴가(계약 1.11절의 큰 글 판정). 조각마다 따로 세면 나뉜 긴 글을 놓친다.
    /// 참이면 모든 조각을 `MessageTextStyle.isPlain`으로 그린다.
    static func isLong(_ pieces: [ArtifactChatPiece]) -> Bool {
        pieces.reduce(0) { total, piece in
            if case .markdown(let text) = piece { total + text.count } else { total }
        } >= MarkdownParser.plainTextLimit
    }

    private static func withoutFirstBreak(_ text: String, when needed: Bool) -> String {
        var scalars = text.unicodeScalars[...]
        guard needed else { return text }
        if scalars.first == "\r" { scalars = scalars.dropFirst() }
        if scalars.first == "\n" { scalars = scalars.dropFirst() }
        return String(scalars)
    }

    /// Python의 `str.isspace`와 같은 공백.
    fileprivate static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value)
    }
}

// MARK: 찾기

/// 답 한 번 훑기. 스트리밍 중에는 글이 늘 때마다 불리므로 UTF-8 바이트에서 줄 단위로 찾는다(위치는 모두 바이트).
private struct Scan {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    /// 답 하나에서 보는 결과물 수(`ARTIFACT_PER_REPLY_MAX`).
    static let maximum = 10
    static let noteLimit = 120

    private(set) var found: [(block: ArtifactFenceBlock, range: Range<Int>)] = []
    private(set) var pending: (title: String, kind: ArtifactKind, start: Int)?
    let count: Int
    private let source: String

    init(_ text: String) {
        var source = text
        source.makeContiguousUTF8()
        self.source = source
        count = source.utf8.count
        source.withUTF8 { find(in: $0) }
    }

    func string(_ range: Range<Int>) -> String {
        let start = source.utf8.index(source.startIndex, offsetBy: range.lowerBound)
        return String(source[start..<source.utf8.index(start, offsetBy: range.count)])
    }

    private mutating func find(in bytes: Bytes) {
        let (closed, open) = Self.codeBlocks(bytes)
        var used: Set<String> = []
        // 표시한 것이 먼저 자리를 차지하고, 표시 없는 것이 남은 자리를 앞에서부터 쓴다.
        for block in closed where block.marked && found.count < Self.maximum {
            guard let item = Self.marked(block, bytes), used.insert(item.slug).inserted else { continue }
            found.append((item, block.range))
        }
        if let open, open.marked, found.count < Self.maximum {
            pending = Self.pending(open, bytes, used: used)
        }
        for block in closed where !block.marked && found.count < Self.maximum {
            guard let item = Self.unmarked(block, bytes, used: used) else { continue }
            used.insert(item.slug)
            found.append((item, block.range))
        }
        found.sort { $0.range.lowerBound < $1.range.lowerBound }
    }

    // MARK: 코드 블록

    private struct CodeBlock {
        /// 여는 줄이 아티팩트 펜스 모양(속성이 맞는지는 아직 모른다).
        var marked: Bool
        var ticks: Int
        /// 여는 백틱 뒤의 글.
        var info: Range<Int>
        var body: Range<Int>
        /// 여는 줄의 처음부터 닫는 줄의 끝까지(그 줄의 줄바꿈 제외).
        var range: Range<Int>
        /// 여는 줄이 줄바꿈으로 끝났는가(아니면 아직 쓰는 중).
        var headerEnded: Bool
    }

    /// 닫힌 코드 블록들과 끝까지 닫히지 않은 블록. 줄마다 한 번만 본다.
    private static func codeBlocks(_ bytes: Bytes) -> (closed: [CodeBlock], open: CodeBlock?) {
        var closed: [CodeBlock] = []
        var open: CodeBlock?
        var start = 0
        while true {
            let newline = first(10, in: bytes, start..<bytes.count)
            var end = newline ?? bytes.count
            if let (indent, ticks) = fence(bytes, start..<end) {
                if newline != nil, bytes[end - 1] == 13 { end -= 1 }
                let info = (start + indent + ticks)..<end
                if var block = open {
                    if ticks >= block.ticks, info.allSatisfy({ isBlank(bytes[$0]) }) {
                        block.body = block.body.lowerBound..<start
                        block.range = block.range.lowerBound..<end
                        closed.append(block)
                        open = nil
                    }
                } else {
                    let marked = indent == 0 && ticks >= 4 && hasMark(bytes, info)
                    // 뒤에 백틱이 또 있으면 한 줄짜리 인라인 코드다. 아티팩트 펜스의 값에는 백틱이 올 수 있다.
                    if marked || first(96, in: bytes, info) == nil {
                        let body = newline.map { $0 + 1 } ?? bytes.count
                        open = CodeBlock(marked: marked, ticks: ticks, info: info, body: body..<bytes.count,
                                         range: start..<bytes.count, headerEnded: newline != nil)
                    }
                }
            }
            guard let newline else { return (closed, open) }
            start = newline + 1
        }
    }

    /// 줄 첫머리의 공백 3칸까지와 백틱 3개 이상.
    private static func fence(_ bytes: Bytes, _ line: Range<Int>) -> (indent: Int, ticks: Int)? {
        var position = line.lowerBound
        while position < line.upperBound, position - line.lowerBound < 3, bytes[position] == 32 { position += 1 }
        let start = position
        while position < line.upperBound, bytes[position] == 96 { position += 1 }
        return position - start >= 3 ? (start - line.lowerBound, position - start) : nil
    }

    private static let mark = Array("hejo-artifact".utf8)

    private static func hasMark(_ bytes: Bytes, _ info: Range<Int>) -> Bool {
        let end = info.lowerBound + mark.count
        guard end <= info.upperBound, bytes[info.lowerBound..<end].elementsEqual(mark) else { return false }
        return end == info.upperBound || isBlank(bytes[end])
    }

    // MARK: 아티팩트 펜스

    private struct Header {
        var slug: String
        var kind: ArtifactKind
        var title: String
        var note: String
        var path: String?
    }

    private static func marked(_ block: CodeBlock, _ bytes: Bytes) -> ArtifactFenceBlock? {
        let (values, valid) = attributes(bytes, block.info)
        guard valid, let found = header(values),
              let text = found.kind == .file ? "" : content(bytes, block.body) else { return nil }
        return ArtifactFenceBlock(slug: found.slug, kind: found.kind, title: found.title, note: found.note, content: text,
                                  path: found.path, raw: string(bytes, block.range), detected: false)
    }

    /// 닫히면 결과물이 될 펜스. 여는 줄이 아직 오는 중이면 읽힌 데까지로 정한다.
    private static func pending(
        _ block: CodeBlock, _ bytes: Bytes, used: Set<String>
    ) -> (title: String, kind: ArtifactKind, start: Int)? {
        let (values, valid) = attributes(bytes, block.info)
        guard block.headerEnded else {
            let kind = values["type"].flatMap(ArtifactKind.init(rawValue:)) ?? .document
            return (trimmed(values["title"] ?? ""), kind, block.range.lowerBound)
        }
        guard valid, let found = header(values), !used.contains(found.slug) else { return nil }
        return (found.title, found.kind, block.range.lowerBound)
    }

    private static func header(_ values: [String: String]) -> Header? {
        let slug = values["id"] ?? "", title = trimmed(values["title"] ?? ""), note = values["note"] ?? ""
        guard (1...64).contains(slug.utf8.count), slug.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
              let kind = ArtifactKind(rawValue: values["type"] ?? ""), kind != .unknown,
              (1...ArtifactLimits.title).contains(ArtifactLimits.count(title)), ArtifactLimits.count(note) <= noteLimit
        else { return nil }
        var path: String?
        if kind == .file {
            guard let value = values["path"], !trimmed(value).isEmpty else { return nil }
            path = value
        }
        return Header(slug: slug, kind: kind, title: title, note: note, path: path)
    }

    /// `hejo-artifact` 뒤의 `이름="값"`들. 모양이 어긋나거나 같은 이름이 두 번이면 거기까지 읽고 `valid`가 거짓이다.
    private static func attributes(_ bytes: Bytes, _ info: Range<Int>) -> (values: [String: String], valid: Bool) {
        var values: [String: String] = [:]
        var end = info.upperBound
        while end > info.lowerBound, isBlank(bytes[end - 1]) { end -= 1 }
        var position = info.lowerBound + mark.count
        while position < end {
            var name = position
            while name < end, isBlank(bytes[name]) { name += 1 }
            var equal = name
            while equal < end, isNameByte(bytes[equal]) { equal += 1 }
            guard name > position, equal > name, equal + 1 < end, bytes[equal] == 61, bytes[equal + 1] == 34,
                  let quote = first(34, in: bytes, (equal + 2)..<end) else { return (values, false) }
            let key = string(bytes, name..<equal)
            guard values[key] == nil else { return (values, false) }
            values[key] = string(bytes, (equal + 2)..<quote)
            position = quote + 1
        }
        return (values, true)
    }

    // MARK: 표시 없는 결과물

    private static func unmarked(_ block: CodeBlock, _ bytes: Bytes, used: Set<String>) -> ArtifactFenceBlock? {
        let info = string(bytes, block.info).unicodeScalars.drop(while: ArtifactFence.isSpace)
        let kind: ArtifactKind, heads: [String], fallback: String
        switch String(info.prefix { !ArtifactFence.isSpace($0) }).lowercased() {
        case "html": (kind, heads, fallback) = (.web, ["<!doctype html", "<html"], "웹페이지")
        case "svg": (kind, heads, fallback) = (.image, ["<svg"], "그림")
        default: return nil
        }
        guard let text = content(bytes, block.body) else { return nil }
        let start = String(text.unicodeScalars.drop(while: ArtifactFence.isSpace).prefix(20)).lowercased().unicodeScalars
        guard heads.contains(where: { start.starts(with: $0.unicodeScalars) }) else { return nil }
        let named = self.title(in: text)
        let title = named.isEmpty ? fallback : named
        // 제목이 없는 것끼리는 서로 다른 결과물일 수 있어 내용으로 가른다.
        let digest = SHA256.hash(data: Data((named.isEmpty ? text : named).utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let base = "\(kind.rawValue)-\(digest)"
        var slug = base, number = 2
        while used.contains(slug) {
            slug = "\(base)-\(number)"
            number += 1
        }
        return ArtifactFenceBlock(slug: slug, kind: kind, title: title, note: "", content: text, path: nil,
                                  raw: string(bytes, block.range), detected: true)
    }

    /// 첫 `<title>`의 글. 공백을 하나로 줄이고 제목 한도까지만.
    private static func title(in content: String) -> String {
        var content = content
        return content.withUTF8 { bytes in
            guard let opened = tag("<title", in: bytes, from: 0, attributes: true),
                  let closed = tag("</title", in: bytes, from: opened.upperBound, attributes: false) else { return "" }
            let words = string(bytes, opened.upperBound..<closed.lowerBound).unicodeScalars
                .split(whereSeparator: ArtifactFence.isSpace).map { String($0) }
            return String(words.joined(separator: " ").unicodeScalars.prefix(ArtifactLimits.title))
        }
    }

    /// `<title …>`(속성 있음)이나 `</title  >`(공백만)의 첫 자리. 대소문자는 가리지 않는다.
    private static func tag(_ name: String, in bytes: Bytes, from start: Int, attributes: Bool) -> Range<Int>? {
        let name = Array(name.utf8)
        var from = start
        while let open = first(60, in: bytes, from..<bytes.count) {
            from = open + 1
            var end = open + name.count
            guard end < bytes.count, zip(bytes[open..<end], name).allSatisfy({ lowercase($0) == $1 }) else { continue }
            if attributes, isTagSpace(bytes[end]) {
                while end < bytes.count, bytes[end] != 60, bytes[end] != 62 { end += 1 }
            } else {
                while end < bytes.count, !attributes, isTagSpace(bytes[end]) { end += 1 }
            }
            if end < bytes.count, bytes[end] == 62 { return open..<(end + 1) }
        }
        return nil
    }

    // MARK: 바이트

    /// 블록 안쪽 글. CRLF는 LF로 읽고 끝 줄바꿈은 뺀다. 비었거나 한도를 넘으면 `nil`.
    private static func content(_ bytes: Bytes, _ body: Range<Int>) -> String? {
        var end = body.upperBound
        if end > body.lowerBound, bytes[end - 1] == 10 { end -= 1 }
        if end > body.lowerBound, bytes[end - 1] == 13 { end -= 1 }
        var buffer: [UInt8] = []
        var from = body.lowerBound
        while let mark = first(13, in: bytes, from..<end) {
            let isBreak = mark + 1 < end && bytes[mark + 1] == 10
            buffer.append(contentsOf: bytes[from..<(isBreak ? mark : mark + 1)])
            from = mark + 1
        }
        let text: String
        if from == body.lowerBound {
            text = string(bytes, from..<end)
        } else {
            buffer.append(contentsOf: bytes[from..<end])
            text = String(decoding: buffer, as: UTF8.self)
        }
        // 바이트 수가 한도 안이면 글자 수도 한도 안이다.
        guard text.utf8.count <= ArtifactLimits.content || ArtifactLimits.count(text) <= ArtifactLimits.content,
              text.unicodeScalars.contains(where: { !ArtifactFence.isSpace($0) }) else { return nil }
        return text
    }

    private static func first(_ byte: UInt8, in bytes: Bytes, _ range: Range<Int>) -> Int? {
        guard !range.isEmpty, let base = bytes.baseAddress,
              let hit = memchr(base + range.lowerBound, Int32(byte), range.count) else { return nil }
        return UnsafeRawPointer(hit) - UnsafeRawPointer(base)
    }

    private static func string(_ bytes: Bytes, _ range: Range<Int>) -> String {
        String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
    }

    private static func trimmed(_ text: String) -> String {
        var scalars = text.unicodeScalars.drop(while: ArtifactFence.isSpace)
        while let last = scalars.last, ArtifactFence.isSpace(last) { scalars.removeLast() }
        return String(scalars)
    }

    private static func isBlank(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }
    private static func isTagSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
    private static func lowercase(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
    private static func isNameByte(_ byte: UInt8) -> Bool {
        (97...122).contains(lowercase(byte)) || (48...57).contains(byte) || byte == 45 || byte == 95
    }
}

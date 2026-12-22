import Foundation

/// 마크다운 원문을 문단 조각과 그 사이 글(빈 줄)로 나눈 것. 다시 이으면 원문과 한 글자도 다르지 않다.
/// 빈 줄에서 나누되 코드 펜스와 목록은 안에 빈 줄이 있어도 끊지 않는다(표에는 빈 줄이 없다).
struct ArtifactSegments {
    struct Block: Identifiable {
        /// 다시 나눠도 바뀌지 않은 문단은 같은 값을 갖는다.
        var id: Int
        /// 마지막 줄의 줄바꿈은 뺀 글.
        var text: String
        /// 다음 문단(또는 글 끝)까지의 줄바꿈과 빈 줄.
        var gap: String
    }

    /// 첫 문단 앞의 빈 줄. 문단이 없으면 글 전체다.
    private(set) var lead = ""
    private(set) var blocks: [Block] = []
    /// 새로 넣는 줄바꿈. 원문의 첫 줄바꿈을 따른다.
    private(set) var newline = "\n"
    private var nextID = 0

    init() {}

    init(_ source: String) {
        let bytes = Array(source.utf8)
        var pieces: [Range<Int>] = []
        var start: Int?
        var end = 0
        var afterBlank = false
        var fence: MarkdownLine.Fence?
        var list: UInt8?
        var foundNewline = false

        var at = 0
        while at < bytes.count {
            var stop = at
            while stop < bytes.count, bytes[stop] != 0x0A, bytes[stop] != 0x0D { stop += 1 }
            var next = stop
            if next < bytes.count {
                let isPair = bytes[next] == 0x0D && next + 1 < bytes.count && bytes[next + 1] == 0x0A
                next += isPair ? 2 : 1
                if !foundNewline {
                    foundNewline = true
                    if isPair { newline = "\r\n" }
                }
            }
            defer { at = next }

            let line = MarkdownLine(bytes[at..<stop])
            if line.isBlank {
                afterBlank = true
                continue
            }
            if let open = fence {
                if line.closes(open, anyIndent: list != nil) { fence = nil }
            } else {
                if start == nil || (afterBlank && !line.continues(list: list)) {
                    if let start { pieces.append(start..<end) }
                    start = at
                    list = nil
                }
                if let marker = line.marker, list == nil || line.indent < 2 { list = marker }
                fence = line.fence(anyIndent: list != nil)
            }
            end = stop
            afterBlank = false
        }
        if let start { pieces.append(start..<end) }

        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        lead = text(0..<(pieces.first?.lowerBound ?? bytes.count))
        for (index, piece) in pieces.enumerated() {
            let next = index + 1 < pieces.count ? pieces[index + 1].lowerBound : bytes.count
            blocks.append(Block(id: index, text: text(piece), gap: text(piece.upperBound..<next)))
        }
        nextID = blocks.count
    }

    var text: String { blocks.reduce(into: lead) { $0 += $1.text; $0 += $1.gap } }

    // MARK: 고치기

    /// 한 문단의 앞 글과 뒤 글. 글자를 칠 때마다 문서 전체를 잇지 않으려고 미리 만들어 둔다.
    func surroundings(of index: Int) -> (head: String, tail: String) {
        let head = blocks[..<index].reduce(into: lead) { $0 += $1.text; $0 += $1.gap }
        let tail = blocks[(index + 1)...].reduce(into: blocks[index].gap) { $0 += $1.text; $0 += $1.gap }
        return (head, tail)
    }

    /// 한 문단을 뺀 글. 앞뒤 빈 줄 가운데 한쪽만 남겨 빈 줄이 쌓이지 않는다.
    func text(removing index: Int) -> String {
        var copy = self
        let removed = copy.blocks.remove(at: index)
        if index > 0, index == copy.blocks.count { copy.blocks[index - 1].gap = removed.gap }
        return copy.text
    }

    /// 글 끝에 빈 문단을 붙인다. 원래 있던 끝 줄바꿈은 새 문단 뒤에 그대로 둔다.
    mutating func appendEmpty() {
        let tail = blocks.last?.gap ?? ""
        if !blocks.isEmpty { blocks[blocks.count - 1].gap = newline + newline }
        blocks.append(Block(id: nextID, text: "", gap: tail))
        nextID += 1
    }

    mutating func setText(_ text: String, at index: Int) { blocks[index].text = text }

    /// 다시 나눈 뒤 앞뒤의 같은 문단에 예전 id를 돌려준다(화면이 바뀐 문단만 다시 그린다).
    func keepingIDs(of old: ArtifactSegments) -> ArtifactSegments {
        var copy = self
        copy.nextID = old.nextID
        let count = blocks.count, oldCount = old.blocks.count, shared = min(count, oldCount)
        var front = 0
        while front < shared, blocks[front].text == old.blocks[front].text { front += 1 }
        var back = 0
        while back < shared - front, blocks[count - 1 - back].text == old.blocks[oldCount - 1 - back].text { back += 1 }
        for index in copy.blocks.indices {
            if index < shared - back {
                copy.blocks[index].id = old.blocks[index].id
            } else if index >= count - back {
                copy.blocks[index].id = old.blocks[oldCount - count + index].id
            } else {
                copy.blocks[index].id = copy.nextID
                copy.nextID += 1
            }
        }
        return copy
    }

    // MARK: 자리(원문의 UTF-8 바이트 수로 센다)

    func start(of index: Int) -> Int {
        blocks[..<index].reduce(lead.utf8.count) { $0 + $1.text.utf8.count + $1.gap.utf8.count }
    }

    /// 원문의 자리가 들어 있는 문단과 그 안의 커서 자리. 문단 사이면 가까운 쪽이다.
    func locate(_ place: Int) -> (index: Int, caret: Int)? {
        var start = lead.utf8.count
        for (index, block) in blocks.enumerated() {
            let end = start + block.text.utf8.count, next = end + block.gap.utf8.count
            if place <= end || index == blocks.count - 1 || place - end < next - place {
                return (index, Self.caret(in: block.text, byte: place - start))
            }
            start = next
        }
        return nil
    }

    // MARK: 입력칸의 글(줄바꿈이 모두 `\n`)과 원문 사이

    static func shown(_ raw: String) -> String {
        guard raw.utf8.contains(0x0D) else { return raw }
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text.makeContiguousUTF8()
        return text
    }

    /// 앞뒤의 빈 줄을 뺀 글과, 앞에서 뺀 길이(UTF-16).
    static func trimmed(_ text: String) -> (text: String, dropped: Int) {
        func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" || scalar == "\n" }
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isBlank($0) }), let last = scalars.lastIndex(where: { !isBlank($0) }) else {
            return ("", 0)
        }
        let start = scalars[..<first].lastIndex(of: "\n").map { scalars.index(after: $0) } ?? scalars.startIndex
        let end = scalars[last...].firstIndex(of: "\n") ?? scalars.endIndex
        return (String(text[start..<end]), text.utf16.distance(from: text.startIndex, to: start))
    }

    static func caret(in raw: String, byte: Int) -> Int {
        var bytes = 0, caret = 0
        var previous: Unicode.Scalar?
        for scalar in raw.unicodeScalars {
            if bytes >= byte { break }
            bytes += UTF8.width(scalar)
            if !(scalar == "\n" && previous == "\r") { caret += UTF16.width(scalar) }
            previous = scalar
        }
        return caret
    }

    static func byte(in raw: String, caret: Int) -> Int {
        var bytes = 0, seen = 0
        var previous: Unicode.Scalar?
        for scalar in raw.unicodeScalars {
            let isPair = scalar == "\n" && previous == "\r"
            if seen >= caret, !isPair { break }
            bytes += UTF8.width(scalar)
            if !isPair { seen += UTF16.width(scalar) }
            previous = scalar
        }
        return bytes
    }

    /// 서식 글에서 누른 자리에 맞는 원문의 커서 자리. 서식 글에는 `**` 같은 기호가 없으므로 같은 글자를 차례로 찾아간다.
    static func caret(in source: String, rendered: String, at index: Int) -> Int {
        func plain(_ unit: UInt16) -> UInt16 { unit == 0x0A ? 0x20 : unit }
        let units = source.utf16.map(plain)
        var at = 0
        for unit in rendered.utf16.prefix(index) {
            if let hit = units[at..<min(at + 80, units.count)].firstIndex(of: plain(unit)) { at = hit + 1 }
        }
        return at
    }
}

/// 문단을 나누는 데 필요한 만큼만 읽은 마크다운 한 줄.
private struct MarkdownLine {
    struct Fence {
        var mark: UInt8
        var count: Int
    }

    private let bytes: ArraySlice<UInt8>
    /// 들여쓰기를 뺀 첫 글자의 자리.
    private let first: Int
    let indent: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        var at = bytes.startIndex, width = 0
        while at < bytes.endIndex, bytes[at] == 0x20 || bytes[at] == 0x09 {
            width += bytes[at] == 0x09 ? 4 : 1
            at += 1
        }
        first = at
        indent = width
    }

    var isBlank: Bool { first == bytes.endIndex }

    /// 목록 표시의 종류(`-`·`*`·`+`, 번호면 `.`·`)`). 종류가 다르면 다른 목록이다.
    var marker: UInt8? { markerEnd.map { bytes[$0 - 1] } }

    private var markerEnd: Int? {
        var at = first
        while at < bytes.endIndex, at - first < 9, (0x30...0x39).contains(bytes[at]) { at += 1 }
        guard at < bytes.endIndex else { return nil }
        let marks: [UInt8] = at > first ? [0x2E, 0x29] : [0x2D, 0x2A, 0x2B]
        guard marks.contains(bytes[at]), at + 1 < bytes.endIndex, bytes[at + 1] == 0x20 || bytes[at + 1] == 0x09 else { return nil }
        return at + 1
    }

    /// 빈 줄 뒤에서도 앞의 목록에 이어지는가.
    func continues(list: UInt8?) -> Bool {
        guard let list else { return false }
        return indent >= 2 || marker == list
    }

    /// 이 줄이 여는 코드 펜스. 목록 안(`anyIndent`)에서는 들여쓰기를 따지지 않고 `- ` 뒤도 본다.
    func fence(anyIndent: Bool) -> Fence? {
        guard anyIndent || indent < 4 else { return nil }
        var at = markerEnd ?? first
        while at < bytes.endIndex, bytes[at] == 0x20 || bytes[at] == 0x09 { at += 1 }
        guard let run = run(from: at) else { return nil }
        // 백틱 펜스의 여는 줄에는 백틱이 더 나오지 않는다(한 줄 코드와 구별).
        if run.mark == 0x60, bytes[(at + run.count)...].contains(0x60) { return nil }
        return run
    }

    func closes(_ fence: Fence, anyIndent: Bool) -> Bool {
        guard anyIndent || indent < 4, let run = run(from: first), run.mark == fence.mark, run.count >= fence.count else { return false }
        return bytes[(first + run.count)...].allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    private func run(from start: Int) -> Fence? {
        guard start < bytes.endIndex, bytes[start] == 0x60 || bytes[start] == 0x7E else { return nil }
        let count = bytes[start...].prefix { $0 == bytes[start] }.count
        return count >= 3 ? Fence(mark: bytes[start], count: count) : nil
    }
}

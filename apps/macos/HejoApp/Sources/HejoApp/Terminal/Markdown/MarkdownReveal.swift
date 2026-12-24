// 파싱한 블록을 보이는 글자 수만큼 자르고 끝부분에 투명도를 싣는다. 그리기를 모르는 순수 함수다.
import Foundation

/// 세는 법: 글자(`Character`) 하나 = 1, 칩 = label 글자 수, 구분선·안내 상자 제목 = 1, 빈 줄·빈 항목·빈 코드·빈 표 줄 = 1.
/// 칩과 표 줄은 쪼개지 않고 첫 글자 차례에 통째로 나타난다(나머지 글자 수는 그대로 쓴다).
enum MarkdownReveal {
    static func count(_ blocks: [MarkdownBlock]) -> Int {
        blocks.reduce(0) { $0 + units($1) }
    }

    /// `frame`은 이 블록들만의 번호다. 아직 안 보이는 블록은 결과에 없고, 다 선명한 블록은 원본 그대로다.
    static func visible(_ blocks: [MarkdownBlock], frame: RevealFrame) -> [RevealedBlock] {
        if frame.solid == .max { return blocks.map { RevealedBlock(block: $0) } }
        var result: [RevealedBlock] = []
        var start = 0
        for block in blocks {
            guard start < frame.shown else { break }
            let end = start + units(block)
            if end <= frame.solid {
                result.append(RevealedBlock(block: block))
            } else {
                var cutter = Cutter(frame: frame, at: start)
                result.append(cutter.cut(block))
            }
            start = end
        }
        return result
    }

    // MARK: 세기

    private static func units(_ block: MarkdownBlock) -> Int {
        switch block {
        case .heading(_, let content), .paragraph(let content): return units(content)
        case .list(let items): return max(1, items.reduce(0) { $0 + units($1.content) })
        case .quote(let meta, let lines): return max(1, (meta.map { units($0) } ?? 0) + units(lines: lines))
        case .callout(_, let lines): return 1 + units(lines: lines)
        case .code(_, let text, _), .plain(let text): return max(1, text.count)
        case .table(let table): return units(row: table.header) + table.rows.reduce(0) { $0 + units(row: $1) }
        case .rule: return 1
        }
    }

    private static func units(_ run: MarkdownInline) -> Int { run.chip?.label.count ?? run.text.count }
    private static func units(_ runs: [MarkdownInline]) -> Int { max(1, runs.reduce(0) { $0 + units($1) }) }
    private static func units(lines: [[MarkdownInline]]) -> Int { lines.reduce(0) { $0 + units($1) } }
    private static func units(row: [[MarkdownInline]]) -> Int {
        max(1, row.reduce(0) { $0 + $1.reduce(0) { $0 + units($1) } })
    }

    // MARK: 자르기

    /// 덜 선명한 블록 하나를 앞에서부터 자른다. `at`은 다음에 볼 글자의 번호다.
    private struct Cutter {
        let frame: RevealFrame
        var at: Int

        private var isVisible: Bool { at < frame.shown }

        mutating func cut(_ block: MarkdownBlock) -> RevealedBlock {
            let first = frame.alpha(at: at)
            switch block {
            case .heading(let level, let content):
                return RevealedBlock(block: .heading(level: level, content: cut(content)))
            case .paragraph(let content):
                return RevealedBlock(block: .paragraph(cut(content)))
            case .list(let items):
                var shown: [MarkdownListItem] = []
                for var item in items {
                    guard isVisible else { break }
                    item.content = cut(item.content)
                    shown.append(item)
                }
                return RevealedBlock(block: .list(shown))
            case .quote(let meta, let lines):
                let meta = meta.map { cut($0) }
                return RevealedBlock(block: .quote(meta: meta, lines: cut(lines: lines)), alpha: first)
            case .callout(let kind, let lines):
                at += 1
                return RevealedBlock(block: .callout(kind, lines: cut(lines: lines)), alpha: first)
            case .code(let language, let text, let closed):
                let (text, tail) = cut(text)
                return RevealedBlock(block: .code(language: language, text: text, closed: closed), alpha: first, tail: tail)
            case .plain(let text):
                let (text, tail) = cut(text)
                return RevealedBlock(block: .plain(text), tail: tail)
            case .table(var table):
                table.header = fade(row: table.header)
                var rows: [[[MarkdownInline]]] = []
                for row in table.rows {
                    guard isVisible else { break }
                    rows.append(fade(row: row))
                }
                table.rows = rows
                return RevealedBlock(block: .table(table), alpha: first)
            case .rule:
                return RevealedBlock(block: .rule, alpha: first)
            }
        }

        private mutating func cut(lines: [[MarkdownInline]]) -> [[MarkdownInline]] {
            var shown: [[MarkdownInline]] = []
            for line in lines {
                guard isVisible else { break }
                shown.append(cut(line))
            }
            return shown
        }

        /// 한 줄. 빈 줄도 한 글자 차례를 쓴다.
        private mutating func cut(_ runs: [MarkdownInline]) -> [MarkdownInline] {
            let start = at
            var shown: [MarkdownInline] = []
            for run in runs {
                guard isVisible else { break }
                let end = at + units(run)
                if end <= frame.solid {
                    shown.append(run)
                } else if run.chip != nil {
                    var chip = run
                    chip.alpha = frame.alpha(at: at)
                    shown.append(chip)
                } else {
                    split(run, end: min(end, frame.shown), into: &shown)
                }
                at = end
            }
            at = max(at, start + 1)
            return shown
        }

        /// `at..<end`의 글자를 투명도가 같은 것끼리 묶어 나눈다.
        private func split(_ run: MarkdownInline, end: Int, into shown: inout [MarkdownInline]) {
            var rest = Substring(run.text)
            var from = at
            while from < end {
                let alpha = frame.alpha(at: from)
                var to = max(from + 1, min(frame.solid, end))
                while to < end, frame.alpha(at: to) == alpha { to += 1 }
                var piece = run
                let cut = rest.index(rest.startIndex, offsetBy: to - from)
                piece.text = String(rest[..<cut])
                piece.alpha = alpha
                shown.append(piece)
                rest = rest[cut...]
                from = to
            }
        }

        /// 서식 조각이 없는 글: 보이는 글과 그 끝 글자들의 투명도.
        private func cut(_ text: String) -> (text: String, tail: [Double]) {
            let shown = text.prefix(frame.shown - at)
            let end = at + shown.count
            return (String(shown), (min(max(at, frame.solid), end)..<end).map { frame.alpha(at: $0) })
        }

        /// 표 한 줄은 첫 글자의 투명도로 통째로 나타난다.
        private mutating func fade(row: [[MarkdownInline]]) -> [[MarkdownInline]] {
            let alpha = frame.alpha(at: at)
            at += units(row: row)
            if alpha == 1 { return row }
            return row.map { $0.map { run in
                var run = run
                run.alpha = alpha
                return run
            } }
        }
    }
}

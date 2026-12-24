// 블록을 보이는 글자 수로 자르고 투명도를 싣는 규칙: 모든 블록 종류를 0자부터 끝까지, 세는 법, 합치기, 나눈 장면과의 일치.
import Foundation
import Testing

@testable import HejoApp

@Suite struct MarkdownRevealTests {
    /// 글자마다 한 칸씩 드러나는 원문(칩과 표 없음).
    private static let steady: [(name: String, source: String, streaming: Bool)] = [
        ("제목 1", "# 큰 제목 **굵게**", false),
        ("제목 2", "## 중간 제목 🙂", false),
        ("제목 3", "### 작은 `제목`", false),
        ("문단", "안녕 **굵게** *기울임* ~~취소~~ <u>밑줄</u> `코드`\n둘째 줄", false),
        ("링크와 색", "앞 [이름](https://example.com/a) <span color=\"빨강\">빨강</span><span color=\"파랑\">파랑</span> https://example.com/b", false),
        ("이모지", "👨‍👩‍👧‍👦 가족 🇰🇷 é 끝👍🏽", false),
        ("목록", "- 하나\n  - 둘 **굵게**\n    - 셋\n      - 넷\n1. 순서\n2. 다음\n[x] 끝냄\n[ ] 남음", false),
        ("여러 줄 항목", "- 첫 줄\n  이어지는 줄\n  또 한 줄\n- 다음", false),
        ("인용", "> 첫 줄\n>\n> 셋째 **줄**", false),
        ("인용 머리 줄", "> 우리 (12/11 08:17): 안녕하세요\n>\n> 다음 줄", false),
        ("머리 줄뿐인 인용", "> 민지 · 어제:", false),
        ("빈 인용", ">", false),
        ("주의", "> [!주의] 24시간이 지나면 **안 돼요**\n>\n> 둘째 줄", false),
        ("참고", "> [!참고]\n> 다음 줄부터", false),
        ("완료", "> [!완료]", false),
        ("닫힌 코드", "```swift\nlet a = 1\n\nlet 나 = \"🙂\"\n```", false),
        ("닫히지 않은 코드", "```\n쓰는 중\n다음", true),
        ("빈 코드", "```\n```", false),
        ("구분선", "---", false),
        ("여러 블록", "# 제목\n\n문단\n\n---\n\n- 항목\n\n```\n코드\n```\n\n> 인용\n\n끝", false),
    ]
    /// 통째로 나타나는 것(칩, 표 줄)이 든 원문.
    private static let whole: [(name: String, source: String, streaming: Bool)] = [
        ("칩", "@흑우 님 HJ001 편과 **@민지** 확인", false),
        ("칩으로 시작하는 목록", "- @흑우\n- HJ0012 도착", false),
        ("표", "| 고객 | 상태 | 수 |\n| :-- | :-: | --: |\n| `taimi` | <span color=\"초록\">답함</span> | 1 |\n| | | |\n| @민지 | HJ001 | |\n\n끝", false),
        ("빈 머리줄 표", "| |\n| --- |\n| 값 |", false),
        ("섞인 글", "## 확인 @흑우\n\n> 민지 · 어제: HJ001 **도착**\n\n> [!주의] @민지 확인\n\n| 편 |\n| --- |\n| HJ001 |\n\n1. [링크](https://example.com/a) @흑우", false),
    ]

    private static func parse(_ sample: (name: String, source: String, streaming: Bool)) -> [MarkdownBlock] {
        MarkdownParser.parse(sample.source, streaming: sample.streaming)
    }

    /// 자른 결과를 비교할 수 있게 푼 조각. 투명도는 뺀다.
    private enum Token: Equatable {
        case mark(String)
        case glyph(MarkdownInline)
    }

    private static func tokens(_ blocks: [MarkdownBlock]) -> [Token] {
        var out: [Token] = []
        func text(_ text: String) { out += text.map { .glyph(MarkdownInline(text: String($0))) } }
        func line(_ mark: String, _ runs: [MarkdownInline]) {
            out.append(.mark(mark))
            for var run in runs {
                run.alpha = 1
                if run.chip != nil { out.append(.glyph(run)); continue }
                for character in run.text {
                    run.text = String(character)
                    out.append(.glyph(run))
                }
            }
        }
        for block in blocks {
            switch block {
            case .heading(let level, let content): line("제목 \(level)", content)
            case .paragraph(let content): line("문단", content)
            case .list(let items):
                out.append(.mark("목록"))
                for item in items { line("항목 \(item.marker) \(item.depth)", item.content) }
            case .quote(let meta, let lines):
                out.append(.mark("인용"))
                if let meta { line("머리", meta) }
                for content in lines { line("줄", content) }
            case .callout(let kind, let lines):
                out.append(.mark("상자 \(kind)"))
                for content in lines { line("줄", content) }
            case .code(let language, let code, let closed): out.append(.mark("코드 \(language ?? "-") \(closed)")); text(code)
            case .table(let table):
                out.append(.mark("표 \(table.alignments)"))
                for (index, row) in ([table.header] + table.rows).enumerated() {
                    out.append(.mark("표 줄 \(index)"))
                    for cell in row { line("칸", cell) }
                }
            case .rule: out.append(.mark("선"))
            case .plain(let plain): out.append(.mark("일반")); text(plain)
            }
        }
        return out
    }

    /// 끝 `fading`자가 옅은 장면. 새 글자일수록 옅고 이웃한 세 글자씩 값이 같다.
    private static func frame(shown: Int, fading: Int = 7) -> RevealFrame {
        let solid = max(0, shown - fading)
        return RevealFrame(shown: shown, solid: solid, alphas: (solid..<shown).map { Double((shown - $0 + 2) / 3) / 4 })
    }

    /// 블록 안의 글줄들(코드와 일반 글 제외).
    private static func lines(_ block: MarkdownBlock) -> [[MarkdownInline]] {
        switch block {
        case .heading(_, let content), .paragraph(let content): return [content]
        case .list(let items): return items.map(\.content)
        case .quote(let meta, let lines): return (meta.map { [$0] } ?? []) + lines
        case .callout(_, let lines): return lines
        case .table(let table): return table.header + table.rows.flatMap { $0 }
        case .code, .plain, .rule: return []
        }
    }

    // MARK: 0자부터 끝까지

    @Test func everyBlockKindGrowsFromNothingToTheOriginal() {
        var documents = (Self.steady + Self.whole).map { ($0.name, Self.parse($0)) }
        documents.append(("일반 글", [.plain("서식 **없는** 글\n둘째 🙂")]))
        documents.append(("빈 일반 글", [.plain("")]))
        for (name, blocks) in documents {
            let total = MarkdownReveal.count(blocks)
            let original = Self.tokens(blocks)
            #expect(total > 0, "\(name)")
            #expect(MarkdownReveal.visible(blocks, frame: Self.frame(shown: 0)).isEmpty, "\(name)")
            var seen = 0
            for shown in 0...total {
                let now = Self.tokens(MarkdownReveal.visible(blocks, frame: Self.frame(shown: shown)).map(\.block))
                #expect(now.count >= seen, "\(name) \(shown)자에서 줄었다")
                #expect(Array(original.prefix(now.count)) == now, "\(name) \(shown)자에서 앞의 글이 바뀌었다")
                if shown > 0 { #expect(!now.isEmpty, "\(name) \(shown)자") }
                seen = now.count
            }
            #expect(seen == original.count, "\(name)")
            let sharp = blocks.map { RevealedBlock(block: $0) }
            #expect(sharp.allSatisfy { $0.isSharp })
            let faint = RevealFrame(shown: total, solid: 0, alphas: Array(repeating: 0.5, count: total))
            #expect(MarkdownReveal.visible(blocks, frame: faint).allSatisfy { !$0.isSharp || $0.block == .plain("") }, "\(name): 옅은 블록")
            #expect(MarkdownReveal.visible(blocks, frame: RevealFrame(shown: total, solid: total, alphas: [])) == sharp, "\(name)")
            #expect(MarkdownReveal.visible(blocks, frame: .all) == sharp, "\(name)")
        }
    }

    @Test func sampleSourcesCoverEveryBlockKind() {
        let kinds = Set((Self.steady + Self.whole).flatMap(Self.parse).map { block -> String in
            switch block {
            case .heading(let level, _): return "제목 \(level)"
            case .paragraph: return "문단"
            case .list: return "목록"
            case .quote(let meta, _): return meta == nil ? "인용" : "머리 줄 인용"
            case .callout(let kind, _): return kind.rawValue
            case .code(_, _, let closed): return closed ? "코드" : "열린 코드"
            case .table: return "표"
            case .rule: return "선"
            case .plain: return "일반"
            }
        })
        #expect(kinds == ["제목 1", "제목 2", "제목 3", "문단", "목록", "인용", "머리 줄 인용", "주의", "참고", "완료", "코드", "열린 코드", "표", "선"])
    }

    /// 칩과 표가 없으면 보이는 글자 수가 장면이 정한 수와 정확히 같다. 칩·표 줄은 앞당겨 통째로 보이므로 그 이상이다.
    @Test func shownCountMatchesTheFrame() {
        for sample in Self.steady {
            let blocks = Self.parse(sample)
            for shown in 0...MarkdownReveal.count(blocks) {
                #expect(MarkdownReveal.count(MarkdownReveal.visible(blocks, frame: Self.frame(shown: shown)).map(\.block)) == shown, "\(sample.name) \(shown)자")
            }
        }
        for sample in Self.whole {
            let blocks = Self.parse(sample)
            for shown in 0...MarkdownReveal.count(blocks) {
                #expect(MarkdownReveal.count(MarkdownReveal.visible(blocks, frame: Self.frame(shown: shown)).map(\.block)) >= shown, "\(sample.name) \(shown)자")
            }
        }
    }

    // MARK: 세는 법

    @Test func countsVisibleCharacters() {
        func count(_ source: String) -> Int { MarkdownReveal.count(MarkdownParser.parse(source)) }
        #expect(MarkdownReveal.count([]) == 0)
        #expect(count("**굵게** 끝") == 4)
        #expect(count("👨‍👩‍👧‍👦\n🇰🇷") == 3)
        #expect(count("@흑우 HJ001") == 9)
        #expect(count("---") == 1)
        #expect(count("> [!완료]") == 1)
        #expect(count("> [!주의] 둘\n>\n> 셋") == 1 + 1 + 1 + 1)
        #expect(count("> 가\n>\n> 나") == 3)
        #expect(count("```\n```") == 1)
        #expect(count("```\n가\n나\n```") == 3)
        #expect(count("| 가나 | 다 |\n| --- | --- |\n| | |\n| 라 | |") == 3 + 1 + 1)
        #expect(MarkdownReveal.count([.plain("")]) == 1)
        #expect(MarkdownReveal.count([.plain("가\n나")]) == 3)
        #expect(MarkdownReveal.count([.list([MarkdownListItem(marker: .bullet, depth: 0, content: [])])]) == 1)
    }

    // MARK: 투명도

    /// 글자마다 정해진 투명도가 실린다(안내 상자 제목과 구분선은 틀의 투명도, 코드는 `tail`).
    @Test func everyCharacterCarriesItsAlpha() {
        for sample in Self.steady {
            let blocks = Self.parse(sample)
            for shown in 0...MarkdownReveal.count(blocks) {
                let frame = Self.frame(shown: shown)
                var at = 0
                for revealed in MarkdownReveal.visible(blocks, frame: frame) {
                    let first = frame.alpha(at: at)
                    switch revealed.block {
                    case .code(_, let text, _):
                        #expect(revealed.alpha == first)
                        let alphas = Array(repeating: 1, count: text.count - revealed.tail.count) + revealed.tail
                        #expect(alphas == text.indices.enumerated().map { frame.alpha(at: at + $0.offset) }, "\(sample.name) \(shown)자")
                        at += max(1, text.count)
                        continue
                    case .rule, .callout:
                        #expect(revealed.alpha == first)
                        at += 1
                    case .quote(_, let lines):
                        #expect(revealed.alpha == first)
                        if lines.isEmpty, Self.lines(revealed.block).isEmpty { at += 1 }
                    default:
                        #expect(revealed.alpha == 1)
                    }
                    #expect(revealed.tail.isEmpty)
                    for line in Self.lines(revealed.block) {
                        let start = at
                        for run in line { for _ in run.text { #expect(run.alpha == frame.alpha(at: at), "\(sample.name) \(shown)자"); at += 1 } }
                        at = max(at, start + 1)
                    }
                }
                #expect(at == shown, "\(sample.name)")
            }
        }
    }

    @Test func neighboursWithTheSameAlphaShareOnePiece() {
        let blocks = MarkdownParser.parse("가나다**라마**바사")
        let frame = RevealFrame(shown: 6, solid: 1, alphas: [1, 0.5, 0.5, 0.5, 0.25])
        // 선명한 앞부분은 투명도 1인 이웃과 합치고, 투명도가 같아도 서식이 다르면 합치지 않는다.
        #expect(MarkdownReveal.visible(blocks, frame: frame) == [RevealedBlock(block: .paragraph([
            MarkdownInline(text: "가나"), MarkdownInline(text: "다", alpha: 0.5),
            MarkdownInline(text: "라마", bold: true, alpha: 0.5),
            MarkdownInline(text: "바", alpha: 0.25),
        ]))])
        for sample in Self.steady {
            let blocks = Self.parse(sample)
            for shown in 0...MarkdownReveal.count(blocks) {
                for line in MarkdownReveal.visible(blocks, frame: Self.frame(shown: shown)).flatMap({ Self.lines($0.block) }) {
                    for (var left, right) in zip(line, line.dropFirst()) {
                        left.text = right.text
                        #expect(left != right, "\(sample.name) \(shown)자: 합치지 않은 조각")
                    }
                }
            }
        }
    }

    @Test func chipAppearsWholeWithItsFirstCharacter() {
        let blocks = MarkdownParser.parse("가 @흑우 나")
        let chip = MarkdownInline(text: "@흑우", chip: .mention("흑우"), alpha: 0.5)
        func runs(_ frame: RevealFrame) -> [MarkdownInline] { MarkdownReveal.visible(blocks, frame: frame).flatMap { Self.lines($0.block) }.flatMap { $0 } }
        #expect(runs(RevealFrame(shown: 2, solid: 2, alphas: [])) == [MarkdownInline(text: "가 ")])
        #expect(runs(RevealFrame(shown: 3, solid: 2, alphas: [0.5])) == [MarkdownInline(text: "가 "), chip])
        #expect(runs(RevealFrame(shown: 5, solid: 2, alphas: [0.5, 0.25, 0.1])) == [MarkdownInline(text: "가 "), chip])
        #expect(runs(RevealFrame(shown: 6, solid: 2, alphas: [0.5, 0.4, 0.3, 0.2])) == [MarkdownInline(text: "가 "), chip, MarkdownInline(text: " ", alpha: 0.2)])
    }

    @Test func tableRowsAppearWholeAndKeepColumns() {
        let blocks = MarkdownParser.parse("| 가나 | 다 |\n| :-: | --: |\n| 라마 | |\n| 바 | 사 |")
        guard case .table(let table) = blocks[0] else { Issue.record("표가 아님"); return }
        func faded(_ row: [[MarkdownInline]], _ alpha: Double) -> [[MarkdownInline]] {
            row.map { $0.map { MarkdownInline(text: $0.text, alpha: alpha) } }
        }
        func shown(_ frame: RevealFrame) -> [RevealedBlock] { MarkdownReveal.visible(blocks, frame: frame) }
        let header = MarkdownTable(header: faded(table.header, 0.5), alignments: [.center, .trailing], rows: [])
        #expect(shown(RevealFrame(shown: 1, solid: 0, alphas: [0.5])) == [RevealedBlock(block: .table(header), alpha: 0.5)])
        #expect(shown(RevealFrame(shown: 3, solid: 0, alphas: [0.5, 0.25, 0.1])) == [RevealedBlock(block: .table(header), alpha: 0.5)])
        let next = MarkdownTable(header: table.header, alignments: table.alignments, rows: [table.rows[0], faded(table.rows[1], 0.25)])
        #expect(shown(RevealFrame(shown: 6, solid: 4, alphas: [0.5, 0.25])) == [RevealedBlock(block: .table(next))])
    }

    @Test func codeAndPlainPutTheirAlphasInTheTail() {
        let code = MarkdownParser.parse("가\n\n```swift\n나다라\n```")
        #expect(MarkdownReveal.visible(code, frame: RevealFrame(shown: 3, solid: 1, alphas: [0.5, 0.25]))
            == [RevealedBlock(block: code[0]), RevealedBlock(block: .code(language: "swift", text: "나다", closed: true), alpha: 0.5, tail: [0.5, 0.25])])
        #expect(MarkdownReveal.visible(code, frame: RevealFrame(shown: 4, solid: 3, alphas: [0.5]))
            == [RevealedBlock(block: code[0]), RevealedBlock(block: code[1], alpha: 1, tail: [0.5])])
        // 빈 코드도 한 글자 차례를 쓰지만 옅게 할 글자는 없다.
        let empty = MarkdownParser.parse("```\n```")
        #expect(MarkdownReveal.visible(empty, frame: RevealFrame(shown: 1, solid: 0, alphas: [0.5])) == [RevealedBlock(block: empty[0], alpha: 0.5)])
        #expect(MarkdownReveal.visible([.plain("가나다")], frame: RevealFrame(shown: 2, solid: 1, alphas: [0.5]))
            == [RevealedBlock(block: .plain("가나"), tail: [0.5])])
    }

    // MARK: 나눈 장면

    /// 블록 묶음을 나눠 `slice`한 장면으로 잘라 이어도 한 번에 자른 것과 같다(결과물 칩이 사이에 끼는 답).
    @Test func slicedFramesMatchTheWholeFrame() {
        let blocks = (Self.steady + Self.whole).flatMap(Self.parse)
        let total = MarkdownReveal.count(blocks)
        for shown in stride(from: 0, through: total, by: 3) + [total] {
            let frame = Self.frame(shown: shown, fading: 40)
            let expected = MarkdownReveal.visible(blocks, frame: frame)
            for cut in [1, blocks.count / 3, blocks.count - 1] {
                let front = Array(blocks[..<cut]), back = Array(blocks[cut...])
                let first = MarkdownReveal.count(front)
                let parts = MarkdownReveal.visible(front, frame: frame.slice(offset: 0, count: first))
                    + MarkdownReveal.visible(back, frame: frame.slice(offset: first, count: total - first))
                #expect(parts == expected, "\(shown)자를 \(cut)번째 블록에서 나눔")
            }
        }
    }
}

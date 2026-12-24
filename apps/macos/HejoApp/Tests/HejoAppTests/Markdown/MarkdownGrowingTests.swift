// 써지는 중인 글: 한 글자씩 늘려 가며 풀어도 보이는 글과 서식이 늘 완성본의 앞부분인지(기호가 나타났다 사라지지 않는지) 본다.
import Foundation
import Testing

@testable import HejoApp

@Suite struct MarkdownGrowingTests {
    /// 보이는 글자와 그 서식. 링크는 주소가 다 와야 알 수 있고 칩은 이름이 다 와야 정해지므로 뺀다.
    private static func glyphs(_ blocks: [MarkdownBlock]) -> [MarkdownInline] {
        func split(_ runs: [MarkdownInline]) -> [MarkdownInline] {
            runs.flatMap { run in
                run.text.map { character in
                    var glyph = run
                    glyph.text = String(character)
                    glyph.link = nil
                    glyph.chip = nil
                    return glyph
                }
            }
        }
        return blocks.flatMap { block -> [MarkdownInline] in
            switch block {
            case .heading(_, let content), .paragraph(let content): return split(content)
            case .list(let items): return items.flatMap { split($0.content) }
            case .quote(let meta, let lines): return split(meta ?? []) + lines.flatMap(split)
            case .callout(_, let lines): return lines.flatMap(split)
            case .code(_, let text, _), .plain(let text): return split([MarkdownInline(text: text)])
            case .table(let table): return table.header.flatMap(split) + table.rows.flatMap { $0.flatMap(split) }
            case .rule: return []
            }
        }
    }

    private static func text(_ glyphs: [MarkdownInline]) -> String { glyphs.map(\.text).joined() }

    @Test(arguments: [
        "**저장 방식은 지금 그대로 두는 것이 가장 좋습니다** 그리고 끝",
        "앞 *기울임* ~~취소~~ ***둘다*** __굵게__ _기울_ 뒤",
        "**굵은 글 안의 *기울임* 과 `코드`** 뒤",
        "앞 `코드 조각` 과 ``안에 ` 하나`` 뒤",
        "<u>밑줄</u> <span color=\"빨강\">빨강 **굵게**</span> 끝",
        "자세한 것은 [문서 이름](https://example.com/a/long/path) 을 보세요. [참고] 배열[0]은 그대로",
        "**[굵은 링크](https://example.com/b)** 뒤",
        "# 큰 **제목**\n\n## 다음\n글",
        "- 하나 **굵게**\n  - 둘\n* 셋\n1. 순서\n2. [ ] 할 일\n- [x] 끝냄",
        "> 첫 줄 **굵게**\n> 둘째\n\n> [!주의] 24시간이 **지나면** 안 돼요\n\n> 우리 (12/11 08:17): 안녕 *하세요*",
        "앞 글\n\n---\n\n뒤 글",
        "표\n\n| 이름 | **값** |\n| :-- | --: |\n| `코드` | 하나 **둘** |\n| 끝 | <u>줄</u> |\n\n뒤",
        "2 * 3 * 4 와 snake_case_name, 2**10, 10~20, 3 < 5 입니다",
        "@흑우 님 HJ001 편, 주소는 https://example.com/c 입니다",
    ]) func everyPrefixLooksLikeTheFinishedText(source: String) {
        let finished = Self.glyphs(MarkdownParser.parse(source))
        var longest = 0
        for length in 1...source.count {
            let glyphs = Self.glyphs(MarkdownParser.parse(String(source.prefix(length)), streaming: true))
            #expect(glyphs == Array(finished.prefix(glyphs.count)), "\(source.prefix(length)) → \(Self.text(glyphs))")
            #expect(glyphs.count >= longest, "보이던 글자가 사라졌다: \(source.prefix(length))")
            longest = max(longest, glyphs.count)
        }
        #expect(longest >= finished.count - 1, "끝에서도 숨은 글이 많다")
    }

    // 서식이 그 줄에서 끝내 닫히지 않으면 원문 글자다. 완료된 글은 숨기지 않는다.
    @Test func unclosedMarkersAreLiteralOnceTheLineOrTheTextEnds() {
        #expect(Self.text(Self.glyphs(MarkdownParser.parse("앞 **열림\n다음", streaming: true))) == "앞 **열림\n다음")
        for source in ["앞 **열림", "앞 `열림", "[이름", "[이름](https://exa", "| 머리 | 값 |", "#", "앞 *"] {
            #expect(Self.text(Self.glyphs(MarkdownParser.parse(source))) == source, "완료된 글")
        }
    }

    @Test func longBracketIsText() {
        let source = "[" + String(repeating: "가", count: 100)
        #expect(Self.text(Self.glyphs(MarkdownParser.parse(source, streaming: true))) == source)
    }
}

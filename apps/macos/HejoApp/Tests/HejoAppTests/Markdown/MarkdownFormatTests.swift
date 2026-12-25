// 채팅 마크다운 렌더러의 11개 서식 각각: 파서 모델과 AttributedString 속성(글꼴 크기·굵기·고정폭·색·밑줄·들여쓰기) 단정.
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@Suite struct MarkdownFormatTests {
    private let theme = MarkdownTheme.dark
    private let size = MarkdownMetrics.referenceBodySize

    private func specs(_ text: AttributedString) -> [(text: String, spec: MarkdownSpanSpec, run: AttributedString.Runs.Run)] {
        text.runs.map { (String(text[$0.range].characters), $0[MarkdownSpanSpecKey.self]!, $0) }
    }

    private func firstBlock(_ source: String) -> MarkdownBlock { MarkdownParser.parse(source)[0] }

    // 서식 1. 제목: 크기 18·15.5·14, 굵게, `#` 아래 가는 줄(수준 1만).
    @Test func f1_headingsUseSizes18_15_5_14BoldAndRuleOnlyForLevelOne() {
        for (level, expected) in [(1, 18.0), (2, 15.5), (3, 14.0)] {
            guard case .heading(let parsedLevel, let content) = firstBlock(String(repeating: "#", count: level) + " 제목") else {
                Issue.record("제목이 아님"); continue
            }
            #expect(parsedLevel == level)
            let runs = specs(MarkdownStyler.attributed(content, role: .heading(level), bodySize: size, theme: theme))
            #expect(runs.count == 1 && runs[0].text == "제목")
            #expect(runs[0].spec.size == expected && runs[0].spec.bold && !runs[0].spec.mono)
            #expect(runs[0].run.font == MarkdownStyler.font(runs[0].spec))
            #expect(runs[0].spec.foreground == (level == 3 ? theme.subheadingInk : theme.headingInk))
        }
        #expect(MarkdownMetrics(bodySize: 13.5).headingSize(1) == 18)
        // 본문 크기를 키우면 같은 비율로 커진다.
        #expect(MarkdownMetrics(bodySize: 27).headingSize(2) == 31)
        // `####` 이상은 3으로 모은다. `#` 뒤 공백이 없으면 제목이 아니다.
        if case .heading(let level, _) = firstBlock("#### 넷") { #expect(level == 3) } else { Issue.record("제목이 아님") }
        if case .paragraph(let runs) = firstBlock("#해시태그") { #expect(runs.map(\.text).joined() == "#해시태그") } else { Issue.record("문단이 아님") }
    }

    // 서식 2. 굵게·기울임·취소선·밑줄.
    @Test func f2_boldItalicStrikeAndUnderlineAttributes() {
        let text = MarkdownTestSupport.styled(MarkdownInlineParser.parse("**굵게** *기울임* ~~취소~~ <u>밑줄</u> ***둘다*** __굵게2__ _기울2_"))
        let runs = specs(text)
        func find(_ word: String) -> (text: String, spec: MarkdownSpanSpec, run: AttributedString.Runs.Run) { runs.first { $0.text == word }! }
        #expect(find("굵게").spec.bold && !find("굵게").spec.italic)
        #expect(find("기울임").spec.italic && !find("기울임").spec.bold)
        #expect(find("취소").run.strikethroughStyle != nil && find("취소").run.underlineStyle == nil)
        #expect(find("밑줄").run.underlineStyle != nil && find("밑줄").run.strikethroughStyle == nil)
        #expect(find("둘다").spec.bold && find("둘다").spec.italic)
        #expect(find("굵게2").spec.bold && find("기울2").spec.italic)
        #expect(find("굵게").spec.size == 13.5 && !find("굵게").spec.mono)
        // 일반 글에는 밑줄·취소선이 없다.
        #expect(find(" ").run.underlineStyle == nil && find(" ").run.strikethroughStyle == nil)
    }

    // 서식 2 보조: 단어 안의 `_`(snake_case)와 곱셈 `*`는 서식이 아니다.
    @Test func f2_underscoreInsideWordsAndSpacedStarsStayLiteral() {
        #expect(MarkdownInlineParser.parse("snake_case_name 그리고 2 * 3 * 4").map(\.text).joined() == "snake_case_name 그리고 2 * 3 * 4")
        #expect(MarkdownInlineParser.parse("snake_case_name 그리고 2 * 3 * 4").count == 1)
    }

    // 서식 3. 인라인 코드: 고정폭, 옅은 바탕, 호박색, 본문보다 작게.
    @Test func f3_inlineCodeIsMonospacedAmberOnLightBackground() {
        let runs = specs(MarkdownTestSupport.styled(MarkdownInlineParser.parse("앞 `taimi_liu` 뒤")))
        #expect(runs.map(\.text) == ["앞 ", "taimi_liu", " 뒤"])
        let code = runs[1]
        #expect(code.spec.mono && code.spec.size == 12.3)
        #expect(code.spec.foreground == theme.inlineCodeInk && code.spec.background == theme.inlineCodeBackground)
        #expect(code.run.font == MarkdownStyler.font(code.spec))
        #expect(code.run.backgroundColor == Color(hex: theme.inlineCodeBackground))
        #expect(!runs[0].spec.mono && runs[0].spec.size == 13.5)
        // 코드 안은 해석하지 않는다.
        #expect(MarkdownInlineParser.parse("`**x** <u>y</u> @a HJ001`").first?.bold == false)
        #expect(MarkdownInlineParser.parse("`**x** <u>y</u> @a HJ001`").count == 1)
        // 호박색은 터미널 팔레트의 호박색 계열.
        #expect(MarkdownTheme.dark.accent == 0xF2B01E && MarkdownTheme.light.accent == 0x8A5C00)
    }

    // 서식 4. 목록: 호박색 글머리·번호, 하위는 2단계까지 들여쓰기, 둘째 줄은 같은 항목 안.
    @Test func f4_listsKeepMarkersDepthAndContinuationLines() {
        let source = "- 가\n  - 나\n    - 다\n      - 라\n- 마\n  이어지는 줄\n\n1. 하나\n2. 둘"
        guard case .list(let items) = firstBlock(source) else { Issue.record("목록이 아님"); return }
        #expect(items.map(\.depth) == [0, 1, 2, 2, 0, 0, 0])
        #expect(items[4].content.map(\.text).joined() == "마\n이어지는 줄")
        #expect(items[5].marker == .number(1) && items[6].marker == .number(2))
        #expect(items[0].marker == .bullet)
        let metrics = MarkdownMetrics(bodySize: size)
        #expect(metrics.listIndent == 18 && CGFloat(items[2].depth) * metrics.listIndent == 36)
        #expect(items[3].content.map(\.text).joined() == "라")
        // 마커 색 = 호박색, 번호 항목 본문은 일반 글.
        #expect(theme.accent == 0xF2B01E)
        // 글머리 없는 줄 `1.5배`는 목록이 아니다.
        if case .paragraph = firstBlock("1.5배 빠르다") {} else { Issue.record("문단이어야 함") }
    }

    // 서식 5. 인용: 왼쪽 파란 막대·옅은 바탕, 첫 줄이 `누가 · 언제:` 꼴이면 작게.
    @Test func f5_quoteMetaLineIsSmallWhenFirstLineLooksLikeWhoAndWhen() {
        guard case .quote(let meta, let lines) = firstBlock("> 우리 · 12/11 08:17: 안녕하세요\n> 둘째 줄") else { Issue.record("인용이 아님"); return }
        let metaRuns = specs(MarkdownTestSupport.styled(meta ?? [], .meta))
        #expect(metaRuns.map(\.text) == ["우리 · 12/11 08:17:"])
        #expect(metaRuns[0].spec.size == 12 && metaRuns[0].spec.foreground == theme.meta)
        #expect(lines.map { $0.map(\.text).joined() } == ["안녕하세요", "둘째 줄"])
        let body = specs(MarkdownTestSupport.styled(lines[0], .quote))
        #expect(body[0].spec.size == 13.5 && body[0].spec.foreground == theme.quoteInk)
        #expect(theme.quoteBar == 0x5B8DEF)

        // 괄호 시각 꼴도 머리 줄이다. 일반 인용은 머리 줄이 없다.
        if case .quote(let m2, _) = firstBlock("> 우리 (12/11 08:17): 본문") { #expect(m2?.map(\.text).joined() == "우리 (12/11 08:17):") } else { Issue.record("인용이 아님") }
        if case .quote(let m3, let l3) = firstBlock("> 그냥 인용: 문장\n> 둘째") { #expect(m3 == nil && l3.count == 2) } else { Issue.record("인용이 아님") }
    }

    // 서식 6. 체크: `[ ]`·`[x]` → ☐·☑ (글머리 있든 없든).
    @Test func f6_checkBoxesBecomeBallotMarkers() {
        guard case .list(let items) = firstBlock("[ ] 환불 안내\n[x] 예약 확인\n- [X] 대문자\n- [ ] 글머리") else { Issue.record("목록이 아님"); return }
        #expect(items.map(\.marker) == [.check(false), .check(true), .check(true), .check(false)])
        #expect(items.map { $0.content.map(\.text).joined() } == ["환불 안내", "예약 확인", "대문자", "글머리"])
        // `[링크](…)`로 시작하는 줄은 체크가 아니다.
        if case .paragraph = firstBlock("[링크](https://example.com)") {} else { Issue.record("문단이어야 함") }
    }

    // 서식 7. 표: GFM 표, 머리 줄 굵게, 정렬, 칸 수 맞춤.
    @Test func f7_tableHeaderIsBoldAndRowsAreNormalizedToHeaderWidth() {
        let source = "| 고객 | 글 | 상태 |\n|:--|:-:|--:|\n| a | b |\n| c | d | e | f |"
        guard case .table(let table) = firstBlock(source) else { Issue.record("표가 아님"); return }
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.header.map { $0.map(\.text).joined() } == ["고객", "글", "상태"])
        #expect(table.rows.count == 2 && table.rows.allSatisfy { $0.count == 3 })
        #expect(table.rows[0][2].isEmpty && table.rows[1].map { $0.map(\.text).joined() } == ["c", "d", "e"])
        let head = specs(MarkdownTestSupport.styled(table.header[0], .tableHeader))[0]
        #expect(head.spec.bold && head.spec.size == 12.5 && head.spec.foreground == theme.headingInk)
        let cell = specs(MarkdownTestSupport.styled(table.rows[1][0], .tableCell))[0]
        #expect(!cell.spec.bold && cell.spec.size == 12.5)
        // 구분 줄이 없으면 표가 아니다. 칸 안의 `\|`와 코드 안의 `|`는 칸 경계가 아니다.
        if case .paragraph = firstBlock("| a | b |\n| c | d |") {} else { Issue.record("문단이어야 함") }
        #expect(MarkdownInlineParser.splitCells("| a \\| b | `x|y` | c |") == ["a | b", "`x|y`", "c"])
    }

    @Test func tableKeepsPipesInsideMatchingBacktickRuns() throws {
        #expect(MarkdownInlineParser.splitCells("| ``미완 | 끝 |") == ["``미완", "끝"])
        let source = "앞\n| 코드 | 값 |\n| --- | --- |\n| ``a|b`` | 끝 |\n| ``a`|b`` | 다음 |"
        let blocks = MarkdownParser.parse(source)
        try #require(blocks.count == 2)
        guard case .table(let table) = blocks[1] else { Issue.record("표가 아님"); return }
        #expect(table.rows == [
            [[MarkdownInline(text: "a|b", code: true)], [MarkdownInline(text: "끝")]],
            [[MarkdownInline(text: "a`|b", code: true)], [MarkdownInline(text: "다음")]],
        ])
    }

    // 서식 8. 글자 색 5색(기존 hejo와 같은 값을 바탕에 맞게 보정).
    @Test func f8_spanColorsMapToFiveNamedColors() {
        let source = "<span color=\"빨강\">가</span><span color='주황'>나</span><span color=\"초록\">다</span><span color=\"파랑\">라</span><span color=\"보라\">마</span>"
        let runs = specs(MarkdownTestSupport.styled(MarkdownInlineParser.parse(source)))
        #expect(runs.map(\.text) == ["가", "나", "다", "라", "마"])
        for (run, name) in zip(runs, MarkdownColorName.allCases) {
            #expect(run.spec.foreground == theme.color(name))
            #expect(run.run.foregroundColor == Color(hex: theme.color(name)))
        }
        #expect(MarkdownTheme.baseColors[.red] == 0xE05252 && MarkdownTheme.baseColors[.orange] == 0xCC7A29
                && MarkdownTheme.baseColors[.green] == 0x309968 && MarkdownTheme.baseColors[.blue] == 0x4285E8
                && MarkdownTheme.baseColors[.purple] == 0xA16BDD)
        // 색 안의 굵게는 색을 유지한다.
        let nested = specs(MarkdownTestSupport.styled(MarkdownInlineParser.parse("<span color=\"빨강\">**위험**</span>")))[0]
        #expect(nested.spec.bold && nested.spec.foreground == theme.color(.red))
    }

    // 서식 9. 코드 블록: 언어 표시, 고정폭, 줄바꿈·들여쓰기 그대로.
    @Test func f9_codeBlockKeepsLanguageAndVerbatimText() {
        guard case .code(let language, let text, let closed) = firstBlock("```swift\nlet a = 1\n    indent **x**\n```") else { Issue.record("코드 블록이 아님"); return }
        #expect(language == "swift" && closed)
        #expect(text == "let a = 1\n    indent **x**")
        let styled = specs(MarkdownStyler.code(text, bodySize: size, theme: theme))
        #expect(styled.count == 1 && styled[0].spec.mono && styled[0].spec.size == 12 && styled[0].spec.foreground == theme.codeBlockInk)
        if case .code(let none, _, _) = firstBlock("```\nx\n```") { #expect(none == nil) } else { Issue.record("코드 블록이 아님") }
    }

    // 서식 9: 연 백틱 수 이상의 백틱만 있는 줄에서 닫힌다. 더 긴 펜스 안의 ``` 줄은 내용이다.
    @Test func f9_codeBlockClosesOnlyWithEnoughBackticks() {
        #expect(MarkdownParser.parse("````md\n```bash\nls\n```\n끝\n````\n뒤") == [
            .code(language: "md", text: "```bash\nls\n```\n끝", closed: true), .paragraph([MarkdownInline(text: "뒤")]),
        ])
        #expect(MarkdownParser.parse("```\n코드\n`````") == [.code(language: nil, text: "코드", closed: true)])
        #expect(MarkdownParser.parse("````\n코드\n```", streaming: true) == [.code(language: nil, text: "코드\n```", closed: false)])
    }

    // 서식 10. 안내 상자.
    @Test func f10_calloutsRecognizeThreeKinds() {
        for (tag, kind) in [("주의", MarkdownCalloutKind.caution), ("참고", .note), ("완료", .done)] {
            guard case .callout(let parsed, let lines) = firstBlock("> [!\(tag)] 본문\n> 둘째") else { Issue.record("안내 상자가 아님"); continue }
            #expect(parsed == kind)
            #expect(lines.map { $0.map(\.text).joined() } == ["본문", "둘째"])
        }
        #expect(MarkdownCalloutKind.caution.title == "⚠ 주의" && MarkdownCalloutKind.note.title == "ⓘ 참고" && MarkdownCalloutKind.done.title == "✓ 완료")
        // 제목만 있는 줄이면 본문은 다음 줄부터. 모르는 종류는 일반 인용.
        if case .callout(_, let lines) = firstBlock("> [!주의]\n> 다음 줄") { #expect(lines.count == 1) } else { Issue.record("안내 상자가 아님") }
        if case .quote = firstBlock("> [!위험] 모름") {} else { Issue.record("인용이어야 함") }
    }

    // 서식 11. 칩과 링크.
    @Test func f11_mentionFlightChipsAndHttpLinks() {
        let runs = specs(MarkdownTestSupport.styled(MarkdownInlineParser.parse("@흑우 HJ001 [링크](https://example.com/a) https://example.com/b.")))
        let chip = runs[0]
        #expect(chip.text == "@흑우" && chip.spec.foreground == theme.chipInk && chip.spec.background == theme.chipBackground)
        #expect(MarkdownLinkRouter.chip(from: chip.run.link!) == .mention("흑우"))
        #expect(runs[2].text == "HJ001" && MarkdownLinkRouter.chip(from: runs[2].run.link!) == .flight("HJ001"))
        let link = runs.first { $0.text == "링크" }!
        #expect(link.run.link == URL(string: "https://example.com/a") && link.run.underlineStyle != nil && link.spec.foreground == theme.linkInk)
        let bare = runs.first { $0.text == "https://example.com/b" }!
        #expect(bare.run.link == URL(string: "https://example.com/b"))   // 끝의 `.`은 링크 밖
        // 이메일·단어 중간·소문자 편명은 칩이 아니다.
        let plain = MarkdownInlineParser.parse("user@example.com xHJ001 HJ12 hj001 @")
        #expect(plain.allSatisfy { $0.chip == nil })
        #expect(plain.map(\.text).joined() == "user@example.com xHJ001 HJ12 hj001 @")
    }

    // 블록 사이 간격은 CSS 여백 겹침(위·아래 중 큰 값).
    @Test func blockGapsCollapseLikeCSSMargins() {
        let h1 = MarkdownBlock.heading(level: 1, content: [])
        let h2 = MarkdownBlock.heading(level: 2, content: [])
        let p = MarkdownBlock.paragraph([])
        #expect(MarkdownMetrics.gap(before: h1, after: p) == 10)
        #expect(MarkdownMetrics.gap(before: p, after: h2) == 14)
        #expect(MarkdownMetrics.gap(before: p, after: p) == 9)
    }
}

// 안전·원문 유지 규칙: 잘못 닫힌 서식, HTML·스크립트 글자 그대로, 링크 스킴 제한, 스트리밍 코드 블록, 큰 글.
import Foundation
import Testing

@testable import HejoApp

@Suite struct MarkdownSafetyTests {
    private func plainText(_ source: String) -> String { MarkdownInlineParser.parse(source).map(\.text).joined() }
    private func isPlain(_ source: String) -> Bool {
        let runs = MarkdownInlineParser.parse(source)
        return runs.count == 1 && runs[0].text == source && !runs[0].bold && !runs[0].italic && !runs[0].strike && !runs[0].underline
            && !runs[0].code && runs[0].color == nil && runs[0].link == nil && runs[0].chip == nil
    }

    // 규칙: 잘못 닫힌 서식은 사라지지 않고 원문 글자로 남는다.
    @Test func unclosedOrMalformedMarkupKeepsOriginalCharacters() {
        for source in ["**굵게 안 닫힘", "*기울임", "~~취소", "`코드 안 닫힘", "<u>밑줄 안 닫힘", "<span color=\"빨강\">안 닫힘",
                       "[링크](https://example.com", "[링크 닫힘 없음", "</u> 닫기만", "<span color=\"핑크\">모르는 색</span>",
                       "<span style=\"color:red\">스타일</span>", "** **", "~ 한 개 ~", "`` ``"] {
            #expect(plainText(source) == source, "원문이 바뀜: \(source)")
        }
        #expect(isPlain("**굵게 안 닫힘"))
        #expect(isPlain("<u>밑줄 안 닫힘"))
        // 일부만 닫힌 경우: 닫힌 쪽만 서식.
        let mixed = MarkdownInlineParser.parse("**닫힘** 그리고 **열림")
        #expect(mixed.first?.bold == true && mixed.map(\.text).joined() == "닫힘 그리고 **열림")
        // 코드 블록 펜스가 안 닫히고 스트리밍이 아니면 원문 그대로.
        let blocks = MarkdownParser.parse("앞\n\n```swift\nlet a = 1", streaming: false)
        #expect(blocks.count == 2)
        if case .paragraph(let runs) = blocks[1] { #expect(runs.map(\.text).joined() == "```swift\nlet a = 1") } else { Issue.record("문단이어야 함") }
    }

    // 규칙: HTML·스크립트는 실행하지 않고 글자 그대로. 허용 태그는 `<u>`와 5색 `<span color>`뿐.
    @Test func htmlAndScriptStayLiteralText() {
        let samples = [
            "<script>alert(1)</script>",
            "<img src=x onerror=alert(1)>",
            "<a href=\"https://example.com\">x</a>",
            "<b>굵게?</b> <i>i</i> <iframe src=\"https://example.com\"></iframe>",
            "<style>body{display:none}</style>",
            "<span onclick=\"x()\" color=\"빨강\">x</span>",
        ]
        for sample in samples {
            let runs = MarkdownInlineParser.parse(sample)
            #expect(runs.map(\.text).joined() == sample, "글자가 바뀜: \(sample)")
            // 속성 안의 맨 `https://` 주소는 http(s) 링크가 될 수 있다(열어도 브라우저뿐). 그 밖의 해석은 없다.
            #expect(runs.allSatisfy { ($0.link == nil || $0.link?.scheme == "https") && $0.color == nil && !$0.underline && !$0.bold && $0.chip == nil })
        }
        // 코드 블록 안의 HTML도 글자.
        if case .code(_, let text, _) = MarkdownParser.parse("```html\n<script>x</script>\n```")[0] { #expect(text == "<script>x</script>") } else { Issue.record("코드 블록이 아님") }
        // `<u>` 안에 스크립트가 있어도 글자.
        let nested = MarkdownInlineParser.parse("<u><script>x</script></u>")
        #expect(nested.map(\.text).joined() == "<script>x</script>" && nested.allSatisfy(\.underline))
        // 허용 태그는 글자 대소문자 무시.
        #expect(MarkdownInlineParser.parse("<U>x</U>").first?.underline == true)
    }

    // 규칙: 링크는 http(s)만. 그 밖의 스킴은 원문 글자로 둔다(내부 칩 주소 위조 포함).
    @Test func onlyHttpAndHttpsLinksAreLinks() {
        for scheme in ["javascript:alert(1)", "file:///etc/hosts", "mailto:user@example.com", "ftp://example.com/a", "data:text/html,x",
                       "hejo-chip://mention?v=%EC%A7%81%EC%9B%90", "tel:123", "https:///nohost", "//example.com"] {
            let source = "[눌러](\(scheme))"
            let runs = MarkdownInlineParser.parse(source)
            #expect(runs.map(\.text).joined() == source, "글자가 바뀜: \(source)")
            #expect(runs.allSatisfy { $0.link == nil })
        }
        for scheme in ["http://example.com/a", "https://example.com/a?b=1#c", "HTTPS://EXAMPLE.COM"] {
            let runs = MarkdownInlineParser.parse("[눌러](\(scheme))")
            #expect(runs.count == 1 && runs[0].text == "눌러" && runs[0].link != nil)
        }
        // 맨 주소: http(s)만, 괄호·마침표 정리.
        #expect(MarkdownInlineParser.parse("javascript:alert(1) 와 ftp://example.com").allSatisfy { $0.link == nil })
        let bare = MarkdownInlineParser.parse("(https://example.com/a).")
        #expect(bare.first { $0.link != nil }?.link == URL(string: "https://example.com/a"))
        #expect(bare.map(\.text).joined() == "(https://example.com/a).")
        // 링크 안에 칩 모양이 있어도 칩이 되지 않는다(중첩 방지).
        #expect(MarkdownInlineParser.parse("[@흑우](https://example.com)").allSatisfy { $0.chip == nil })
    }

    // 규칙: 눌림 처리도 http(s)만 연다.
    @MainActor @Test func routerOpensOnlyWebURLs() {
        var opened: [URL] = []
        let router = MarkdownLinkRouter(onMention: { _ in }, onFlight: { _ in }, open: { opened.append($0) })
        #expect(router.handle(URL(string: "https://example.com")!))
        #expect(router.handle(URL(string: "http://example.com")!))
        #expect(!router.handle(URL(string: "javascript:alert(1)")!))
        #expect(!router.handle(URL(string: "file:///etc/hosts")!))
        #expect(!router.handle(URL(string: "mailto:user@example.com")!))
        #expect(opened.map(\.absoluteString) == ["https://example.com", "http://example.com"])
    }

    // 규칙: 스트리밍 중 닫히지 않은 코드 블록은 끝까지 코드로 본다.
    @Test func streamingKeepsUnclosedCodeBlockAsCodeToTheEnd() {
        let source = "설명\n\n```bash\nhermes profile list\n# **굵게 아님** <u>x</u>"
        let blocks = MarkdownParser.parse(source, streaming: true)
        #expect(blocks.count == 2)
        guard case .code(let language, let text, let closed) = blocks[1] else { Issue.record("코드 블록이 아님"); return }
        #expect(language == "bash" && !closed)
        #expect(text == "hermes profile list\n# **굵게 아님** <u>x</u>")
        // 조각이 이어져도 매번 같은 규칙: 펜스만 있는 조각, 닫힘이 도착한 조각.
        if case .code(let l, let t, let c) = MarkdownParser.parse("```py", streaming: true)[0] { #expect(l == "py" && t.isEmpty && !c) } else { Issue.record("코드 블록이 아님") }
        let done = MarkdownParser.parse(source + "\n```\n뒤", streaming: true)
        #expect(done.count == 3)
        if case .code(_, _, let c) = done[1] { #expect(c) } else { Issue.record("코드 블록이 아님") }
    }

    // 규칙: 20,000자 이상은 서식 없이 일반 글.
    @Test func hugeTextFallsBackToPlainText() {
        let big = String(repeating: "**굵게** ", count: 3_000)   // 24,000자
        #expect(big.count >= 20_000)
        let blocks = MarkdownParser.parse(big)
        #expect(blocks == [.plain(big)])
        let edge = String(repeating: "가", count: 20_000)
        #expect(MarkdownParser.parse(edge) == [.plain(edge)])
        let under = "**굵게** " + String(repeating: "가", count: 19_000)
        if case .paragraph(let runs) = MarkdownParser.parse(under)[0] { #expect(runs.first?.bold == true) } else { Issue.record("문단이어야 함") }
        // 큰 글은 서식 없는 속성 문자열로 그려진다.
        let plain = MarkdownStyler.describe(MarkdownStyler.plain("**x**", bodySize: 13.5, theme: .dark))
        #expect(plain == ["**x**|13|#E4E6EB"] || plain == ["**x**|13.5|#E4E6EB"])
    }

    // 개행 정리: CRLF도 줄로 센다.
    @Test func crlfIsTreatedAsNewline() {
        let blocks = MarkdownParser.parse("# 제목\r\n\r\n- a\r\n- b")
        #expect(blocks.count == 2)
        if case .list(let items) = blocks[1] { #expect(items.count == 2) } else { Issue.record("목록이 아님") }
    }
}

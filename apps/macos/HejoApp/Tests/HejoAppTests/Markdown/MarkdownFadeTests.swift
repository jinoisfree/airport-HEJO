// 나타나는 중인 글자의 서식: 투명도 1이면 기존 서식과 같고, 옅으면 글자색·배경색만 옅어지고 링크가 빠지는지 단정한다.
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@Suite struct MarkdownFadeTests {
    private let size = MarkdownMetrics.referenceBodySize
    private static let line = "글 **굵게** *기울임* ~~취소~~ <u>밑줄</u> `코드` <span color=\"빨강\">빨강</span> [링크](https://example.com/a) @흑우 HJ001"
    private static let roles: [MarkdownTextRole] = [
        .body, .heading(1), .heading(2), .heading(3), .meta, .quote, .tableHeader, .tableCell, .callout(.caution),
    ]

    private func faded(_ runs: [MarkdownInline], _ alpha: Double) -> [MarkdownInline] {
        runs.map { var run = $0; run.alpha = alpha; return run }
    }

    private func pieces(_ text: AttributedString) -> [(text: String, run: AttributedString.Runs.Run)] {
        text.runs.map { (String(text[$0.range].characters), $0) }
    }

    // 투명도 1: 색은 불투명한 원래 색이고 링크가 있다(속성 전체를 손으로 만든 기대값과 비교).
    @Test(arguments: [MarkdownTheme.dark, .light])
    func opaqueRunsKeepExactAttributes(theme: MarkdownTheme) throws {
        let url = try #require(URL(string: "https://example.com/a"))
        func expected(_ text: String, _ spec: MarkdownSpanSpec, underline: Bool = false, link: URL? = nil) -> AttributedString {
            var piece = AttributedString(text)
            piece.font = MarkdownStyler.font(spec)
            piece.foregroundColor = Color(hex: spec.foreground)
            if let background = spec.background { piece.backgroundColor = Color(hex: background) }
            if underline { piece.underlineStyle = .single }
            if let link { piece.link = link }
            piece[MarkdownSpanSpecKey.self] = spec
            return piece
        }
        func spec(_ foreground: UInt32, _ background: UInt32? = nil, size: Double = 13.5, mono: Bool = false) -> MarkdownSpanSpec {
            MarkdownSpanSpec(size: size, bold: false, italic: false, mono: mono, foreground: foreground, background: background)
        }
        let styled = MarkdownStyler.attributed(MarkdownInlineParser.parse("글 `코드` [링크](https://example.com/a) @흑우"), bodySize: size, theme: theme)
        let want = expected("글 ", spec(theme.ink))
            + expected("코드", spec(theme.inlineCodeInk, theme.inlineCodeBackground, size: 12.3, mono: true))
            + expected(" ", spec(theme.ink))
            + expected("링크", spec(theme.linkInk), underline: true, link: url)
            + expected(" ", spec(theme.ink))
            + expected("@흑우", spec(theme.chipInk, theme.chipBackground), link: MarkdownLinkRouter.url(for: .mention("흑우")))
        #expect(styled == want)
    }

    // 옅은 조각: 글자색·배경색에 투명도가 곱해지고 링크만 빠진다. 글자·글꼴·밑줄·취소선은 그대로라 배치가 바뀌지 않는다.
    @Test(arguments: roles)
    func fadedRunsScaleColorsAndDropLinks(role: MarkdownTextRole) {
        let runs = MarkdownInlineParser.parse(Self.line)
        let solid = pieces(MarkdownTestSupport.styled(runs, role))
        let light = pieces(MarkdownTestSupport.styled(faded(runs, 0.25), role))
        #expect(solid.contains { $0.run.link != nil } && solid.contains { $0.run.backgroundColor != nil })
        #expect(light.map(\.text) == solid.map(\.text))
        for (a, b) in zip(solid, light) {
            guard let spec = b.run[MarkdownSpanSpecKey.self] else { Issue.record("서식 값이 없음: \(b.text)"); continue }
            #expect(spec == a.run[MarkdownSpanSpecKey.self] && b.run.font == a.run.font)
            #expect(b.run.foregroundColor == Color(hex: spec.foreground, opacity: 0.25))
            #expect(b.run.backgroundColor == spec.background.map { Color(hex: $0, opacity: 0.25) })
            #expect(b.run.underlineStyle == a.run.underlineStyle && b.run.strikethroughStyle == a.run.strikethroughStyle)
            #expect(b.run.link == nil, "\(b.text)")
        }
    }

    // 한 줄에 선명한 조각과 옅은 조각이 섞이면 옅은 쪽만 바뀐다.
    @Test func onlyFadedRunsChangeInMixedLine() {
        let chip = MarkdownInline(text: "@흑우", chip: .mention("흑우"))
        let runs = pieces(MarkdownTestSupport.styled([chip] + faded([MarkdownInline(text: " 뒤"), chip], 0.5)))
        #expect(runs.map(\.text) == ["@흑우", " 뒤", "@흑우"])
        #expect(runs.map { $0.run.link != nil } == [true, false, false])
        #expect(runs[0].run.foregroundColor == Color(hex: MarkdownTestSupport.theme.chipInk))
    }

    // tail: 마지막 tail.count 글자에 하나씩, 이웃한 같은 값은 한 조각. 1은 앞의 선명한 글과 합친다.
    @Test func tailCoversLastCharactersAndMergesEqualNeighbours() {
        func parts(_ text: String, _ tail: [Double]) -> [String] {
            MarkdownStyler.fadedRuns(text, tail: tail).map { "\($0.text)|\($0.alpha)" }
        }
        #expect(parts("가나다라마바", [0.75, 0.5, 0.5, 0.25]) == ["가나|1.0", "다|0.75", "라마|0.5", "바|0.25"])
        #expect(parts("가나다라", [1, 1, 0.5]) == ["가나다|1.0", "라|0.5"])
        #expect(parts("가나", [0.5, 0.5]) == ["가나|0.5"])
        #expect(parts("가나", []) == ["가나|1.0"])
        // 합쳐진 글자(이모지)도 한 글자로 센다.
        #expect(parts("a👨‍👩‍👧b", [0.5, 0.25]) == ["a|1.0", "👨‍👩‍👧|0.5", "b|0.25"])
        // 글이 tail보다 짧으면 끝을 맞춘다. 빈 코드 블록은 한 글자로 세지만 그릴 글자는 없다.
        #expect(parts("나", [0.75, 0.25]) == ["나|0.25"])
        #expect(parts("", [0.5]).isEmpty)
    }

    // 코드·서식 없는 글: tail이 없거나 모두 1이면 기존과 같고, 있으면 끝 글자의 색만 옅다.
    @Test func codeAndPlainApplyTailToColorOnly() {
        let theme = MarkdownTestSupport.theme
        let text = "let a = 1\nlet b"
        let code = MarkdownStyler.code(text, bodySize: size, theme: theme)
        let plain = MarkdownStyler.plain(text, bodySize: size, theme: theme)
        #expect(MarkdownStyler.describe(code) == ["let a = 1⏎let b|12|m|#CFE3FF"])
        #expect(MarkdownStyler.describe(plain) == ["let a = 1⏎let b|13.5|#E4E6EB"])
        #expect(MarkdownStyler.code(text, bodySize: size, theme: theme, tail: [1, 1]) == code)
        #expect(MarkdownStyler.plain(text, bodySize: size, theme: theme, tail: [1, 1]) == plain)
        #expect(MarkdownStyler.code("", bodySize: size, theme: theme, tail: [0.5]) == AttributedString())

        for (styled, solid, ink) in [
            (MarkdownStyler.code(text, bodySize: size, theme: theme, tail: [0.5, 0.5, 0.25]), code, theme.codeBlockInk),
            (MarkdownStyler.plain(text, bodySize: size, theme: theme, tail: [0.5, 0.5, 0.25]), plain, theme.ink),
        ] {
            let runs = pieces(styled)
            #expect(runs.map(\.text) == ["let a = 1\nle", "t ", "b"])
            #expect(runs.map(\.run.foregroundColor) == [Color(hex: ink), Color(hex: ink, opacity: 0.5), Color(hex: ink, opacity: 0.25)])
            #expect(runs.allSatisfy { $0.run.font == solid.runs.first?.font })
        }
    }

    // 목록 기호와 제목 1의 밑줄은 그 줄 첫 조각의 투명도를 쓴다. 글이 없으면 선명하다.
    @Test func leadAlphaIsFirstRunAlpha() {
        #expect(MarkdownStyler.leadAlpha([MarkdownInline(text: "가", alpha: 0.5), MarkdownInline(text: "나", alpha: 0.25)]) == 0.5)
        #expect(MarkdownStyler.leadAlpha([MarkdownInline(text: "가")]) == 1)
        #expect(MarkdownStyler.leadAlpha([]) == 1)
    }
}

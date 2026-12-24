// 답 하나를 이루는 조각(글·결과물 칩)의 번호 매기기와, 긴 글은 효과 없이 보이는 규칙.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite @MainActor struct AnswerRevealPartsTests {
    private func parts(_ source: String, streaming: Bool = false, artifacts: [MessageArtifact]? = []) -> AnswerRevealParts {
        AnswerRevealParts(source: source, isStreaming: streaming, artifacts: artifacts)
    }

    @Test func veryLongTextIsNotAnimated() {
        #expect(!parts(String(repeating: "가", count: 19_999)).isImmediate)
        #expect(parts(String(repeating: "가", count: 20_000)).isImmediate)
        let half = String(repeating: "가 ", count: 5_200)
        let split = half + "\n````hejo-artifact id=\"b\" type=\"web\" title=\"요금\"\n<p>1</p>\n````\n" + half
        #expect(parts(split).isImmediate, "조각으로 나뉜 긴 글")
    }

    // 글 5자 + 칩 1 + 글 3자.
    @Test func chipTakesItsTurnBetweenTheTexts() throws {
        let source = "가나다라마\n````hejo-artifact id=\"b\" type=\"web\" title=\"요금\"\n<p>1</p>\n````\n바사아"
        let parts = parts(source, streaming: true)
        try #require(parts.parts.count == 3)
        #expect(parts.total == 9)
        func shape(_ frame: RevealFrame) -> [String] {
            parts.visible(in: frame).map {
                switch $0 {
                case .markdown(let blocks): "글\(MarkdownReveal.count(blocks.map(\.block)))"
                case .chip(_, let alpha): "칩\(alpha)"
                }
            }
        }
        #expect(shape(RevealFrame(shown: 5, solid: 5, alphas: [])) == ["글5"])
        #expect(shape(RevealFrame(shown: 6, solid: 5, alphas: [0.25])) == ["글5", "칩0.25"])
        #expect(shape(RevealFrame(shown: 8, solid: 6, alphas: [0.5, 0.25])) == ["글5", "칩1.0", "글2"])
        #expect(shape(.all) == ["글5", "칩1.0", "글3"])
    }

    // 기호만 온 답도 말풍선이 한 줄 높이를 갖는다.
    @Test func textWithNothingToShowYetKeepsOneLine() {
        let parts = parts("**", streaming: true)
        #expect(parts.total == 0)
        #expect(parts.visible(in: RevealFrame(shown: 0, solid: 0, alphas: [])).count == 1)
    }
}

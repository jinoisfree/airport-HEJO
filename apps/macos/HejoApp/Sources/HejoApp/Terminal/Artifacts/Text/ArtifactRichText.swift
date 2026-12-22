import AppKit

/// 비교 색.
enum ArtifactTextMark: Equatable, Sendable { case added, removed }

/// 마크다운 문서를 글자 하나짜리 서식 글로 바꾼다. 열어 보기·비교·PDF·Word·인쇄가 모두 이것을 쓴다.
enum ArtifactRichText {
    static func make(_ markdown: String, mark: ArtifactTextMark? = nil) -> NSAttributedString {
        NSAttributedString(string: markdown, attributes: [.font: NSFont.systemFont(ofSize: 14)])
    }
}

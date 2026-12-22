import SwiftUI

/// 종이 위의 문서. 끌어 고르면 '이 부분 고치기'와 '복사'가 뜬다. `onQuote`가 `nil`이면 '복사'만 뜬다.
struct ArtifactDocumentView: View {
    let markdown: String
    var zoom = 100
    var onQuote: ((String) -> Void)?

    var body: some View { Text(markdown) }
}

/// 이미 만들어진 서식 글을 같은 종이에 보인다(비교 화면).
struct ArtifactAttributedView: View {
    let text: NSAttributedString
    var zoom = 100

    var body: some View { Text(AttributedString(text)) }
}

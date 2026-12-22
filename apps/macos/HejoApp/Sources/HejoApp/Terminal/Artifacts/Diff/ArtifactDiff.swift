import HejoCore
import SwiftUI

struct ArtifactDiffCount: Equatable, Sendable {
    var added = 0
    var removed = 0
}

/// 두 판의 비교 계산.
enum ArtifactDiff {
    static func count(kind: ArtifactKind, old: String, new: String) -> ArtifactDiffCount { .init() }
}

/// 비교 화면. 문서와 표는 종이에, 웹페이지와 그림은 코드로 보인다.
struct ArtifactDiffView: View {
    let kind: ArtifactKind
    let old: String
    let new: String
    var zoom = 100

    var body: some View { Text(new) }
}

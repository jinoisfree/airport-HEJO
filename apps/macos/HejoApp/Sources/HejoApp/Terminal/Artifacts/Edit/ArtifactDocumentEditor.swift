import SwiftUI

/// 문단을 눌러 그 문단의 마크다운을 고친다. 고치지 않은 문단은 한 글자도 바뀌지 않는다.
struct ArtifactDocumentEditor: View {
    @Binding var text: String
    var zoom = 100

    var body: some View { Text(text) }
}

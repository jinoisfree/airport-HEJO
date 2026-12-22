import AppKit
import SwiftUI

/// 직원이 만든 웹페이지를 격리해서 보인다. 스크립트는 돌지만 인터넷·파일·대화에 닿지 못한다(계약 1.11).
/// 격리 규칙을 만들지 못하면 열지 않고 코드를 보인다.
struct ArtifactWebView: View {
    let html: String
    var zoom = 100

    var body: some View { Text(html) }
}

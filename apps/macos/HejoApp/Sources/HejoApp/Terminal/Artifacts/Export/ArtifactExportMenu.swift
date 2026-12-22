import HejoCore
import SwiftUI

/// '내보내기' 차림표의 내용. `Menu`나 오른쪽 클릭 메뉴 안에 넣는다. 결과와 실패는 `model.notice`로 알린다.
struct ArtifactExportMenu: View {
    let artifact: Artifact
    /// `nil`이면 최신 판.
    var version: Int?
    let model: any ArtifactScreenModel

    var body: some View { EmptyView() }
}

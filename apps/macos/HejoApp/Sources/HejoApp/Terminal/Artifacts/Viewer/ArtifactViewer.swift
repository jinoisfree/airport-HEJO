import HejoCore
import SwiftUI

/// 결과물 하나를 열어 보는 화면. 오른쪽 '대화' 탭에는 `chat`이 들어간다.
struct ArtifactViewer<Chat: View>: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    @ViewBuilder let chat: () -> Chat

    var body: some View { EmptyView() }
}

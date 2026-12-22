import HejoCore
import SwiftUI

/// 왼쪽: GATES, 묶음, 모아 보기.
struct ArtifactSidebar: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View { EmptyView() }
}

/// 목록 위: 제목, 검색칸, 새로 만들기, 종류 탭, 정렬, 선택, 보기 전환.
struct ArtifactToolbar: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View { EmptyView() }
}

/// 고르는 중에 아래에 뜨는 막대. 고르는 중이 아니면 아무것도 그리지 않는다.
struct ArtifactSelectionBar: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View { EmptyView() }
}

/// `state.dialog`에 맞는 창을 화면 가운데에 띄운다. 없으면 아무것도 그리지 않는다.
struct ArtifactDialogs: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View { EmptyView() }
}

/// 결과물 하나의 메뉴(카드의 `···`와 오른쪽 클릭, 열어 보기의 `···`).
struct ArtifactItemMenu: View {
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    /// 열어 보기 화면에서는 '열기'와 '내보내기'를 뺀다.
    var inViewer = false

    var body: some View { EmptyView() }
}

/// '묶음에 넣기' 차림표의 내용.
struct ArtifactCollectionMenu: View {
    let ids: [String]
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View { EmptyView() }
}

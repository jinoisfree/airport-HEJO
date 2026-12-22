import SwiftUI

/// 채팅 속 결과물 칩. 웹 보기를 쓰지 않는다. `open`이 `nil`이면 누를 수 없다.
struct ArtifactChip: View {
    let chip: ArtifactChipModel
    var open: ((_ artifactID: String, _ version: Int) -> Void)?

    var body: some View { Text(chip.title) }
}

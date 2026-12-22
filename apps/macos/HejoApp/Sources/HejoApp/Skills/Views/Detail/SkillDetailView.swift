// 오른쪽 상세(너비 392). 뼈대: V2 갈래가 채운다.
import SwiftUI

struct SkillDetailView: View {
    let state: SkillDetailState
    let send: SkillSend
    var body: some View { Text(state.item.title) }
}

// 새로 만들기·고치기·가르치기 창. 뼈대: V3 갈래가 채운다.
import SwiftUI

struct SkillEditorSheet: View {
    let state: SkillSheetState
    let send: SkillSend
    var body: some View { Text(state.staffName) }
}

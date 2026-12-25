import SwiftUI

/// 새 예약·고치기의 다섯 칸 창. 쓰는 글은 이 화면이 들고 있다. `state.session`이 바뀌면 새로 만든다.
struct ScheduleEditorView: View {
    let state: ScheduleEditorState
    let staff: [ScheduleStaff]
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { Color.clear }
}

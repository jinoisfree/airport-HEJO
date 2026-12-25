import SwiftUI

/// 위쪽 안내판: 다음 실행과 오늘의 실행들.
struct ScheduleBoardView: View {
    let state: ScheduleBoardState
    let now: Date
    let selected: ScheduleID?
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { EmptyView() }
}

import SwiftUI

/// 주간 탭.
struct ScheduleWeekView: View {
    let state: ScheduleWeekState
    let selected: ScheduleID?
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { Color.clear }
}

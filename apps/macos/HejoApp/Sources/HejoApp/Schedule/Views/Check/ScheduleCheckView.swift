import SwiftUI

/// 점검 탭의 왼쪽.
struct ScheduleCheckView: View {
    let state: ScheduleCheckState
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { Color.clear }
}

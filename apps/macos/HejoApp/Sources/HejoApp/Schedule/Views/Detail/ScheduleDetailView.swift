import SwiftUI

/// 오른쪽 상세(392pt 카드의 안쪽).
struct ScheduleDetailView: View {
    let state: ScheduleDetailState
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { Color.clear }
}

import SwiftUI

/// 예약이 하나도 없을 때. 견본 문장을 누르면 채워진 창이 열린다.
struct ScheduleEmptyView: View {
    let staff: [ScheduleStaff]
    let canChange: Bool
    let send: ScheduleSend

    var body: some View { Color.clear }
}

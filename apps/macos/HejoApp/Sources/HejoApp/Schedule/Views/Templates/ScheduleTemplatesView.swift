import SwiftUI

/// 견본 탭: 왼쪽 목록과 오른쪽 빈칸(392pt 카드)을 함께 그린다.
struct ScheduleTemplatesView: View {
    let state: ScheduleTemplatesState
    let query: String
    let staff: [ScheduleStaff]
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { Color.clear }
}

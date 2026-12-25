import SwiftUI

/// 목록 탭.
struct ScheduleListView: View {
    let state: ScheduleListState
    let now: Date
    let selected: ScheduleID?
    /// 거짓이면 바꾸는 단추를 잠근다.
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View { Color.clear }
}

import SwiftUI

struct RecallAutomationView: View {
    @ObservedObject var model: ControlRoomSettingsModel

    var body: some View {
        DisclosureGroup("기기와 내보내기 알림") {
            RecallDeviceView(model: model)
            RecallMailView()
        }
        DisclosureGroup("암호화한 iCloud 복구본") {
            RecallCloudView()
        }
    }
}

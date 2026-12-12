// 정보 탭의 '업데이트' 구역: 상태 줄, 자동 업데이트 켬/끔, 업데이트 확인·지금 업데이트, 서명한 곳을 확인하지 않는 설치의 안내.
import SwiftUI

struct AppUpdateSection: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Section("업데이트") {
            LabeledContent("상태", value: updater.state.statusText)
            if let detail = updater.state.detailText {
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Toggle("자동 업데이트", isOn: Binding(get: { updater.isAutomatic }, set: { updater.setAutomatic($0) }))
                .disabled(updater.state == .developmentBuild)
            Text(updater.isAutomatic
                 ? "새 버전을 알아서 받아 두고, 터미널 창이 닫혀 있을 때 설치해요."
                 : "새 버전이 있으면 알려만 줘요. '지금 업데이트'를 누르면 받아서 설치해요.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("업데이트 확인") { updater.checkNow() }.disabled(!updater.state.canCheck)
                if updater.state.canUpdateNow {
                    Button("지금 업데이트") { updater.updateNow() }
                }
            }
            if let result = updater.lastResult { Text(result).font(.caption).foregroundStyle(.secondary) }
            if let caption = updater.signerCaption { Text(caption).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

// HEJO v1 7단계 신규(갈래 S). 알림 탭(S10–S12). 권한 요청·거부면 시스템 설정 열기, 종류별 켜기·표시 방식·소리.
import Foundation

@MainActor
final class NotificationSettingsModel: ObservableObject {
    let store: SettingsStore
    private let notifications: any NotificationControlling
    @Published private(set) var authorization: NotificationAuthorization = .notDetermined

    init(store: SettingsStore, notifications: any NotificationControlling) {
        self.store = store
        self.notifications = notifications
    }

    func refresh() async { authorization = await notifications.authorizationStatus() }

    /// S10 알림 허용. 아직 묻지 않았으면 권한을 요청한다. 거부 상태에서는 요청해도 창이 뜨지 않으므로 시스템 설정을 연다.
    func requestPermission() async {
        let current = await notifications.authorizationStatus()
        switch current {
        case .notDetermined: authorization = await notifications.requestAuthorization()
        case .denied: authorization = current; notifications.openSystemSettings()
        case .authorized, .unavailable: authorization = current
        }
    }

    func openSystemSettings() { notifications.openSystemSettings() }

    func setKind(_ kind: NotificationKind, enabled: Bool) {
        store.setNotifies(enabled, for: kind)
        objectWillChange.send()
    }
    func setDisplay(_ display: NotificationDisplay) { store.notificationDisplay = display; objectWillChange.send() }
    func setSound(_ on: Bool) { store.notificationSound = on; objectWillChange.send() }

    var statusText: String {
        switch authorization {
        case .notDetermined: return "아직 허용하지 않았어요."
        case .denied: return "시스템 설정에서 꺼져 있어요."
        case .authorized: return "허용됨"
        case .unavailable(let reason): return reason
        }
    }
}

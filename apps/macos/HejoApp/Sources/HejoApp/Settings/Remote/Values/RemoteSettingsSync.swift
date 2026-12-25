import Foundation
import HejoCore

/// 서버가 바라는 값을 받아 적용하고 결과를 보고한다(계약 6절 **맥 앱 설정**).
@MainActor
final class RemoteSettingsSync {
    private let client: @MainActor () -> PluginClient?
    private let server: @MainActor () -> String?
    private let values: any RemoteValuing
    private let actions: any RemoteActing
    private let defaults: UserDefaults

    init(
        client: @escaping @MainActor () -> PluginClient?, server: @escaping @MainActor () -> String?,
        values: any RemoteValuing, actions: any RemoteActing, defaults: UserDefaults = .standard
    ) {
        self.client = client
        self.server = server
        self.values = values
        self.actions = actions
        self.defaults = defaults
    }

    /// 서버에 연결됐거나(`true`) 끊겼다(`false`). 같은 값으로 여러 번 불릴 수 있다.
    func connectionChanged(connected: Bool) {}
    /// 연결된 서버의 이벤트.
    func handle(_ event: HejoEvent) {}
    /// 앱이 앞으로 왔다.
    func appBecameActive() {}
}

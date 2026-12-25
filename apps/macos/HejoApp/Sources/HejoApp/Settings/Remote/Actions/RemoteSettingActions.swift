import Foundation
import HejoCore

/// 이 맥에서만 하는 실행(서버 추가·전환·빼기, 로그아웃, 업데이트 설치)과 설정 화면 열기.
@MainActor
final class RemoteSettingActions: RemoteActing {
    private let context: SettingsContext
    private let openScreen: @MainActor (SettingsAnchor) -> Void
    private let defaults: UserDefaults

    init(
        context: SettingsContext, openScreen: @escaping @MainActor (SettingsAnchor) -> Void,
        defaults: UserDefaults = .standard
    ) {
        self.context = context
        self.openScreen = openScreen
        self.defaults = defaults
    }

    let keys: Set<String> = ["app.server_add", "app.server_switch", "app.server_remove", "app.logout", "app.update"]
    func run(key: String, value: JSONValue, revision: Int, server: String) async -> RemoteOutcome? {
        .failed("이 앱에서 할 수 없는 일입니다.")
    }
    func settled(server: String) -> [AppSettingsReport.Result] { [] }
    func open(screen: String) -> Bool { false }
}

import Observation

/// 창은 앱이 소유한다. 설정에서 서버 전환을 위해 터미널 모델을 참조하므로 역참조는 약하게 둔다.
@MainActor @Observable
final class TerminalNavigation {
    weak var context: SettingsContext?
    private(set) var showingSettings = false
    @ObservationIgnored var prepareSettings: () -> Bool = { true }
    @ObservationIgnored var clearFocus: () -> Void = {}

    func openSettings(_ tab: SettingsTab? = nil) {
        guard let context, prepareSettings() else { return }
        clearFocus()
        context.navigation.select(tab ?? context.navigation.selected)
        showingSettings = true
        Task { await context.refreshAll() }
    }

    func showChat() {
        clearFocus()
        showingSettings = false
    }

    func settingsVisible(terminalVisible: Bool) -> Bool {
        terminalVisible && showingSettings
    }
}

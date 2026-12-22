import Observation

/// 창은 앱이 소유한다. 설정에서 서버 전환을 위해 터미널 모델을 참조하므로 역참조는 약하게 둔다.
@MainActor @Observable
final class TerminalNavigation {
    weak var context: SettingsContext?
    private(set) var showingSettings = false
    private(set) var showingArtifacts = false
    @ObservationIgnored var prepareSettings: () -> Bool = { true }
    @ObservationIgnored var clearFocus: () -> Void = {}

    func openSettings(_ tab: SettingsTab? = nil, target: SettingsAnchor? = nil) {
        guard let context, prepareSettings() else { return }
        clearFocus()
        context.navigation.select(tab ?? context.navigation.selected, target: target)
        showingArtifacts = false
        showingSettings = true
        Task { await context.refreshAll() }
    }

    /// 개발실(설정 > 에이전트 > AI 개발실)을 연다. "개발실에 맡기기"가 초안을 둔 뒤 부른다.
    func openStudioDevelopment() {
        guard let context, prepareSettings() else { return }
        clearFocus()
        context.navigation.select(.agents, target: .studioDevelopment)
        showingArtifacts = false
        showingSettings = true
        Task { await context.refreshAll() }
    }

    func showChat() {
        clearFocus()
        showingSettings = false
        showingArtifacts = false
    }

    func showArtifacts() {
        clearFocus()
        showingSettings = false
        showingArtifacts = true
    }

    func settingsVisible(terminalVisible: Bool) -> Bool {
        terminalVisible && showingSettings
    }
}

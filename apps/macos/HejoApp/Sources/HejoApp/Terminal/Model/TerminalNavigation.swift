import Observation

/// 창은 앱이 소유한다. 설정에서 서버 전환을 위해 터미널 모델을 참조하므로 역참조는 약하게 둔다.
@MainActor @Observable
final class TerminalNavigation {
    /// 채팅 자리에 보이는 화면. 값이 하나라 둘이 함께 켜지지 않는다. 금융 창은 채팅 상태에서만 뜬다.
    enum Screen { case chat, settings, artifacts, schedule, skills }

    weak var context: SettingsContext?
    private(set) var screen = Screen.chat
    var showingSettings: Bool { screen == .settings }
    var showingArtifacts: Bool { screen == .artifacts }
    var showingSchedule: Bool { screen == .schedule }
    var showingSkillMarket: Bool { screen == .skills }
    @ObservationIgnored var prepareSettings: () -> Bool = { true }
    @ObservationIgnored var clearFocus: () -> Void = {}
    /// 보던 화면을 떠나도 되면 받은 일을 한다. 스킬·예약에서 쓰던 글을 묻고 아티팩트·예약에 들어오기 전 대화로 되돌리는 일은 모델이 건다.
    @ObservationIgnored var leave: @MainActor (@escaping @MainActor () -> Void) -> Void = { $0() }

    func openSettings(_ tab: SettingsTab? = nil, target: SettingsAnchor? = nil) {
        // 묻는 창이 가려진 창에 뜨지 않게 창부터 보인다.
        guard let context, prepareSettings() else { return }
        leave { [self] in
            context.navigation.select(tab ?? context.navigation.selected, target: target)
            show(.settings)
            Task { await context.refreshAll() }
        }
    }

    /// 개발실(설정 > 에이전트 > AI 개발실)을 연다. "개발실에 맡기기"가 초안을 둔 뒤 부른다.
    func openStudioDevelopment() { openSettings(.agents, target: .studioDevelopment) }

    func showChat() { show(.chat) }

    /// 묻지 않고 바꾼다. 다른 화면에서 넘어올 때는 `leave` 안에서 부른다.
    func show(_ screen: Screen) {
        clearFocus()
        self.screen = screen
    }

    func settingsVisible(terminalVisible: Bool) -> Bool {
        terminalVisible && showingSettings
    }
}

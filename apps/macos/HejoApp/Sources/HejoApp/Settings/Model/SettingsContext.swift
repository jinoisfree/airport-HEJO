// HEJO v1 7단계 신규(갈래 S). 설정 창이 쓰는 모델 묶음. `App/`가 `SettingsEnvironment`를 채워 만든다.
import AppKit
import Combine
import Foundation
import HejoCore

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published private(set) var selected: SettingsTab = .chat
    @Published var target: SettingsAnchor?
    @Published var query = ""
    @Published private(set) var revision = 0
    var closeTerminal: () -> Void = {}
    var quit: () -> Void = {}

    func select(_ tab: SettingsTab, target: SettingsAnchor? = nil) {
        query = ""
        selected = tab == .safety ? .agents : tab
        self.target = tab == .safety ? .approval : target
        revision += 1
    }
}

/// `App/`가 연결해 주는 바깥 의존. 시험은 모의로 채운다.
@MainActor
struct SettingsEnvironment {
    var store: SettingsStore
    var services: SettingsServices
    var api: any SettingsServerAPI
    var switching: any ConnectionSwitching
    var credentialStoreFor: @Sendable (ConnectionTarget) -> any CredentialStore
    var petSettings: PetSettings
    var onPetAction: ((PetAction) -> Void)?
    var onPetChange: (() -> Void)?
    var threeTapStatus: () -> (unavailable: Bool, text: String) = { (false, "") }
    /// 전역 단축키·상태 막대가 터미널을 여닫을 때 부른다.
    var toggleTerminal: @MainActor () -> Void
    /// 이 Mac의 홈 폴더(기본: 실제 홈). 시험은 가짜 값을 넣는다.
    var homeDirectory: @MainActor () -> String = { NSHomeDirectory() }
    var appInfo: AppInfo = .current()
    /// 말풍선·앱 안 표시로 보낼 알림을 받는다.
    var showInApp: @MainActor (NotificationNotice, NotificationRoute) -> Void = { _, _ in }
    var onTopicRestored: (@MainActor (ArchivedTopic) -> Void)?
    var onMotionChange: (@MainActor (Bool) -> Void)?
    var onMenuBarChange: (@MainActor (Bool) -> Void)?
    var systemReduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// 앱 자체 업데이트. 제공하지 않는 빌드에서는 사용 불가 안내를 표시한다.
    var updater: AppUpdater?
    var studioConsentProvider: (@MainActor () -> StudioConsentSession?)? = nil
}

@MainActor
final class SettingsContext {
    let store: SettingsStore
    let navigation = SettingsNavigation()
    let employeeActivity = EmployeeSettingsActivity()
    let general: GeneralSettingsModel
    let connection: ConnectionSettingsModel
    let notifications: NotificationSettingsModel
    let pet: PetSettingsModel
    let agents: AgentSettingsModel
    let hire: AgentHireModel
    let projects: ProjectSettingsModel
    let chat: ChatSettingsModel
    let about: AboutModel
    let updater: AppUpdater?
    let notificationDispatcher: NotificationDispatcher

    init(_ environment: SettingsEnvironment) {
        let store = environment.store
        self.store = store
        let general = GeneralSettingsModel(
            store: store, services: environment.services, toggleTerminal: environment.toggleTerminal,
            systemReduceMotion: environment.systemReduceMotion)
        general.onMotionChange = environment.onMotionChange
        general.onMenuBarChange = environment.onMenuBarChange
        self.general = general
        let connection = ConnectionSettingsModel(
            store: store, switching: environment.switching, api: environment.api,
            credentialStoreFor: environment.credentialStoreFor)
        self.connection = connection
        notifications = NotificationSettingsModel(store: store, notifications: environment.services.notifications)
        pet = PetSettingsModel(
            settings: environment.petSettings, onAction: environment.onPetAction, onChange: environment.onPetChange,
            threeTapStatus: environment.threeTapStatus)
        let agents = AgentSettingsModel(api: environment.api, confirmation: environment.services.confirmation,
                                        studioConsentProvider: environment.studioConsentProvider)
        self.agents = agents
        agents.studioPreferences = store.chat
        connection.$activeAddress.removeDuplicates().dropFirst()
            .map { _ in UUID() }.assign(to: &agents.$studioServerGeneration)
        hire = AgentHireModel(api: environment.api, agents: agents)
        let projects = ProjectSettingsModel(api: environment.api, homeDirectory: { [connection] in
            connection.activeIsThisMac ? environment.homeDirectory() : nil
        })
        projects.onTopicRestored = environment.onTopicRestored
        self.projects = projects
        chat = ChatSettingsModel(api: environment.api)
        about = AboutModel(
            info: environment.appInfo, store: store, connection: connection, general: general,
            clipboard: environment.services.clipboard, revealer: environment.services.revealer)
        updater = environment.updater
        notificationDispatcher = NotificationDispatcher(
            store: store, notifications: environment.services.notifications, activity: environment.services.activity,
            showInApp: environment.showInApp)
    }

    /// 창을 열 때 서버·권한 상태를 새로 읽는다.
    func refreshAll() async {
        general.refreshLoginItem()
        await notifications.refresh()
        await connection.refreshStatus()
    }
}

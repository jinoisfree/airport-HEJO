// HEJO v1 7단계 신규(갈래 S). 설정 창이 쓰는 모델 묶음. `App/`가 `SettingsEnvironment`를 채워 만든다.
import AppKit
import Combine
import Foundation
import HejoCore
import SwiftUI

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published private(set) var selected: SettingsTab = .chat
    @Published var target: SettingsAnchor?
    @Published var query = ""
    @Published private(set) var revision = 0
    var closeTerminal: () -> Void = {}
    var quit: () -> Void = {}
    /// 설정 > 관제실의 '관제 기록부 열기'. 설정의 관제 기록부 탭(헤드 기억 화면)을 연다.
    /// `App/`(또는 터미널 창의 `bindSettings`)가 `TerminalModel.openHeadMemory()`로 잇는다. 잇기 전에는 아무것도 하지 않는다.
    var openHeadMemory: () -> Void = {}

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
    /// 이 Mac의 승인 열쇠. 시험은 실제 보안 칩과 키체인을 쓰지 않게 비워 두거나 소프트웨어 열쇠를 넣는다.
    var studioSigner: StudioConsentSigner?
    /// 이 Mac의 통화 설정. `App/`는 통화 모델과 같은 것을 넣는다.
    var voicePreferences = VoicePreferences()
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
    /// 설정 > 관제실과 직원 탭의 '관제탑 관리'·'고용 템플릿'이 함께 쓰는 서버 상태.
    let controlRoom: ControlRoomSettingsModel
    /// 설정 > 펫의 '관제실 칸'(이 Mac 설정).
    let controlRoomBox: ControlRoomBoxSettingsModel
    /// 설정 > 관제실의 '음성대화'.
    let voice: VoiceSettingsModel
    private var voiceWatches: Set<AnyCancellable> = []
    let chat: ChatSettingsModel
    let about: AboutModel
    let updater: AppUpdater?
    let notificationDispatcher: NotificationDispatcher
    /// 설정 > 금고가 보이는 금고 세션. 터미널 모델이 소유하고 `App/`가 잇는다. 잇기 전(시험·연결 전)에는 로그인 안내를 보인다.
    var vault: VaultSession?
    /// 설정 > 금고 머리의 안내문과 **승인 요청 · 기기 관리** 버튼. 터미널 창의 `bindSettings`가 잇는다. 잇기 전에는 버튼이 꺼져 있다.
    var vaultApprovals: (@MainActor () -> AnyView)?
    /// 설정 > 관제 기록부의 화면. 터미널 창의 `bindSettings`가 잇는다. 잇기 전에는 탭이 안내만 보인다.
    var headMemoryPanel: (@MainActor () -> AnyView)?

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
                                        studioSigner: environment.studioSigner)
        self.agents = agents
        agents.studioPreferences = store.chat
        connection.$activeAddress.removeDuplicates().dropFirst()
            .handleEvents(receiveOutput: { [weak agents] _ in agents?.dropStudioWork() })
            .map { _ in UUID() }.assign(to: &agents.$studioServerGeneration)
        hire = AgentHireModel(api: environment.api, agents: agents)
        let projects = ProjectSettingsModel(api: environment.api, homeDirectory: { [connection] in
            connection.activeIsThisMac ? environment.homeDirectory() : nil
        })
        projects.onTopicRestored = environment.onTopicRestored
        self.projects = projects
        let controlRoom = ControlRoomSettingsModel(api: environment.api, confirmation: environment.services.confirmation)
        self.controlRoom = controlRoom
        controlRoomBox = ControlRoomBoxSettingsModel(store: store)
        let voice = VoiceSettingsModel(
            api: environment.api, confirmation: environment.services.confirmation, preferences: environment.voicePreferences)
        self.voice = voice
        chat = ChatSettingsModel(api: environment.api)
        about = AboutModel(
            info: environment.appInfo, store: store, connection: connection, general: general,
            clipboard: environment.services.clipboard, revealer: environment.services.revealer)
        updater = environment.updater
        notificationDispatcher = NotificationDispatcher(
            store: store, notifications: environment.services.notifications, activity: environment.services.activity,
            showInApp: environment.showInApp)
        // 음성대화 값은 서버와 헤드에 딸려 있어 둘 중 하나가 바뀌면 이전 값을 버리고 다시 읽는다.
        connection.$activeAddress.removeDuplicates().dropFirst()
            .sink { [weak voice] _ in voice?.connectionChanged() }.store(in: &voiceWatches)
        controlRoom.$head.map { $0?.profile }.removeDuplicates()
            .sink { [weak voice] in voice?.headChanged(to: $0) }.store(in: &voiceWatches)
    }

    /// 창을 열 때 서버·권한 상태를 새로 읽는다.
    func refreshAll() async {
        general.refreshLoginItem()
        await notifications.refresh()
        await connection.refreshStatus()
    }
}

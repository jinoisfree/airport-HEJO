// 메뉴 막대 아이콘과 창·펫·설정 창 컨트롤러 연결(공유 파일, 구현 담당만 수정).
// 펫은 터미널 창의 공개 메서드(보이기·숨기기·프레임·화면 캡처)와 터미널 상태 모델만 쓴다.
// 설정 창(7단계)은 시스템 서비스·서버 어댑터·서버 전환을 여기서 채워 `SettingsEnvironment`로 넘긴다.
import AppKit
import HejoCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminal: TerminalWindowController?
    private var deviceCoordinator: DeviceCoordinator?
    private var activityPanel: DeviceActivityPanel?
    private var pet: PetController?
    private var settingsContext: SettingsContext?
    /// 헤드가 바꾼 이 맥의 설정을 받아 적용하고 보고한다.
    private var remoteSettings: RemoteSettingsSync?
    private var updater: AppUpdater?
    private var updateMenu: UpdateMenuItems?
    private var statusItem: (any StatusItemControlling)?
    /// 메뉴 막대에 보인 통화 상태(음소거 여부, 통화가 아니면 `nil`). 같으면 다시 그리지 않아 열린 메뉴의 항목이 바뀌지 않는다.
    private var shownCall: Bool?
    /// 연결되기 전에 누른 알림의 주제.
    private var pressedTopicID: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 표준 편집 단축키(⌘C·⌘V 등)를 글 입력 칸에 전달할 주 메뉴. 메뉴 막대에는 보이지 않는다.
        MainMenu.install(on: NSApplication.shared)
        RecallCloudController.shared.start()
        // 서버 주소는 UserDefaults, 인증 정보는 주소마다 따로 키체인에 둔다(다른 서버로 옮겨도 쿠키가 새 서버로 가지 않는다).
        let credentialStoreFor: @Sendable (ConnectionTarget) -> any CredentialStore = {
            KeychainCredentialStore(account: ConnectorProvider.keychainAccount(for: $0))
        }
        let connections = ConnectorProvider(addressStore: UserDefaultsAddressStore(), credentialStoreFor: credentialStoreFor)
        // 이 맥의 승인 열쇠. 말로 지시한 푸시의 자동 서명과 설정·AI 개발실의 최종 버튼이 함께 쓴다.
        let studioSigner = StudioConsentSigner(keys: StudioEnclaveKeyStore())
        var dependencies = TerminalDependencies(connections: connections)
        dependencies.pushSigning = ApprovalSigning(signer: studioSigner)
        let terminal = TerminalWindowController(dependencies: dependencies)
        self.terminal = terminal

        // 펫 그림을 읽지 못해도(번들 문제) 터미널과 메뉴 막대는 그대로 동작한다.
        do {
            let pet = try PetController(terminal: terminal)
            pet.show()
            pet.startThreeTap()
            self.pet = pet
        } catch {
            NSLog("펫을 시작하지 못했다: \(error)")
        }

        pet?.voiceCalling = terminal.model.voiceCall

        // 설정 창: 시스템 기능은 `SettingsServices.system`, 서버 호출은 지금 연결의 `PluginClient`로 간다.
        let model = terminal.model
        // 서버 연결이나 직원 활성화 여부와 무관하게 이전 실행의 잔여물을 확인한다.
        _ = DeviceCleanup.recover()
        let coordinator = DeviceCoordinator(ui: .shared)
        coordinator.start { [weak model] in model?.pluginClient }
        deviceCoordinator = coordinator
        if let pet = self.pet {
            activityPanel = DeviceActivityPanel(pet: pet.panel) { [weak pet, weak model] in
                pet?.openTerminal()
                guard model?.ensureFullMode() == true else { return }
                if let topic = DeviceActivityModel.shared.request?.topicID {
                    Task { await model?.openTopic(id: topic) }
                }
            }
        }
        let api = PluginSettingsAPI(
            plugin: { await MainActor.run { model.pluginClient } },
            hermesStatus: { await MainActor.run { model.connectedStatus } },
            financeProjectID: { await MainActor.run { model.financeProject?.id } })
        let pet = self.pet
        // 앱 자체 업데이트(정보 탭·메뉴 막대). 터미널의 연결·창·보내기 상태를 보고 확인·받기·설치한다.
        let store = model.settingsStore
        let updater = AppUpdater.live(store: store, logFolder: AppInfo.defaultLogFolder)
        self.updater = updater
        updateMenu = UpdateMenuItems(updater: updater)
        // 알림과 개발실은 창이 열려 있는지가 아니라 사용자가 보고 있는지를 물어 알림을 줄인다.
        let presentation = model.presentation
        let terminalSeen: @MainActor () -> Bool = { presentation.windowSeen() }
        StudioSystemAttentionNotifier.windowSeen = terminalSeen
        let environment = SettingsEnvironment(
            store: store,
            services: SettingsServices.system(
                makeStatusMenu: { [weak self] in self?.makeStatusMenu() ?? NSMenu() }, terminalSeen: terminalSeen),
            api: api,
            switching: TerminalConnectionSwitcher(model: model, openTerminal: { [weak terminal] in
                terminal?.model.navigation.showChat()
                terminal?.show(makeKey: true)
            }),
            credentialStoreFor: credentialStoreFor,
            petSettings: pet?.settings ?? PetSettings(),
            onPetAction: { pet?.runner.dispatch($0) },
            onPetChange: { pet?.applySettings() },
            threeTapStatus: { pet.map { ($0.threeTap.unavailable, $0.threeTap.statusText) } ?? (true, "") },
            toggleTerminal: { [weak self] in self?.toggleTerminal() },
            showInApp: { [weak pet] notice, route in
                guard route == .petBubble else { return }
                pet?.showNotice(id: notice.id, title: notice.title, body: notice.body)
            },
            onMotionChange: nil,
            onMenuBarChange: nil,
            updater: updater,
            studioSigner: studioSigner,
            voicePreferences: model.voicePreferences)
        // 대상 저장소의 실제 이름은 관리자 소유 정책 파일에서만 읽는다. 없으면 게시 동작이 사유와 함께 막힌다.
        StudioTargets.configure(StudioPolicyTargetDirectory(file: URL(fileURLWithPath:
            "/private/var/db/hejo-studio/\(geteuid())/Targets/targets.json")))
        let context = SettingsContext(environment)
        settingsContext = context
        // 설정 > 금고 탭은 터미널 모델의 금고 세션(연결·헤드·화면 잠금 상태)을 그대로 쓴다.
        context.vault = model.vault
        terminal.bindSettings(context, open: { [weak pet] in pet?.openTerminal() })
        context.voice.onTurnedOff = { [weak model] in model?.voiceCall.voiceTurnedOff() }
        context.navigation.quit = { NSApp.terminate(nil) }
        context.agents.openStudioDevices = { [weak model] in model?.navigation.openSettings(.agents, target: .studioDevices) }
        pet?.onOpenSettings = { [weak model] tab in model?.navigation.openSettings(tab) }
        model.onOpenSettings = { [weak model] tab in
            model?.navigation.openSettings(SettingsTab(rawValue: tab) ?? .agents)
        }
        var movePet: (@MainActor (CGPoint) -> Void)?
        if let pet { movePet = { [weak pet] point in pet?.movePet(to: point) } }
        remoteSettings = RemoteSettingsSync(
            client: { [weak model] in model?.pluginClient }, server: { [weak model] in model?.currentAddress },
            values: RemoteSettingValues(context: context, movePet: movePet),
            actions: RemoteSettingActions(context: context, openScreen: { [weak terminal, weak pet, weak model] anchor in
                if let pet { pet.openTerminal() } else { terminal?.show(makeKey: true) }
                model?.navigation.openSettings(anchor.tab, target: anchor)
            }))
        connectNotifications(environment.services.notifications, dispatcher: context.notificationDispatcher)
        updater.attach(terminal: terminal, pet: pet, settingsVisible: { [weak terminal] in
            guard let terminal else { return false }
            return terminal.model.presentation.mode == .full && terminal.model.navigation.settingsVisible(terminalVisible: terminal.isVisible)
        })
        self.statusItem = environment.services.statusItem
        followVoiceCall()
        // 메뉴 막대 아이콘(보임/숨김), 전역 단축키, 로그인 항목, 테마 등 저장된 설정을 시작할 때 한 번 적용한다.
        context.general.applyAtLaunch()
    }

    /// 시험용: 앱 시작(키체인·설정 창·상태 막대) 없이 이미 만든 터미널 창과 펫을 잇는다.
    func attachForTesting(terminal: TerminalWindowController, pet: PetController?) {
        self.terminal = terminal
        self.pet = pet
    }

    /// 이미 켜진 앱을 Finder·Dock에서 다시 열었을 때. 가려지거나 최소화된 창은 앞으로 가져오고, 나머지는 기본 동작에 맡긴다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let terminal else { return true }
        terminal.refreshWindowState()
        switch terminal.windowState {
        case .covered, .minimized:
            if let pet { pet.openTerminal() } else { terminal.show(makeKey: true) }
            return false
        case .closed, .front:
            return true
        }
    }

    /// 연결된 서버의 이벤트를 알림 정책으로 보내고(허락·질문·완료·실패), 시스템 알림을 누르면 터미널에서 그 주제를 연다.
    func connectNotifications(_ notifications: any NotificationControlling, dispatcher: NotificationDispatcher) {
        guard let model = terminal?.model else { return }
        model.onEvent = { [weak self, weak model, weak dispatcher] event in
            self?.remoteSettings?.handle(event)
            let connection = model?.pluginClient?.connectionID
            dispatcher?.connectionChanged(to: connection)
            Task { [weak model, weak dispatcher] in
                // 처리하기 전에 연결이 바뀌었으면 이전 연결의 이벤트다.
                guard model?.pluginClient?.connectionID == connection else { return }
                await dispatcher?.handle(event)
            }
        }
        followConnection(of: model, dispatcher: dispatcher)
        notifications.onSelect { [weak self] topicID in
            guard let self, let terminal = self.terminal else { return }
            if let pet = self.pet { pet.openTerminal() } else { terminal.show(makeKey: true) }
            self.pressedTopicID = topicID
            self.openPressedTopic(terminal.model)
        }
    }

    /// 누른 알림의 주제를 연다. 알림을 눌러 앱이 켜졌거나 연결 중이면 연결된 뒤에 연다.
    private func openPressedTopic(_ model: TerminalModel) {
        guard model.phase.isConnected, let topicID = pressedTopicID else { return }
        pressedTopicID = nil
        Task { await model.openTopic(id: topicID) }
    }

    /// 연결이 끊기거나 로그인이 풀리면 다음 이벤트를 기다리지 않고 알림 쪽에 알린다.
    private func followConnection(of model: TerminalModel, dispatcher: NotificationDispatcher) {
        let connected = withObservationTracking {
            model.phase.isConnected
        } onChange: { [weak self, weak model, weak dispatcher] in
            Task { @MainActor [weak self, weak model, weak dispatcher] in
                guard let self, let model, let dispatcher else { return }
                self.followConnection(of: model, dispatcher: dispatcher)
            }
        }
        dispatcher.connectionChanged(to: connected ? model.pluginClient?.connectionID : nil)
        remoteSettings?.connectionChanged(connected: connected)
        openPressedTopic(model)
    }

    func applicationDidBecomeActive(_ notification: Notification) { remoteSettings?.appBecameActive() }

    func applicationWillTerminate(_ notification: Notification) {
        terminal?.model.voiceCall.shutDown()
        deviceCoordinator?.shutdown()
        activityPanel?.tearDown()
        pet?.tearDown()
        // 작업 VM 헬퍼를 남기지 않는다. 종료 처리는 정해진 유예 안에서 끝난다.
        let done = DispatchSemaphore(value: 0)
        // 주 스레드가 기다리는 동안에도 끝나도록 주 행위자를 거치지 않고 등록부에서 바로 끝낸다.
        let registry = StudioDevelopmentHost.registry
        Task.detached { await registry.stopAll(); done.signal() }
        _ = done.wait(timeout: .now() + 15)
    }

    /// 상태 막대 메뉴. 제목·단축키·동작은 `MenuBarCommand`·`MenuBarRouter`(M1)가 한곳에서 정하고, 설정 창 진입점을 하나 더 둔다.
    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        for command in MenuBarCommand.allCases {
            if command == .quit {
                updateMenu?.addItems(to: menu)
                let vault = NSMenuItem(title: Self.vaultMenuTitle, action: #selector(openVault), keyEquivalent: "")
                vault.target = self
                menu.addItem(vault)
                let settings = NSMenuItem(title: "설정…", action: #selector(openSettings), keyEquivalent: "")
                settings.target = self
                menu.addItem(settings)
                menu.addItem(.separator())
            }
            let menuItem = NSMenuItem(title: command.title, action: #selector(menuCommand(_:)), keyEquivalent: command.keyEquivalent)
            menuItem.target = self
            menuItem.representedObject = command.rawValue
            menu.addItem(menuItem)
        }
        return menu
    }

    /// 통화 중이면 메뉴 막대에 빨간 마이크와 끊기·음소거 항목을 보인다. 터미널을 닫아 두어도 마이크가 켜진 것을 알 수 있다.
    private func followVoiceCall() {
        guard let call = terminal?.model.voiceCall else { return }
        let shown: Bool? = withObservationTracking {
            call.phase.isInCall ? call.muted : nil
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followVoiceCall() }
        }
        guard shown != shownCall else { return }
        shownCall = shown
        guard let muted = shown else {
            statusItem?.showCall(title: nil, muted: false, items: [])
            return
        }
        let hangUp = NSMenuItem(title: "통화 끊기", action: #selector(hangUpVoiceCall), keyEquivalent: "")
        let mute = NSMenuItem(title: muted ? "음소거 해제" : "음소거", action: #selector(toggleVoiceMute), keyEquivalent: "")
        for item in [hangUp, mute] { item.target = self }
        statusItem?.showCall(title: "HEJO 통화 중", muted: muted, items: [hangUp, mute, .separator()])
    }

    @objc private func hangUpVoiceCall() { terminal?.model.voiceCall.hangUp() }
    @objc private func toggleVoiceMute() { terminal?.model.voiceCall.toggleMute() }

    /// 메뉴 막대의 금고 항목. 별도 창 대신 설정 > 금고 탭을 연다.
    static let vaultMenuTitle = "금고…"

    @objc func openVault() {
        terminal?.model.openVault()
    }

    private lazy var menuRouter = MenuBarRouter(
        toggleTerminal: { [weak self] in self?.toggleTerminal() },
        showPetSettings: { [weak self] in self?.terminal?.model.navigation.openSettings(.pet) },
        quit: { NSApp.terminate(nil) })

    /// 메뉴 막대 항목이 눌렸을 때(③ 메뉴 막대 경로). 펫 여닫기 지연 측정 시험(`PetOpenTimingTests`)이 이 처리 함수를 직접 부른다.
    @objc func menuCommand(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let command = MenuBarCommand(rawValue: raw) else { return }
        menuRouter.perform(command)
    }

    @objc private func openSettings() {
        terminal?.model.navigation.openSettings()
    }

    /// 메뉴 막대·전역 단축키가 함께 쓰는 터미널 여닫기.
    func toggleTerminal() {
        if let pet {
            pet.toggleTerminal()
        } else if let terminal {
            terminal.toggle()
        }
    }
}

// 업데이트를 앱에 잇는다: 실제 부품으로 만들기, 터미널 연결·창 보이기·보내기 상태, 펫 말풍선 알림, 메뉴 막대 항목.
import AppKit
import Combine
import HejoCore

extension AppUpdater {
    /// 실제 앱용: 지금 번들·PID, 시스템 임시 폴더, ditto·codesign, 이 프로세스의 서명(Security 프레임워크),
    /// 떨어진 셸 도우미, `NSApp.terminate`.
    static func live(store: SettingsStore, logFolder: URL, bundle: Bundle = .main) -> AppUpdater {
        let signing = SecurityCodeSigning()
        return AppUpdater(Dependencies(
            app: AppBuildInfo.current(bundle: bundle), bundleURL: bundle.bundleURL,
            processID: ProcessInfo.processInfo.processIdentifier, store: store,
            marker: PendingUpdateMarker(defaults: store.defaults), workspace: .system,
            preparer: UpdateVerifier(processes: SystemProcessRunner(), signing: signing), signing: signing,
            installer: HelperInstaller(launcher: DetachedShellLauncher(), log: logFolder.appendingPathComponent("update-helper.log")),
            terminator: SystemAppTerminator(), sleeper: TaskSleeper()))
    }

    /// 터미널(연결·창·보내기·쓰던 글)·내부 설정과 펫에 잇고, 지난 업데이트 결과를 한 번 알린다.
    func attach(terminal: TerminalWindowController, pet: PetController?, settingsVisible: @escaping @MainActor () -> Bool) {
        let model = terminal.model
        source = { model.pluginClient.map { PluginReleaseSource(client: $0) } }
        hasUnsentWork = {
            model.hubWork.hasUnsentWork || model.hasParkedStart || Self.hasUnsentWork(
                isSending: model.isSending, inCall: model.voiceCall.phase.isInCall, drafts: Array(model.drafts.values),
                newTopic: model.topicStart, artifact: model.artifacts.editing, newArtifact: model.artifactScreen.create.text,
                inStudio: TopicDeletionNotice.studios.contains { $0.hasUnsentWork })
        }
        canInstallQuietly = { [weak terminal, weak self] in
            guard let terminal, let self else { return false }
            // 최소화한 창은 보이지 않아도 닫은 것이 아니다. 다시 꺼내려는 창을 앱째 끝내지 않는다.
            return Self.isQuietMoment(
                terminalVisible: terminal.isOpen, settingsVisible: settingsVisible(), unsentWork: self.hasUnsentWork())
        }
        let confirmation = AlertConfirmation()
        confirm = { title, message, confirmTitle in
            await confirmation.confirm(title: title, message: message, confirmTitle: confirmTitle)
        }
        presentNotice = { [weak pet] text in
            Task { @MainActor in
                // 펫이 자리를 잡은 뒤 말풍선으로 보인다. 말풍선을 못 띄우면(쉬는 중·터미널이 맨 앞) 시스템 알림으로 보낸다.
                try? await Task.sleep(for: .seconds(3))
                if pet?.showNotice(id: "app-update-result", title: "HEJO 업데이트", body: text) == true { return }
                let notifications = SystemNotifications()
                guard await notifications.authorizationStatus().allowsPosting else { return }
                await notifications.post(SystemNotice(
                    id: "app-update-result", title: "HEJO 업데이트", body: text, sound: false, topicID: nil, kind: .completed))
            }
        }
        // 터미널 창이 닫히면(가림 상태가 바뀌면) 설치 준비됨인지 다시 본다.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: terminal.panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.terminalVisibilityChanged() }
        })
        observeConnection(model)
        launched()
    }

    /// 앱을 끝내면 사라질 것이 있다: 보내는 중이거나 통화 중이거나, 어느 주제·새 주제 카드·아티팩트·개발실이든
    /// 쓰던 글·첨부(올리는 중 포함)가 있다.
    nonisolated static func hasUnsentWork(
        isSending: Bool, inCall: Bool, drafts: [TopicDraft], newTopic: TopicStartCard?, artifact: ArtifactEditDraft?, newArtifact: String,
        inStudio: Bool
    ) -> Bool {
        isSending || inCall || inStudio || newTopic?.hasContent == true || artifact?.isDirty == true
            || !ArtifactPickText.trimmed(newArtifact).isEmpty || drafts.contains { !$0.text.isEmpty || !$0.attachments.isEmpty }
    }

    /// 자동 설치해도 되는 조용한 때: 터미널과 내부 설정이 닫혀 있고 사라질 것이 없다.
    nonisolated static func isQuietMoment(terminalVisible: Bool, settingsVisible: Bool, unsentWork: Bool) -> Bool {
        !terminalVisible && !settingsVisible && !unsentWork
    }

    /// 터미널 모델의 연결 단계를 지켜본다(연결됨이고 플러그인 클라이언트가 있을 때만 연결로 본다).
    private func observeConnection(_ model: TerminalModel) {
        let connected = withObservationTracking {
            if case .connected = model.phase { return true }
            return false
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model else { return }
                self.observeConnection(model)
            }
        }
        connectionChanged(connected && model.pluginClient != nil)
    }
}

/// 메뉴 막대 메뉴의 버전 줄(누를 수 없음)과 업데이트 항목. 항목 제목은 업데이트 상태를 따른다.
@MainActor
final class UpdateMenuItems: NSObject, NSMenuItemValidation {
    private let updater: AppUpdater
    private weak var actionItem: NSMenuItem?
    private var subscription: AnyCancellable?

    init(updater: AppUpdater) {
        self.updater = updater
        super.init()
        subscription = updater.$state.sink { [weak self] state in
            MainActor.assumeIsolated { self?.refresh(state) }
        }
    }

    /// 메뉴 끝에 구분선·버전 줄·업데이트 항목을 붙인다.
    func addItems(to menu: NSMenu) {
        menu.addItem(.separator())
        let version = NSMenuItem(title: updater.app.menuLine, action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        let action = NSMenuItem(title: updater.state.menuTitle, action: #selector(performUpdateItem), keyEquivalent: "")
        action.target = self
        menu.addItem(action)
        actionItem = action
    }

    private func refresh(_ state: AppUpdateState) {
        actionItem?.title = state.menuTitle
    }

    @objc private func performUpdateItem() {
        if updater.state.canUpdateNow { updater.updateNow() } else { updater.checkNow() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem === actionItem ? updater.state.menuEnabled : true
    }
}

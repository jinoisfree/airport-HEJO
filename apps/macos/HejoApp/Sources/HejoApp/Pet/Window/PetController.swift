// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift).
// 변경: 펫 패널 하나만 소유하고(말풍선 포함), 대화창을 안에 품던 구조를 걷어냈다. 펫 클릭·세 손가락 탭·말풍선 '대화 열기'는
// 터미널 창(`TerminalWindowController`)을 펼치고 접는다(`PetTerminalFlow`). 자세·말풍선은 HejoCore 상태(`PetSnapshot`)에서 정한다.
// 위치 기억·화면 바뀜 복구·화면 잠김 때 멈춤·동작 줄이기 규칙은 원본과 같다.
// 10단계 추가 2(갈래 E): 원본의 펫 기준 배치를 이식했다. 터미널을 열 때 `PetPlacement(expanded:)` 규칙으로 창 프레임을 정하고, 펫을 끌면 창이
// 같이 움직이며(`PetTerminalDocking.drag`), 창을 끌거나 크기를 바꾸면 펫이 따라온다(`PetTerminalDocking`). 터미널이 보이는 동안 펫 패널은 창보다 한 단계
// 위에 떠서 창 머리에 걸터앉는다. 동작 줄이기에서도 붙어 다니고 변형만 없다. 전체 화면 창과는 붙지 않는다.
// 10단계 보완 2(갈래 E): 터미널이 열려 있는 동안 펫 패널은 펫 칸만 감싼다(`PetPlacement(dockedSprite:)`, 숨은 말풍선 자리를 빼서 패널이 펫과
// 1:1로 움직인다). 여닫기가 끝나면 말풍선 자리를 다시 맞춘다. 펫은 언제나 화면 안으로 제한해 놓고, 창은 `PetTerminalDocking`이 보이는 영역 안에 둔다.
// 여닫기는 실제 터미널 창 자체가 펫 몸통 쪽을 기준으로 0.16초 동안 나타나고 사라진다(`PetTerminalFlow`·`PetWindowMotion`).
// 창이 보이는 순간 펫 높이를 다시 정해 펫이 창 위에 걸터앉은 채로 보인다.
// 갈래 P: 사용자가 창을 보고 있고(맨 앞이거나 열리는 중) 창 안 관제실 칸이 보이면 바깥 펫 패널을 0.25초 페이드로 감추고 그동안 누름을 받지 않는다(`PetPresence`).
// 닫으면 다시 나타난다. 패널은 내리지 않는다(세 손가락 탭 허용 판정이 `panel.isVisible`을 쓴다). 동작 줄이기에서는 바로 바꾼다.
// 터미널 창은 다른 앱 창에 가려지거나 Dock에 최소화된다. 그동안 사용자는 창을 보지 못하므로 닫힌 때와 같이 펫과 말풍선을 보이고 창과 떨어진다
// (`PetTerminalFlow.isSeen`). 창 상태가 바뀌면 `onWindowStateChanged`에서 한 번 정리하고, 여닫는 흐름이 바꾼 상태는 `onSettled`가 정리한다.
import AppKit
import Observation
import HejoCore

/// 펫 진입 클래스. 앱 진입점이 만들어 `show()`만 부르면 된다.
///
/// 연결 방법(진입점):
/// ```swift
/// let terminal = TerminalWindowController(connector: ...)
/// let pet = try PetController(terminal: terminal)   // terminal.onCloseRequested도 여기서 건다(펫 쪽으로 사라짐)
/// pet.show()                                        // 펫 창을 띄운다
/// pet.startThreeTap()                               // 세 손가락 탭(설정에서 끌 수 있고, 못 열면 조용히 꺼진다)
/// // 메뉴 막대 '터미널 열기/닫기' → pet.toggleTerminal()
/// // 설정 창(7단계): 펫 우클릭 메뉴·메뉴 막대 '펫 설정…'은 `onOpenSettings(.pet)`을 부른다.
/// pet.onOpenSettings = { terminal.model.navigation.openSettings($0) }
/// let petTab = pet.makeSettingsModel()                                // 설정 창 펫 탭 모델(옛 펫 설정 창을 대신한다)
/// // 알림 정책이 '펫 말풍선'으로 보낸 알림 → pet.showNotice(id:title:body:)
/// ```
@MainActor
final class PetController: NSObject {
    let panel: PetPanel
    let pet: PetView
    let settings: PetSettings
    let threeTap: ThreeTapController
    let flow: PetTerminalFlow
    private let host: PetTerminalHost
    private var terminal: TerminalWindowController? { host as? TerminalWindowController }
    private let source: PetStateSource
    /// 펫의 모든 버튼·클릭이 이 러너의 이름 있는 동작(`PetAction`)을 거친다(통화 버튼만 `VoiceCalling`을 바로 부른다).
    let runner: PetActionRunner
    /// 펫과 터미널 창을 붙여 다니게 한다(열 때 배치·끌기·창 이동·크기 변경).
    private(set) var docking: PetTerminalDocking!
    private let clock: PetTransitionClock
    private var notices = PetNoticeEngine()
    private var sendDetector = PetSendDetector()
    private(set) var snapshot = PetSnapshot()
    private(set) var placementTarget: PetPlacement?
    /// 바깥 펫 숨김 상태(같은 목표면 다시 페이드하지 않는다).
    private(set) var presence = PetPresence.State()
    private var previewTimer: Timer?
    private var refreshTimer: Timer?
    private var replyTimer: Timer?
    private var refreshing = false
    /// 이번 펫 끌기가 창도 함께 옮기는가(끌지 않으면 `nil`). 도중에 창과 떨어지면 놓을 때까지 펫만 옮긴다. 창이 다시 앞에 와도 그 사이 움직인 만큼 창이 튀지 않는다.
    private var dragsWindow: Bool?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    /// 설정 창의 탭을 연다(펫 우클릭 메뉴·메뉴 막대 '펫 설정…'). 앱 진입점이 터미널 내부 설정에 잇는다.
    var onOpenSettings: (SettingsTab) -> Void = { _ in }
    var displays: () -> [PetDisplay] = { PetDisplay.current }
    var reducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// 인증의 남은 시간과 통화 시간을 재는 벽시계(시험에서 바꾼다).
    var wallClock: () -> Date = { Date() }
    /// 헤드 통화. 통화 중이면 말풍선에 상태와 버튼을 보인다. 앱 진입점이 채우고, `nil`이면 통화 전과 같다.
    var voiceCalling: (any VoiceCalling)? {
        didSet {
            guard oldValue !== voiceCalling else { return }
            callGeneration += 1
            if panel.isVisible { refresh() }
            observeCall(callGeneration)
        }
    }
    /// 통화 객체가 바뀌면 앞 객체의 관찰을 끝낸다.
    private var callGeneration = 0
    /// 터미널 창 안 관제실 칸이 보이는지. 편의 생성자가 터미널 모델에 잇는다.
    var controlRoomVisible: () -> Bool = { false }
    var screenAwake: () -> Bool = {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return !(session?["CGSSessionScreenIsLocked"] as? Bool ?? false) && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    /// 앱 진입점이 쓰는 생성자. 터미널 창과 그 모델(읽기)을 받는다.
    /// - Parameters:
    ///   - actions: 말풍선 버튼 동작. 비우면 터미널 모델을 쓰는 기본 구현(`TerminalModelPetActions`).
    ///   - settings: 펫 설정(UserDefaults). 시험에서는 임시 도메인을 준다.
    ///   - threeTap: 세 손가락 탭. 시험에서는 가짜 리더를 넣는다.
    convenience init(terminal: TerminalWindowController, actions: PetActions? = nil,
                     settings: PetSettings = PetSettings(), threeTap: ThreeTapController? = nil) throws {
        try self.init(host: terminal, source: terminal.model, actions: actions ?? TerminalModelPetActions(model: terminal.model),
                      settings: settings, atlas: SpriteAtlas(), threeTap: threeTap ?? ThreeTapController(settings: settings))
        controlRoomVisible = { [weak terminal] in terminal?.model.controlRoomVisible ?? false }
    }

    init(host: PetTerminalHost, source: PetStateSource, actions: PetActions, settings: PetSettings,
         atlas: SpriteAtlas, threeTap: ThreeTapController) throws {
        self.host = host; self.source = source; self.settings = settings; self.threeTap = threeTap
        runner = PetActionRunner(actions: actions, settings: settings, threeTap: threeTap)
        pet = PetView(atlas: atlas)
        panel = PetPanel(contentRect: .zero, styleMask: PetWindowPolicy.styleMask, backing: .buffered, defer: false)
        let uptimeClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        flow = PetTerminalFlow(host: host, clock: uptimeClock,
                               reducedMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })
        clock = PetTransitionClock { _ in }
        super.init()
        configurePanel()
        configureDocking()
        wire()
        applySettings()
        let screen = displays().first ?? PetDisplay.nearest(to: .zero, in: [])
        placePet(at: settings.position ?? PetLayout.defaultOrigin(visible: screen.visible, scale: pet.petScale))
        pet.animationsAllowed = screenAwake()
    }

    // MARK: 구성

    private func configurePanel() {
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = PetWindowPolicy.baseLevel; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = PetWindowPolicy.collectionBehavior
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = pet
        panel.onEscape = { [weak self] in self?.pet.bubbleReply?.escape() ?? false }
    }

    private func configureDocking() {
        let docking = PetTerminalDocking(host: host, settings: settings)
        docking.displays = { [weak self] in self?.displays() ?? [] }
        docking.petSprite = { [weak self] in self?.placementTarget?.globalSprite }
        docking.scale = { [weak self] in self?.pet.petScale ?? 1 }
        docking.placePet = { [weak self] origin in
            guard let self else { return nil }
            self.placePet(at: origin)
            return self.placementTarget?.globalSprite
        }
        docking.persistPetPosition = { [weak self] in self?.endPetDrag() }
        docking.isOpen = { [weak self] in self?.flow.isSeen ?? false }
        docking.canDock = { [weak self] in
            guard let self, self.panel.isVisible else { return false }
            let presentation = self.terminal?.model.presentation
            return presentation?.switching != true && presentation?.mode != .light && !self.controlRoomVisible()
        }
        docking.commitPetDrag = { [weak self] in self?.terminal?.commitPetDrag() }
        self.docking = docking
        terminal?.petScreen = { [weak self] in
            guard let self, self.panel.isVisible, let sprite = self.placementTarget?.globalSprite else { return nil }
            return self.docking.visibleArea(forPet: sprite)
        }
        terminal?.fullDockFrame = { [weak self] preferred, minimum in
            guard let self, self.panel.isVisible, !self.controlRoomVisible() else { return nil }
            return self.docking.openingFrame(preferred: preferred, minimum: minimum)
        }
    }

    private func wire() {
        host.onCloseRequested = { [weak self] in self?.closeTerminal() }
        terminal?.model.presentation.onModeChanged = { [weak self] in self?.updatePresence(reattach: true) }
        flow.onWillClose = { [weak self] in
            guard let self else { return }
            self.terminal?.model.presentation.cancelSwitch()
            if self.docking.isDocked { self.endPetDrag() }
        }
        host.onFrameChanged = { [weak self] in self?.docking.hostFrameChanged($0) }
        flow.anchor = { [weak self] in
            guard let target = self?.placementTarget else { return nil }
            let body = PetLayout.visibleSprite(in: target.globalSprite)
            return CGPoint(x: body.midX, y: body.midY)
        }
        flow.onClockNeeded = { [weak self] on in
            guard let self else { return }
            if on { self.clock.start(for: self.panel) } else { self.clock.stop() }
        }
        flow.onShown = { [weak self] in self?.updatePresence(reattach: true) }
        flow.onSettled = { [weak self] _ in self?.settle() }
        host.onWindowStateChanged = { [weak self] in
            // 흐름이 창을 보이거나 숨기는 중이면 끝날 때 `onSettled`가 정리한다. 여기서도 하면 두 번 돌고 중간 상태로 펫이 깜박인다.
            guard let self, !self.flow.isBusy else { return }
            self.settle()
            // 앞으로 돌아온 창에 펫을 다시 앉힌다. 끄는 중이면 펫은 손을 따라가고 놓을 때 앉는다.
            self.updatePresence(reattach: self.dragsWindow == nil)
        }
        clock.replaceTick { [weak self] _ in self?.flow.tick() }
        flow.reducedMotion = { [weak self] in self?.reducedMotion() ?? true }
        pet.reduceMotion = { [weak self] in self?.reducedMotion() ?? true }
        pet.terminalOpenProvider = { [weak self] in self?.flow.isSeen ?? false }
        runner.effects = makeEffects()
        runner.bindThreeTap()
        pet.onClick = { [weak self] in self?.runner.dispatch(.toggleTerminal(.click)) }
        pet.onBubbleOpen = { [weak self] in self?.runner.dispatch(.openTerminal) }
        pet.onReadingChange = { [weak self] in self?.refresh() }
        pet.onBubbleAction = { [weak self] in self?.runner.dispatch(PetAction($0)) }
        pet.foldedBubble.onCallButton = { [weak self] in self?.performCall($0) }
        pet.onDragMove = { [weak self] in self?.dragPet(to: $0) }
        // 놓으면 먼저 펫이 창 머리의 가장 가까운 자리로 돌아가 앉고(`endDrag`), 그 자리를 저장한다.
        pet.onDragEnded = { [weak self] in
            guard let self else { return }
            let petOnly = self.dragsWindow == false
            self.dragsWindow = nil
            self.docking.endDrag()
            if petOnly { self.docking.attachToWindow() }      // 끄는 사이 창이 앞으로 왔으면 그 창에 앉는다
            self.endPetDrag()
        }
        pet.onBubbleSize = { [weak self] in
            guard let self, let origin = self.placementTarget?.anchorOrigin else { return }
            self.placePet(at: origin)
        }
        pet.onMenu = { [weak self] event in self?.showMenu(event) }
        let card = BubbleReplyCard()
        card.onSubmit = { [weak self] text, target in
            guard let self else { return false }
            return await self.runner.perform(self.runner.replyAction(topicID: target.topicID, text: text, to: target.profile.map { [$0] }))
        }
        pet.installBubbleReply(card)
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            guard let self, let p = self.placementTarget else { return }
            self.placePet(at: p.anchorOrigin)
            self.docking.refit()
        }
        // 다른 앱을 누르면 그 창이 위로 온다. 창을 가렸는지는 알림이 없어 이때와 1초 타이머에서 다시 본다.
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.host.refreshWindowState() }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observe(NSWorkspace.shared.notificationCenter, name) { [weak self] in self?.pet.animationsAllowed = self?.screenAwake() ?? true }
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observe(DistributedNotificationCenter.default(), Notification.Name(name)) { [weak self] in self?.pet.animationsAllowed = self?.screenAwake() ?? true }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { body() } }
        observers.append((center, token))
    }

    // MARK: 공개 동작

    /// 펫 창을 띄우고 HejoCore 상태 관찰을 시작한다.
    func show() {
        panel.orderFrontRegardless()
        if flow.isOpenOrOpening { updatePresence(reattach: true) }
        refresh()
        observeSource()
        if refreshTimer == nil {
            // 일반 알림 만료, 인증 말풍선의 남은 시간·만료와 펫 설정을 갱신한다. 창이 가려졌는지도 여기서 본다
            // (`refresh()`는 답이 흐르는 동안 자주 불려 창 목록 조회를 넣지 않는다).
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.host.refreshWindowState(); self?.refresh() }
            }
            RunLoop.main.add(t, forMode: .common); refreshTimer = t
        }
    }
    func hide() { panel.orderOut(nil) }
    /// 세 손가락 탭을 시작한다. 비공개 프레임워크를 열지 못하면 아무 표시 없이 꺼진다.
    func startThreeTap() { threeTap.start() }

    // 열 때는 창이 펫 쪽에서 커져 나오는 동안 펫이 사라지고, 닫을 때는 창이 펫 쪽으로 줄어드는 동안 펫이 나타난다.
    func toggleTerminal() { flow.toggle(); updatePresence() }
    func openTerminal() { flow.open(); updatePresence() }
    func closeTerminal() { flow.close(); updatePresence() }
    /// 세 손가락 탭: 펫이 보이고 쉬는 중이 아닐 때만 터미널을 여닫는다(러너의 `gestureAllowed`).
    func threeFingerTapped() { runner.dispatch(.toggleTerminal(.threeFingerTap)) }

    func tearDown() {
        for item in observers { item.center.removeObserver(item.token) }
        observers = []
        previewTimer?.invalidate(); refreshTimer?.invalidate(); refreshTimer = nil
        replyTimer?.invalidate(); replyTimer = nil
        threeTap.stop(); clock.stop()
        callGeneration += 1
        host.onFrameChanged = nil
        host.onWindowStateChanged = nil
        host.onCloseRequested = nil
        terminal?.model.presentation.onModeChanged = nil
        terminal?.petScreen = nil
        terminal?.fullDockFrame = nil
        host.applyAppearance(.identity); panel.orderOut(nil)
        panel.alphaValue = 1; pet.concealed = false
        presence = PetPresence.State()
    }

    // MARK: 상태 반영

    /// 여닫기가 끝났거나 창이 가려짐·최소화·앞으로 바뀐 뒤 펫 쪽을 한 번 맞춘다.
    private func settle() {
        refresh()
        // 창을 보고 있으면 숨은 말풍선 자리를 빼고(펫은 그 자리 그대로), 아니면 말풍선 자리를 되살린다.
        if let origin = placementTarget?.anchorOrigin { placePet(at: origin) }
        refreshPanelLevel()
    }

    private func observeSource() {
        withObservationTracking {
            _ = source.petSnapshot
            _ = controlRoomVisible()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.observeSource()
            }
        }
    }

    /// 통화 상태·자막·음소거가 바뀔 때마다 말풍선을 다시 그린다(통화 시간은 1초 타이머가 갱신한다).
    private func observeCall(_ generation: Int) {
        guard generation == callGeneration, let calling = voiceCalling else { return }
        withObservationTracking {
            _ = PetCallStatus(calling)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.callGeneration == generation else { return }
                if self.panel.isVisible { self.refresh() }
                self.observeCall(generation)
            }
        }
    }

    /// 통화 버튼. 결과는 통화 상태로 돌아와 관찰이 다시 그린다. '열기'는 말풍선을 누른 것과 같은 길이다.
    private func performCall(_ button: PetCallButton) {
        switch button {
        case .stopSpeaking: voiceCalling?.stopSpeaking()
        case .cancelTurn: voiceCalling?.cancelTurn()
        case .mute, .unmute: voiceCalling?.toggleMute()
        case .open: runner.dispatch(.openTerminal)
        case .hangUp: voiceCalling?.hangUp()
        }
    }

    /// 터미널 모델의 지금 상태를 읽어 자세 신호·말풍선·배지에 반영한다.
    func refresh() {
        // 본문 교체 중에는 이전 스크롤 예약과 입력 포커스도 해제될 수 있다.
        guard !refreshing else { return }
        refreshing = true
        let reading = pet.reading
        defer {
            refreshing = false
            if reading != pet.reading && notices.notice.replyBody != nil { refresh() }
        }
        snapshot = source.petSnapshot
        snapshot.call = voiceCalling.flatMap { PetCallStatus($0) }
        let signals = PetSignals(snapshot)
        if sendDetector.update(snapshot) { pet.noteSend() }
        let now = uptime()
        if notices.update(snapshot, now: now, paused: pet.isPaused, terminalOpen: flow.isSeen,
                          reading: reading, date: wallClock()) { pet.requestReplyJump() }
        pet.signals = signals
        let strip = pet.foldedBubble.callStripHeight
        pet.foldedBubble.call = notices.notice.call
        pet.bubbleNotice = notices.notice
        // 버튼 수가 같으면 펫 뷰가 크기를 다시 묻지 않으므로 통화 줄이 붙거나 떨어질 때는 여기서 맞춘다.
        if strip != pet.foldedBubble.callStripHeight { pet.onBubbleSize?() }
        pet.unreadCount = snapshot.attentionCount
        pet.bubbleReplyConnected = snapshot.connected
        let notice = notices.notice
        let target = notice.kind == .reply ? notice.topicID.map { BubbleReplyTarget(topicID: $0, profile: notice.profile, speaker: notice.sender) } : nil
        pet.bubbleReply?.aim(target)
        replyTimer?.invalidate()
        replyTimer = nil
        if notice.replyBody != nil, let end = notice.until {
            let timer = Timer(timeInterval: max(0, end - uptime()), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            replyTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        // 1초마다 돌므로 관제실 칸 설정 변경도 따라간다. 여닫기가 끝날 때(`flow.onSettled`)도 여기를 거친다.
        updatePresence()
    }

    /// 바깥 펫 숨김·보임을 맞춘다. 목표가 바뀌었을 때만 페이드하고, 패널은 내리지 않는다(`panel.isVisible` 유지).
    func updatePresence(reattach: Bool = false) {
        let target = PetPresence.hidden(terminalOpen: flow.isSeen, controlRoomVisible: controlRoomVisible(),
                                        mode: terminal?.model.presentation.mode ?? .full)
        if reattach || target != presence.hidden {
            docking.attachToWindow()
            refreshPanelLevel()
        }
        guard let fade = presence.update(hidden: target, reducedMotion: reducedMotion()) else { return }
        // `panel.ignoresMouseEvents`는 쓰지 않는다. 한 번이라도 대입하면(`false` 포함) macOS가 투명 부분의 자동 클릭 통과를 끈다.
        pet.concealed = fade.hidden
        if fade.duration > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fade.duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().alphaValue = fade.alpha
            }
        } else {
            panel.alphaValue = fade.alpha
        }
    }

    /// 러너가 부르는 화면 쪽 부수 효과.
    private func makeEffects() -> PetActionRunner.Effects {
        var effects = PetActionRunner.Effects()
        effects.toggleTerminal = { [weak self] in self?.toggleTerminal() }
        effects.openTerminal = { [weak self] in
            guard let self else { return }
            // 통화 말풍선은 통화 쪽이 아는 음성 주제를 연다.
            if self.notices.notice.kind == .call, let calling = self.voiceCalling {
                self.openTerminal()
                calling.openTopic()
                return
            }
            // 열면 말풍선이 사라지므로 해당 알림의 주제를 먼저 잡는다.
            let topic = self.notices.notice.topicID
            self.openTerminal()
            guard let topic, let model = self.terminal?.model, model.ensureFullMode() else { return }
            let generation = model.presentation.generation
            Task { @MainActor [weak model] in
                guard let model, model.presentation.generation == generation else { return }
                await model.openTopic(id: topic)
            }
        }
        effects.applySettings = { [weak self] in self?.applySettings() }
        effects.previewMotion = { [weak self] in self?.preview() }
        effects.previewPointer = { [weak self] in self?.previewPointer() }
        effects.movePetToDefault = { [weak self] in self?.movePetToDefault() }
        effects.dismissBubble = { [weak self] in self?.notices.dismiss(); self?.refresh() }
        effects.secureInputResult = { [weak self] id, text in
            guard let self else { return }
            self.notices.noteSecureInputResult(id: id, text: text, now: self.uptime())
        }
        effects.openLink = { NSWorkspace.shared.open($0) }
        effects.refresh = { [weak self] in self?.refresh() }
        effects.gestureAllowed = { [weak self] in self.map { $0.panel.isVisible && !$0.pet.isPaused } ?? false }
        return effects
    }

    // MARK: 설정

    /// 저장된 설정을 화면에 맞춘다.
    func applySettings() {
        pet.bubbleName = settings.name
        pet.bubbleAlwaysShown = settings.bubbleAlwaysShown
        pet.bubbleReplyAllowed = settings.bubbleReplyEnabled
        pet.isPaused = settings.paused
        let scale = settings.scale
        if abs(scale - pet.petScale) > 0.0005 { resizePet(to: scale) }
        pet.updateFoldedBubble()
    }

    private func resizePet(to scale: CGFloat) {
        let sprite = placementTarget?.globalSprite
        pet.petScale = scale
        if let sprite { placePet(at: PetLayout.resizedSprite(sprite, scale: scale).origin); endPetDrag(); docking.refit() }
    }

    /// 내부 설정의 펫 화면을 연다. 터미널 안에서 같은 설정을 사용한다.
    func showSettings() { onOpenSettings(.pet) }

    /// 설정 창 펫 탭 모델. 이름·크기는 모델이 같은 UserDefaults 키에 바로 저장하고 `applySettings`로 화면에 맞추며,
    /// 체크 3개·미리보기 2개·위치 초기화는 `PetAction`으로 러너에 넘긴다(옛 창과 같은 경로). 세 손가락 탭 상태가 바뀌면 탭이 다시 그려진다.
    func makeSettingsModel() -> PetSettingsModel {
        let model = PetSettingsModel(
            settings: settings,
            onAction: { [weak self] in self?.runner.dispatch($0) },
            onChange: { [weak self] in self?.applySettings() },
            threeTapStatus: { [threeTap] in (threeTap.unavailable, threeTap.statusText) })
        threeTap.onChange = { [weak model] in model?.objectWillChange.send() }
        return model
    }

    /// 알림 정책(S12 `.petBubble`)이 보낸 알림을 말풍선에 12초 보인다(답장 알림 종류). 쉬는 중이거나 사용자가 창을 보고 있으면 보이지 않고 `false`.
    @discardableResult
    func showNotice(id: String, title: String, body: String) -> Bool {
        guard !pet.isPaused else { return false }
        // 막 가려진 창을 보고 있다고 여기면 이 알림은 다시 오지 않고 사라진다.
        host.refreshWindowState()
        guard !flow.isSeen else { return false }
        guard notices.post(id: id, headline: title, detail: body, now: uptime()) else { return false }
        pet.requestReplyJump()
        refresh()
        return true
    }

    /// '펫 위치 초기화'(설정 창·메뉴): 저장된 자리를 지우고 기본 자리로 옮긴다.
    func resetPosition() { runner.dispatch(.resetPosition) }

    private func movePetToDefault() {
        let screen = displays().first ?? PetDisplay.nearest(to: .zero, in: [])
        movePet(to: PetLayout.defaultOrigin(visible: screen.visible, scale: pet.petScale))
    }

    /// 화면 밖이면 안으로 당겨 놓는다. 저장된 자리는 바꾸지 않는다.
    func movePet(to origin: CGPoint) {
        placePet(at: origin)
        docking.refit()
    }

    func togglePaused() {
        settings.paused.toggle()
        pet.isPaused = settings.paused
        refresh()
    }

    // MARK: 미리보기

    func preview() { previewTimer?.invalidate(); pet.previewLook = false; previewStep(0) }
    private func previewStep(_ row: Int) {
        guard row < PetPreview.names.count else { pet.previewRow = nil; pet.updateFoldedBubble(); return }
        pet.previewRow = row; pet.updateFoldedBubble()
        previewTimer = Timer.scheduledTimer(withTimeInterval: PetPreview.seconds(forRow: row), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.previewStep(row + 1) }
        }
    }
    func previewPointer() {
        previewTimer?.invalidate(); pet.previewRow = nil; pet.previewLook = true; pet.updateFoldedBubble()
        previewTimer = Timer.scheduledTimer(withTimeInterval: PetPreview.pointerSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishPreview() }
        }
    }
    func finishPreview() { previewTimer?.invalidate(); previewTimer = nil; pet.previewRow = nil; pet.previewLook = false; pet.updateFoldedBubble() }

    // MARK: 메뉴

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()
        func item(_ title: String, _ action: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, action: action); menu.addItem(entry)
        }
        // 앞으로 올려도 가려지는 창은 누르면 닫힌다(`TerminalToggle.next`).
        item(flow.isSeen || host.raiseFailed ? "터미널 닫기" : "터미널 열기") { [weak self] in self?.runner.dispatch(.toggleTerminal(.click)) }
        item("펫 설정…") { [weak self] in self?.onOpenSettings(.pet) }
        item(pet.isPaused ? "펫 깨우기" : "펫 쉬게 하기") { [weak self] in self?.togglePaused() }
        item("펫 위치 초기화") { [weak self] in self?.resetPosition() }
        NSMenu.popUpContextMenu(menu, with: event, for: pet)
    }

    // MARK: 배치

    /// 펫 몸을 `origin`에 두고 말풍선을 위나 아래에 맞춘다. 높이는 몸통이 메뉴 막대를 넘으면 그 위로 올린다.
    /// 사용자가 창을 보고 있으면 말풍선이 숨어 있으므로 패널은 펫 칸만 감싼다. 어느 때든 펫은 화면 안으로 제한한다.
    func placePet(at origin: CGPoint) {
        let sprite = CGRect(origin: origin, size: PetLayout(scale: pet.petScale).spriteSize)
        let foot = PetLayout.visibleSprite(in: sprite)
        let screen = PetDisplay.nearest(to: CGPoint(x: foot.midX, y: foot.minY), in: displays())
        func bubbleSize() -> CGSize {
            var size = pet.foldedSize(maxWidth: max(0, screen.visible.width - 2 * PetLayout.bubbleMargin))
            size.height += pet.foldedBubble.callStripHeight
            return size
        }
        let target = flow.isSeen
            ? PetPlacement(dockedSprite: PetLayout.constrainedSprite(sprite, screen: screen.visible, screenFrame: screen.frame))
            : PetPlacement(spriteOrigin: origin, scale: pet.petScale, visibleFrame: screen.visible, screenFrame: screen.frame,
                           bubbleSize: bubbleSize())
        placementTarget = target
        CATransaction.begin(); CATransaction.setDisableActions(true)
        panel.setFrame(target.windowFrame, display: false)
        pet.arrange(target)
        applyLevel(spriteBodyMaxY: PetLayout.placementSprite(in: target.globalSprite).maxY, visibleMaxY: screen.visible.maxY)
        CATransaction.commit()
    }

    /// 펫을 끄는 중 한 번 움직인다. 터미널이 붙어 있으면 창을 펫 이동량만큼 보이는 영역 안에서 옮기고(`PetTerminalDocking.drag`), 아니면 펫만 옮긴다.
    private func dragPet(to origin: CGPoint) {
        guard !presence.hidden else { return }
        // 끌기를 시작할 때 한 번 다시 본다. 막 가려진 창이 뒤에서 함께 움직여 그 자리가 저장되지 않게 한다.
        if dragsWindow == nil, docking.isDocked { host.refreshWindowState() }
        let together = (dragsWindow ?? docking.isDocked) && docking.drag(to: origin)
        dragsWindow = together
        if !together { placePet(at: origin) }
    }

    private func endPetDrag() {
        guard let p = placementTarget else { return }
        settings.position = p.anchorOrigin
    }

    /// 터미널이 보이거나 닫힌 뒤 펫 패널 높이를 다시 정한다(보이는 동안은 창보다 한 단계 위).
    private func refreshPanelLevel() {
        guard let p = placementTarget else { return }
        let body = PetLayout.placementSprite(in: p.globalSprite)
        let screen = PetDisplay.nearest(to: CGPoint(x: body.midX, y: body.minY), in: displays())
        applyLevel(spriteBodyMaxY: body.maxY, visibleMaxY: screen.visible.maxY)
    }

    private func applyLevel(spriteBodyMaxY: CGFloat, visibleMaxY: CGFloat) {
        let base = PetWindowPolicy.level(spriteBodyMaxY: spriteBodyMaxY, visibleMaxY: visibleMaxY)
        panel.level = host.isVisible ? PetWindowPolicy.perchedLevel(base: base, terminal: host.windowLevel) : base
    }
}

/// 클로저를 부르는 메뉴 항목.
private final class ClosureMenuItem: NSMenuItem {
    private let body: () -> Void
    init(title: String, action: @escaping () -> Void) {
        body = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { body() }
}

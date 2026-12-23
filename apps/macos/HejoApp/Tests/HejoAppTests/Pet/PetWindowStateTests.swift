// 터미널 창이 다른 앱 창에 가려지거나 최소화됐을 때의 펫 시험(AC3·6·9·10·11). 창은 열려 있어도 사용자가 보지 못하므로 닫힌 때처럼
// 펫과 말풍선이 나오고, 펫을 끌어도 창은 그대로 있어야 한다. 앞으로 돌아오면 원래 규칙(숨김·붙기)으로 돌아간다.
// 창은 상태를 시험이 직접 정하는 가짜(`StateHost`)이고 설정은 임시 `UserDefaults`다. 실제 창은 `PetDockRealWindowTests`가 본다.
import AppKit
import HejoCore
import Observation
import Testing
@testable import HejoApp

// MARK: 모의 부품

/// 상태를 직접 정하는 터미널 창. 실제 창처럼 `show`·`hide` 안에서 상태 알림을, 프레임을 쓰면 이동 알림을 바로 보낸다.
@MainActor private final class StateHost: PetTerminalHost {
    var windowState = TerminalWindowState.closed { didSet { if windowState != oldValue { onWindowStateChanged?() } } }
    var onWindowStateChanged: (() -> Void)?
    /// 다시 계산해야 드러나는 실제 상태.
    var actual: TerminalWindowState?
    var refreshes = 0
    func refreshWindowState() {
        refreshes += 1
        if let actual { self.actual = nil; windowState = actual }
    }
    var isVisible: Bool { windowState == .covered || windowState == .front }
    var windowLevel = NSWindow.Level.normal
    var minimumSize = CGSize(width: 400, height: 300)
    /// 펫 쪽이 창을 옮긴 횟수.
    var writes = 0
    var frame = StateHost.start { didSet { writes += 1; onFrameChanged?(frame) } }
    var onFrameChanged: ((CGRect) -> Void)?
    var onCloseRequested: (() -> Void)?
    var shows: [Bool] = []
    func show(makeKey: Bool) { shows.append(makeKey); windowState = .front }
    func hide() { windowState = .closed }

    static let start = CGRect(x: 400, y: 200, width: 800, height: 500)
}

@MainActor private final class StateSource: PetStateSource, PetActions {
    private var stored = PetFixtures.snapshot(last: PetFixtures.message("old"))
    /// 펫이 상태를 읽은 횟수. `refresh()` 한 번에 한 번이라 정리가 몇 번 돌았는지 센다.
    var reads = 0
    var petSnapshot: PetSnapshot {
        get { reads += 1; return stored }
        set { stored = newValue }
    }
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
}

@MainActor @Observable private final class StateCalling: VoiceCalling {
    var phase: VoicePhase = .listening
    var topicID: String? = "voice"
    var startedAt: Date? = Date()
    var muted = false
    var deepNext = false
    var caption: VoiceCaption?
    var lastEnded: VoiceEndedRecord?
    var settings: HeadVoice?
    var enabling = false
    func start() {}
    func hangUp() {}
    func toggleMute() {}
    func stopSpeaking() {}
    func cancelTurn() {}
    func toggleDeepNext() {}
    func openTopic() {}
    func enable() {}
    func dismiss() {}
    func handle(_ event: HejoEvent) {}
    func quiets(_ event: HejoEvent) -> Bool { false }
}

/// 창이 앞에 열려 있고 펫이 떠 있는 상태에서 시작하는 틀. 움직임은 줄여 바로 끝낸다.
@MainActor private final class StateRig {
    let host = StateHost(), source = StateSource()
    let settings: PetSettings
    let controller: PetController
    private let removeDefaults: () -> Void

    init(controlRoom: Bool = false) throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-window-state")
        removeDefaults = cleanup
        settings = PetSettings(defaults: defaults)
        controller = try PetController(host: host, source: source, actions: source, settings: settings,
                                       atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        controller.displays = {
            [PetDisplay(frame: CGRect(x: 0, y: 0, width: 1800, height: 1200), visible: CGRect(x: 0, y: 30, width: 1800, height: 1140))]
        }
        controller.reducedMotion = { true }
        controller.controlRoomVisible = { controlRoom }
        controller.pet.animationsAllowed = false
        controller.pet.pointerLocation = { CGPoint(x: -10_000, y: -10_000) }
        controller.show()
        controller.placePet(at: CGPoint(x: 700, y: 650))
        controller.openTerminal()
        host.writes = 0
    }

    func cleanUp() { controller.tearDown(); removeDefaults() }

    /// 화면 한 컷을 돌려 펫 뷰가 창 상태를 다시 묻게 한다(평소에는 60Hz로 돈다).
    func drawFrame() {
        controller.pet.animationsAllowed = true
        controller.pet.animate()
        controller.pet.animationsAllowed = false
    }

    var panel: PetPanel { controller.panel }
    var placement: PetPlacement { controller.placementTarget! }
    /// 펫 패널에 접힌 말풍선 자리가 있다.
    var hasBubbleRoom: Bool { placement.bubbleRect.height > 0 }
    /// 펫이 창 머리에 걸터앉아 있다.
    var isSeated: Bool {
        abs(PetLayout.placementSprite(in: placement.globalSprite).minY + PetLayout.headerPerch - host.frame.maxY) < 0.01
    }
}

@Suite @MainActor struct PetWindowStateTests {
    /// 사용자가 창을 보지 못하는 두 상태.
    nonisolated static let unseen = [TerminalWindowState.covered, .minimized]

    // 규칙(AC3): 창 높이와 상태가 어떻든 펫은 `.floating` 이상이고, 창이 화면에 있으면 창보다 높다. 말풍선 자리는 창을 보고 있을 때만 없다.
    // 닫힘 → 최소화처럼 여닫기를 거치지 않은 바뀜에서도 맞는다.
    @Test func petStaysOnTopInEveryState() throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        for level in [NSWindow.Level.normal, .floating, PetWindowPolicy.aboveMenuBarLevel] {
            rig.host.windowLevel = level
            for state in [TerminalWindowState.covered, .front, .minimized, .closed, .minimized, .front, .closed] {
                rig.host.windowState = state
                let pet = rig.panel.level.rawValue
                #expect(pet >= NSWindow.Level.floating.rawValue, "\(level.rawValue) \(state)")
                #expect(!rig.host.isVisible || pet > level.rawValue, "\(level.rawValue) \(state)")
                #expect(rig.hasBubbleRoom == (state != .front), "\(level.rawValue) \(state)")
                #expect(rig.panel.frame == rig.placement.windowFrame)
            }
        }
    }

    // 규칙(AC6): 가려졌거나 최소화된 창을 열면 같은 프레임 그대로 앞으로 와 키 창이 되고, 돌아온 즉시 보인다. 펫은 그 창에 다시 앉는다.
    // 창 상태 알림이 `show` 안에서 와도 펫 정리는 한 번만 돈다.
    @Test(arguments: unseen)
    func openingBringsTheSameWindowForward(state: TerminalWindowState) throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        rig.host.windowState = state
        rig.host.shows = []
        rig.source.reads = 0
        rig.controller.openTerminal()
        #expect(rig.host.isVisible && rig.host.shows == [true])
        #expect(rig.source.reads == 1)
        #expect(rig.host.writes == 0 && rig.host.frame == StateHost.start)
        #expect(rig.controller.docking.isDocked && rig.isSeated && !rig.hasBubbleRoom)

        // 앞에 온 창은 다음 토글에 닫히고, 이때도 정리는 한 번이다.
        rig.source.reads = 0
        rig.controller.toggleTerminal()
        #expect(rig.host.windowState == .closed && rig.source.reads == 1 && rig.hasBubbleRoom)
    }

    // 규칙(AC9): 창이 가려지거나 최소화되면 숨었던 바깥 펫이 나타나고, 앞으로 돌아오면 다시 숨는다. 값이 바뀔 때 한 번만 정리한다.
    @Test(arguments: unseen)
    func petAppearsWhileTheWindowIsOutOfSight(state: TerminalWindowState) throws {
        let rig = try StateRig(controlRoom: true)
        defer { rig.cleanUp() }
        #expect(rig.controller.presence.hidden && rig.panel.alphaValue == 0 && rig.controller.pet.concealed)
        rig.source.reads = 0
        rig.host.windowState = state
        #expect(!rig.controller.presence.hidden && rig.panel.alphaValue == 1 && !rig.controller.pet.concealed)
        #expect(rig.hasBubbleRoom && rig.source.reads == 1)
        rig.host.windowState = .front
        #expect(rig.controller.presence.hidden && rig.panel.alphaValue == 0 && rig.controller.pet.concealed)
        #expect(rig.panel.isVisible && rig.source.reads == 2)
    }

    enum Bubble: CaseIterable { case reply, approval, question, call }

    // 규칙(AC9): 창을 못 보는 동안 답장·허락·질문·통화 말풍선이 보인다. 창이 앞으로 돌아오면 말풍선이 숨는다.
    @Test(arguments: unseen, Bubble.allCases)
    func bubblesShowWhileTheWindowIsOutOfSight(state: TerminalWindowState, bubble: Bubble) throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        let pet = rig.controller.pet
        rig.drawFrame()
        #expect(pet.terminalOpen && !pet.bubbleShown)
        rig.host.windowState = state
        let kind: PetBubbleKind
        switch bubble {
        case .reply:
            rig.source.petSnapshot = PetFixtures.snapshot(last: PetFixtures.message("new", seq: 2))
            kind = .reply
        case .approval:
            rig.source.petSnapshot = PetFixtures.snapshot(pending: [PetFixtures.approval()])
            kind = .approval
        case .question:
            rig.source.petSnapshot = PetFixtures.snapshot(pending: [PetFixtures.question()])
            kind = .approval
        case .call:
            rig.controller.voiceCalling = StateCalling()
            kind = .call
        }
        rig.controller.refresh()
        rig.drawFrame()
        #expect(!pet.terminalOpen && pet.bubbleShown && pet.bubbleNotice.kind == kind)
        #expect(pet.foldedBubble.frame.height > 0)

        rig.host.windowState = .front
        rig.drawFrame()
        #expect(pet.terminalOpen && !pet.bubbleShown)
    }

    // 규칙(AC10): 알림 정책이 보낸 알림은 창을 못 보는 동안 말풍선으로 보이고 `true`, 창이 앞에 있으면 `false`(다른 길로 알린다).
    @Test(arguments: unseen)
    func noticesAreAcceptedOnlyWhileTheWindowIsOutOfSight(state: TerminalWindowState) throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        #expect(!rig.controller.showNotice(id: "front", title: "보고 있음", body: "내용"))
        rig.host.windowState = state
        #expect(rig.controller.showNotice(id: "hidden", title: "작업 완료", body: "내용"))
        rig.drawFrame()
        #expect(rig.controller.pet.bubbleNotice.headline == "작업 완료" && rig.controller.pet.bubbleShown)
        rig.host.windowState = .front
        #expect(rig.controller.pet.bubbleNotice.headline != "작업 완료")
        #expect(!rig.controller.showNotice(id: "again", title: "보고 있음", body: "내용"))
    }

    // 규칙(AC10·11): 창이 막 가려져 기억한 상태가 낡았어도 알림을 받는 순간과 펫을 끌기 시작하는 순간에는 다시 본다.
    // 그러지 않으면 알림은 사라지고, 가려진 창이 펫과 함께 움직여 그 자리가 저장된다.
    @Test func staleStateIsRecheckedForNoticesAndDragStart() throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        rig.host.actual = .covered
        #expect(rig.controller.showNotice(id: "late", title: "작업 완료", body: "내용"))

        rig.host.windowState = .front
        rig.host.writes = 0
        rig.host.actual = .covered
        let origin = rig.placement.anchorOrigin
        rig.controller.pet.onDragMove?(CGPoint(x: origin.x + 60, y: origin.y))
        rig.controller.pet.onDragEnded?()
        #expect(rig.host.writes == 0 && rig.host.frame == StateHost.start)
    }

    // 규칙(AC11): 창을 못 보는 동안 펫을 끌면 펫만 움직인다. 창 프레임과 저장한 창 자리는 그대로고, 펫 자리만 저장한다.
    @Test(arguments: unseen)
    func draggingMovesOnlyThePet(state: TerminalWindowState) throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        rig.settings.setTerminalFrame(StateHost.start, for: .full)
        rig.host.windowState = state
        let origin = rig.placement.anchorOrigin
        rig.controller.pet.onDragMove?(CGPoint(x: origin.x + 60, y: origin.y + 20))
        rig.controller.pet.onDragMove?(CGPoint(x: origin.x + 120, y: origin.y + 40))
        rig.controller.pet.onDragEnded?()
        let moved = CGPoint(x: origin.x + 120, y: origin.y + 40)
        #expect(rig.placement.anchorOrigin == moved && rig.settings.position == moved)
        #expect(rig.host.writes == 0 && rig.host.frame == StateHost.start)
        #expect(rig.settings.terminalFrame(for: .full) == StateHost.start)
    }

    // 규칙(AC11): 끄는 도중 창이 가려지면 그 자리에 두고 펫만 손을 따라간다. 도중에 다시 앞으로 와도 그 사이 움직인 만큼 창이 튀지 않고,
    // 놓으면 펫이 창에 돌아가 앉는다. 다음 끌기부터 다시 함께 움직인다.
    @Test(arguments: unseen)
    func windowStaysPutWhenItsStateChangesMidDrag(state: TerminalWindowState) throws {
        let rig = try StateRig()
        defer { rig.cleanUp() }
        let origin = rig.placement.anchorOrigin
        func drag(_ dx: CGFloat, from start: CGPoint) { rig.controller.pet.onDragMove?(CGPoint(x: start.x + dx, y: start.y)) }
        drag(30, from: origin)
        let left = StateHost.start.offsetBy(dx: 30, dy: 0)
        #expect(rig.host.frame == left)
        rig.host.windowState = state
        drag(150, from: origin)
        rig.host.windowState = .front
        #expect(rig.placement.anchorOrigin == CGPoint(x: origin.x + 150, y: origin.y))     // 손에서 빠져나가지 않는다
        drag(200, from: origin)
        #expect(rig.host.frame == left && rig.placement.anchorOrigin.x == origin.x + 200)
        rig.controller.pet.onDragEnded?()
        #expect(rig.host.frame == left && rig.host.writes == 1 && rig.isSeated)

        let seated = rig.placement.anchorOrigin
        drag(-20, from: seated)
        #expect(rig.host.frame == left.offsetBy(dx: -20, dy: 0))
        rig.controller.pet.onDragEnded?()
    }

    // 규칙: 다른 앱이 활성화되면 가림을 다시 본다. 자주 불리는 `refresh()`는 창 목록을 조회하지 않고, 정리한 뒤에는 아무 알림도 받지 않는다.
    @Test func activationOfAnotherAppRechecksTheWindow() async throws {
        let rig = try StateRig(controlRoom: true)
        defer { rig.cleanUp() }
        /// 시스템 알림을 넣고 처리될 틈을 준다(1초 타이머가 대신 돌기 전에 끝난다).
        func activate() async {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
            try? await Task.sleep(for: .milliseconds(50))
        }
        rig.host.refreshes = 0
        rig.controller.refresh()
        #expect(rig.host.refreshes == 0 && rig.controller.presence.hidden)
        rig.host.actual = .covered
        await activate()
        #expect(rig.host.refreshes > 0 && !rig.controller.presence.hidden)

        rig.controller.tearDown()
        rig.host.refreshes = 0
        let listening = rig.host.onWindowStateChanged != nil
        await activate()
        #expect(!listening && rig.host.refreshes == 0)
    }
}

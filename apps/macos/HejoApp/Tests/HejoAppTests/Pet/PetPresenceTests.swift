// 바깥 펫 숨김 시험(갈래 P, 수락 기준 B1–B4). 순수 규칙(`PetPresence`)은 값으로, 컨트롤러 반영은 가짜 터미널 창으로 확인한다.
// 터미널을 열고 관제실 칸이 보이면 펫 패널이 투명해지고 펫 뷰가 누름을 받지 않되(`PetView.concealed`) 패널은 계속 떠 있어야 한다(세 손가락 탭 허용 판정이 `panel.isVisible`을 쓴다).
// 임시 UserDefaults 도메인과 가짜 창만 쓴다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

// MARK: 모의 부품

@MainActor private final class PresenceHost: PetTerminalHost {
    var windowState = TerminalWindowState.closed { didSet { if windowState != oldValue { onWindowStateChanged?() } } }
    var isVisible: Bool { windowState == .covered || windowState == .front }
    var onWindowStateChanged: (() -> Void)?
    var frame = CGRect(x: 100, y: 100, width: 1280, height: 800)
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { windowState = .front }
    func hide() { windowState = .closed }
}

@MainActor private final class PresenceSource: PetStateSource {
    var petSnapshot = PetSnapshot()
}

@MainActor private final class PresenceActions: PetActions {
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
}

// MARK: 순수 규칙

@Suite struct PetPresenceRuleTests {
    // 규칙(B1·B3): 사용자가 창을 보고 있고(맨 앞이거나 열리는 중) 관제실 칸이 보일 때만 숨는다(네 가지 경우).
    @Test func hiddenConditionTable() {
        #expect(PetPresence.hidden(terminalOpen: true, controlRoomVisible: true))
        #expect(!PetPresence.hidden(terminalOpen: true, controlRoomVisible: false))
        #expect(!PetPresence.hidden(terminalOpen: false, controlRoomVisible: true))
        #expect(!PetPresence.hidden(terminalOpen: false, controlRoomVisible: false))
    }

    // 규칙(B1·B2): 목표가 바뀌면 0.25초 페이드로 숨김은 불투명도 0, 보임은 1. 같은 목표를 반복하면 다시 페이드하지 않는다.
    @Test func fadesOnlyWhenTargetChanges() {
        var state = PetPresence.State()
        #expect(state.update(hidden: false, reducedMotion: false) == nil)       // 처음은 보임
        let hide = state.update(hidden: true, reducedMotion: false)
        #expect(hide == PetPresence.Fade(hidden: true, alpha: 0, duration: 0.25))
        #expect(state.hidden)
        #expect(state.update(hidden: true, reducedMotion: false) == nil)        // 같은 목표: 재페이드 없음
        let show = state.update(hidden: false, reducedMotion: false)
        #expect(show == PetPresence.Fade(hidden: false, alpha: 1, duration: 0.25))
        #expect(state.update(hidden: false, reducedMotion: false) == nil)
    }

    // 규칙: 동작 줄이기에서는 페이드 없이 바로 바꾼다.
    @Test func reducedMotionAppliesInstantly() {
        var state = PetPresence.State()
        #expect(state.update(hidden: true, reducedMotion: true)?.duration == 0)
        #expect(state.update(hidden: false, reducedMotion: true)?.duration == 0)
    }
}

// MARK: 컨트롤러 반영

@Suite @MainActor struct PetPresenceControllerTests {
    private func makeController(host: PresenceHost, defaults: UserDefaults, controlRoom: @escaping () -> Bool) throws -> PetController {
        let settings = PetSettings(defaults: defaults)
        let controller = try PetController(host: host, source: PresenceSource(), actions: PresenceActions(), settings: settings,
                                           atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        controller.reducedMotion = { true }      // 여닫기·페이드를 바로 끝낸다
        controller.controlRoomVisible = controlRoom
        controller.pet.animationsAllowed = false
        return controller
    }

    // 규칙(B1·B2·B4): 관제실 칸이 보일 때 열면 펫이 투명해지고 누름을 받지 않으며 패널은 그대로 떠 있다(세 손가락 탭 허용 유지).
    // 닫으면 다시 불투명해지고 누름을 받는다.
    @Test func openHidesAndCloseShowsWithPanelStillVisible() throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-presence")
        defer { cleanup() }
        let host = PresenceHost()
        let controller = try makeController(host: host, defaults: defaults, controlRoom: { true })
        defer { controller.tearDown() }
        controller.show()
        #expect(controller.panel.alphaValue == 1 && !controller.pet.concealed)

        controller.openTerminal()
        #expect(host.isVisible)
        #expect(controller.presence.hidden)
        #expect(controller.panel.alphaValue == 0 && controller.pet.concealed)
        #expect(controller.panel.isVisible)                                   // 내리지 않는다
        controller.refresh()                                                  // 1초 갱신이 돌아도 같은 목표
        #expect(controller.presence.hidden && controller.panel.alphaValue == 0 && controller.pet.concealed)

        controller.closeTerminal()
        #expect(!host.isVisible)
        #expect(!controller.presence.hidden)
        #expect(controller.panel.alphaValue == 1 && !controller.pet.concealed)
        #expect(controller.panel.isVisible)
    }

    // 규칙(AC9): 창이 가려지거나 최소화되면 관제실 칸도 보이지 않으므로 바깥 펫이 나타나 누름을 받고, 창이 앞으로 돌아오면 다시 숨는다.
    @Test(arguments: [TerminalWindowState.covered, .minimized])
    func coveredOrMinimizedWindowBringsThePetBack(state: TerminalWindowState) throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-presence-covered")
        defer { cleanup() }
        let host = PresenceHost()
        let controller = try makeController(host: host, defaults: defaults, controlRoom: { true })
        defer { controller.tearDown() }
        controller.show()
        controller.openTerminal()
        #expect(controller.presence.hidden && controller.panel.alphaValue == 0)

        host.windowState = state
        #expect(!controller.presence.hidden && controller.panel.alphaValue == 1 && !controller.pet.concealed)
        controller.refresh()                                                  // 1초 갱신이 돌아도 그대로 보인다
        #expect(!controller.presence.hidden && controller.panel.alphaValue == 1)

        host.windowState = .front
        #expect(controller.presence.hidden && controller.panel.alphaValue == 0 && controller.pet.concealed)
        #expect(controller.panel.isVisible)
    }

    // 규칙(B3): 관제실 칸을 꺼 두었으면 열어도 펫은 숨지 않는다. 열린 동안 칸을 켜면 다음 갱신에서 숨는다.
    @Test func controlRoomOffKeepsPetShown() throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-presence-off")
        defer { cleanup() }
        let host = PresenceHost()
        var controlRoom = false
        let controller = try makeController(host: host, defaults: defaults, controlRoom: { controlRoom })
        defer { controller.tearDown() }
        controller.show()
        controller.toggleTerminal()
        #expect(host.isVisible)
        #expect(!controller.presence.hidden)
        #expect(controller.panel.alphaValue == 1 && !controller.pet.concealed)

        controlRoom = true
        controller.refresh()
        #expect(controller.presence.hidden && controller.panel.alphaValue == 0 && controller.pet.concealed)
    }

    // 규칙: 정리하면 패널 투명도와 펫의 누름 받기를 되돌린다.
    @Test func tearDownRestoresPanel() throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-presence-teardown")
        defer { cleanup() }
        let host = PresenceHost()
        let controller = try makeController(host: host, defaults: defaults, controlRoom: { true })
        controller.show()
        controller.openTerminal()
        #expect(controller.panel.alphaValue == 0 && controller.pet.concealed)
        controller.tearDown()
        #expect(controller.panel.alphaValue == 1 && !controller.pet.concealed)
    }
}

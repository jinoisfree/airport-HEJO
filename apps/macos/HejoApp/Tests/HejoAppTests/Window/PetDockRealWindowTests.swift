// 10단계 보완 2(갈래 E): AX 스모크 PET 실패(창 +40pt → 펫 0pt, 펫 -27pt 끌기 → 창 -60pt) 회귀 시험. 시험 함수 이름은 `pet_`로 시작한다.
// 가짜 창이 아니라 진짜 `TerminalWindowController`(NSPanel)와 진짜 `PetController`(펫 패널)를 띄워, 스모크처럼 펫 '패널' 프레임과 창 프레임의
// 이동량을 잰다. 펫은 기본 자리(화면 오른쪽 아래)에 둔다 — 스모크가 실패한 자리다(펫이 화면 오른쪽 가장자리 근처라 펫 제한·말풍선 제한이 걸렸다).
// 연결은 시작하지 않고(`startsModel: false`) 설정은 임시 `UserDefaults`다. 화면이 없거나 작은 환경이면 건너뛴다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor private final class RealSource: PetStateSource { var petSnapshot = PetSnapshot() }
@MainActor private final class RealActions: PetActions {
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
}

/// 스프라이트 시트를 읽는 데 1~2초 걸려(메인 액터를 막는다) 이 파일의 시험이 함께 쓴다.
@MainActor private let sharedAtlas = try! SpriteAtlas()

/// 진짜 터미널 창과 진짜 펫 패널. 창 이동 알림(`NSWindow.didMoveNotification`)과 펫 쪽 창 알림 횟수를 센다.
@MainActor private final class RealRig {
    let suite = "hejo.test.pet-real-dock." + UUID().uuidString
    let defaults: UserDefaults
    let settings: PetSettings
    let terminal: TerminalWindowController
    let pet: PetController
    let visible: CGRect
    private(set) var windowMoves = 0
    private(set) var frameNotices = 0
    private var token: NSObjectProtocol?

    init?() throws {
        guard let visible = NSScreen.main?.visibleFrame, visible.width >= 1400, visible.height >= 900 else { return nil }
        self.visible = visible
        defaults = UserDefaults(suiteName: suite)!
        settings = PetSettings(defaults: defaults)
        settings.terminalSize = CGSize(width: 1280, height: 768)        // 스모크 때의 창 크기
        let dependencies = TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") })
        terminal = TerminalWindowController(dependencies: dependencies, sizeSettings: settings, startsModel: false)
        pet = try PetController(host: terminal, source: RealSource(), actions: RealActions(), settings: settings,
                                atlas: sharedAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        pet.pet.animationsAllowed = false
        pet.show()
        pet.placePet(at: PetLayout.defaultOrigin(visible: visible, scale: pet.pet.petScale))
        // 펫 컨트롤러가 건 창 알림을 감싸 횟수를 센다(되먹임이 있으면 늘어난다).
        let forward = terminal.onFrameChanged
        terminal.onFrameChanged = { [unowned self] frame in frameNotices += 1; forward?(frame) }
        token = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: terminal.panel, queue: nil) { [unowned self] _ in
            MainActor.assumeIsolated { windowMoves += 1 }
        }
    }

    func cleanUp() {
        if let token { NotificationCenter.default.removeObserver(token) }
        pet.tearDown(); terminal.hide()
        defaults.removePersistentDomain(forName: suite)
    }

    /// 실제 펫 클릭과 같은 경로로 연다(변형이 끝날 때까지 기다린다).
    func open() {
        pet.openTerminal()
        settle()
    }

    func settle() {
        spin(0.5)
        if pet.flow.isAnimating { pet.flow.tick() }
        spin()
    }

    func spin(_ seconds: TimeInterval = 0.25) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func resetCounts() { windowMoves = 0; frameNotices = 0 }

    var window: CGRect { terminal.panel.frame }
    var panel: CGRect { pet.panel.frame }
    var sprite: CGRect { pet.placementTarget!.globalSprite }

    /// 실제 PetView 입력(누름 → 끌기 n번 → 뗌)으로 펫을 `dx, dy`만큼 끈다. 스모크의 CGEvent 끌기처럼 여러 번에 나눠 보낸다.
    func dragPet(dx: CGFloat, dy: CGFloat, steps: Int = 12) throws {
        let center = PetLayout.visibleSprite(in: pet.pet.spriteRect)
        let candidates = [CGPoint(x: center.midX, y: center.midY), CGPoint(x: center.midX, y: center.midY + 20), CGPoint(x: center.midX, y: center.midY - 20),
                          CGPoint(x: center.midX - 20, y: center.midY), CGPoint(x: center.midX + 20, y: center.midY)]
        let point = try #require(candidates.first { pet.pet.spriteContains($0) })
        let press = pet.panel.convertPoint(toScreen: point)
        var pointer = press
        pet.pet.pointerLocation = { pointer }
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: pet.panel.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        pet.pet.mouseDown(with: event(.leftMouseDown))
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            pointer = CGPoint(x: press.x + dx * t, y: press.y + dy * t)
            pet.pet.mouseDragged(with: event(.leftMouseDragged))
        }
        pet.pet.mouseUp(with: event(.leftMouseUp))
        spin()
    }
}

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1) -> Bool { abs(a - b) <= tolerance }

@Suite(.serialized) @MainActor struct PetDockRealWindowTests {
    // 규칙: 열린 터미널 창을 `setFrameOrigin`으로 +40pt 옮기면 펫(스프라이트와 펫 패널 둘 다)이 +40pt 따라온다.
    // 화면 오른쪽 가장자리 근처라 펫이 화면 밖으로 조금 나가도 제한하지 않는다. 창 이동 알림은 1회, 펫 쪽은 창을 다시 쓰지 않는다.
    @Test func pet_windowSetFrameOriginMovesThePetOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        #expect(rig.terminal.isVisible)
        let window = rig.window, panel = rig.panel, sprite = rig.sprite
        rig.resetCounts()
        rig.terminal.panel.setFrameOrigin(CGPoint(x: window.minX + 40, y: window.minY))
        rig.spin()
        #expect(near(rig.window.minX - window.minX, 40) && near(rig.window.minY, window.minY))
        #expect(near(rig.sprite.minX - sprite.minX, 40) && near(rig.sprite.minY, sprite.minY))
        #expect(near(rig.panel.minX - panel.minX, 40) && near(rig.panel.minY, panel.minY))
        #expect(rig.windowMoves == 1 && rig.frameNotices == 1)        // 되먹임 없음: 펫이 창을 다시 옮기지 않았다
        #expect(rig.settings.position == rig.sprite.origin)            // 따라온 펫 자리를 저장한다
    }

    // 규칙: 접근성 위치 설정(AXPosition, 스모크의 `winmove`가 부르는 AppKit 처리 경로)으로 창을 옮겨도 펫이 같은 만큼 따라온다.
    @Test func pet_accessibilityPositionMovesThePetOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        let window = rig.window, panel = rig.panel
        rig.resetCounts()
        // 같은 프로세스에서 부르는 이 경로는 AppKit 화면 좌표(왼쪽 아래 원점)를 받는다(실측: 왼쪽 위 원점 값을 주면 세로로 어긋났다).
        rig.terminal.panel.accessibilitySetValue(NSValue(point: CGPoint(x: window.minX + 40, y: window.minY)), forAttribute: .position)
        rig.spin()
        #expect(near(rig.window.minX - window.minX, 40) && near(rig.window.minY, window.minY))
        #expect(near(rig.panel.minX - panel.minX, 40) && near(rig.panel.minY, panel.minY))
        #expect(rig.windowMoves == 1 && rig.frameNotices == 1)
    }

    // 규칙: 펫을 실제 마우스 입력으로 -27pt 끌면 창도 -27pt 움직인다(두 번 적용되지 않는다). 끌기 이동마다 창 이동은 1회다.
    @Test func pet_draggingThePetMovesTheWindowOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        let window = rig.window, panel = rig.panel, sprite = rig.sprite
        rig.resetCounts()
        try rig.dragPet(dx: -27, dy: 0, steps: 6)
        #expect(near(rig.sprite.minX - sprite.minX, -27) && near(rig.sprite.minY, sprite.minY))
        #expect(near(rig.panel.minX - panel.minX, -27) && near(rig.panel.minY, panel.minY))
        #expect(near(rig.window.minX - window.minX, -27) && near(rig.window.minY, window.minY))
        #expect(rig.windowMoves == rig.frameNotices && rig.windowMoves >= 1 && rig.windowMoves <= 6)   // 끌기 이동마다 창 쓰기 1회
        #expect(rig.terminal.isVisible)                                                                 // 끌기는 클릭이 아니다
    }

    // 규칙: 스모크 순서 그대로 — 창 +40pt(펫이 화면 가장자리 밖으로 조금 나간다) 뒤 펫 -60pt 끌기. 두 번 모두 펫 패널과 창 이동량이 같다.
    // 고치기 전 같은 순서의 실측: 창 +40 → 펫 패널 0, 펫 끌기 -60 → 펫 패널 -27·창 -80(창을 화면 안으로 따로 밀었다).
    @Test func pet_smokeSequenceKeepsBothDirectionsOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        var window = rig.window, panel = rig.panel
        rig.terminal.panel.setFrameOrigin(CGPoint(x: window.minX + 40, y: window.minY))
        rig.spin()
        #expect(near(rig.window.minX - window.minX, 40) && near(rig.panel.minX - panel.minX, 40))
        window = rig.window; panel = rig.panel
        try rig.dragPet(dx: -60, dy: 0)
        #expect(near(rig.panel.minX - panel.minX, -60) && near(rig.window.minX - window.minX, -60))
        // 끌고 난 뒤 창을 다시 옮겨도 붙은 상대 위치가 그대로다.
        window = rig.window; panel = rig.panel
        rig.terminal.panel.setFrameOrigin(CGPoint(x: window.minX - 33, y: window.minY + 21))
        rig.spin()
        #expect(near(rig.panel.minX - panel.minX, -33) && near(rig.panel.minY - panel.minY, 21))
    }

    // 규칙: 터미널이 열려 있는 동안 펫 패널은 숨은 말풍선 자리 없이 펫 칸(+여백 12)만 감싸고, 닫으면 말풍선 자리가 돌아온다.
    @Test func pet_panelWrapsOnlyThePetWhileTheTerminalIsOpen() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        let closed = rig.panel
        rig.open()
        #expect(rig.panel == rig.sprite.insetBy(dx: -12, dy: -12).integral)
        rig.pet.closeTerminal()
        rig.settle()
        #expect(!rig.terminal.isVisible)
        #expect(rig.panel.height > rig.sprite.height + 24 + 40)      // 접힌 말풍선 자리가 다시 들어 있다
        #expect(near(rig.panel.height, closed.height))
    }
}

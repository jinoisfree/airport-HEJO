// 10단계 보완 2(갈래 E): AX 스모크 PET 실패(창 +40pt → 펫 0pt, 펫 -27pt 끌기 → 창 -60pt) 회귀 시험. 시험 함수 이름은 `pet_`로 시작한다.
// 가짜 창이 아니라 진짜 `TerminalWindowController`(NSPanel)와 진짜 `PetController`(펫 패널)를 띄워, 스모크처럼 펫 '패널' 프레임과 창 프레임의
// 이동량을 잰다. 펫은 기본 자리(화면 오른쪽 아래)에 둔다 — 스모크가 실패한 자리다(펫이 화면 오른쪽 가장자리 근처라 펫 제한·말풍선 제한이 걸렸다).
// 창은 화면의 보이는 영역 밖으로 나가지 않는다. 그래서 1:1 이동은 벽에서 먼 쪽(왼쪽)으로 재고, 벽 쪽으로는 창이 영역 안에 머무는지를 잰다.
// 연결은 시작하지 않고(`startsModel: false`) 설정은 임시 `UserDefaults`다. 화면이 없거나 작은 환경이면 건너뛴다.
// 여닫기(창 자체의 0.16초 나타남)의 실제 창 단정(바로 보임·키 창·되돌리기·동작 줄이기·닫은 뒤 포커스)도 여기 있다.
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


/// 진짜 터미널 창과 진짜 펫 패널. 창 이동 알림(`NSWindow.didMoveNotification`)과 펫 쪽 창 알림 횟수를 센다.
@MainActor private final class RealRig {
    let suite = TestDefaults.name("pet-real-dock")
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
        terminal = TerminalWindowController(dependencies: dependencies.memoryPhotos(), sizeSettings: settings, startsModel: false)
        terminal.coverage = { _ in false }                              // 시험하는 Mac에 떠 있는 다른 앱 창에 결과가 흔들리지 않게 한다
        pet = try PetController(host: terminal, source: RealSource(), actions: RealActions(), settings: settings,
                                atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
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
        TestDefaults.remove(suite)
    }

    /// 실제 펫 클릭과 같은 경로로 연다(나타남이 끝날 때까지 기다린다).
    func open() {
        pet.openTerminal()
        settle()
    }

    /// 나타남·사라짐이 끝나기를 기다린다(끝나면 바로 돌아온다. 한도 1초, 넘으면 시험 실패).
    func settle() {
        let done = spin(until: { !pet.flow.isAnimating }, timeout: 1)
        #expect(done, "여닫기 전환이 1초 안에 끝나지 않았다")
        spin()
    }

    /// 메인 실행 고리를 짧게 돌린다. 조건이 참이 되면 바로 돌아온다(메인 스레드를 오래 붙잡지 않는다).
    /// 조건이 없으면 `minimum`(기본 0.02초, 60Hz 한 프레임 이상)만 돌려 창 이동 알림·되먹임이 처리될 틈을 준다.
    @discardableResult
    func spin(until condition: () -> Bool = { false }, timeout: TimeInterval = 0.02) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.main.run(until: min(deadline, Date().addingTimeInterval(0.005)))
        }
        return true
    }

    /// 창의 접근성 위치(AXPosition)를 설정한다. 접근성 클라이언트의 위치 설정이 도착하는 창 쪽 처리기
    /// (`accessibilitySetPositionAttribute:`, 받은 위치를 창 프레임에 적용한다)를 부른다.
    /// 공개 진입점 `accessibilitySetValue(_:forAttribute:)`를 쓰지 않는 까닭(실측): 같은 프로세스에서 어떤 뷰든 한 번이라도
    /// `setAccessibilityLabel`·`setAccessibilityIdentifier` 같은 NSAccessibility 속성 설정자를 부르면(입력칸 `ComposerTextView`가 그렇다,
    /// 시험에서는 `ComposerEditCommandTests`가 먼저 돌 때), 그 뒤 이 진입점이 창의 위치 설정을 오류 없이 버린다(창 이동 알림 0, 프레임 그대로,
    /// 1.5초를 기다려도 같다). 키 창·첫 응답자·입력기 창·주 메뉴·`finishLaunching`과는 관계없음을 하나씩 확인했다.
    /// 진입점이 실제로 부르는 처리기를 직접 불러 시험이 앞서 돈 시험의 프로세스 상태에 기대지 않게 한다.
    func setAccessibilityPosition(_ point: CGPoint) {
        let handler = Selector(("accessibilitySetPositionAttribute:"))
        #expect(terminal.panel.responds(to: handler), "AppKit 창의 AXPosition 처리기가 없다")
        _ = terminal.panel.perform(handler, with: NSValue(point: point))
    }

    /// 전환 도중을 보려고 정해진 시간만 돌린다.
    func spin(_ seconds: TimeInterval) { spin(timeout: seconds) }
    func resetCounts() { windowMoves = 0; frameNotices = 0 }

    var window: CGRect { terminal.panel.frame }
    var panel: CGRect { pet.panel.frame }
    var sprite: CGRect { pet.placementTarget!.globalSprite }

    /// 실제 PetView 입력(누름 → 끌기 n번 → 뗌)으로 펫을 `dx, dy`만큼 끈다. 스모크의 CGEvent 끌기처럼 여러 번에 나눠 보낸다.
    /// `each`는 끌기 이동마다(떼기 전) 부른다.
    func dragPet(dx: CGFloat, dy: CGFloat, steps: Int = 12, each: () -> Void = {}) throws {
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
            each()
        }
        pet.pet.mouseUp(with: event(.leftMouseUp))
        spin()
    }
}

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1) -> Bool { abs(a - b) <= tolerance }

@Suite(.serialized, .oneWindow) @MainActor struct PetDockRealWindowTests {
    // 규칙: 열린 터미널 창을 `setFrameOrigin`으로 -40pt(벽에서 먼 쪽) 옮기면 펫(스프라이트와 펫 패널 둘 다)이 -40pt 따라온다.
    // 창 이동 알림은 1회, 펫 쪽은 창을 다시 쓰지 않는다.
    @Test func pet_windowSetFrameOriginMovesThePetOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        #expect(rig.terminal.isVisible)
        let window = rig.window, panel = rig.panel, sprite = rig.sprite
        rig.resetCounts()
        rig.terminal.panel.setFrameOrigin(CGPoint(x: window.minX - 40, y: window.minY))
        rig.spin()
        #expect(near(rig.window.minX - window.minX, -40) && near(rig.window.minY, window.minY))
        #expect(near(rig.sprite.minX - sprite.minX, -40) && near(rig.sprite.minY, sprite.minY))
        #expect(near(rig.panel.minX - panel.minX, -40) && near(rig.panel.minY, panel.minY))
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
        rig.setAccessibilityPosition(CGPoint(x: window.minX - 40, y: window.minY))
        rig.spin()
        #expect(near(rig.window.minX - window.minX, -40) && near(rig.window.minY, window.minY))
        #expect(near(rig.panel.minX - panel.minX, -40) && near(rig.panel.minY, panel.minY))
        #expect(rig.windowMoves == 1 && rig.frameNotices == 1)
    }

    // 규칙: 펫을 실제 마우스 입력으로 -27pt 끌면 창도 -27pt 움직인다(두 번 적용되지 않는다). 끌기 이동마다 창 이동은 1회다.
    @Test func pet_draggingThePetMovesTheWindowOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        let window = rig.window, panel = rig.panel, sprite = rig.sprite
        rig.resetCounts()
        #expect(rig.settings.terminalFrame(for: .full) == nil)
        try rig.dragPet(dx: -27, dy: 0, steps: 6) {
            #expect(rig.settings.terminalFrame(for: .full) == nil)
        }
        #expect(rig.settings.terminalFrame(for: .full) == rig.window)
        #expect(near(rig.sprite.minX - sprite.minX, -27) && near(rig.sprite.minY, sprite.minY))
        #expect(near(rig.panel.minX - panel.minX, -27) && near(rig.panel.minY, panel.minY))
        #expect(near(rig.window.minX - window.minX, -27) && near(rig.window.minY, window.minY))
        #expect(rig.windowMoves == rig.frameNotices && rig.windowMoves >= 1 && rig.windowMoves <= 6)   // 끌기 이동마다 창 쓰기 1회
        #expect(rig.terminal.isVisible)                                                                 // 끌기는 클릭이 아니다
    }

    @Test func pet_reopeningKeepsSavedFramesAfterMovingTheWaitingPet() throws {
        let candidate = try RealRig()
        let rig = try #require(candidate)
        defer { rig.cleanUp() }
        rig.pet.reducedMotion = { true }
        let full = CGRect(x: rig.visible.minX + 15, y: rig.visible.minY + 20, width: 1280, height: 768)
        let light = CGRect(x: rig.visible.minX + 100, y: rig.visible.minY + 40, width: 420, height: 800)
        rig.settings.setTerminalFrame(full, for: .full)
        rig.settings.setTerminalFrame(light, for: .light)
        rig.open()
        #expect(rig.window == full)
        rig.pet.closeTerminal()
        let idle = CGPoint(x: rig.visible.midX, y: rig.visible.midY)
        rig.pet.placePet(at: idle)
        rig.open()
        #expect(rig.window == full)
        try #require(rig.terminal.model.switchTerminalMode())
        #expect(rig.window == light && rig.pet.panel.alphaValue == 0 && rig.pet.pet.concealed)
        rig.pet.closeTerminal()
        rig.pet.placePet(at: idle)
        let waiting = rig.sprite
        rig.open()
        #expect(rig.window == light && rig.sprite == waiting)
        rig.terminal.panel.setFrameOrigin(CGPoint(x: light.minX + 40, y: light.minY))
        rig.spin()
        #expect(rig.sprite == waiting)
        #expect(rig.settings.terminalFrame(for: .light) == light.offsetBy(dx: 40, dy: 0))
        try #require(rig.terminal.model.switchTerminalMode())
        #expect(rig.window == full && rig.pet.panel.alphaValue == 1 && !rig.pet.pet.concealed)
        #expect(rig.settings.terminalFrame(for: .full) == full)
        print("WIN pet-reopen full=\(rig.window) light=\(light) hiddenPetStayed=\(waiting)")
    }

    // 규칙: 스모크 순서(창 옮기기 → 펫 끌기 → 창 옮기기)를 벽에 닿지 않는 방향으로. 세 번 모두 펫 패널과 창 이동량이 같다.
    @Test func pet_smokeSequenceKeepsBothDirectionsOneToOne() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        var window = rig.window, panel = rig.panel
        rig.terminal.panel.setFrameOrigin(CGPoint(x: window.minX - 40, y: window.minY))
        rig.spin()
        #expect(near(rig.window.minX - window.minX, -40) && near(rig.panel.minX - panel.minX, -40))
        window = rig.window; panel = rig.panel
        try rig.dragPet(dx: -60, dy: 0)
        #expect(near(rig.panel.minX - panel.minX, -60) && near(rig.window.minX - window.minX, -60))
        // 끌고 난 뒤 창을 다시 옮겨도 붙은 상대 위치가 그대로다.
        window = rig.window; panel = rig.panel
        rig.terminal.panel.setFrameOrigin(CGPoint(x: window.minX - 33, y: window.minY - 21))
        rig.spin()
        #expect(near(rig.panel.minX - panel.minX, -33) && near(rig.panel.minY - panel.minY, -21))
    }

    // 규칙(창 제한): 펫을 화면 밖 방향(오른쪽·위·왼쪽·아래)으로 끌어도 끄는 동안 매 이동마다 창 프레임이 보이는 영역 안이다.
    // 놓은 뒤 창은 움직이지 않고, 펫은 창 가로 범위 안에서 창에 붙은 자리(창이 펫 위면 창 밑)로 돌아가 앉는다.
    @Test func pet_draggingTowardTheEdgesKeepsTheWindowInsideTheVisibleFrame() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.open()
        let visible = rig.visible
        func inside(_ frame: CGRect) -> Bool {
            frame.minX >= visible.minX - 0.5 && frame.maxX <= visible.maxX + 0.5 && frame.minY >= visible.minY - 0.5 && frame.maxY <= visible.maxY + 0.5
        }
        #expect(inside(rig.window))
        var outside: [CGRect] = []
        for (dx, dy) in [(CGFloat(400), CGFloat(0)), (0, 700), (-3000, 0), (0, -3000), (2500, 2500)] {
            let size = rig.window.size
            try rig.dragPet(dx: dx, dy: dy, steps: 8) { if !inside(rig.window) { outside.append(rig.window) } }
            #expect(rig.window.size == size)
            #expect(inside(rig.window), "놓은 뒤 창이 영역 밖: \(rig.window) 영역 \(visible)")
            // 놓은 뒤: 펫 발 중심이 창 가로 범위 안이고, 창 머리(또는 창 밑)에 붙어 있다.
            let foot = PetLayout.visibleSprite(in: rig.sprite), body = PetLayout.placementSprite(in: rig.sprite)
            #expect(foot.midX >= rig.window.minX - 1 && foot.midX <= rig.window.maxX + 1)
            let perched = near(body.minY + PetLayout.headerPerch, rig.window.maxY)
                || (rig.window.minY >= body.maxY - 1 && rig.window.minY <= rig.sprite.maxY + 8 + 1)
            let pushedByScreen = body.maxY >= NSScreen.main!.frame.maxY - 1 || rig.sprite.minY <= NSScreen.main!.frame.minY + 1
            #expect(perched || pushedByScreen, "놓은 뒤 펫이 창에 붙지 않았다: 펫 \(rig.sprite) 창 \(rig.window)")
        }
        #expect(outside.isEmpty, "끄는 동안 창이 영역 밖으로 나갔다: \(outside.prefix(3))")
        #expect(rig.terminal.isVisible)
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

    // 규칙: 열기 입력 직후 실제 창이 화면에 있고 키 창이며, 나타나는 동안만 흐리고 작다. 끝나면 제 모양이고 펫이 창 위에 걸터앉는다.
    // 닫으면 창이 숨고 키 창 자리를 내놓는다(포커스가 원래 앱으로 돌아간다). 숨은 창의 모양은 제 모양으로 돌아가 있다.
    @Test func pet_openShowsTheRealWindowAtOnceAndCloseGivesFocusBack() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.pet.openTerminal()
        #expect(rig.terminal.isVisible)                                                // 입력 직후 실제 창이 있다
        #expect(rig.pet.flow.isAnimating && rig.terminal.appearanceState.opacity < 1 && rig.terminal.appearanceState.scale < 1)
        #expect(rig.pet.panel.level.rawValue > rig.terminal.windowLevel.rawValue)      // 나타나는 동안에도 펫이 창 위다
        // 키 창은 프로세스에 하나라 병렬로 도는 다른 실제 창 시험과 겨룬다. 고정 50ms 대신 키 창이 될 때까지(한도 2초) 기다린다.
        #expect(rig.spin(until: { rig.terminal.panel.isKeyWindow }, timeout: 2))        // 곧 키 창이 된다
        rig.settle()
        #expect(!rig.pet.flow.isAnimating && rig.terminal.appearanceState.opacity == 1 && rig.terminal.appearanceState.scale == 1)
        #expect(rig.panel == rig.sprite.insetBy(dx: -12, dy: -12).integral)              // 1:1 붙기 배치
        rig.pet.closeTerminal()
        #expect(rig.terminal.isVisible && rig.terminal.appearanceState.opacity < 1)       // 바로 흐려지기 시작한다
        rig.settle()
        #expect(!rig.terminal.isVisible && !rig.terminal.panel.isKeyWindow && NSApp.keyWindow !== rig.terminal.panel)
        #expect(rig.terminal.appearanceState.opacity == 1 && rig.terminal.appearanceState.scale == 1)
    }

    // 규칙(AC-04): 나타나는 도중에 닫으면 지금 모양에서 되돌아가 닫히고, 사라지는 도중에 열면 같은 창이 다시 커진다.
    @Test func pet_reversingMidTransitionUsesTheSameWindow() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.pet.openTerminal()
        rig.spin(0.05)
        rig.pet.closeTerminal()
        #expect(rig.pet.flow.isAnimating && !rig.pet.flow.isOpenOrOpening)
        rig.settle()
        #expect(!rig.terminal.isVisible && rig.terminal.appearanceState.opacity == 1)
        rig.open()
        rig.pet.closeTerminal()
        rig.spin(0.05)
        rig.pet.openTerminal()
        rig.settle()
        #expect(rig.terminal.isVisible && rig.terminal.appearanceState.opacity == 1 && rig.terminal.appearanceState.scale == 1)
        #expect(rig.panel == rig.sprite.insetBy(dx: -12, dy: -12).integral)
    }

    // 규칙(AC3·6·9): 창은 다른 앱과 같은 높이에 있고 펫은 그보다 높다. 창이 가려지면 숨었던 펫이 말풍선 자리와 함께 나타나고, 다시 열면
    // 여는 효과 없이 같은 자리에서 앞으로 와 키 창이 된다.
    @Test func pet_staysAboveTheWindowAndReturnsWhenItIsCovered() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.pet.reducedMotion = { true }
        rig.pet.controlRoomVisible = { true }
        rig.open()
        func petIsAbove() -> Bool {
            rig.pet.panel.level.rawValue >= NSWindow.Level.floating.rawValue && rig.pet.panel.level.rawValue > rig.terminal.windowLevel.rawValue
        }
        #expect(rig.terminal.windowLevel == .normal && petIsAbove())
        #expect(rig.pet.panel.alphaValue == 0 && rig.pet.pet.concealed)
        let frame = rig.window

        // 막 앞으로 온 창은 잠깐 앞에 있는 것으로 친다. 그 확인이 끝난 뒤에 가려져도 1초 타이머가 스스로 알아챈다.
        rig.spin(0.4)
        rig.terminal.coverage = { _ in true }
        let covered = rig.spin(until: { rig.terminal.windowState == .covered }, timeout: 2.5)
        #expect(covered && rig.terminal.isVisible)
        #expect(petIsAbove() && rig.pet.panel.alphaValue == 1 && !rig.pet.pet.concealed)
        #expect(rig.panel.height > rig.sprite.height + 24 + 40)      // 접힌 말풍선 자리가 있다

        rig.pet.openTerminal()                                         // 아직 가려진 창이라 앞으로 가져오는 길을 탄다
        rig.terminal.coverage = { _ in false }
        #expect(rig.terminal.windowState == .front && !rig.pet.flow.isAnimating && rig.window == frame)
        #expect(rig.terminal.appearanceState.opacity == 1 && rig.terminal.appearanceState.scale == 1)
        #expect(petIsAbove() && rig.pet.panel.alphaValue == 0 && rig.pet.pet.concealed)
        #expect(rig.spin(until: { rig.terminal.panel.isKeyWindow }, timeout: 2))
    }

    // 규칙(AC-04): 동작 줄이기에서는 움직임 없이 바로 제 모양으로 보이고 바로 숨는다.
    @Test func pet_reducedMotionShowsInstantly() throws {
        guard let rig = try RealRig() else { return }
        defer { rig.cleanUp() }
        rig.pet.reducedMotion = { true }
        rig.pet.openTerminal()
        #expect(rig.terminal.isVisible && rig.terminal.panel.isKeyWindow && !rig.pet.flow.isAnimating)
        #expect(rig.terminal.appearanceState.opacity == 1 && rig.terminal.appearanceState.scale == 1)
        rig.pet.closeTerminal()
        #expect(!rig.terminal.isVisible && !rig.pet.flow.isAnimating)
    }
}

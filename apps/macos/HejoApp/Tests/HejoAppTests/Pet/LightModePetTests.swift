import AppKit
import Testing
@testable import HejoApp

/// 실제 두 패널을 쓰되 연결과 트랙패드는 열지 않는다.
@Suite(.serialized) @MainActor struct LightModePetTests {
    private func makeWindow(_ settings: PetSettings) -> TerminalWindowController {
        _ = NSApplication.shared
        let dependencies = TerminalDependencies(
            connect: { fatalError("연결 금지") }, login: { _, _, _ in fatalError("로그인 금지") })
        let window = TerminalWindowController(dependencies: dependencies.memoryPhotos(), sizeSettings: settings, startsModel: false)
        window.coverage = { _ in false }                 // 시험하는 Mac에 떠 있는 다른 앱 창이 토글 결과를 바꾸지 않게 한다
        return window
    }

    private func makePet(_ window: TerminalWindowController, settings: PetSettings) throws -> PetController {
        var time: TimeInterval = 0
        let tap = ThreeTapController(settings: settings, live: false, now: { time += 1; return time })
        tap.receive(.ready)
        let controller = try PetController(host: window, source: window.model, actions: TerminalModelPetActions(model: window.model),
                                           settings: settings, atlas: sharedPetAtlas, threeTap: tap)
        controller.reducedMotion = { true }
        controller.pet.animationsAllowed = false
        controller.controlRoomVisible = { false }
        controller.show()
        return controller
    }

    // 01·13. 최초 전체, 클릭과 탭으로 마지막 라이트 복원. 투명한 패널도 탭을 받을 수 있다.
    @Test func tapsAndClicksRestoreTheLastModeAndClosingShowsThePet() throws {
        let (defaults, _, cleanup) = TestDefaults.make("light-pet")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let window = makeWindow(settings)
        let pet = try makePet(window, settings: settings)
        defer { pet.tearDown(); window.hide() }
        pet.threeTap.tapped()
        #expect(window.isVisible && window.model.presentation.mode == .full)
        #expect(pet.docking.isDocked && pet.panel.alphaValue == 1 && !pet.pet.concealed)
        window.model.closeHandler?()
        #expect(!window.isVisible && pet.panel.isVisible)
        pet.pet.onClick?()
        #expect(window.isVisible && window.model.presentation.mode == .full)
        try #require(window.model.switchTerminalMode())
        #expect(settings.lastTerminalMode == .light)
        for _ in 0..<2 {
            #expect(window.isVisible && window.model.presentation.mode == .light)
            #expect(pet.panel.isVisible && pet.panel.alphaValue == 0 && pet.pet.concealed)
            #expect(!pet.docking.isDocked)
            pet.threeTap.tapped()
            #expect(!window.isVisible && pet.panel.alphaValue == 1 && !pet.pet.concealed)
            pet.threeTap.tapped()
        }
        #expect(window.isVisible && window.model.presentation.mode == .light)
        print("[pet-light] frame=\(window.frame) alpha=\(pet.panel.alphaValue) concealed=\(pet.pet.concealed)")
        window.model.closeHandler?()
        pet.threeTap.setEnabled(false)
        pet.threeTap.tapped()
        pet.threeFingerTapped()
        #expect(!window.isVisible)
        pet.threeTap.setEnabled(true)
        pet.togglePaused()
        pet.threeTap.tapped()
        #expect(!window.isVisible)
        pet.pet.onClick?()
        #expect(window.isVisible && window.model.presentation.mode == .light)
        try #require(window.model.switchTerminalMode())
        #expect(pet.docking.isDocked && pet.panel.alphaValue == 1 && !pet.pet.concealed)
        pet.controlRoomVisible = { true }
        pet.refresh()
        #expect(!pet.docking.isDocked && pet.panel.alphaValue == 0 && pet.pet.concealed)
        let frame = window.frame
        pet.controlRoomVisible = { false }
        pet.refresh()
        #expect(window.frame == frame && pet.docking.isDocked && pet.panel.alphaValue == 1 && !pet.pet.concealed)
    }

    // 12. 창별 저장 프레임을 복원하고, 라이트에서는 대기 펫의 위치를 유지한다.
    @Test func panelRestoresEachFrameAndCommitsOnlyTheFinishedPetDrag() throws {
        let (defaults, _, cleanup) = TestDefaults.make("light-pet-frames")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let visible = try #require(NSScreen.main?.visibleFrame)
        let minimum = TerminalWindowPolicy.minimumContentSize()
        let full = CGRect(x: visible.minX + 40, y: visible.minY + 20, width: minimum.width, height: minimum.height)
        let light = CGRect(x: visible.minX + 12, y: visible.minY + 12, width: 410, height: 610)
        settings.setTerminalFrame(full, for: .full)
        settings.setTerminalFrame(light, for: .light)
        settings.lastTerminalMode = .light
        let window = makeWindow(settings)
        let pet = try makePet(window, settings: settings)
        defer { pet.tearDown(); window.hide() }
        let waiting = try #require(pet.placementTarget?.anchorOrigin)
        pet.openTerminal()
        #expect(window.frame == light && !pet.docking.isDocked)
        window.frame = light.offsetBy(dx: 40, dy: 0)
        pet.docking.refit()
        #expect(pet.placementTarget?.anchorOrigin == waiting && settings.terminalFrame(for: .light) == light)
        pet.closeTerminal()
        #expect(pet.placementTarget?.anchorOrigin == waiting)
        pet.openTerminal()
        #expect(window.frame == light)
        try #require(window.model.switchTerminalMode())
        #expect(window.frame == full && pet.docking.isDocked)
        let origin = try #require(pet.placementTarget?.anchorOrigin)
        pet.pet.onDragMove?(CGPoint(x: origin.x - 10, y: origin.y))
        pet.pet.onDragMove?(CGPoint(x: origin.x - 20, y: origin.y))
        let moved = window.frame
        #expect(moved == full.offsetBy(dx: -20, dy: 0))
        #expect(settings.terminalFrame(for: .full) == full)
        pet.pet.onDragEnded?()
        #expect(settings.terminalFrame(for: .full) == moved && settings.terminalFrame(for: .light) == light)
        pet.closeTerminal()
        pet.placePet(at: CGPoint(x: visible.midX, y: visible.midY))
        pet.openTerminal()
        #expect(window.frame == moved)
        print("[pet-drag] full=\(full) moved=\(moved) restored=\(window.frame) light=\(light)")
    }

    // 13. 펫을 만들지 못한 경우에도 메뉴 동작이 실제 패널 하나를 여닫는다.
    @Test func menuWithoutAPetReopensBothModes() {
        let (defaults, _, cleanup) = TestDefaults.make("light-menu")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let app = AppDelegate()
        for mode in [TerminalMode.full, .light] {
            settings.lastTerminalMode = mode
            let window = makeWindow(settings)
            defer { window.hide() }
            app.attachForTesting(terminal: window, pet: nil)
            app.toggleTerminal()
            #expect(window.isVisible && window.model.presentation.mode == mode)
            print("[pet-menu] mode=\(mode.rawValue) frame=\(window.frame) visible=\(window.isVisible)")
            app.toggleTerminal()
            #expect(!window.isVisible && settings.lastTerminalMode == mode)
            app.toggleTerminal()
            #expect(window.isVisible && window.model.presentation.mode == mode)
            window.model.closeHandler?()
            #expect(!window.isVisible)
        }
    }
}

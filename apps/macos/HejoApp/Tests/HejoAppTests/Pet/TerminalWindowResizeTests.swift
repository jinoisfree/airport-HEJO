// 10단계 추가 3(갈래 E): 터미널 창 크기 조절 시험. 시험 함수 이름은 controls.md의 L1(창 크기 조절) 머리말 `l1_`로 시작한다.
// 제목 막대는 투명·신호등은 숨긴 채 `.resizable`·`.titled`·`.fullSizeContentView` 스타일인지,
// 최소 크기가 `TerminalWindowPolicy.minimumContentSize()`와 같은지, 사용자가 바꾼 크기만 저장·복원되는지, 크기를 바꾼 뒤 펫이 머리 위 같은 자리에
// 다시 앉는지를 진짜 `TerminalWindowController`로 단정한다. 연결은 시작하지 않고(`startsModel: false`) 저장소는 임시 `UserDefaults`다.
import AppKit
import Foundation
import SwiftUI
import HejoCore
import Testing
@testable import HejoApp

@MainActor private struct WindowRig {
    let defaults: UserDefaults
    let suite: String
    let settings: PetSettings
    let controller: TerminalWindowController

    init(saved: CGSize? = nil, frame: CGRect? = nil) {
        suite = TestDefaults.name("terminal-resize")
        defaults = UserDefaults(suiteName: suite)!
        settings = PetSettings(defaults: defaults)
        settings.terminalSize = saved
        let dependencies = TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") })
        controller = TerminalWindowController(dependencies: dependencies.memoryPhotos(), frame: frame, sizeSettings: settings, startsModel: false)
        controller.coverage = { _ in false }
    }

    func cleanUp() {
        controller.hide()
        TestDefaults.remove(suite)
    }

    static var minimum: CGSize { TerminalWindowPolicy.minimumContentSize() }
    /// 시험이 쓸 수 있는 화면 보이는 영역(없으면 `nil`: 화면 없는 환경은 건너뛴다).
    static var visible: CGRect? { NSScreen.main?.visibleFrame }
}

@Suite(.serialized, .oneWindow) @MainActor struct TerminalWindowResizeTests {
    // 규칙: 패널은 크기 조절이 되는 제목 막대 있는 창이고(제목 막대는 내용 위에 겹친다) 포커스를 빼앗지 않는 패널이다. 
    @Test func l1_styleMaskIsResizableTitledFullSizeNonactivating() {
        let rig = WindowRig()
        defer { rig.cleanUp() }
        let mask = rig.controller.styleMask
        #expect(mask.contains(.resizable) && mask.contains(.titled) && mask.contains(.fullSizeContentView) && mask.contains(.nonactivatingPanel))
    }

    // 규칙: 제목 막대는 투명하고 제목 글자가 없으며 신호등 단추 3개는 숨겨진다(닫기는 화면의 빨간 점이 맡는다).
    @Test func l1_titlebarIsInvisibleAndTrafficLightsHidden() {
        let rig = WindowRig()
        defer { rig.cleanUp() }
        #expect(rig.controller.hasInvisibleTitlebar)
        #expect(rig.controller.standardButtonsHidden)
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            #expect(rig.controller.panel.standardWindowButton(type)?.isHidden == true)
        }
    }

    // 규칙: 지금 모양은 그대로다: 투명 배경, 그림자, 입력할 때만 키 창. 다른 앱 창처럼 가려지도록 떠 있는 패널은 아니고, 앱을 옮겨도 사라지지 않는다.
    @Test func l1_lookAndFocusBehaviourAreKept() {
        let rig = WindowRig()
        defer { rig.cleanUp() }
        let panel = rig.controller.panel
        #expect(!panel.isOpaque && panel.backgroundColor == .clear && panel.hasShadow)
        #expect(!panel.isFloatingPanel && panel.level == .normal && panel.becomesKeyOnlyIfNeeded && !panel.hidesOnDeactivate)
        #expect(!panel.canBecomeMain && panel.canBecomeKey)
        rig.controller.setKeyInputAllowed(false)
        #expect(!panel.canBecomeKey)
    }

    // 규칙: 제목 막대가 내용을 밀지 않는다: 내용 뷰가 창 프레임 전체를 채운다(`fullSizeContentView`).
    @Test func l1_contentFillsTheWholeFrame() throws {
        let minimum = WindowRig.minimum
        let rig = WindowRig(frame: CGRect(x: 100, y: 100, width: minimum.width + 80, height: minimum.height + 60))
        defer { rig.cleanUp() }
        let panel = rig.controller.panel
        let content = try #require(panel.contentView)
        #expect(content.frame.size == panel.frame.size)
        #expect(content.bounds.size == panel.frame.size)
        // 제목 막대 자리는 비어 있지 않고 내용이 채운다. SwiftUI가 그 자리만큼 안쪽으로 밀지 않는다(안전 영역 끔).
        #expect(panel.contentLayoutRect.height < panel.frame.height)
        let hosting = try #require(content as? NSHostingView<TerminalRootView>)
        #expect(hosting.safeAreaRegions.isEmpty)
        // 펫 여닫기 나타남은 그림을 찍지 않고 창 불투명도와 내용 층 배율만 바꾼다. 제 모양으로 돌리면 원래대로다.
        rig.controller.applyAppearance(PetWindowAppearance(opacity: 0.4, scale: 0.94, anchor: CGPoint(x: panel.frame.maxX, y: panel.frame.minY)))
        #expect(abs(rig.controller.appearanceState.opacity - 0.4) < 0.01 && abs(rig.controller.appearanceState.scale - 0.94) < 1e-6)
        #expect(content.frame.size == panel.frame.size)                  // 창·내용 뷰 크기는 그대로다
        rig.controller.applyAppearance(.identity)
        #expect(rig.controller.appearanceState.opacity == 1 && rig.controller.appearanceState.scale == 1)
    }

    // 규칙: 최소 크기는 `TerminalWindowPolicy.minimumContentSize()`이고 프레임 크기 기준이다(펫 붙이기의 `minimumSize`도 같은 값).
    @Test func l1_minimumSizeIsThePolicyValue() {
        let rig = WindowRig()
        defer { rig.cleanUp() }
        #expect(rig.controller.panel.minSize == WindowRig.minimum)
        #expect(rig.controller.minimumSize == WindowRig.minimum)
    }

    // 규칙: 최대 크기는 창이 있는 화면의 보이는 영역이다(영역이 최소보다 작으면 최소).
    @Test func l1_maximumSizeIsTheVisibleArea() throws {
        let rig = WindowRig()
        defer { rig.cleanUp() }
        let visible = try #require(WindowRig.visible)
        let expected = TerminalWindowSizing.maximumSize(visibleFrame: visible, minimum: WindowRig.minimum)
        #expect(rig.controller.maximumSize == expected)
        #expect(expected.width >= WindowRig.minimum.width && expected.height >= WindowRig.minimum.height)
        let tight = TerminalWindowSizing.maximumSize(visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 500), minimum: CGSize(width: 1080, height: 680))
        #expect(tight == CGSize(width: 1080, height: 680))
    }

    // MARK: 저장·복원

    // 규칙(순수): 저장된 크기를 쓰되 최소보다 작으면 최소로 올리고, 화면보다 크면 화면으로 줄인다. 저장값이 없으면 기본 크기.
    @Test func l1_initialFrameUsesSavedSizeClampedToMinimumAndScreen() {
        let visible = CGRect(x: 0, y: 30, width: 1800, height: 1140)
        let minimum = CGSize(width: 1080, height: 680)
        let preferred = CGSize(width: 1280, height: 800)
        #expect(TerminalWindowSizing.initialFrame(saved: nil, preferred: preferred, minimum: minimum, visibleFrame: visible).size == preferred)
        #expect(TerminalWindowSizing.initialFrame(saved: CGSize(width: 1500, height: 900), preferred: preferred, minimum: minimum, visibleFrame: visible).size
                == CGSize(width: 1500, height: 900))
        #expect(TerminalWindowSizing.initialFrame(saved: CGSize(width: 900, height: 500), preferred: preferred, minimum: minimum, visibleFrame: visible).size == minimum)
        let shrunk = TerminalWindowSizing.initialFrame(saved: CGSize(width: 3000, height: 2000), preferred: preferred, minimum: minimum, visibleFrame: visible)
        #expect(shrunk.size == visible.size && visible.contains(shrunk))
    }

    // 규칙(순수): 사용자가 바꾼 크기만 저장한다. 안 보일 때·전체 화면·우리가 쓴 프레임은 저장하지 않는다.
    @Test func l1_persistRule() {
        #expect(TerminalWindowSizing.shouldPersist(isVisible: true, isFullScreen: false, isProgrammatic: false))
        #expect(!TerminalWindowSizing.shouldPersist(isVisible: false, isFullScreen: false, isProgrammatic: false))
        #expect(!TerminalWindowSizing.shouldPersist(isVisible: true, isFullScreen: true, isProgrammatic: false))
        #expect(!TerminalWindowSizing.shouldPersist(isVisible: true, isFullScreen: false, isProgrammatic: true))
    }

    // 규칙: 저장된 사용자 크기로 다음에 열린다(저장값이 없으면 기본 크기).
    @Test func l1_savedSizeIsRestoredOnNextOpen() throws {
        let visible = try #require(WindowRig.visible)
        let minimum = WindowRig.minimum
        let wanted = CGSize(width: min(minimum.width + 60, visible.width), height: min(minimum.height + 40, visible.height))
        guard wanted.width >= minimum.width, wanted.height >= minimum.height else { return }   // 화면이 최소보다 작은 환경은 건너뛴다
        let rig = WindowRig(saved: wanted)
        defer { rig.cleanUp() }
        #expect(rig.controller.frame.size == wanted)
    }

    // 규칙: 사용자가 끌어서(접근성 크기 설정 포함) 바꾼 크기는 저장된다.
    @Test func l1_userResizeIsPersisted() throws {
        let visible = try #require(WindowRig.visible)
        let minimum = WindowRig.minimum
        guard visible.width >= minimum.width + 40, visible.height >= minimum.height + 30 else { return }
        let rig = WindowRig(frame: CGRect(x: visible.minX + 10, y: visible.minY + 10, width: minimum.width, height: minimum.height))
        defer { rig.cleanUp() }
        rig.controller.show()
        #expect(rig.settings.terminalSize == nil)           // 열기만으로는 저장하지 않는다
        let resized = CGRect(x: visible.minX + 10, y: visible.minY + 10, width: minimum.width + 40, height: minimum.height + 30)
        rig.controller.panel.setFrame(resized, display: true)   // 앱 밖(사용자·접근성)이 바꾼 것
        #expect(rig.controller.frame.size == resized.size)
        #expect(rig.settings.terminalSize == resized.size)
    }

    // 규칙: 우리가 쓴 프레임(펫 붙이기가 화면에 맞추려 줄인 크기 포함)은 저장하지 않는다. 안 보이는 동안의 크기 변경도 저장하지 않는다.
    @Test func l1_programmaticAndHiddenResizesAreNotPersisted() throws {
        let visible = try #require(WindowRig.visible)
        let minimum = WindowRig.minimum
        guard visible.width >= minimum.width + 40, visible.height >= minimum.height + 30 else { return }
        let rig = WindowRig(frame: CGRect(x: visible.minX + 10, y: visible.minY + 10, width: minimum.width, height: minimum.height))
        defer { rig.cleanUp() }
        let larger = CGRect(x: visible.minX + 10, y: visible.minY + 10, width: minimum.width + 40, height: minimum.height + 30)
        rig.controller.panel.setFrame(larger, display: false)   // 안 보이는 동안
        #expect(rig.settings.terminalSize == nil)
        rig.controller.show()
        rig.controller.frame = CGRect(x: visible.minX + 10, y: visible.minY + 10, width: minimum.width + 10, height: minimum.height + 10)
        #expect(rig.settings.terminalSize == nil)
        rig.controller.setFrame(larger, animate: false)
        #expect(rig.settings.terminalSize == nil)
    }

    // MARK: 펫 붙이기와 크기 변경

    // 규칙: 새 스타일에서도 창 크기 변경 알림이 오고(`onFrameChanged`), 펫은 머리 위 같은 가로 비율 자리에 다시 앉는다. 펫은 창 크기를 되돌려 쓰지 않는다.
    @Test func l1_resizingTheRealWindowReseatsThePetAtTheSameRatio() throws {
        let rig = WindowRig()
        defer { rig.cleanUp() }
        let minimum = WindowRig.minimum
        let screen = CGRect(x: 0, y: 0, width: 4000, height: 2600)
        let display = PetDisplay(frame: screen, visible: screen.insetBy(dx: 0, dy: 30))
        let docking = PetTerminalDocking(host: rig.controller, settings: rig.settings)
        var pet = CGRect(origin: CGPoint(x: 900, y: 1500), size: PetLayout(scale: 1).spriteSize)
        docking.displays = { [display] }
        docking.petSprite = { pet }
        docking.scale = { 1 }
        docking.placePet = { origin in pet = CGRect(origin: origin, size: pet.size); return pet }
        docking.isOpen = { true }
        var notifications = 0
        rig.controller.onFrameChanged = { frame in notifications += 1; docking.hostFrameChanged(frame) }

        docking.placeForOpening()       // 우리가 쓴 프레임: 알림이 와도 무시된다
        rig.controller.show()
        notifications = 0
        let opened = rig.controller.frame
        let ratio = PetDockGeometry.ratio(sprite: pet, frame: opened)
        #expect(opened.size.width >= minimum.width && opened.size.height >= minimum.height)

        for size in [CGSize(width: minimum.width + 120, height: minimum.height + 90), CGSize(width: minimum.width + 20, height: minimum.height + 200)] {
            let frame = rig.controller.frame
            // 펫 쪽에 붙은 윗변(아래에 둔 창은 윗변)과 왼쪽 변을 그대로 두고 크기만 바꾼다. 사용자가 오른쪽 아래 모서리를 끄는 것과 같다.
            let resized = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
            rig.controller.panel.setFrame(resized, display: true)
            #expect(rig.controller.frame == resized)
            #expect(abs(PetDockGeometry.ratio(sprite: pet, frame: resized) - ratio) < 1e-6)
            #expect(abs(PetLayout.placementSprite(in: pet).minY + PetLayout.headerPerch - resized.maxY) < 0.01)
            #expect(rig.settings.terminalSize == resized.size && docking.preferredSize == resized.size)
        }
        #expect(notifications >= 2)
    }
}

// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import Testing
@testable import HejoApp

/// 터미널 창 설정 계산(AC12): 높이, 메뉴 막대 영역, collectionBehavior, 스타일, 처음 프레임.
@Suite struct TerminalWindowPolicyTests {
    // 화면 1440×900, 메뉴 막대 25pt(visibleFrame 위쪽이 875까지).
    private let screen = ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))

    // 규칙: 메뉴 막대 영역은 화면 위쪽에서 visibleFrame을 뺀 띠다.
    @Test func menuBarRegionIsTheStripAboveVisibleFrame() {
        #expect(TerminalWindowPolicy.menuBarRegion(screen: screen) == CGRect(x: 0, y: 875, width: 1440, height: 25))
    }

    // 규칙: 메뉴 막대가 자동으로 숨겨져 visibleFrame이 화면 끝까지 올라오면 24pt 띠로 본다.
    @Test func hiddenMenuBarUsesFallbackStrip() {
        let hidden = ScreenGeometry(frame: screen.frame, visibleFrame: screen.frame)
        #expect(TerminalWindowPolicy.menuBarRegion(screen: hidden) == CGRect(x: 0, y: 876, width: 1440, height: 24))
    }

    // 규칙: 메뉴 막대 영역에 닿지 않으면 `.floating`.
    @Test func windowBelowMenuBarIsFloating() {
        let frame = CGRect(x: 100, y: 100, width: 800, height: 500)
        #expect(TerminalWindowPolicy.level(windowFrame: frame, screens: [screen]) == .floating)
    }

    // 규칙: 메뉴 막대 영역과 겹치면 그 위 높이다.
    @Test func windowTouchingMenuBarIsAboveIt() {
        let frame = CGRect(x: 100, y: 400, width: 800, height: 480)   // 위쪽 끝 880 > 875
        #expect(TerminalWindowPolicy.level(windowFrame: frame, screens: [screen]) == .aboveMenuBar)
    }

    // 규칙: 메뉴 막대 바로 아래에 딱 붙기만 하고 겹치지 않으면 `.floating`이다(경계값).
    @Test func windowExactlyBelowMenuBarDoesNotOverlap() {
        let frame = CGRect(x: 100, y: 375, width: 800, height: 500)   // 위쪽 끝 875
        #expect(TerminalWindowPolicy.level(windowFrame: frame, screens: [screen]) == .floating)
        let oneUp = CGRect(x: 100, y: 376, width: 800, height: 500)    // 위쪽 끝 876
        #expect(TerminalWindowPolicy.level(windowFrame: oneUp, screens: [screen]) == .aboveMenuBar)
    }

    // 규칙: 화면 어디와도 겹치지 않는 창은 `.floating`(방어).
    @Test func windowOffAllScreensIsFloating() {
        #expect(TerminalWindowPolicy.level(windowFrame: CGRect(x: 5000, y: 5000, width: 100, height: 100), screens: [screen]) == .floating)
        #expect(TerminalWindowPolicy.level(windowFrame: CGRect(x: 0, y: 0, width: 100, height: 100), screens: []) == .floating)
    }

    // 규칙: 창은 가장 많이 겹치는 화면의 메뉴 막대로 판단한다.
    @Test func levelUsesTheScreenWithMostOverlap() {
        let right = ScreenGeometry(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1050))
        // 왼쪽 화면에는 조금, 오른쪽 화면에 대부분 걸친 창: 오른쪽 화면 기준 메뉴 막대(1050 이상)와 겹치지 않는다.
        let frame = CGRect(x: 1400, y: 500, width: 1000, height: 540)   // 위쪽 끝 1040
        #expect(TerminalWindowPolicy.screen(for: frame, in: [screen, right]) == right)
        #expect(TerminalWindowPolicy.level(windowFrame: frame, screens: [screen, right]) == .floating)
    }

    // 규칙: 높이 값은 `.floating`은 그대로, 메뉴 막대 위는 메뉴 막대·상태 막대보다 높다.
    @Test func levelsMapToAppKitLevels() {
        #expect(TerminalWindowLevel.normal.nsLevel == .normal)
        #expect(TerminalWindowLevel.floating.nsLevel == .floating)
        #expect(TerminalWindowLevel.aboveMenuBar.nsLevel.rawValue == NSWindow.Level.statusBar.rawValue + 1)
        #expect(TerminalWindowLevel.aboveMenuBar.nsLevel.rawValue > NSWindow.Level.mainMenu.rawValue)
        #expect(TerminalWindowLevel.aboveMenuBar.nsLevel.rawValue > NSWindow.Level.statusBar.rawValue)
    }

    @Test func pinAndMenuBarIntersectionDetermineTheLevelIndependently() {
        let contact = CGRect(x: 120, y: 275, width: 380, height: 600)
        for (mode, pinned, regular, overlapping) in [
            (TerminalMode.full, false, TerminalWindowLevel.floating, TerminalWindowLevel.aboveMenuBar),
            (.full, true, .floating, .aboveMenuBar),
            (.light, false, .normal, .normal),
            (.light, true, .floating, .aboveMenuBar)
        ] {
            func level(_ delta: CGFloat, _ screens: [ScreenGeometry]) -> TerminalWindowLevel {
                TerminalWindowPolicy.level(windowFrame: contact.offsetBy(dx: 0, dy: delta), screens: screens, mode: mode, pinned: pinned)
            }
            #expect(level(-1, [screen]) == regular)
            #expect(level(0, [screen]) == regular)
            #expect(level(1, [screen]) == overlapping)
            #expect(level(1, []) == regular)
            #expect(level(1, [screen]) == overlapping)
        }
    }

    // 규칙: 모든 Spaces와 다른 앱의 전체화면 위에 뜨려면 canJoinAllSpaces·fullScreenAuxiliary가 있어야 하고,
    // 이 둘과 함께 쓸 수 없는 moveToActiveSpace·fullScreenPrimary·fullScreenNone은 없어야 한다.
    @Test func collectionBehaviorAllowsAllSpacesAndFullScreen() {
        let behavior = TerminalWindowPolicy.collectionBehavior
        #expect(behavior.contains(.canJoinAllSpaces))
        #expect(behavior.contains(.fullScreenAuxiliary))
        #expect(!behavior.contains(.moveToActiveSpace))
        #expect(!behavior.contains(.fullScreenPrimary))
        #expect(!behavior.contains(.fullScreenNone))
    }

    // 규칙(10단계 추가 3): 패널은 애플 기본 방식으로 크기를 바꿀 수 있고(`.titled`·`.resizable`·`.fullSizeContentView`) 포커스를 빼앗지 않는다.
    @Test func styleMaskIsResizableTitledFullSizeNonActivating() {
        let mask = TerminalWindowPolicy.styleMask
        #expect(mask == [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel])
        #expect(mask.contains(.resizable) && mask.contains(.titled) && mask.contains(.fullSizeContentView))
        #expect(mask.contains(.nonactivatingPanel))
        #expect(!mask.contains(.closable) && !mask.contains(.miniaturizable))
    }

    // 규칙: 처음 프레임은 보이는 영역 가운데이고, 선호 크기가 영역보다 크면 영역에 맞춘다.
    @Test func defaultFrameIsCenteredAndClamped() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        #expect(TerminalWindowPolicy.defaultFrame(visibleFrame: visible, preferred: CGSize(width: 1280, height: 800)) == CGRect(x: 80, y: 38, width: 1280, height: 800))
        let small = CGRect(x: 0, y: 0, width: 1024, height: 700)
        #expect(TerminalWindowPolicy.defaultFrame(visibleFrame: small, preferred: CGSize(width: 1280, height: 800)) == small)
    }
}

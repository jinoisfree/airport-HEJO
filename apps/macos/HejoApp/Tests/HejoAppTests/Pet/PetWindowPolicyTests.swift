// 펫 창이 AC12와 같이 다른 앱의 전체화면 위에 뜨고 포커스를 빼앗지 않는 설정(순수 값) 시험.
import AppKit
import Testing
@testable import HejoApp

@Suite struct PetWindowPolicyTests {
    // 규칙: 모든 Spaces에 나타나고(canJoinAllSpaces) 전체화면 앱 위에도 뜬다(fullScreenAuxiliary).
    @Test func collectionBehaviorFloatsOverFullScreen() {
        let behavior = PetWindowPolicy.collectionBehavior
        #expect(behavior.contains(.canJoinAllSpaces) && behavior.contains(.fullScreenAuxiliary))
        // 서로 어긋나는 값과 같이 쓰면 AppKit이 예외를 던진다.
        #expect(!behavior.contains(.moveToActiveSpace) && !behavior.contains(.fullScreenPrimary) && !behavior.contains(.fullScreenNone))
    }

    // 규칙: 테두리 없는 비활성화 패널이다(포커스를 빼앗지 않는다).
    @Test func styleDoesNotActivate() {
        #expect(PetWindowPolicy.styleMask.contains(.nonactivatingPanel) && PetWindowPolicy.styleMask.contains(.borderless))
    }

    // 규칙: 높이는 보통 .floating 이상이고, 몸통이 화면 보이는 영역 위로 나가면 메뉴 막대 위다.
    @Test func levelRules() {
        #expect(PetWindowPolicy.baseLevel.rawValue >= NSWindow.Level.floating.rawValue)
        #expect(PetWindowPolicy.level(spriteBodyMaxY: 700, visibleMaxY: 875) == .floating)
        #expect(PetWindowPolicy.level(spriteBodyMaxY: 875, visibleMaxY: 875) == .floating)
        #expect(PetWindowPolicy.level(spriteBodyMaxY: 880, visibleMaxY: 875).rawValue > NSWindow.Level.mainMenu.rawValue)
    }

    // 규칙: 변형 그림은 터미널 창이 가질 수 있는 가장 높은 높이(메뉴 막대 위) 위에 뜬다.
    @Test func genieIsAboveTerminalWindow() {
        let screen = ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let highestTerminal = TerminalWindowPolicy.level(windowFrame: CGRect(x: 0, y: 500, width: 1280, height: 400), screens: [screen]).nsLevel
        #expect(highestTerminal.rawValue > NSWindow.Level.floating.rawValue)
        #expect(PetWindowPolicy.genieLevel.rawValue > highestTerminal.rawValue)
    }

    // 규칙(10단계 추가 2): 터미널이 보이는 동안 펫은 터미널보다 한 단계 위(창 머리에 걸터앉는다). 이미 더 높으면 그대로다.
    @Test func perchedLevelIsAboveTerminalWindow() {
        let terminalHigh = TerminalLevelForTest.aboveMenuBar
        #expect(PetWindowPolicy.perchedLevel(base: .floating, terminal: .floating).rawValue == NSWindow.Level.floating.rawValue + 1)
        #expect(PetWindowPolicy.perchedLevel(base: .floating, terminal: terminalHigh).rawValue == terminalHigh.rawValue + 1)
        #expect(PetWindowPolicy.perchedLevel(base: PetWindowPolicy.aboveMenuBarLevel, terminal: .floating) == PetWindowPolicy.aboveMenuBarLevel)
    }

    // 규칙: 펫 패널은 입력줄이 열려 있을 때만 키 창이 될 수 있다(기본은 포커스를 받지 않는다).
    @MainActor @Test func panelOnlyKeyWhileReplyIsOpen() {
        let panel = PetPanel(contentRect: .zero, styleMask: PetWindowPolicy.styleMask, backing: .buffered, defer: true)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        panel.bubbleReplyPresented = true
        #expect(panel.canBecomeKey)
    }
}

private enum TerminalLevelForTest {
    static var aboveMenuBar: NSWindow.Level { TerminalWindowLevel.aboveMenuBar.nsLevel }
}

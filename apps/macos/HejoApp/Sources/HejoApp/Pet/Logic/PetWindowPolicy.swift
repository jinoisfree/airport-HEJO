// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 panel 설정·apply()의 높이 규칙).
// 변경: 순수 함수로 뽑아 시험할 수 있게 했다. AC12(터미널 창)와 같이 다른 앱의 전체화면 위에도 뜬다.
import AppKit

enum PetWindowPolicy {
    /// 모든 Spaces에 나타나고(`canJoinAllSpaces`) 다른 앱의 전체화면 위에도 뜬다(`fullScreenAuxiliary`).
    static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    /// 테두리 없는 패널. 활성화(포커스)를 빼앗지 않는다.
    static let styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
    /// 보통은 다른 앱 창 위(`.floating`).
    static let baseLevel: NSWindow.Level = .floating
    /// 몸통 위쪽이 화면의 보이는 영역 위로 나가면 메뉴 막대 위.
    static let aboveMenuBarLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
    /// 여닫는 변형 그림은 터미널 창(최대 `statusBar + 1`) 위에 뜬다.
    static let genieLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)

    /// 터미널 창이 보이는 동안 펫은 창보다 한 단계 위에 떠서 창 머리에 걸터앉는다(원래 높이보다 낮아지지 않는다).
    static func perchedLevel(base: NSWindow.Level, terminal: NSWindow.Level) -> NSWindow.Level {
        NSWindow.Level(rawValue: max(base.rawValue, terminal.rawValue + 1))
    }

    static func level(spriteBodyMaxY: CGFloat, visibleMaxY: CGFloat) -> NSWindow.Level {
        spriteBodyMaxY > visibleMaxY ? aboveMenuBarLevel : baseLevel
    }
}

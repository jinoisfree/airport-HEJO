// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation

/// 메뉴 막대 아이콘 메뉴의 항목(M1). 제목·단축키와 동작 연결을 한곳에 두어 `App/`이 같은 값을 쓰고 시험이 같은 값을 본다.
enum MenuBarCommand: String, CaseIterable, Sendable {
    case toggleTerminal, showPetSettings, quit

    var title: String {
        switch self {
        case .toggleTerminal: return "터미널 열기/닫기"
        case .showPetSettings: return "펫 설정…"
        case .quit: return "HEJO 종료"
        }
    }

    var keyEquivalent: String {
        switch self {
        case .toggleTerminal: return ""
        case .showPetSettings: return ","
        case .quit: return "q"
        }
    }
}

/// 터미널 창 열기/닫기 토글이 할 일.
enum TerminalToggle: Equatable, Sendable {
    case show, hide

    /// 맨 앞에 있으면 숨기고, 닫혔거나 최소화됐거나 가려져 있으면 보인다(보이지 않는 창을 닫는 헛누름을 막는다).
    /// 앞으로 올려도 가려지는 창은 숨긴다. 그러지 않으면 닫을 길이 없다.
    static func next(_ state: TerminalWindowState, raiseFailed: Bool = false) -> TerminalToggle {
        state == .front || (state == .covered && raiseFailed) ? .hide : .show
    }

    static func next(isVisible: Bool) -> TerminalToggle { isVisible ? .hide : .show }
}

/// 메뉴 항목이 눌렸을 때 부를 동작 묶음. `App/`의 `AppDelegate`가 창·펫 컨트롤러 동작으로 채운다.
@MainActor
struct MenuBarRouter {
    var toggleTerminal: () -> Void
    var showPetSettings: () -> Void
    var quit: () -> Void

    func perform(_ command: MenuBarCommand) {
        switch command {
        case .toggleTerminal: toggleTerminal()
        case .showPetSettings: showPetSettings()
        case .quit: quit()
        }
    }
}

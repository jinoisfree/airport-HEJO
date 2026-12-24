// 앱 주 메뉴: 표준 편집 항목(실행 취소·다시 실행·잘라내기·복사·붙여넣기·모두 선택)과 창 항목(최소화 ⌘M).
// 메뉴 막대 상주 앱(`.accessory`)이라 메뉴 막대에는 보이지 않지만, `NSApplication`이 키 창에서 처리되지 않은 ⌘ 조합을
// 이 메뉴의 단축키로 찾아 첫 응답자에게 표준 동작을 보낸다. 그래서 입력창·설정 창·검색 칸 같은 모든 글 입력 칸과
// 말풍선에서 선택한 글이 따로 단축키를 가로채지 않아도 ⌘C·⌘V 등을 받는다. ⌘M도 같은 길로 키 창에 간다.
// 상태 막대 메뉴·전역 단축키와는 무관하다.
import AppKit

@MainActor
enum MainMenu {
    struct EditItem: Equatable {
        var title: String
        var action: Selector
        var key: String
        var modifiers: NSEvent.ModifierFlags = [.command]
    }

    static let editTitle = "편집"
    static let windowTitle = "창"

    /// 편집 메뉴 항목(차례대로). `nil`은 구분선.
    static let editItems: [EditItem?] = [
        EditItem(title: "실행 취소", action: Selector(("undo:")), key: "z"),
        // 대문자 단축키 글자는 Shift를 뜻한다(⇧⌘Z).
        EditItem(title: "다시 실행", action: Selector(("redo:")), key: "Z"),
        nil,
        EditItem(title: "잘라내기", action: #selector(NSText.cut(_:)), key: "x"),
        EditItem(title: "복사", action: #selector(NSText.copy(_:)), key: "c"),
        EditItem(title: "붙여넣기", action: #selector(NSText.paste(_:)), key: "v"),
        EditItem(title: "모두 선택", action: #selector(NSText.selectAll(_:)), key: "a"),
    ]

    /// 첫 항목은 앱 메뉴 자리(비어 있음), 둘째가 편집 메뉴, 셋째가 창 메뉴다. 항목의 대상은 첫 응답자(`target == nil`)다.
    static func make() -> NSMenu {
        let main = NSMenu(title: "MainMenu")
        let appItem = NSMenuItem(title: "HEJO", action: nil, keyEquivalent: "")
        appItem.submenu = NSMenu(title: "HEJO")
        main.addItem(appItem)

        let edit = NSMenu(title: editTitle)
        for item in editItems {
            guard let item else { edit.addItem(.separator()); continue }
            let menuItem = NSMenuItem(title: item.title, action: item.action, keyEquivalent: item.key)
            menuItem.keyEquivalentModifierMask = item.modifiers
            edit.addItem(menuItem)
        }
        let editItem = NSMenuItem(title: editTitle, action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)

        // 대상을 정하지 않아 키 창이 받는다. 터미널 창은 `TerminalPanel`이 노란 단추와 같은 길로 최소화한다.
        let window = NSMenu(title: windowTitle)
        let minimize = NSMenuItem(title: "최소화", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        minimize.keyEquivalentModifierMask = [.command]
        window.addItem(minimize)
        let windowItem = NSMenuItem(title: windowTitle, action: nil, keyEquivalent: "")
        windowItem.submenu = window
        main.addItem(windowItem)
        return main
    }

    /// 앱에 주 메뉴를 단다.
    static func install(on app: NSApplication) {
        app.mainMenu = make()
    }
}

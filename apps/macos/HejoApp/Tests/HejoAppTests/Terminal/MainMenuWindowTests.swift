// 앱 주 메뉴의 "창" 메뉴(최소화 ⌘M)와, 그 메뉴를 더해도 앱 메뉴 자리와 편집 메뉴가 그대로인지 확인한다.
// 메뉴를 만들기만 하고 앱에 달지 않는다(다른 시험의 단축키에 영향을 주지 않는다). 실제 최소화는 창 시험이 맡는다.
import AppKit
import Testing

@testable import HejoApp

@MainActor @Suite struct MainMenuWindowTests {
    // 규칙: 창 메뉴에는 최소화 하나가 있고, ⌘M으로 키 창에 표준 최소화 동작을 보낸다(대상 없음).
    @Test func windowMenuHasMinimizeWithCommandM() throws {
        let item = try #require(MainMenu.make().items.first { $0.title == "창" })
        let window = try #require(item.submenu)
        #expect(window.title == "창")
        #expect(window.items.count == 1)
        let minimize = try #require(window.items.first)
        #expect(minimize.title == "최소화")
        #expect(minimize.keyEquivalent == "m")
        #expect(minimize.keyEquivalentModifierMask == [.command])
        #expect(minimize.action == #selector(NSWindow.performMiniaturize(_:)))
        #expect(minimize.target == nil)
    }

    // 규칙: 첫 항목은 앱 메뉴 자리, 둘째는 편집 메뉴 그대로다. 창 메뉴는 그 뒤에 붙는다.
    @Test func windowMenuLeavesAppAndEditMenusInPlace() throws {
        let menu = MainMenu.make()
        #expect(menu.items.map(\.title) == ["HEJO", "편집", "창"])
        #expect(menu.items.first?.submenu?.items.isEmpty == true)
        let edit = try #require(menu.items[1].submenu)
        #expect(edit.items.map { $0.isSeparatorItem ? "-" : $0.title }
            == ["실행 취소", "다시 실행", "-", "잘라내기", "복사", "붙여넣기", "모두 선택"])
        #expect(edit.items.filter { !$0.isSeparatorItem }.map(\.keyEquivalent) == ["z", "Z", "x", "c", "v", "a"])
    }

    // 규칙: 단축키가 겹치면 앞선 메뉴 항목만 불리므로, 주 메뉴 안에서 같은 단축키를 두 번 쓰지 않는다.
    @Test func keyEquivalentsAreUnique() {
        let keys = MainMenu.make().items.flatMap { $0.submenu?.items ?? [] }.map(\.keyEquivalent).filter { !$0.isEmpty }
        #expect(Set(keys).count == keys.count)
    }
}

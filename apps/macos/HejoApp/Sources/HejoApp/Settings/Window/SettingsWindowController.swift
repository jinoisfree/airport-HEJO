// HEJO v1 7단계 신규(갈래 S). 설정 창. 메뉴·단축키·펫 메뉴는 `open(tab:)`을 부른다(연결은 `App/`).
import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let context: SettingsContext
    private(set) var window: NSWindow?

    init(context: SettingsContext) { self.context = context }

    /// 설정 창을 열고 그 탭을 보인다. 이미 열려 있으면 탭만 바꿔 앞으로 가져온다.
    func open(tab: SettingsTab = .general) {
        context.navigation.selected = tab
        let window = self.window ?? makeWindow()
        self.window = window
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        Task { await context.refreshAll() }
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func close() { window?.orderOut(nil) }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 680, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "HEJO 설정"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: SettingsRootView(context: context))
        return window
    }
}

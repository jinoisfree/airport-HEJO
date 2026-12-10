// 메뉴 막대 아이콘과 창·펫 컨트롤러 연결(공유 파일, 구현 담당만 수정).
import AppKit
import HejoCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var terminal: TerminalWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let terminal = TerminalWindowController(connector: HejoConnector(credentialStore: KeychainCredentialStore()))
        self.terminal = terminal

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "airplane", accessibilityDescription: "HEJO")
        let menu = NSMenu()
        let toggle = NSMenuItem(title: "터미널 열기/닫기", action: #selector(toggleTerminal), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "HEJO 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    @objc private func toggleTerminal() {
        guard let terminal else { return }
        if terminal.isVisible { terminal.hide() } else { terminal.show() }
    }
}

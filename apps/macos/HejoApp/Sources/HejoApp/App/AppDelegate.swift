// 메뉴 막대 아이콘과 창·펫 컨트롤러 연결(공유 파일, 구현 담당만 수정).
// 펫은 터미널 창의 공개 메서드(보이기·숨기기·프레임·화면 캡처)와 터미널 상태 모델만 쓴다.
import AppKit
import HejoCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var terminal: TerminalWindowController?
    private var pet: PetController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 서버 주소는 UserDefaults, 인증 정보는 주소마다 따로 키체인에 둔다(다른 서버로 옮겨도 쿠키가 새 서버로 가지 않는다).
        let connections = ConnectorProvider(
            addressStore: UserDefaultsAddressStore(),
            credentialStoreFor: { KeychainCredentialStore(account: ConnectorProvider.keychainAccount(for: $0)) })
        let terminal = TerminalWindowController(dependencies: TerminalDependencies(connections: connections))
        self.terminal = terminal

        // 펫 그림을 읽지 못해도(번들 문제) 터미널과 메뉴 막대는 그대로 동작한다.
        do {
            let pet = try PetController(terminal: terminal)
            pet.show()
            pet.startThreeTap()
            self.pet = pet
        } catch {
            NSLog("펫을 시작하지 못했다: \(error)")
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "airplane", accessibilityDescription: "HEJO")
        // 메뉴 항목의 제목·단축키·동작은 `MenuBarCommand`·`MenuBarRouter`(M1)가 한곳에서 정한다.
        let menu = NSMenu()
        for command in MenuBarCommand.allCases {
            if command == .quit { menu.addItem(.separator()) }
            let menuItem = NSMenuItem(title: command.title, action: #selector(menuCommand(_:)), keyEquivalent: command.keyEquivalent)
            menuItem.target = self
            menuItem.representedObject = command.rawValue
            menu.addItem(menuItem)
        }
        item.menu = menu
        statusItem = item
    }

    func applicationWillTerminate(_ notification: Notification) {
        pet?.tearDown()
    }

    private lazy var menuRouter = MenuBarRouter(
        toggleTerminal: { [weak self] in self?.toggleTerminal() },
        showPetSettings: { [weak self] in self?.pet?.showSettings() },
        quit: { NSApp.terminate(nil) })

    @objc private func menuCommand(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let command = MenuBarCommand(rawValue: raw) else { return }
        menuRouter.perform(command)
    }

    private func toggleTerminal() {
        if let pet {
            pet.toggleTerminal()
        } else if let terminal {
            terminal.toggle()
        }
    }
}

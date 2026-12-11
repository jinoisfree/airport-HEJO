// HEJO v1 7단계 신규(갈래 S). 일반 탭(S1–S5): 값을 바꾸면 시스템 기능을 실제로 부르고 상태를 화면에 보여 준다.
import AppKit
import Foundation

@MainActor
final class GeneralSettingsModel: ObservableObject {
    let store: SettingsStore
    private let services: SettingsServices
    private let toggleTerminal: @MainActor () -> Void
    private let systemReduceMotion: @MainActor () -> Bool
    /// 동작 줄이기 값이 바뀌었을 때(활주로·회전 빛·펫이 다시 읽는다).
    var onMotionChange: (@MainActor (Bool) -> Void)?
    /// 메뉴 막대 아이콘을 켜고 끈 뒤(펫 우클릭 메뉴가 '설정 열기' 줄을 다시 정한다).
    var onMenuBarChange: (@MainActor (Bool) -> Void)?

    @Published private(set) var loginItemStatus: LoginItemStatus
    @Published private(set) var loginItemMessage: String?
    @Published private(set) var hotKeyMessage: String?
    @Published private(set) var hotKeyActive = false

    init(
        store: SettingsStore, services: SettingsServices,
        toggleTerminal: @escaping @MainActor () -> Void,
        systemReduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.store = store
        self.services = services
        self.toggleTerminal = toggleTerminal
        self.systemReduceMotion = systemReduceMotion
        loginItemStatus = services.loginItem.status
    }

    var isMotionReduced: Bool {
        MotionPolicy.isReduced(setting: store.reduceMotion, systemReduceMotion: systemReduceMotion())
    }

    var petMenuShowsOpenSettings: Bool { PetMenuPolicy.showsOpenSettings(menuBarIconVisible: store.showMenuBarIcon) }

    /// 앱을 켤 때 저장된 설정을 한 번 적용한다(테마·메뉴 막대·단축키).
    func applyAtLaunch() {
        services.appearance.apply(store.theme)
        applyMenuBar()
        if store.hotKeyEnabled { registerHotKey(store.hotKeyCombo) }
        refreshLoginItem()
        onMotionChange?(isMotionReduced)
    }

    // MARK: S1 로그인 시 열기

    func refreshLoginItem() { loginItemStatus = services.loginItem.status }

    func setLaunchAtLogin(_ on: Bool) {
        loginItemMessage = nil
        refreshLoginItem()
        if case .unavailable(let reason) = loginItemStatus {
            store.launchAtLogin = false
            loginItemMessage = reason
            return
        }
        do {
            try services.loginItem.setEnabled(on)
            loginItemMessage = nil
        } catch {
            loginItemMessage = "로그인 항목을 바꾸지 못했어요: \(error.localizedDescription)"
        }
        refreshLoginItem()
        store.launchAtLogin = loginItemStatus.isOn
        if loginItemStatus == .requiresApproval {
            loginItemMessage = "시스템 설정 > 일반 > 로그인 항목에서 HEJO를 허용해 주세요."
        }
    }

    // MARK: S2 메뉴 막대 아이콘

    func setMenuBarIcon(_ on: Bool) {
        store.showMenuBarIcon = on
        applyMenuBar()
    }

    private func applyMenuBar() {
        if store.showMenuBarIcon { services.statusItem.show() } else { services.statusItem.hide() }
        onMenuBarChange?(store.showMenuBarIcon)
    }

    // MARK: S3 전역 단축키

    func setHotKeyEnabled(_ on: Bool) {
        if on { registerHotKey(store.hotKeyCombo) } else { disableHotKey() }
    }

    /// 조합을 바꾼다. 켜져 있으면 바로 다시 등록한다.
    func setHotKeyCombo(_ combo: HotKeyCombo) {
        store.hotKeyCombo = combo
        if store.hotKeyEnabled { registerHotKey(combo) }
    }

    private func registerHotKey(_ combo: HotKeyCombo) {
        hotKeyMessage = nil
        guard combo.isValid else {
            disableHotKey()
            hotKeyMessage = "⌘·⌥·⌃ 중 하나 이상을 함께 눌러야 해요."
            return
        }
        let toggle = toggleTerminal
        switch services.hotKey.register(combo, handler: { toggle() }) {
        case .registered:
            store.hotKeyEnabled = true
            hotKeyActive = true
        case .conflict:
            store.hotKeyEnabled = false
            hotKeyActive = false
            hotKeyMessage = "\(combo.displayString)는 다른 앱이나 시스템이 이미 쓰고 있어요. 다른 조합을 골라 주세요."
        case .failed(let code):
            store.hotKeyEnabled = false
            hotKeyActive = false
            hotKeyMessage = "단축키를 등록하지 못했어요(코드 \(code))."
        }
    }

    private func disableHotKey() {
        services.hotKey.unregister()
        store.hotKeyEnabled = false
        hotKeyActive = false
    }

    // MARK: S4 테마 · S5 동작 줄이기

    func setTheme(_ theme: ThemeChoice) {
        store.theme = theme
        services.appearance.apply(theme)
    }

    func setReduceMotion(_ setting: ReduceMotionSetting) {
        store.reduceMotion = setting
        objectWillChange.send()
        onMotionChange?(isMotionReduced)
    }
}

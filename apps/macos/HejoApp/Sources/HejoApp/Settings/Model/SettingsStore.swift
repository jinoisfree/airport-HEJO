// HEJO v1 7단계 신규(갈래 S). 앱 설정 저장소. UserDefaults(주입 가능)에만 쓰고 키는 `hejo.settings.*`다.
// 인증 정보·비밀번호·토큰·대화 본문은 여기에 두지 않는다(인증은 키체인, 대화는 서버).
import Combine
import Foundation

/// 설정 키 이름. 다른 갈래(터미널·펫)가 같은 값을 읽을 때 이 상수를 쓴다.
enum SettingsKeys {
    static let prefix = "hejo.settings."

    // 일반
    static let launchAtLogin = prefix + "general.launchAtLogin"
    static let showMenuBarIcon = prefix + "general.showMenuBarIcon"
    static let hotKeyEnabled = prefix + "general.hotKey.enabled"
    static let hotKeyCode = prefix + "general.hotKey.keyCode"
    static let hotKeyModifiers = prefix + "general.hotKey.modifiers"
    static let theme = prefix + "general.theme"
    static let reduceMotion = prefix + "general.reduceMotion"

    // 연결(사용 중 서버 주소는 기존 `UserDefaultsAddressStore.key`를 그대로 쓴다)
    static let servers = prefix + "connection.servers"

    // 알림
    static func notify(_ kind: NotificationKind) -> String { prefix + "notifications.kind." + kind.rawValue }
    static let notificationDisplay = prefix + "notifications.display"
    static let notificationSound = prefix + "notifications.sound"

    // 채팅
    static let chatSendKey = prefix + "chat.sendKey"
    static let chatDefaultSendMode = prefix + "chat.defaultSendMode"
    static let chatToolDisplay = prefix + "chat.toolDisplay"
    static let chatMessageButtons = prefix + "chat.messageButtons"
    /// 본문 글자 크기(숫자, `BodyTextSize`). 일반 탭에서 고르고 채팅 서식(`Terminal/Markdown`)이 읽는다.
    static let chatBodySize = prefix + "chat.bodySize"

    // 정보(앱 자체 업데이트)
    static let autoUpdate = prefix + "about.autoUpdate"

    /// 이 저장소가 쓰는 모든 키(시험이 비밀값 이름이 없는지, 접두어가 맞는지 확인한다).
    static var all: [String] {
        [launchAtLogin, showMenuBarIcon, hotKeyEnabled, hotKeyCode, hotKeyModifiers, theme, reduceMotion, servers,
         notificationDisplay, notificationSound, chatSendKey, chatDefaultSendMode, chatToolDisplay, chatMessageButtons,
         chatBodySize, autoUpdate]
            + NotificationKind.allCases.map(notify)
    }
}

extension Notification.Name {
    /// 설정 값이 바뀌었다. `userInfo["key"]`에 바뀐 키. 터미널·펫이 화면을 다시 그릴 때 듣는다.
    static let hejoSettingsDidChange = Notification.Name("hejo.settings.didChange")
}

/// 앱 설정. 화면(SwiftUI)은 `ObservableObject`로 구독하고, 다른 갈래는 `ChatPreferences`처럼 값만 읽는다.
final class SettingsStore: ObservableObject, @unchecked Sendable {
    let defaults: UserDefaults
    private let center: NotificationCenter

    init(defaults: UserDefaults = .standard, center: NotificationCenter = .default) {
        self.defaults = defaults
        self.center = center
    }

    private func changed(_ key: String) {
        objectWillChange.send()
        center.post(name: .hejoSettingsDidChange, object: nil, userInfo: ["key": key])
    }

    /// 이 저장소 밖의 값(예: `ControlRoomPreferences`)을 같은 UserDefaults에 쓴 뒤 터미널·펫에 알린다.
    func announceChange(_ key: String) { changed(key) }

    private func bool(_ key: String, default value: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? value }
    private func setBool(_ value: Bool, _ key: String) { defaults.set(value, forKey: key); changed(key) }
    private func choice<T: RawRepresentable>(_ key: String, default value: T) -> T where T.RawValue == String {
        defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? value
    }
    private func setChoice<T: RawRepresentable>(_ value: T, _ key: String) where T.RawValue == String {
        defaults.set(value.rawValue, forKey: key); changed(key)
    }

    // MARK: 일반

    /// 사용자가 원하는 값(실제 등록 상태는 `LoginItemControlling.status`).
    var launchAtLogin: Bool {
        get { bool(SettingsKeys.launchAtLogin, default: false) }
        set { setBool(newValue, SettingsKeys.launchAtLogin) }
    }
    var showMenuBarIcon: Bool {
        get { bool(SettingsKeys.showMenuBarIcon, default: true) }
        set { setBool(newValue, SettingsKeys.showMenuBarIcon) }
    }
    var hotKeyEnabled: Bool {
        get { bool(SettingsKeys.hotKeyEnabled, default: false) }
        set { setBool(newValue, SettingsKeys.hotKeyEnabled) }
    }
    var hotKeyCombo: HotKeyCombo {
        get {
            guard let code = defaults.object(forKey: SettingsKeys.hotKeyCode) as? Int,
                  let modifiers = defaults.object(forKey: SettingsKeys.hotKeyModifiers) as? Int,
                  let keyCode = UInt32(exactly: code),
                  let mask = UInt32(exactly: modifiers) else { return .default }
            return HotKeyCombo(keyCode: keyCode, modifiers: HotKeyModifiers(rawValue: mask))
        }
        set {
            defaults.set(Int(newValue.keyCode), forKey: SettingsKeys.hotKeyCode)
            defaults.set(Int(newValue.modifiers.rawValue), forKey: SettingsKeys.hotKeyModifiers)
            changed(SettingsKeys.hotKeyCode)
        }
    }
    var theme: ThemeChoice {
        get { choice(SettingsKeys.theme, default: .system) }
        set { setChoice(newValue, SettingsKeys.theme) }
    }
    var reduceMotion: ReduceMotionSetting {
        get { choice(SettingsKeys.reduceMotion, default: .followSystem) }
        set { setChoice(newValue, SettingsKeys.reduceMotion) }
    }

    // MARK: 알림

    func notifies(_ kind: NotificationKind) -> Bool { bool(SettingsKeys.notify(kind), default: true) }
    func setNotifies(_ on: Bool, for kind: NotificationKind) { setBool(on, SettingsKeys.notify(kind)) }
    var notificationDisplay: NotificationDisplay {
        get { choice(SettingsKeys.notificationDisplay, default: .system) }
        set { setChoice(newValue, SettingsKeys.notificationDisplay) }
    }
    var notificationSound: Bool {
        get { bool(SettingsKeys.notificationSound, default: true) }
        set { setBool(newValue, SettingsKeys.notificationSound) }
    }
    var notificationPreferences: NotificationPreferences {
        NotificationPreferences(
            enabledKinds: Set(NotificationKind.allCases.filter(notifies)),
            display: notificationDisplay, sound: notificationSound)
    }

    // MARK: 채팅

    /// 현재 연결에서만 확인한 지원 여부. 저장된 전송 설정은 바꾸지 않는다.
    @Published var supportsSplitReplies = false
    var chat: ChatPreferences { ChatPreferences(defaults: defaults, supportsSplitReplies: supportsSplitReplies) }
    var sendKey: SendKeyChoice {
        get { chat.sendKey }
        set { setChoice(newValue, SettingsKeys.chatSendKey) }
    }
    var defaultSendMode: ChatSendMode {
        get { chat.defaultSendMode }
        set { setChoice(newValue, SettingsKeys.chatDefaultSendMode) }
    }
    var toolDisplay: ToolDisplayMode {
        get { chat.toolDisplay }
        set { setChoice(newValue, SettingsKeys.chatToolDisplay) }
    }
    var showMessageButtons: Bool {
        get { chat.showsMessageButtons }
        set { setBool(newValue, SettingsKeys.chatMessageButtons) }
    }

    /// 본문 글자 크기. 바꾸면 열려 있는 채팅이 `BodyTextSizeSource`를 거쳐 곧바로 다시 그려진다.
    var bodyTextSize: BodyTextSize {
        get { BodyTextSize.read(from: defaults) }
        set { BodyTextSize.write(newValue, to: defaults); changed(SettingsKeys.chatBodySize) }
    }

    // MARK: 정보

    /// 새 빌드를 알아서 받아 두고, 터미널 창이 닫혀 있을 때 설치한다(끄면 '지금 업데이트'를 눌러야 받는다).
    var autoUpdate: Bool {
        get { bool(SettingsKeys.autoUpdate, default: true) }
        set { setBool(newValue, SettingsKeys.autoUpdate) }
    }

    // MARK: 서버 목록(S6·S9)

    /// 저장된 서버 주소들(스킴 포함 정규화 문자열). 비밀은 없고 주소만 있다.
    var savedServers: [String] {
        get { defaults.stringArray(forKey: SettingsKeys.servers) ?? [] }
        set { defaults.set(newValue, forKey: SettingsKeys.servers); changed(SettingsKeys.servers) }
    }
}

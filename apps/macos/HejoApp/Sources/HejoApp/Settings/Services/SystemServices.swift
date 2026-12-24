// HEJO v1 7단계 신규(갈래 S). 시스템 기능을 얇은 프로토콜 뒤에 둔다. 실제 구현은 이 파일 아래쪽, 시험용 모의는 시험 폴더에 있다.
// 실제 구현은 시험에서 부르지 않는다(로그인 항목·핫키·알림·상태 막대는 사용자 Mac에 흔적을 남긴다).
import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement
import UserNotifications

// MARK: S1 로그인 시 열기

enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case disabled
    /// 등록은 됐지만 시스템 설정 > 로그인 항목에서 허용해야 한다.
    case requiresApproval
    /// `HEJO.app` 번들로 실행하지 않았거나 시스템이 쓸 수 없다고 한다. 사유를 화면에 보여 준다.
    case unavailable(reason: String)

    var isOn: Bool { self == .enabled || self == .requiresApproval }
}

@MainActor
protocol LoginItemControlling: AnyObject {
    var status: LoginItemStatus { get }
    /// 등록·해제. 실패는 던진다. `unavailable`이면 호출하지 않는다.
    func setEnabled(_ enabled: Bool) throws
}

@MainActor
final class SystemLoginItem: LoginItemControlling {
    static let unavailableReason = "HEJO.app으로 실행할 때만 켤 수 있어요."
    private let bundle: Bundle
    init(bundle: Bundle = .main) { self.bundle = bundle }

    private var isAppBundle: Bool { bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil }

    var status: LoginItemStatus {
        guard isAppBundle else { return .unavailable(reason: Self.unavailableReason) }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .disabled
        case .notFound: return .unavailable(reason: "시스템이 이 앱을 로그인 항목으로 찾지 못했어요.")
        @unknown default: return .disabled
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

// MARK: S3 전역 단축키

enum HotKeyRegistration: Equatable, Sendable {
    case registered
    /// 다른 앱이나 시스템이 이미 쓰는 조합.
    case conflict
    case failed(code: Int)
}

@MainActor
protocol GlobalHotKeyControlling: AnyObject {
    /// 지금 등록된 조합(없으면 `nil`).
    var registered: HotKeyCombo? { get }
    /// 이전 등록을 풀고 새로 등록한다. 누르면 `handler`가 메인에서 불린다.
    func register(_ combo: HotKeyCombo, handler: @escaping @MainActor () -> Void) -> HotKeyRegistration
    func unregister()
}

/// Carbon 이벤트 콜백(C 함수)에서 메인 쪽으로 넘기는 다리. 핫키는 앱에 하나뿐이라 전역 하나를 쓴다.
private final class HotKeyBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    func set(_ newHandler: (@Sendable () -> Void)?) { lock.lock(); handler = newHandler; lock.unlock() }
    func fire() { lock.lock(); let current = handler; lock.unlock(); current?() }
}
private let hotKeyBridge = HotKeyBridge()

@MainActor
final class CarbonHotKey: GlobalHotKeyControlling {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private(set) var registered: HotKeyCombo?
    private static let signature: OSType = 0x4845_4A4F // 'HEJO'

    func register(_ combo: HotKeyCombo, handler: @escaping @MainActor () -> Void) -> HotKeyRegistration {
        unregister()
        installEventHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers.rawValue, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            return status == OSStatus(eventHotKeyExistsErr) ? .conflict : .failed(code: Int(status))
        }
        hotKeyRef = ref
        registered = combo
        hotKeyBridge.set { Task { @MainActor in handler() } }
        return .registered
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registered = nil
        hotKeyBridge.set(nil)
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            hotKeyBridge.fire()
            return noErr
        }, 1, &spec, nil, &eventHandler)
    }
}

// MARK: S10–S12 알림

enum NotificationAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
    case unavailable(reason: String)

    var allowsPosting: Bool { self == .authorized }
}

/// 시스템 알림 한 건. 본문 대신 일반 문구만 담는다(대화 내용을 알림 센터에 남기지 않는다).
struct SystemNotice: Equatable, Sendable {
    var id: String
    var title: String
    var body: String
    var sound: Bool
    var topicID: String?
    var kind: NotificationKind
}

@MainActor
protocol NotificationControlling: AnyObject {
    func authorizationStatus() async -> NotificationAuthorization
    func requestAuthorization() async -> NotificationAuthorization
    func post(_ notice: SystemNotice) async
    /// 게시한 알림을 지운다(이미 보인 것과 아직 대기 중인 것 모두). 없는 id면 아무 일도 없다.
    func withdraw(id: String)
    /// 사용자가 주제가 있는 알림을 누르면 그 주제 id로 부른다.
    func onSelect(_ open: @escaping @MainActor (String) -> Void)
    func openSystemSettings()
}

/// 게시만 하는 구현(시험용 대역 등)의 기본값: 아무것도 하지 않는다.
extension NotificationControlling {
    func withdraw(id: String) {}
    func onSelect(_ open: @escaping @MainActor (String) -> Void) {}
}

/// 알림 센터의 대리자. 알림 센터에는 대리자가 하나뿐이라 배너 표시와 누름을 함께 맡는다.
private final class SystemNoticeDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let open: @MainActor (String) -> Void
    init(_ open: @escaping @MainActor (String) -> Void) { self.open = open }

    /// 앱이 활성이어도 시스템 알림을 배너로 띄운다. macOS는 이 응답이 없으면 활성 앱이 보낸 알림을 표시하지 않는다.
    /// 창을 보고 있어 배너가 필요 없는 알림은 `NotificationPolicy`가 이미 앱 안 표시로 보낸다.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// 알림을 누르면 게시할 때 실은 주제를 연다.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let topicID = SystemNotifications.topicID(in: response.notification.request.content.userInfo) {
            Task { @MainActor [open] in open(topicID) }
        }
        completionHandler()
    }
}

@MainActor
final class SystemNotifications: NotificationControlling {
    private let bundle: Bundle
    /// 알림 센터는 대리자를 약하게 잡으므로 여기서 붙들어 둔다.
    private var delegate: SystemNoticeDelegate?
    init(bundle: Bundle = .main) { self.bundle = bundle }

    private var available: Bool { bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil }
    private static let unavailable = NotificationAuthorization.unavailable(reason: "HEJO.app으로 실행할 때만 쓸 수 있어요.")

    func authorizationStatus() async -> NotificationAuthorization {
        guard available else { return Self.unavailable }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return Self.map(settings.authorizationStatus)
    }

    func requestAuthorization() async -> NotificationAuthorization {
        guard available else { return Self.unavailable }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        return await authorizationStatus()
    }

    func post(_ notice: SystemNotice) async {
        guard available else { return }
        let request = UNNotificationRequest(identifier: notice.id, content: Self.content(for: notice), trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    func withdraw(id: String) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// 대리자를 다는 유일한 곳. 앱이 시작할 때 한 번 부르며, 그 뒤로 다른 `SystemNotifications`가 게시한 알림에도 똑같이 적용된다.
    func onSelect(_ open: @escaping @MainActor (String) -> Void) {
        guard available else { return }
        let delegate = SystemNoticeDelegate(open)
        self.delegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
    }

    static func content(for notice: SystemNotice) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = notice.sound ? .default : nil
        if let topicID = notice.topicID { content.userInfo = [topicKey: topicID] }
        content.threadIdentifier = notice.topicID ?? notice.kind.rawValue
        return content
    }

    private nonisolated static let topicKey = "topic_id"

    /// 게시할 때 실은 주제 id.
    nonisolated static func topicID(in userInfo: [AnyHashable: Any]) -> String? { userInfo[topicKey] as? String }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func map(_ status: UNAuthorizationStatus) -> NotificationAuthorization {
        switch status {
        case .authorized, .provisional, .ephemeral: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }
}

// MARK: S4 테마

@MainActor
protocol AppearanceApplying: AnyObject {
    func apply(_ theme: ThemeChoice)
}

extension ThemeChoice {
    /// 시스템 따름이면 `nil`(앱이 시스템 모양을 따른다).
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light: return .aqua
        case .dark: return .darkAqua
        }
    }
}

@MainActor
final class SystemAppearance: AppearanceApplying {
    func apply(_ theme: ThemeChoice) {
        NSApplication.shared.appearance = theme.appearanceName.flatMap { NSAppearance(named: $0) }
    }
}

// MARK: S2 상태 막대

@MainActor
protocol StatusItemControlling: AnyObject {
    var isVisible: Bool { get }
    func show()
    func hide()
    /// 통화 중 표시. `title`이 `nil`이면 평소 모양으로 돌아간다. `items`는 메뉴 맨 위에 붙는다.
    func showCall(title: String?, muted: Bool, items: [NSMenuItem])
}

extension StatusItemControlling {
    func showCall(title: String?, muted: Bool, items: [NSMenuItem]) {}
}

/// 메뉴 막대 아이콘. 메뉴는 호출자가 만들어 준다(항목 연결은 `App/`).
@MainActor
final class SystemStatusItem: StatusItemControlling {
    private var item: NSStatusItem?
    private let makeMenu: () -> NSMenu
    private var call: (title: String, muted: Bool, items: [NSMenuItem])?
    init(makeMenu: @escaping () -> NSMenu) { self.makeMenu = makeMenu }

    var isVisible: Bool { item != nil }

    func show() {
        guard item == nil else { return }
        let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        created.menu = makeMenu()
        item = created
        render()
    }

    func showCall(title: String?, muted: Bool, items: [NSMenuItem]) {
        for old in call?.items ?? [] { old.menu?.removeItem(old) }
        call = title.map { ($0, muted, items) }
        render()
    }

    private func render() {
        guard let item else { return }
        guard let call else {
            item.button?.image = NSImage(systemSymbolName: "airplane", accessibilityDescription: "HEJO")
            item.button?.attributedTitle = NSAttributedString()
            return
        }
        let symbol = NSImage(systemSymbolName: call.muted ? "mic.slash.fill" : "mic.fill", accessibilityDescription: call.title)
        item.button?.image = symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
        item.button?.imagePosition = .imageLeading
        item.button?.attributedTitle = NSAttributedString(
            string: " " + call.title,
            attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.menuBarFont(ofSize: 0)])
        for (index, entry) in call.items.enumerated() where entry.menu == nil { item.menu?.insertItem(entry, at: index) }
    }

    func hide() {
        guard let item else { return }
        for entry in call?.items ?? [] { entry.menu?.removeItem(entry) }
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
    }
}

// MARK: 클립보드·Finder·앞 창·확인 질문

@MainActor
protocol SettingsClipboard: AnyObject {
    func copy(_ text: String)
}

@MainActor
final class SystemSettingsClipboard: SettingsClipboard {
    func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

@MainActor
protocol FileRevealing: AnyObject {
    /// 폴더를 Finder에서 연다(없으면 만든다).
    func open(folder: URL)
}

@MainActor
final class SystemFileRevealing: FileRevealing {
    func open(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}

/// 지금 HEJO가 앞에 있는가(알림을 앱 안에서 보여 줄지 정한다).
@MainActor
protocol AppActivityProviding: AnyObject {
    var isActive: Bool { get }
}

/// 앱이 활성이고 터미널 창도 맨 앞일 때만 앞에 있다고 본다. 창이 가려지거나 최소화되면 앱 안 표시를 볼 수 없어 알림을 놓친다.
@MainActor
final class SystemAppActivity: AppActivityProviding {
    private let terminalSeen: @MainActor () -> Bool
    private let appActive: @MainActor () -> Bool

    /// `appActive`는 시험이 앱의 활성 여부를 정할 때만 바꾼다.
    init(terminalSeen: @escaping @MainActor () -> Bool,
         appActive: @escaping @MainActor () -> Bool = { NSApplication.shared.isActive }) {
        self.terminalSeen = terminalSeen
        self.appActive = appActive
    }

    var isActive: Bool { appActive() && terminalSeen() }
}

/// 확인 질문(`off` 승인 모드·비싼 모델). 승인하면 `true`.
@MainActor
protocol ConfirmationPrompting: AnyObject {
    func confirm(title: String, message: String, confirmTitle: String) async -> Bool
}

@MainActor
final class AlertConfirmation: ConfirmationPrompting {
    func confirm(title: String, message: String, confirmTitle: String) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: 묶음

/// 설정 창이 쓰는 시스템 기능 묶음. 시험은 모의로 채운다.
@MainActor
struct SettingsServices {
    var loginItem: any LoginItemControlling
    var hotKey: any GlobalHotKeyControlling
    var notifications: any NotificationControlling
    var appearance: any AppearanceApplying
    var statusItem: any StatusItemControlling
    var clipboard: any SettingsClipboard
    var revealer: any FileRevealing
    var activity: any AppActivityProviding
    var confirmation: any ConfirmationPrompting

    /// 실제 구현. 상태 막대 메뉴와 터미널 창을 보고 있는지는 `App/`가 넘긴다.
    static func system(makeStatusMenu: @escaping () -> NSMenu,
                       terminalSeen: @escaping @MainActor () -> Bool) -> SettingsServices {
        SettingsServices(
            loginItem: SystemLoginItem(), hotKey: CarbonHotKey(), notifications: SystemNotifications(),
            appearance: SystemAppearance(), statusItem: SystemStatusItem(makeMenu: makeStatusMenu),
            clipboard: SystemSettingsClipboard(), revealer: SystemFileRevealing(),
            activity: SystemAppActivity(terminalSeen: terminalSeen),
            confirmation: AlertConfirmation())
    }
}

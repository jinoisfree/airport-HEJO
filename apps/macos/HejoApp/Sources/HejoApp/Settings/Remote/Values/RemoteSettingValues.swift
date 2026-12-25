import Foundation
import HejoCore

/// 헤드가 바꿀 수 있는 이 맥의 설정 값(계약 6절 **맥 앱 설정** 표). 설정 하나가 표의 한 줄이고, 설정 화면과 같은 함수로 읽고 쓴다.
@MainActor
final class RemoteSettingValues: RemoteValuing {
    private struct Row {
        let key: String
        let read: @MainActor () -> JSONValue?
        let write: @MainActor (JSONValue) -> RemoteOutcome
    }

    static let unknownKey = "이 앱에서 바꿀 수 없는 설정입니다."
    static let wrongValue = "이 설정에 쓸 수 없는 값이라 바꾸지 않았습니다."
    static let notConfirmed = "바꾼 값이 확인되지 않았습니다."
    static let cannotMovePet = "지금은 펫을 옮길 수 없습니다."
    static let loginItemFailed = "로그인 항목을 바꾸지 못했습니다."
    static let loginItemNeedsApproval = "시스템 설정 > 일반 > 로그인 항목에서 HEJO를 허용해 주세요."

    private let rows: [String: Row]

    /// `movePet`은 펫 창을 그 자리로 옮긴다(화면 밖이면 안으로 당긴다). 없으면 `app.pet_position`의 `{x, y}`는 실패다.
    init(context: SettingsContext, movePet: (@MainActor (CGPoint) -> Void)? = nil) {
        rows = Dictionary(uniqueKeysWithValues: Self.table(context, movePet: movePet).map { ($0.key, $0) })
    }

    func current() -> [String: JSONValue] { rows.compactMapValues { $0.read() } }

    func apply(key: String, value: JSONValue) async -> RemoteOutcome {
        rows[key]?.write(value) ?? .failed(Self.unknownKey)
    }

    // MARK: 표

    private static func table(_ context: SettingsContext, movePet: (@MainActor (CGPoint) -> Void)?) -> [Row] {
        let store = context.store, general = context.general, notifications = context.notifications
        let pet = context.pet, box = context.controlRoomBox, voice = context.voice.preferences
        return [
            // 채팅
            row("app.body_size", parse: { number($0).flatMap(BodyTextSize.init(rawValue:)) }, json: { .number($0.rawValue) },
                get: { store.bodyTextSize }, set: { store.bodyTextSize = $0; return nil }),
            choice("app.send_key", get: { store.sendKey }, set: { store.sendKey = $0 }),
            choice("app.send_mode", get: { store.defaultSendMode }, set: { store.defaultSendMode = $0 }),
            choice("app.tool_display", get: { store.toolDisplay }, set: { store.toolDisplay = $0 }),
            flag("app.message_buttons", get: { store.showMessageButtons }, set: { store.showMessageButtons = $0 }),
            // 알림
            row("app.notify_kinds", parse: kinds, json: { .array($0.map { .string($0.rawValue) }) },
                get: { NotificationKind.allCases.filter(store.notifies) },
                set: { wanted in
                    for kind in NotificationKind.allCases where store.notifies(kind) != wanted.contains(kind) {
                        notifications.setKind(kind, enabled: wanted.contains(kind))
                    }
                    return nil
                }),
            choice("app.notify_display", get: { store.notificationDisplay }, set: { notifications.setDisplay($0) }),
            flag("app.notify_sound", get: { store.notificationSound }, set: { notifications.setSound($0) }),
            // 펫
            row("app.pet_name", parse: petName, json: { .string($0) }, get: { pet.name }, set: { pet.commitName($0); return nil }),
            row("app.pet_size", parse: { whole($0).flatMap { PetSettings.scaleRange.contains(Double($0)) ? Double($0) : nil } },
                // 슬라이더로 고른 소수는 화면에 보이는 정수로 알린다.
                json: { .number($0.rounded()) }, get: { pet.scalePercent }, set: { pet.setScale($0); return nil }),
            petPosition(pet, move: movePet),
            flag("app.pet_bubble", get: { pet.bubbleAlwaysShown }, set: { pet.setBubbleAlwaysShown($0) }),
            flag("app.pet_reply", get: { pet.bubbleReplyEnabled }, set: { pet.setBubbleReplyEnabled($0) }),
            flag("app.three_tap", get: { pet.threeTapEnabled }, set: { pet.setThreeTapEnabled($0) },
                 problem: { pet.threeTapStatus().unavailable ? pet.threeTapStatus().text : nil }),
            flag("app.control_room_box", get: { box.visible }, set: { box.setVisible($0) }),
            choice("app.control_room_click", get: { box.clickTarget }, set: { box.setClickTarget($0) }),
            // 일반
            choice("app.theme", get: { store.theme }, set: { general.setTheme($0) }),
            choice("app.reduce_motion", get: { store.reduceMotion }, set: { general.setReduceMotion($0) }),
            flag("app.menu_bar", get: { store.showMenuBarIcon }, set: { general.setMenuBarIcon($0) }),
            flag("app.hot_key", get: { general.hotKeyActive }, set: { general.setHotKeyEnabled($0) }, problem: { general.hotKeyMessage }),
            hotKeyCombo(general),
            loginItem(general),
            flag("app.auto_update", get: { store.autoUpdate }, set: { on in
                if let updater = context.updater { updater.setAutomatic(on) } else { store.autoUpdate = on }
            }),
            // 통화
            flag("app.voice_greeting", get: { voice.greeting }, set: { voice.greeting = $0 }),
            flag("app.voice_keeps", get: { voice.keepsWhenClosed }, set: { voice.keepsWhenClosed = $0 }),
            row("app.voice_idle_minutes",
                parse: { whole($0).flatMap { VoicePreferences.idleMinuteChoices.contains($0) ? $0 : nil } },
                json: { .number(Double($0)) }, get: { voice.idleMinutes }, set: { voice.idleMinutes = $0; return nil }),
        ]
    }

    // MARK: 따로 볼 것이 있는 줄

    /// `null`은 기본 자리로 돌리고, `{x, y}`는 되돌리기가 이전 자리로 옮길 때 온다.
    private static func petPosition(_ pet: PetSettingsModel, move: (@MainActor (CGPoint) -> Void)?) -> Row {
        row("app.pet_position", parse: { value -> CGPoint?? in
            if value == .null { return .some(nil) }
            guard case .object(let fields) = value, fields.count == 2, let x = fields["x"].flatMap(number),
                  let y = fields["y"].flatMap(number) else { return nil }
            return .some(CGPoint(x: x, y: y))
        }, json: { point in
            point.map { .object(["x": .number($0.x), "y": .number($0.y)]) } ?? .null
        }, get: { pet.settings.position }, set: { point in
            guard let point else { pet.resetPosition(); return nil }
            guard let move else { return cannotMovePet }
            pet.settings.position = point
            move(point)
            return nil
        })
    }

    /// 켜져 있던 단축키를 새 조합으로 등록하지 못하면 쓰던 조합으로 되돌린다.
    private static func hotKeyCombo(_ general: GeneralSettingsModel) -> Row {
        let store = general.store
        return row("app.hot_key_combo", parse: { $0.stringValue.flatMap(RemoteHotKey.combo) },
                   json: { RemoteHotKey.text($0).map { .string($0) } }, get: { store.hotKeyCombo }, set: { combo in
            let before = store.hotKeyCombo, wasActive = general.hotKeyActive
            general.setHotKeyCombo(combo)
            guard wasActive, !general.hotKeyActive else { return nil }
            let problem = general.hotKeyMessage
            general.setHotKeyCombo(before)
            general.setHotKeyEnabled(true)
            return problem
        })
    }

    /// 시스템 설정의 허용을 기다리는 동안은 아직 열리지 않으므로 켜진 것으로 치지 않는다.
    private static func loginItem(_ general: GeneralSettingsModel) -> Row {
        flag("app.login_item", get: {
            general.refreshLoginItem()
            return general.loginItemStatus == .enabled
        }, set: { on in
            // 시스템 설정에서 바뀌었을 수 있어 먼저 다시 읽는다. 이미 등록된 앱을 다시 등록하면 시스템이 오류를 낸다.
            general.refreshLoginItem()
            if general.loginItemStatus.isOn != on { general.setLaunchAtLogin(on) }
        }, problem: {
            switch general.loginItemStatus {
            case .unavailable(let reason): reason
            case .requiresApproval: loginItemNeedsApproval
            case .enabled, .disabled: loginItemFailed
            }
        })
    }

    // MARK: 줄 만들기

    /// `parse`가 `nil`이면 틀린 값이라 아무것도 하지 않는다. `set`은 문제가 있으면 그 까닭을 돌려준다.
    /// 쓴 뒤 다시 읽어 같을 때만 성공이다. `json`이 `nil`인 값은 보고하지 않는다.
    private static func row<T: Equatable>(
        _ key: String, parse: @escaping @MainActor (JSONValue) -> T?, json: @escaping @MainActor (T) -> JSONValue?,
        get: @escaping @MainActor () -> T, set: @escaping @MainActor (T) -> String?
    ) -> Row {
        Row(key: key, read: { json(get()) }, write: { value in
            guard let wanted = parse(value) else { return .failed(wrongValue) }
            let problem = set(wanted)
            return get() == wanted ? .done : .failed(problem ?? notConfirmed)
        })
    }

    private static func flag(
        _ key: String, get: @escaping @MainActor () -> Bool, set: @escaping @MainActor (Bool) -> Void,
        problem: @escaping @MainActor () -> String? = { nil }
    ) -> Row {
        row(key, parse: { if case .bool(let on) = $0 { on } else { nil } }, json: { .bool($0) }, get: get,
            set: { set($0); return problem() })
    }

    /// 저장 이름이 계약의 값과 같은 고르기.
    private static func choice<T: RawRepresentable & Equatable>(
        _ key: String, get: @escaping @MainActor () -> T, set: @escaping @MainActor (T) -> Void
    ) -> Row where T.RawValue == String {
        row(key, parse: { $0.stringValue.flatMap { T(rawValue: $0) } }, json: { .string($0.rawValue) }, get: get,
            set: { set($0); return nil })
    }

    // MARK: 값 읽기

    private static func number(_ value: JSONValue) -> Double? {
        if case .number(let number) = value, number.isFinite { number } else { nil }
    }

    private static func whole(_ value: JSONValue) -> Int? { number(value).flatMap(Int.init(exactly:)) }

    /// 겹치지 않고 정해진 순서인 부분 배열만 받는다.
    private static func kinds(_ value: JSONValue) -> [NotificationKind]? {
        guard case .array(let items) = value else { return nil }
        let wanted = items.compactMap { $0.stringValue.flatMap(NotificationKind.init(rawValue:)) }
        return wanted.count == items.count && wanted == NotificationKind.allCases.filter(wanted.contains) ? wanted : nil
    }

    private static func petName(_ value: JSONValue) -> String? {
        guard let name = value.stringValue.map(PetIdentity.normalized) else { return nil }
        return PetIdentity.validationMessage(for: name) == nil ? name : nil
    }
}

/// `app.hot_key_combo`의 글(예: `control+option+H`)과 단축키 조합 사이의 변환.
enum RemoteHotKey {
    private static let modifiers: [(name: String, value: HotKeyModifiers)] = [
        ("control", .control), ("option", .option), ("shift", .shift), ("command", .command),
    ]

    /// 앱이 등록할 수 있는 조합만 글로 나타낸다.
    static func text(_ combo: HotKeyCombo) -> String? {
        let used = modifiers.filter { combo.modifiers.contains($0.value) }
        guard combo.isValid, HotKeyModifiers(used.map(\.value)) == combo.modifiers,
              let key = HotKeyCatalog.label(forKeyCode: combo.keyCode) else { return nil }
        return (used.map(\.name) + [key]).joined(separator: "+")
    }

    /// 보조키의 순서까지 맞는 글만 받는다.
    static func combo(_ text: String) -> HotKeyCombo? {
        let parts = text.components(separatedBy: "+")
        guard let code = HotKeyCatalog.keys.first(where: { $0.label == parts.last })?.code else { return nil }
        let used = modifiers.filter { parts.dropLast().contains($0.name) }
        let combo = HotKeyCombo(keyCode: code, modifiers: HotKeyModifiers(used.map(\.value)))
        return self.text(combo) == text ? combo : nil
    }
}

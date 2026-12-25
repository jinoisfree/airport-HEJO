// 헤드가 바꾸는 이 맥의 설정 값(계약 6절 **맥 앱 설정** 표). 시스템 기능은 모의 부품이고 저장소는 임시 묶음이다.
import Carbon.HIToolbox
import Combine
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 정해 둔 조합만 등록을 거절하는 단축키.
@MainActor private final class PickyHotKey: GlobalHotKeyControlling {
    var registered: HotKeyCombo?
    var taken: [HotKeyCombo] = []
    func register(_ combo: HotKeyCombo, handler: @escaping @MainActor () -> Void) -> HotKeyRegistration {
        registered = taken.contains(combo) ? nil : combo
        return registered == nil ? .conflict : .registered
    }
    func unregister() { registered = nil }
}

@MainActor private struct RemoteValuesRig {
    let rig: SettingsRig
    let hotKey = PickyHotKey()
    let context: SettingsContext
    let values: RemoteSettingValues

    init(
        _ defaults: UserDefaults, threeTap: (unavailable: Bool, text: String) = (false, ""),
        movePet: (@MainActor (CGPoint) -> Void)? = { _ in }
    ) {
        rig = SettingsRig(defaults: defaults)
        let services = SettingsServices(
            loginItem: rig.loginItem, hotKey: hotKey, notifications: rig.notifications, appearance: rig.appearance,
            statusItem: rig.statusItem, clipboard: rig.clipboard, revealer: rig.revealer, activity: rig.activity,
            confirmation: rig.confirmation)
        context = SettingsContext(SettingsEnvironment(
            store: rig.store, services: services, api: rig.api, switching: rig.switching,
            credentialStoreFor: { [credentials = rig.credentials] in credentials.storeFor($0) },
            petSettings: PetSettings(defaults: defaults), threeTapStatus: { threeTap }, toggleTerminal: {},
            homeDirectory: { fakeHome }, voicePreferences: VoicePreferences(defaults: defaults)))
        values = RemoteSettingValues(context: context, movePet: movePet)
    }
}

/// 계약의 key마다 차례로 써 볼 값. 마지막 값은 앱의 기본값과 다르다.
private let samples: [String: [JSONValue]] = [
    "app.body_size": [.number(12), .number(13.5), .number(15), .number(17)],
    "app.send_key": [.string("enter"), .string("commandEnter")],
    "app.send_mode": [.string("queue"), .string("steer")],
    "app.tool_display": [.string("detailed"), .string("summary"), .string("off")],
    "app.message_buttons": [.bool(true), .bool(false)],
    "app.notify_kinds": [
        .array([.string("approval"), .string("question"), .string("completed"), .string("failed")]), .array([]),
        .array([.string("question"), .string("failed")]),
    ],
    "app.notify_display": [.string("system"), .string("petBubble")],
    "app.notify_sound": [.bool(true), .bool(false)],
    "app.pet_name": [.string("가"), .string(String(repeating: "나", count: 20))],
    "app.pet_size": [.number(25), .number(200), .number(80)],
    "app.pet_position": [.null, .object(["x": .number(120.5), "y": .number(-40)])],
    "app.pet_bubble": [.bool(false), .bool(true)],
    "app.pet_reply": [.bool(true), .bool(false)],
    "app.three_tap": [.bool(true), .bool(false)],
    "app.control_room_box": [.bool(true), .bool(false)],
    "app.control_room_click": [.string("chat"), .string("memory")],
    "app.theme": [.string("system"), .string("light"), .string("dark")],
    "app.reduce_motion": [.string("followSystem"), .string("alwaysOn")],
    "app.menu_bar": [.bool(true), .bool(false)],
    "app.hot_key": [.bool(false), .bool(true)],
    "app.login_item": [.bool(false), .bool(true)],
    "app.auto_update": [.bool(true), .bool(false)],
    "app.hot_key_combo": [.string("control+option+H"), .string("control+option+shift+command+Space")],
    "app.voice_greeting": [.bool(true), .bool(false)],
    "app.voice_keeps": [.bool(true), .bool(false)],
    "app.voice_idle_minutes": [.number(1), .number(3), .number(5), .number(10)],
]

/// 맥 전용 실행. 값이 아니라서 `RemoteSettingValues`가 다루지 않는다.
private let macOnly: Set<String> = ["app.server_add", "app.server_switch", "app.server_remove", "app.logout", "app.update"]

/// 계약 6절 표의 첫 칸에 있는 key 전부.
private func contractKeys() throws -> Set<String> {
    let text = try String(contentsOf: SettingsRepositoryFiles.root.appendingPathComponent("docs/api-contract.md"), encoding: .utf8)
    let rows = text.components(separatedBy: "\n").drop { $0 != "| `key` | 값 |" }.prefix { $0.hasPrefix("|") }
    return Set(rows.flatMap { row in
        row.components(separatedBy: "|")[1].components(separatedBy: "`").filter { $0.hasPrefix("app.") }
    })
}

@MainActor
@Suite struct RemoteSettingValuesTests {
    @Test func tableMatchesContract() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let keys = try contractKeys()
        #expect(macOnly.isSubset(of: keys))
        #expect(Set(samples.keys) == keys.subtracting(macOnly))
        #expect(Set(RemoteValuesRig(defaults).values.current().keys) == keys.subtracting(macOnly))
    }

    @Test(arguments: samples.keys.sorted())
    func writesAndReadsBack(key: String) async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults)
        for value in try #require(samples[key]) {
            #expect(await fixture.values.apply(key: key, value: value) == .done, "\(value)")
            #expect(fixture.values.current()[key] == value)
        }
        // 등록 상태를 읽는 둘 말고는 앱을 다시 켜도 그 값이다.
        guard !["app.hot_key", "app.login_item"].contains(key) else { return }
        #expect(RemoteValuesRig(defaults).values.current()[key] == samples[key]?.last)
    }

    @Test func wrongValuesChangeNothing() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults)
        for (key, values) in samples { _ = await fixture.values.apply(key: key, value: values.last!) }
        let before = fixture.values.current()
        let wrong: [String: [JSONValue]] = [
            "app.body_size": [.number(14), .string("15")],
            "app.send_key": [.string("Enter"), .bool(true)],
            "app.notify_kinds": [
                .string("question"), .array([.string("failed"), .string("question")]), .array([.string("question"), .string("question")]),
                .array([.string("question"), .string("other")]), .array([.number(1)]),
            ],
            "app.pet_name": [.string("  "), .string(String(repeating: "다", count: 21)), .number(1)],
            "app.pet_size": [.number(24), .number(201), .number(80.5), .string("80")],
            "app.pet_position": [
                .string("null"), .object([:]), .object(["x": .number(1)]), .object(["x": .number(1), "y": .string("2")]),
                .object(["x": .number(1), "y": .number(2), "z": .number(3)]),
            ],
            "app.hot_key_combo": [
                .string("H"), .string("option+control+H"),
                .string("control+control+H"), .string("control+h"), .string("control+F1"), .string("shift+A"),
                .string("control+"), .string("control"), .string(""), .string("control+option"), .string("fn+control+H"), .null,
            ],
            "app.voice_idle_minutes": [.number(2), .number(3.5), .string("3")],
            "app.theme": [.string("blue"), .null],
        ]
        for (key, values) in wrong {
            for value in values {
                #expect(await fixture.values.apply(key: key, value: value) == .failed(RemoteSettingValues.wrongValue), "\(key) \(value)")
            }
        }
        for (key, values) in samples where values.last == .bool(true) || values.last == .bool(false) {
            for value in [JSONValue.number(1), .string("true"), .null] {
                #expect(await fixture.values.apply(key: key, value: value) == .failed(RemoteSettingValues.wrongValue), "\(key) \(value)")
            }
        }
        for key in macOnly.union(["app.unknown", "app.theme "]) {
            #expect(await fixture.values.apply(key: key, value: .bool(true)) == .failed(RemoteSettingValues.unknownKey))
        }
        #expect(fixture.values.current() == before)
    }

    // 저장만 바뀌는 것이 아니라 화면이 쓰는 모델과 시스템 기능이 함께 바뀐다.
    @Test func changesReachTheAppAndOpenScreens() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults), context = fixture.context
        var petActions: [PetAction] = [], petChanges = 0, redraws: [String: Int] = [:]
        context.pet.onAction = { petActions.append($0) }
        context.pet.onChange = { petChanges += 1 }
        let watches = [
            context.store.objectWillChange.sink { redraws["store", default: 0] += 1 },
            context.pet.objectWillChange.sink { redraws["pet", default: 0] += 1 },
            context.notifications.objectWillChange.sink { redraws["notifications", default: 0] += 1 },
            context.controlRoomBox.objectWillChange.sink { redraws["box", default: 0] += 1 },
        ]
        defer { watches.forEach { $0.cancel() } }

        for key in [
            "app.theme", "app.menu_bar", "app.hot_key", "app.login_item", "app.notify_sound", "app.pet_size", "app.control_room_box",
        ] {
            #expect(await fixture.values.apply(key: key, value: samples[key]!.last!) == .done)
        }
        // 펫 동작을 받는 곳이 실제로 바꾸지 않았으면 성공이 아니다.
        #expect(await fixture.values.apply(key: "app.pet_bubble", value: .bool(true)) == .failed(RemoteSettingValues.notConfirmed))

        #expect(fixture.rig.appearance.applied == [.dark])
        #expect(fixture.rig.statusItem.hides == 1)
        #expect(fixture.hotKey.registered == .default)
        #expect(fixture.rig.loginItem.calls == [true])
        #expect(petActions == [.setBubbleAlwaysShown(true)] && petChanges == 1)
        #expect(Set(redraws.keys) == ["store", "pet", "notifications", "box"])
    }

    @Test func petMovesOnlyThroughTheWindow() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        var moved: [CGPoint] = []
        let spot: JSONValue = .object(["x": .number(10), "y": .number(20)])
        let fixture = RemoteValuesRig(defaults, movePet: { moved.append($0) })
        #expect(await fixture.values.apply(key: "app.pet_position", value: spot) == .done)
        #expect(moved == [CGPoint(x: 10, y: 20)])
        // 옮길 창이 없으면 저장도 하지 않는다.
        let still = RemoteValuesRig(defaults, movePet: nil)
        #expect(await still.values.apply(key: "app.pet_position", value: .null) == .done)
        #expect(await still.values.apply(key: "app.pet_position", value: spot) == .failed(RemoteSettingValues.cannotMovePet))
        #expect(still.values.current()["app.pet_position"] == .null)
    }

    @Test func petNameIsStoredTheWayTheAppStoresIt() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults)
        #expect(await fixture.values.apply(key: "app.pet_name", value: .string(" 내  펫 ")) == .done)
        #expect(fixture.values.current()["app.pet_name"] == .string("내 펫"))
        // 슬라이더로 고른 소수 크기는 화면에 보이는 정수로 알린다.
        fixture.context.pet.setScale(80.4)
        #expect(fixture.values.current()["app.pet_size"] == .number(80))
    }

    @Test func threeTapUnavailableHere() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults, threeTap: (true, "이 Mac에서는 쓸 수 없어요."))
        #expect(await fixture.values.apply(key: "app.three_tap", value: .bool(true)) == .failed("이 Mac에서는 쓸 수 없어요."))
        #expect(fixture.values.current()["app.three_tap"] == .bool(false))
    }

    // MARK: 단축키

    // 계약의 글쇠 전부를 고를 수 있고 글과 조합이 서로 바뀐다.
    @Test func everyContractKeyCanBeChosen() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults)
        let letters = (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }
        let names = letters + (0...9).map(String.init) + ["Space"]
        #expect(Set(HotKeyCatalog.keys.map(\.label)) == Set(names))
        for name in names {
            let text = "shift+command+\(name)"
            #expect(await fixture.values.apply(key: "app.hot_key_combo", value: .string(text)) == .done, "\(text)")
            #expect(fixture.values.current()["app.hot_key_combo"] == .string(text))
        }
        #expect(RemoteHotKey.combo("control+option+H") == HotKeyCombo(keyCode: UInt32(kVK_ANSI_H), modifiers: [.control, .option]))
    }

    @Test func comboOutsideTheTableIsNotReported() {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults)
        for combo in [
            HotKeyCombo(keyCode: UInt32(kVK_Return), modifiers: .command), HotKeyCombo(keyCode: UInt32(kVK_F1), modifiers: .command),
            HotKeyCombo(keyCode: 4, modifiers: []), HotKeyCombo(keyCode: 4, modifiers: .shift),
        ] {
            fixture.context.store.hotKeyCombo = combo
            #expect(fixture.values.current()["app.hot_key_combo"] == nil)
        }
    }

    @Test func hotKeyConflictKeepsTheWorkingOne() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults)
        let taken = try #require(RemoteHotKey.combo("command+K"))
        fixture.hotKey.taken = [taken]
        #expect(await fixture.values.apply(key: "app.hot_key", value: .bool(true)) == .done)
        let outcome = await fixture.values.apply(key: "app.hot_key_combo", value: .string("command+K"))
        #expect(!outcome.ok && outcome.reason?.contains("⌘K") == true)
        #expect(fixture.hotKey.registered == .default && fixture.context.general.hotKeyActive)
        #expect(fixture.values.current()["app.hot_key_combo"] == .string("control+option+H"))
        #expect(fixture.values.current()["app.hot_key"] == .bool(true))
        // 꺼 둔 채로 막힌 조합을 골라 두었으면 켜기가 실패한다.
        #expect(await fixture.values.apply(key: "app.hot_key", value: .bool(false)) == .done)
        #expect(await fixture.values.apply(key: "app.hot_key_combo", value: .string("command+K")) == .done)
        #expect(await fixture.values.apply(key: "app.hot_key", value: .bool(true)).ok == false)
        #expect(fixture.values.current()["app.hot_key"] == .bool(false))
    }

    // MARK: 로그인 항목

    @Test func loginItemFailures() async {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let fixture = RemoteValuesRig(defaults), item = fixture.rig.loginItem
        func turnOn() async -> RemoteOutcome { await fixture.values.apply(key: "app.login_item", value: .bool(true)) }

        // 시스템이 준 오류 글에는 경로가 섞일 수 있어 싣지 않는다.
        item.failure = NSError(domain: "example", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(fakeHome)/HEJO.app"])
        #expect(await turnOn() == .failed(RemoteSettingValues.loginItemFailed))
        item.failure = nil
        item.status = .requiresApproval
        #expect(await turnOn() == .failed(RemoteSettingValues.loginItemNeedsApproval))
        #expect(fixture.values.current()["app.login_item"] == .bool(false))
        item.status = .unavailable(reason: "HEJO.app으로 실행할 때만 켤 수 있어요.")
        #expect(await turnOn() == .failed("HEJO.app으로 실행할 때만 켤 수 있어요."))
        // 이미 켜져 있으면 다시 등록하지 않는다.
        item.status = .enabled
        item.calls = []
        #expect(await turnOn() == .done)
        #expect(item.calls.isEmpty)
    }
}

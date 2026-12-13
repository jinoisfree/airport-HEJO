import SwiftUI

struct GeneralTabView: View {
    @ObservedObject var model: GeneralSettingsModel
    @ObservedObject var store: SettingsStore

    private func hotKeyBinding<T>(_ get: @escaping (HotKeyCombo) -> T, _ set: @escaping (inout HotKeyCombo, T) -> Void) -> Binding<T> {
        Binding(get: { get(store.hotKeyCombo) }, set: { value in
            var combo = store.hotKeyCombo
            set(&combo, value)
            model.setHotKeyCombo(combo)
        })
    }

    private func modifierBinding(_ modifier: HotKeyModifiers) -> Binding<Bool> {
        hotKeyBinding({ $0.modifiers.contains(modifier) }, { combo, on in
            if on { combo.modifiers.insert(modifier) } else { combo.modifiers.remove(modifier) }
        })
    }

    var body: some View {
        SettingsPage {
            SettingsCard("시작") {
                Toggle("로그인할 때 HEJO 열기", isOn: Binding(get: { model.loginItemStatus.isOn }, set: { model.setLaunchAtLogin($0) }))
                    .disabled({ if case .unavailable = model.loginItemStatus { return true } else { return false } }())
                    .settingsAnchor(.loginItem)
                if case .unavailable(let reason) = model.loginItemStatus { Text(reason).font(.caption).foregroundStyle(.secondary) }
                if let message = model.loginItemMessage { Text(message).font(.caption).foregroundStyle(.orange) }
            }
            SettingsCard("메뉴 막대") {
                Toggle("메뉴 막대 아이콘 보이기", isOn: Binding(get: { store.showMenuBarIcon }, set: { model.setMenuBarIcon($0) }))
                    .settingsAnchor(.menuBar)
                if !store.showMenuBarIcon {
                    Text("숨기면 펫을 우클릭해서 설정을 열 수 있어요.").font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsCard("터미널 열기 단축키") {
                Toggle("전역 단축키 쓰기", isOn: Binding(get: { store.hotKeyEnabled }, set: { model.setHotKeyEnabled($0) }))
                    .settingsAnchor(.hotKey)
                Picker("키", selection: hotKeyBinding({ $0.keyCode }, { $0.keyCode = $1 })) {
                    ForEach(HotKeyCatalog.keys, id: \.code) { Text($0.label).tag($0.code) }
                }
                .settingsAnchor(.keyCombo)
                HStack {
                    Toggle("⌃", isOn: modifierBinding(.control))
                    Toggle("⌥", isOn: modifierBinding(.option))
                    Toggle("⇧", isOn: modifierBinding(.shift))
                    Toggle("⌘", isOn: modifierBinding(.command))
                    Spacer()
                    Text(store.hotKeyCombo.displayString).font(.system(.body, design: .monospaced))
                }
                .toggleStyle(.checkbox)
                if let message = model.hotKeyMessage { Text(message).font(.caption).foregroundStyle(.red) }
            }
            SettingsCard("모양") {
                Picker("테마", selection: Binding(get: { store.theme }, set: { model.setTheme($0) })) {
                    ForEach(ThemeChoice.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor(.theme)
                Picker("동작 줄이기", selection: Binding(get: { store.reduceMotion }, set: { model.setReduceMotion($0) })) {
                    ForEach(ReduceMotionSetting.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor(.motion)
                Text("켜면 활주로·회전 빛·펫의 움직임이 멈춰요.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct NotificationsTabView: View {
    @ObservedObject var model: NotificationSettingsModel
    @ObservedObject var store: SettingsStore

    var body: some View {
        SettingsPage {
            SettingsCard("권한") {
                HStack {
                    Text("시스템 알림: \(model.statusText)")
                    Spacer()
                    Button("알림 허용") { Task { await model.requestPermission() } }
                    if model.authorization == .denied { Button("시스템 설정 열기") { model.openSystemSettings() } }
                }
                .settingsAnchor(.permission)
            }
            SettingsCard("알려 줄 일") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(NotificationKind.allCases) { kind in
                        Toggle(kind.title, isOn: Binding(get: { store.notifies(kind) }, set: { model.setKind(kind, enabled: $0) }))
                    }
                }
                .settingsAnchor(.events)
            }
            SettingsCard("표시 방식") {
                Picker("방식", selection: Binding(get: { store.notificationDisplay }, set: { model.setDisplay($0) })) {
                    ForEach(NotificationDisplay.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .settingsAnchor(.display)
                Toggle("소리", isOn: Binding(get: { store.notificationSound }, set: { model.setSound($0) }))
                    .settingsAnchor(.sound)
                Text("HEJO가 앞에 있을 때는 시스템 알림 대신 앱 안에서 보여 줘요.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { await model.refresh() }
    }
}

struct ChatTabView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var model: ChatSettingsModel

    var body: some View {
        SettingsPage {
            SettingsCard("채팅 미리보기") {
                HStack(spacing: 20) {
                    Picker(BodyTextSizeText.title, selection: $store.bodyTextSize) {
                        ForEach(BodyTextSize.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityIdentifier(BodyTextSizeText.identifier)
                    ChatPreviewView(store: store)
                }
                .settingsAnchor(.bodySize)
                Text(BodyTextSizeText.note).font(.caption).foregroundStyle(.secondary)
            }
            SettingsCard("입력창") {
                Picker("보내기 키", selection: Binding(get: { store.sendKey }, set: { store.sendKey = $0 })) {
                    ForEach(SendKeyChoice.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor(.sendKey)
                Picker("답하는 중에 보내면", selection: Binding(get: { store.defaultSendMode }, set: { store.defaultSendMode = $0 })) {
                    Text(ChatSendMode.queue.settingsTitle).tag(ChatSendMode.queue)
                    Text(ChatSendMode.steer.settingsTitle).tag(ChatSendMode.steer)
                }
                .settingsAnchor(.sendMode)
                Text("⌥↩는 기본의 반대 방식으로 보내요. 끼워 넣기는 현재 답에 반영되지 않을 수 있어요.").font(.caption).foregroundStyle(.secondary)
            }
            SettingsCard("답변 표시") {
                Picker("도구·스킬 표시", selection: Binding(get: { store.toolDisplay }, set: { store.toolDisplay = $0 })) {
                    ForEach(ToolDisplayMode.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor(.toolDisplay)
                Toggle("메시지 아래 '다시 시도' 버튼 보이기", isOn: Binding(get: { store.showMessageButtons }, set: { store.showMessageButtons = $0 }))
                    .settingsAnchor(.retry)
            }
            SettingsCard("직원 답 서식") {
                Toggle(ChatSettingsModel.formatGuideTitle, isOn: Binding(get: { model.formatGuide }, set: { on in Task { await model.setFormatGuide(on) } }))
                    .accessibilityIdentifier(ChatSettingsModel.formatGuideIdentifier)
                    .settingsAnchor(.formatGuide)
                Text(ChatSettingsModel.formatGuideNote).font(.caption).foregroundStyle(.secondary)
                if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
            }
        }
        .task { await model.load() }
    }
}

/// 채팅 탭 '본문 글자 크기' 글·식별자(AX 스모크가 찾는다).
enum BodyTextSizeText {
    static let title = "본문 글자 크기"
    static let note = "채팅 말풍선의 본문·제목·코드·표가 같은 비율로 바로 바뀌어요."
    static let identifier = "settings.general.bodySize"
}

// 설정 > 업무 관리 > 관제실의 '먼저 말 걸기' 카드(`GET`·`PUT /head/proactive`, 계약 V7.8).
// 화면 값은 서버가 돌려준 값(또는 다시 읽은 값)으로만 정한다. 바꾸면 그 값 하나만 지금 판과 함께 보낸다.
// 시각은 서버의 한국 시간 벽시계 값(`HH:MM`)이라 기기 시간대와 무관하게 시·분만 고른다.
import HejoCore
import SwiftUI

struct ProactiveSettingsView: View {
    @ObservedObject var model: ControlRoomSettingsModel

    private typealias Copy = ControlRoomSettingsText

    var body: some View {
        SettingsCard("먼저 말 걸기") {
            Text(Copy.proactiveExplain).font(.callout)
                .settingsAnchor(.headProactive)
            if model.head?.isAssigned == false {
                Text(Copy.proactiveHeadUnassigned).font(.caption).foregroundStyle(.secondary)
            }
            if let proactive = model.proactive {
                settings(proactive)
            } else {
                Text(model.proactiveMessage ?? "불러오는 중이에요.").foregroundStyle(.secondary)
            }
            if model.proactive != nil, let message = model.proactiveMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("새로고침") { Task { await model.loadProactive() } }
                    .accessibilityIdentifier("settings.controlRoom.proactive.reload")
                if model.proactiveBusy { ProgressView().controlSize(.small) }
            }
        }
        .accessibilityIdentifier("settings.controlRoom.proactive")
        .disabled(model.proactiveBusy)
        .task { await model.loadProactive() }
    }

    @ViewBuilder
    private func settings(_ proactive: HeadProactive) -> some View {
        HStack {
            Text(Copy.proactiveToggle)
            Spacer()
            Toggle(Copy.proactiveToggle, isOn: Binding(
                get: { proactive.enabled },
                set: { on in Task { await model.setProactiveEnabled(on) } }))
                .labelsHidden()
                .accessibilityIdentifier("settings.controlRoom.proactive.enabled")
        }
        if let hold = Copy.proactiveHold(proactive.hold) {
            Text(hold).font(.caption).foregroundStyle(.orange)
        }

        Divider()
        HStack {
            Text(Copy.proactiveDailyLimit)
            Spacer()
            Text(Copy.proactiveSentToday(proactive.sentToday)).font(.caption).foregroundStyle(.secondary)
            Text(Copy.proactiveDailyLimitValue(proactive.dailyLimit)).monospacedDigit()
            Stepper(
                Copy.proactiveDailyLimit,
                value: Binding(
                    get: { proactive.dailyLimit },
                    set: { value in Task { await model.setProactiveDailyLimit(value) } }),
                in: ControlRoomSettingsModel.proactiveDailyLimitRange)
                .labelsHidden()
                .accessibilityIdentifier("settings.controlRoom.proactive.dailyLimit")
        }
        if proactive.dailyLimit == 0 {
            Text(Copy.proactiveRequestedOnly).font(.caption).foregroundStyle(.secondary)
        }
        Text(Copy.proactiveRequestedNote).font(.caption).foregroundStyle(.secondary)

        Divider()
        HStack {
            Text(Copy.proactiveQuiet)
            Spacer()
            clockPicker(Copy.proactiveQuietStart, value: proactive.quietStart, id: "quietStart") { time in
                await model.setProactiveQuietStart(time)
            }
            Text("~").foregroundStyle(.secondary)
            clockPicker(Copy.proactiveQuietEnd, value: proactive.quietEnd, id: "quietEnd") { time in
                await model.setProactiveQuietEnd(time)
            }
        }
        if proactive.quietStart == proactive.quietEnd {
            Text(Copy.proactiveQuietNone).font(.caption).foregroundStyle(.secondary)
        }
        Text(Copy.proactiveQuietNote).font(.caption).foregroundStyle(.secondary)
        Text(Copy.proactiveTimeZone).font(.caption).foregroundStyle(.secondary)
    }

    /// 시·분 고르기 둘. 서버 값을 읽지 못하면(계약상 없는 경우) 글자 그대로 보이고 고르지 않는다.
    @ViewBuilder
    private func clockPicker(
        _ label: String, value: String, id: String, save: @escaping @MainActor (ProactiveClockTime) async -> Void
    ) -> some View {
        if let time = ProactiveClockTime(text: value) {
            HStack(spacing: 4) {
                Text(label).foregroundStyle(.secondary)
                Picker("\(label) 시", selection: Binding(
                    get: { time.hour },
                    set: { hour in
                        guard let next = ProactiveClockTime(hour: hour, minute: time.minute) else { return }
                        Task { await save(next) }
                    })) {
                    ForEach(ProactiveClockTime.hours, id: \.self) { Text(String(format: "%02d시", $0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("settings.controlRoom.proactive.\(id).hour")
                Picker("\(label) 분", selection: Binding(
                    get: { time.minute },
                    set: { minute in
                        guard let next = ProactiveClockTime(hour: time.hour, minute: minute) else { return }
                        Task { await save(next) }
                    })) {
                    ForEach(ProactiveClockTime.minuteChoices(including: time.minute), id: \.self) {
                        Text(String(format: "%02d분", $0)).tag($0)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("settings.controlRoom.proactive.\(id).minute")
            }
        } else {
            Text("\(label) \(value)").foregroundStyle(.secondary)
        }
    }
}

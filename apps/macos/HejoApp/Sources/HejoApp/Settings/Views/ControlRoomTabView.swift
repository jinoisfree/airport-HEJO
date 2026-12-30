// 설정 > 업무 관리 > 관제실(헤드 지정·음성대화·정리 담당·정리 상태·직원별 헤드 관리·먼저 말 걸기·관제 기록부). 작업 head-control-room.
// 관제실 칸의 화면 설정(보이기·누르면 갈 곳)은 펫 탭, 고용 템플릿과 직원 한 명의 '관제탑 관리'는 직원 탭에 있다.
import HejoCore
import SwiftUI

struct ControlRoomTabView: View {
    let context: SettingsContext

    var body: some View {
        ControlRoomSettingsPage(model: context.controlRoom, voice: context.voice, navigation: context.navigation)
    }
}

private struct ControlRoomSettingsPage: View {
    @ObservedObject var model: ControlRoomSettingsModel
    let voice: VoiceSettingsModel
    let navigation: SettingsNavigation

    var body: some View {
        SettingsPage {
            headCard
            macPreviewCard
            VoiceSettingsView(model: voice)
            memoryProfileCard
            statusCard
            scopeCard
            ProactiveSettingsView(model: model)
            ratingFeedbackCard
            memoryCard
            ClaudeMemorySettingsView(model: model)
        }
        .disabled(model.busy)
        .task { await model.load() }
    }

    private var macPreviewCard: some View {
        SettingsCard("서버 맥 미니 모니터") {
            if let enabled = model.macPreviewEnabled {
                Toggle("헤드가 서버 맥을 조작할 때 채팅에 표시", isOn: Binding(
                    get: { enabled },
                    set: { value in Task { await model.updateMacPreview(value) } }))
                    .disabled(model.macPreviewBusy)
                    .accessibilityIdentifier("settings.controlRoom.macPreview")
            } else if model.macPreviewBusy {
                Text("불러오는 중이에요.").foregroundStyle(.secondary)
            }
            Text("모든 기기에 적용돼요. 서버 맥의 주 화면 전체가 보여서 다른 창이나 알림, 입력 중인 정보도 보일 수 있어요.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = model.macPreviewMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
                Button("다시 불러오기") { Task { await model.updateMacPreview() } }
                    .disabled(model.macPreviewBusy)
            }
        }
        .settingsAnchor(.macPreview)
        .task { await model.updateMacPreview() }
    }

    private var ratingFeedbackCard: some View {
        SettingsCard("답 평가 전달") {
            if let enabled = model.ratingFeedback {
                Toggle("답을 쓴 직원에게 평가 전달", isOn: Binding(
                    get: { enabled },
                    set: { value in Task { await model.setRatingFeedback(enabled: value) } }))
                    .disabled(model.ratingFeedbackBusy)
                    .accessibilityIdentifier("settings.controlRoom.ratingFeedback")
            } else if model.ratingFeedbackBusy {
                Text("불러오는 중이에요.").foregroundStyle(.secondary)
            }
            Text("같은 주제에서 해당 직원이 다음 답을 준비할 때 평가를 한 번만 알려 줘요. 끄면 대기 중이거나 꺼진 동안 받은 평가는 다시 켜도 전달하지 않아요.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = model.ratingFeedbackMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
                Button("다시 불러오기") { Task { await model.loadRatingFeedback() } }
                    .disabled(model.ratingFeedbackBusy)
            }
        }
        .settingsAnchor(.ratingFeedback)
        .task { await model.loadRatingFeedback() }
    }

    // MARK: 헤드

    private var headCard: some View {
        SettingsCard("헤드(관제탑) · 서버에 한 명") {
            if let head = model.head {
                HStack {
                    Picker("헤드", selection: Binding(
                        get: { head.profile },
                        set: { value in Task { await model.assignHead(value) } })) {
                        ForEach(model.headCandidates) { candidate in
                            if candidate.profile.isEmpty {
                                Text(candidate.title).tag(candidate.profile).selectionDisabled()
                            } else {
                                Text(candidate.title).tag(candidate.profile)
                            }
                        }
                    }
                    .accessibilityIdentifier("settings.controlRoom.head")
                    Spacer()
                    Button("해제") { Task { await model.releaseHead() } }
                        .disabled(!head.isAssigned)
                        .accessibilityIdentifier("settings.controlRoom.releaseHead")
                }
                .settingsAnchor(.head)
                if head.isAssigned {
                    Text(ControlRoomSettingsText.tool(head.tool)).font(.caption)
                        .foregroundStyle(head.tool == "ready" ? Color.secondary : Color.orange)
                } else {
                    Text("헤드를 지정하면 관제실에서 헤드와 대화하고, 헤드가 HEJO 대화를 기억해요.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(model.headMessage ?? "불러오는 중이에요.").foregroundStyle(.secondary)
                    .settingsAnchor(.head)
                Button("다시 불러오기") { Task { await model.load() } }
            }
            Text(ControlRoomSettingsText.releaseNote).font(.caption).foregroundStyle(.secondary)
            if model.head != nil, let message = model.headMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    // MARK: 정리 담당

    private var memoryProfileCard: some View {
        SettingsCard("기억 정리 담당") {
            Picker("정리 담당", selection: Binding(
                get: { model.head?.memoryProfile ?? "" },
                set: { value in Task { await model.setMemoryProfile(value) } })) {
                ForEach(model.memoryProfileCandidates) { Text($0.title).tag($0.profile) }
            }
            .disabled(model.head == nil)
            .accessibilityIdentifier("settings.controlRoom.memoryProfile")
            .settingsAnchor(.headMemoryProfile)
            Text(ControlRoomSettingsText.memoryProfileHint).font(.caption).foregroundStyle(.secondary)
            Text(ControlRoomSettingsText.hiddenRolesNote).font(.caption).foregroundStyle(.secondary)
            if let message = model.memoryProfileMessage { Text(message).font(.caption).foregroundStyle(.orange) }
        }
    }

    // MARK: 정리 상태

    private var statusCard: some View {
        SettingsCard("정리 상태") {
            if let memory = model.head?.memory {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    ForEach(ControlRoomSettingsText.statusRows(memory)) { row in
                        GridRow {
                            Text(row.label).foregroundStyle(.secondary)
                            Text(row.value)
                                .foregroundStyle(row.label == "일시 정지" && memory.paused ? Color.orange : Color.primary)
                        }
                    }
                }
                .accessibilityIdentifier("settings.controlRoom.status")
            } else {
                Text("헤드 상태를 읽으면 기억 수와 정리 상태가 보여요.").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 직원별 헤드 관리

    private var scopeCard: some View {
        SettingsCard("직원별 헤드 관리") {
            Text(ControlRoomSettingsText.scopeExplain).font(.callout)
                .settingsAnchor(.headScope)
            if model.scope.isEmpty {
                Text(model.scopeMessage ?? "관리할 직원이 없어요.").foregroundStyle(.secondary)
            }
            ForEach(model.scope) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.displayName)
                        if row.head {
                            Text("헤드 자신 · 끌 수 없음").font(.caption).foregroundStyle(.secondary)
                        } else if !row.managed {
                            Text(ControlRoomSettingsText.independent).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle(row.displayName, isOn: Binding(
                        get: { row.managed },
                        set: { on in Task { await model.setManaged(row.profile, managed: on) } }))
                        .labelsHidden()
                        .disabled(row.head)
                        .accessibilityIdentifier("settings.controlRoom.scope.\(row.profile)")
                }
            }
            if !model.scope.isEmpty, let message = model.scopeMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            Text(ControlRoomSettingsText.scopeChatHint).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: 기억 관리

    private var memoryCard: some View {
        SettingsCard("기억 관리") {
            HStack {
                Button("관제 기록부 열기") { navigation.openHeadMemory() }
                    .accessibilityIdentifier("settings.controlRoom.openMemory")
                Button("기억 다시 만들기") { Task { await model.rebuildMemory() } }
                    .disabled(model.head?.isAssigned != true)
                    .accessibilityIdentifier("settings.controlRoom.rebuild")
            }
            Text("관제 기록부에서 기억을 찾아보고 고치거나 지울 수 있어요. 다시 만들기는 사용자가 고친 기억을 남겨요.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = model.memoryMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
            Button {
                navigation.select(.agents, target: .hireTemplate)
            } label: {
                Label(ControlRoomSettingsText.hireTemplateLink, systemImage: "arrow.right.circle")
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("settings.controlRoom.hireTemplateLink")
        }
    }
}

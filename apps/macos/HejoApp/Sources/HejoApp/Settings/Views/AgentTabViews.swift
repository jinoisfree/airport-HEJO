// HEJO v1 7단계 신규(갈래 S). 직원·안전·프로젝트·펫 탭 화면.
import SwiftUI

private struct AgentPicker: View {
    @ObservedObject var model: AgentSettingsModel
    var body: some View {
        Picker("직원", selection: Binding(get: { model.profile ?? "" }, set: { value in Task { await model.select(value) } })) {
            ForEach(model.agents) { Text($0.displayName).tag($0.profile) }
        }
    }
}

struct AgentsTabView: View {
    @ObservedObject var model: AgentSettingsModel
    @SettingsLocal private var provider = ""
    @SettingsLocal private var modelID = ""

    var body: some View {
        Form {
            Section { AgentPicker(model: model) }
            if let config = model.config {
                Section("기본 모델") {
                    Text("지금: " + (config.model.map { "\($0.provider) / \($0.id)" } ?? "프로필 기본"))
                    if let options = model.modelOptions, !options.models.isEmpty {
                        Picker("모델 고르기", selection: Binding(
                            get: { config.model ?? options.models[0].ref },
                            set: { ref in Task { await model.setModel(ref) } })) {
                            ForEach(options.models) { Text($0.label).tag($0.ref) }
                        }
                    } else {
                        HStack {
                            TextField("제공자", text: $provider)
                            TextField("모델 id", text: $modelID)
                            Button("적용") { Task { await model.setModel(AgentModelRef(provider: provider, id: modelID)) } }
                                .disabled(provider.isEmpty || modelID.isEmpty)
                        }
                    }
                    Text(AgentSettingsText.modelNotClearableNotice).font(.caption).foregroundStyle(.secondary)
                    Text("새 세션부터 적용돼요.").font(.caption).foregroundStyle(.secondary)
                }
                Section("기본 추론") {
                    Picker("추론 단계", selection: Binding(
                        get: { config.reasoning ?? "" },
                        set: { value in Task { await model.setReasoning(value) } })) {
                        if config.reasoning == nil || !ReasoningChoices.all.contains(config.reasoning ?? "") {
                            Text(config.reasoning ?? "프로필 기본").tag(config.reasoning ?? "")
                        }
                        ForEach(ReasoningChoices.all, id: \.self) { Text($0).tag($0) }
                    }
                }
                if config.reasoning != nil && config.reasoningClearable {
                    Button("추론을 프로필 기본으로 되돌리기") { Task { await model.clearReasoning() } }
                }
                Section("툴셋") {
                    ForEach(config.toolsets) { toolset in
                        Toggle(isOn: Binding(get: { toolset.enabled }, set: { on in Task { await model.setToolset(toolset.name, enabled: on) } })) {
                            HStack {
                                Text(toolset.name)
                                if !toolset.configured { Text("연결 필요").font(.caption).foregroundStyle(.orange) }
                            }
                        }
                    }
                }
                Section("스킬") {
                    ForEach(config.skills) { skill in
                        Toggle(skill.name, isOn: Binding(get: { skill.enabled }, set: { on in Task { await model.setSkill(skill.name, enabled: on) } }))
                    }
                }
            }
            Text(AgentSettingsText.otherPathsNotice).font(.caption).foregroundStyle(.secondary)
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .formStyle(.grouped)
        .task { await model.loadAgents() }
    }
}

struct SafetyTabView: View {
    @ObservedObject var model: AgentSettingsModel
    @SettingsLocal private var timeoutText = ""

    var body: some View {
        Form {
            Section { AgentPicker(model: model) }
            if let config = model.config {
                Section("승인 모드") {
                    Picker("모드", selection: Binding(get: { config.approvals.mode }, set: { mode in Task { await model.setApprovalMode(mode) } })) {
                        ForEach(SettingsApprovalMode.allCases) { Text($0.title).tag($0) }
                    }
                    if config.approvals.mode == .off {
                        Text("지금은 위험한 명령도 묻지 않고 실행해요.").font(.caption).foregroundStyle(.red)
                    }
                }
                Section("승인 시간 제한") {
                    HStack {
                        TextField("초", text: $timeoutText).frame(width: 90)
                        Text("초 (\(ApprovalTimeoutRule.hint))").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("저장") { Task { await model.setApprovalTimeout(timeoutText) } }
                    }
                    Text("지금: \(config.approvals.timeout)초").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(AgentSettingsText.otherPathsNotice).font(.caption).foregroundStyle(.secondary)
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .formStyle(.grouped)
        .task { await model.loadAgents(); timeoutText = model.config.map { String($0.approvals.timeout) } ?? "" }
    }
}

struct ProjectsTabView: View {
    @ObservedObject var model: ProjectSettingsModel
    @SettingsLocal private var rootText = ""

    var body: some View {
        Form {
            Section("새 프로젝트 기본 폴더") {
                HStack {
                    TextField("~/HEJO", text: $rootText)
                    Button("저장") { Task { await model.saveWorkspaceRoot(rootText) } }
                }
                Text("홈 폴더 아래만 쓸 수 있어요. 지금: \(model.workspaceRoot)").font(.caption).foregroundStyle(.secondary)
            }
            Section("보관한 주제") {
                if model.archived.isEmpty { Text("보관한 주제가 없어요.").foregroundStyle(.secondary) }
                ForEach(model.archived) { topic in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(topic.title)
                            Text("\(topic.projectName) · \(topic.flightCode)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("복원") { Task { await model.restore(topic) } }
                    }
                }
            }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .formStyle(.grouped)
        .task { await model.load(); rootText = model.workspaceRoot }
    }
}

struct PetTabView: View {
    @ObservedObject var model: PetSettingsModel
    @SettingsLocal private var nameText = ""

    var body: some View {
        Form {
            Section("이름·크기") {
                TextField("펫 이름", text: $nameText).onSubmit { model.commitName(nameText) }
                Text(model.nameHint).font(.caption).foregroundStyle(model.nameIsInvalid ? Color.red : Color.secondary)
                HStack {
                    Slider(value: Binding(get: { model.scalePercent }, set: { model.setScale($0) }), in: PetSettings.scaleRange)
                    Text("\(Int(model.scalePercent.rounded()))%").frame(width: 50, alignment: .trailing)
                }
            }
            Section("말풍선·입력") {
                Toggle("말풍선 항상 보이기", isOn: Binding(get: { model.bubbleAlwaysShown }, set: { model.setBubbleAlwaysShown($0) }))
                Toggle("말풍선에서 바로 답하기", isOn: Binding(get: { model.bubbleReplyEnabled }, set: { model.setBubbleReplyEnabled($0) }))
                Toggle(ThreeTapController.title, isOn: Binding(get: { model.threeTapEnabled }, set: { model.setThreeTapEnabled($0) }))
                    .disabled(model.threeTapStatus().unavailable)
                Text(model.threeTapStatus().text).font(.caption).foregroundStyle(.secondary)
            }
            Section("미리보기") {
                HStack {
                    Button("동작 미리보기") { model.previewMotion() }
                    Button("마우스 따라보기 미리보기") { model.previewPointer() }
                    Button("펫 위치 초기화") { model.resetPosition() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { nameText = model.name }
    }
}

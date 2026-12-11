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

/// S26 '＋ 새 직원 고용' 시트: 템플릿 고르기 → 이름 → 고용. 고용만 하고 어느 프로젝트에도 넣지 않는다.
private struct HireSheet: View {
    @ObservedObject var hire: AgentHireModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(HireText.title).font(.title3.bold())
            if let result = hire.result { hired(result) } else { form }
        }
        .padding(20)
        .frame(width: 520)
    }

    @ViewBuilder private var form: some View {
        if !hire.loaded {
            ProgressView().controlSize(.small)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(hire.templates) { template in
                    let selected = hire.selectedTemplate == template.id
                    Button { hire.selectedTemplate = template.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(template.label).font(.headline)
                            Text(template.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
                    }
                    .buttonStyle(.hejo)
                    .accessibilityLabel(template.label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings.hire.template.\(template.id)")
                }
            }
            if let line = hire.toolsetsLine { Text(line).font(.caption).foregroundStyle(.secondary) }
            TextField(HireText.nameField, text: $hire.name).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings.hire.name")
            TextField(HireText.displayNameField, text: $hire.displayName).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings.hire.displayName")
            Text(HireText.enterProjectNotice).font(.caption).foregroundStyle(.secondary)
            if let failure = hire.failure { Text(failure).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("취소") { hire.dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings.hire.cancel")
                Button("고용") { Task { await hire.submit() } }.keyboardShortcut(.defaultAction)
                    .disabled(!hire.canSubmit)
                    .accessibilityIdentifier("settings.hire.submit")
            }
        }
    }

    private func hired(_ result: SettingsHireResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(HireText.hired(result.displayName)).font(.headline)
            if !result.needsConnection.isEmpty {
                Text(HireText.needsConnection(result.needsConnection)).font(.callout).foregroundStyle(.secondary)
            }
            Text(HireText.enterProjectNotice).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("닫기") { hire.dismiss() }.keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings.hire.close")
            }
        }
    }
}

struct AgentsTabView: View {
    @ObservedObject var model: AgentSettingsModel
    @ObservedObject var hire: AgentHireModel
    @SettingsLocal private var provider = ""
    @SettingsLocal private var modelID = ""

    var body: some View {
        Form {
            Section {
                Button(HireText.button) { Task { await hire.begin() } }
                    .accessibilityIdentifier("settings.agents.hire")
                if let notice = hire.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            }
            Section { AgentPicker(model: model) }
            if let config = model.config {
                Section("기본 모델") {
                    Text("지금: " + (config.model.map { "\($0.provider) / \($0.id)" } ?? "프로필 기본"))
                    let choice = AgentModelChoice(options: model.modelOptions, current: config.model)
                    switch choice.mode {
                    case .picker:
                        Picker("모델 고르기", selection: Binding(
                            get: { choice.selection },
                            set: { tag in
                                guard let tag, let ref = choice.reference(for: tag) else { return }
                                Task { await model.setModel(ref) }
                            })) {
                            if let line = choice.outsideLine, let tag = choice.outsideTag {
                                Text(line).tag(Optional(tag)).selectionDisabled()
                            }
                            ForEach(choice.groups) { group in
                                Section(group.title) {
                                    ForEach(group.entries) { entry in
                                        Text(entry.displayName).tag(Optional(AgentModelChoice.Tag.model(entry.agentRef)))
                                    }
                                }
                            }
                        }
                    case .notice(let text):
                        Text(text).foregroundStyle(.secondary)
                    case .directEntry:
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
                Section(AgentSettingsText.formatGuideTitle) {
                    Toggle(AgentSettingsText.formatGuideTitle, isOn: Binding(
                        get: { config.formatGuide }, set: { on in Task { await model.setFormatGuide(on) } }))
                        .accessibilityIdentifier(AgentSettingsText.formatGuideIdentifier)
                    if config.formatGuideSet {
                        Button(AgentSettingsText.formatGuideFollowCommon) { Task { await model.followCommonFormatGuide() } }
                            .accessibilityIdentifier(AgentSettingsText.formatGuideFollowCommonIdentifier)
                    } else {
                        Text(AgentSettingsText.formatGuideFollowing).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(AgentSettingsText.formatGuideNote).font(.caption).foregroundStyle(.secondary)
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
        .sheet(isPresented: $hire.isPresented) { HireSheet(hire: hire) }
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

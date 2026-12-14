import SwiftUI

/// 직원별 요청이 끝나기 전에 다른 직원의 설정을 읽거나 변경하지 않는다.
@MainActor
final class EmployeeSettingsActivity: ObservableObject {
    @Published private(set) var busy = false

    @discardableResult
    func run(_ action: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard !busy else { return nil }
        busy = true
        return Task {
            defer { busy = false }
            await action()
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

/// 직원 설정과 금융 창이 고용 모델을 공유하므로 요청한 창에서만 시트를 연다.
struct HireSheetPresenter: View {
    @ObservedObject var hire: AgentHireModel
    @Binding var requested: Bool
    var onHired: () -> Void = {}

    var body: some View {
        Group {
            if requested {
                Color.clear.sheet(isPresented: $hire.isPresented) { HireSheet(hire: hire) }
            }
        }
        .onChange(of: hire.isPresented) { _, open in
            guard requested, !open else { return }
            requested = false
            if hire.result != nil { onHired() }
        }
    }
}

struct AgentsTabView: View {
    @ObservedObject var model: AgentSettingsModel
    @ObservedObject var hire: AgentHireModel
    @ObservedObject var activity: EmployeeSettingsActivity
    @SettingsLocal private var provider = ""
    @SettingsLocal private var modelID = ""
    @SettingsLocal private var timeoutText = ""
    @SettingsLocal private var requestedHire = false

    init(model: AgentSettingsModel, hire: AgentHireModel, activity: EmployeeSettingsActivity = EmployeeSettingsActivity()) {
        self.model = model
        self.hire = hire
        self.activity = activity
    }

    var body: some View {
        SettingsPage {
            SettingsCard("직원") {
                HStack {
                    if model.agents.isEmpty {
                        Text(activity.busy ? "직원을 불러오는 중이에요." : "선택할 수 있는 직원이 없어요.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("직원", selection: Binding(
                            get: { model.profile ?? "" },
                            set: { value in activity.run { await model.select(value) } })) {
                            ForEach(model.agents) { Text($0.displayName).tag($0.profile) }
                        }
                    }
                    Spacer()
                    Button(HireText.button) {
                        activity.run {
                            guard !hire.isPresented else { return }
                            requestedHire = true
                            await hire.begin()
                        }
                    }
                        .disabled(hire.isPresented)
                        .accessibilityIdentifier("settings.agents.hire")
                }
                .settingsAnchor(.employee)
                if let notice = hire.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                Text(AgentSettingsText.otherPathsNotice).font(.caption).foregroundStyle(.secondary)
            }
            if !model.agents.isEmpty, let config = model.config {
                approval(config)
                defaults(config)
                capabilities(config)
            }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .disabled(activity.busy || model.busy || hire.busy)
        .onAppear {
            activity.run {
                await model.loadAgents()
                if model.config == nil, let profile = model.profile, model.message == nil {
                    await model.select(profile)
                }
            }
        }
        .onChange(of: model.profile, initial: true) {
            provider = ""
            modelID = ""
            timeoutText = model.config.map { String($0.approvals.timeout) } ?? ""
        }
        .onChange(of: model.config?.approvals.timeout) { _, seconds in
            timeoutText = seconds.map { String($0) } ?? ""
        }
        .background { HireSheetPresenter(hire: hire, requested: $requestedHire) }
    }

    private func approval(_ config: SettingsAgentConfig) -> some View {
        SettingsCard("작업 승인") {
            Picker("승인 모드", selection: Binding(
                get: { config.approvals.mode },
                set: { mode in activity.run { await model.setApprovalMode(mode) } })) {
                ForEach(SettingsApprovalMode.allCases) { Text($0.title).tag($0) }
            }
            .settingsAnchor(.approval)
            if config.approvals.mode == .off {
                Text("지금은 위험한 명령도 묻지 않고 실행해요.").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Text("승인 시간 제한")
                TextField("초", text: $timeoutText).frame(width: 90)
                Text("초 (\(ApprovalTimeoutRule.hint))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("저장") { activity.run { _ = await model.setApprovalTimeout(timeoutText) } }
            }
            .settingsAnchor(.timeout)
            Text("지금: \(config.approvals.timeout)초").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func defaults(_ config: SettingsAgentConfig) -> some View {
        SettingsCard("기본 모델") {
            Text("지금: " + (config.model.map { "\($0.provider) / \($0.id)" } ?? "프로필 기본"))
            let choice = AgentModelChoice(options: model.modelOptions, current: config.model)
            VStack(alignment: .leading) {
                switch choice.mode {
                case .picker:
                    Picker("모델 고르기", selection: Binding(
                        get: { choice.selection },
                        set: { tag in
                            guard let tag, let ref = choice.reference(for: tag) else { return }
                            activity.run { await model.setModel(ref) }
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
                        Button("적용") { activity.run { await model.setModel(AgentModelRef(provider: provider, id: modelID)) } }
                            .disabled(provider.isEmpty || modelID.isEmpty)
                    }
                }
            }
            .settingsAnchor(.model)
            Text(AgentSettingsText.modelNotClearableNotice).font(.caption).foregroundStyle(.secondary)
            Text("새 세션부터 적용돼요.").font(.caption).foregroundStyle(.secondary)
        }
        SettingsCard("기본 추론") {
            Picker("추론 단계", selection: Binding(
                get: { config.reasoning ?? "" },
                set: { value in activity.run { await model.setReasoning(value) } })) {
                if config.reasoning == nil || !ReasoningChoices.all.contains(config.reasoning ?? "") {
                    Text(config.reasoning ?? "프로필 기본").tag(config.reasoning ?? "")
                }
                ForEach(ReasoningChoices.all, id: \.self) { Text($0).tag($0) }
            }
            .settingsAnchor(.reasoning)
            if config.reasoning != nil && config.reasoningClearable {
                Button("추론을 프로필 기본으로 되돌리기") { activity.run { await model.clearReasoning() } }
            }
        }
        SettingsCard(AgentSettingsText.formatGuideTitle) {
            Toggle(AgentSettingsText.formatGuideTitle, isOn: Binding(
                get: { config.formatGuide }, set: { on in activity.run { await model.setFormatGuide(on) } }))
                .accessibilityIdentifier(AgentSettingsText.formatGuideIdentifier)
                .settingsAnchor(.agentFormat)
            if config.formatGuideSet {
                Button(AgentSettingsText.formatGuideFollowCommon) { activity.run { await model.followCommonFormatGuide() } }
                    .accessibilityIdentifier(AgentSettingsText.formatGuideFollowCommonIdentifier)
            } else {
                Text(AgentSettingsText.formatGuideFollowing).font(.caption).foregroundStyle(.secondary)
            }
            Text(AgentSettingsText.formatGuideNote).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func capabilities(_ config: SettingsAgentConfig) -> some View {
        SettingsCard("툴셋") {
            SettingsListRows(items: config.toolsets, anchor: .tools, empty: "사용할 수 있는 툴셋이 없어요.") { toolset in
                Toggle(isOn: Binding(get: { toolset.enabled }, set: { on in activity.run { await model.setToolset(toolset.name, enabled: on) } })) {
                    HStack {
                        Text(toolset.name)
                        if !toolset.configured { Text("연결 필요").font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
        }
        SettingsCard("스킬") {
            SettingsListRows(items: config.skills, anchor: .skills, empty: "사용할 수 있는 스킬이 없어요.") { skill in
                Toggle(skill.name, isOn: Binding(get: { skill.enabled }, set: { on in activity.run { await model.setSkill(skill.name, enabled: on) } }))
            }
        }
    }
}

/// 목록이 화면보다 길어도 검색하면 첫 조작 행 또는 빈 상태 안내가 보인다.
private struct SettingsListRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let anchor: SettingsAnchor
    let empty: String
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        VStack(alignment: .leading) {
            if let first = items.first {
                row(first)
            } else {
                Text(empty).foregroundStyle(.secondary)
            }
        }
        .settingsAnchor(anchor)
        ForEach(items.dropFirst(), content: row)
    }
}

struct ProjectsTabView: View {
    @ObservedObject var model: ProjectSettingsModel
    @SettingsLocal private var rootText = ""

    var body: some View {
        SettingsPage {
            SettingsCard("새 프로젝트 기본 폴더") {
                HStack {
                    TextField("~/HEJO", text: $rootText)
                    Button("저장") { Task { await model.saveWorkspaceRoot(rootText) } }
                }
                .settingsAnchor(.folder)
                Text("홈 폴더 아래만 쓸 수 있어요. 지금: \(model.workspaceRoot)").font(.caption).foregroundStyle(.secondary)
            }
            SettingsCard("보관한 주제") {
                SettingsListRows(items: model.archived, anchor: .archive, empty: "보관한 주제가 없어요.") { topic in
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
        .task { await model.load(); rootText = model.workspaceRoot }
    }
}

struct PetTabView: View {
    @ObservedObject var model: PetSettingsModel
    @SettingsLocal private var nameText = ""

    var body: some View {
        SettingsPage {
            SettingsCard("이름·크기") {
                TextField("펫 이름", text: $nameText).onSubmit { model.commitName(nameText) }
                    .settingsAnchor(.petName)
                Text(model.nameHint).font(.caption).foregroundStyle(model.nameIsInvalid ? Color.red : Color.secondary)
                HStack {
                    Slider(value: Binding(get: { model.scalePercent }, set: { model.setScale($0) }), in: PetSettings.scaleRange)
                        .accessibilityLabel("펫 크기")
                    Text("\(Int(model.scalePercent.rounded()))%").frame(width: 50, alignment: .trailing)
                }
                .settingsAnchor(.petSize)
            }
            SettingsCard("말풍선·입력") {
                Toggle("말풍선 항상 보이기", isOn: Binding(get: { model.bubbleAlwaysShown }, set: { model.setBubbleAlwaysShown($0) }))
                    .settingsAnchor(.bubble)
                Toggle("말풍선에서 바로 답하기", isOn: Binding(get: { model.bubbleReplyEnabled }, set: { model.setBubbleReplyEnabled($0) }))
                    .settingsAnchor(.reply)
                Toggle(ThreeTapController.title, isOn: Binding(get: { model.threeTapEnabled }, set: { model.setThreeTapEnabled($0) }))
                    .disabled(model.threeTapStatus().unavailable)
                    .settingsAnchor(.threeTap)
                Text(model.threeTapStatus().text).font(.caption).foregroundStyle(.secondary)
            }
            SettingsCard("미리보기") {
                HStack {
                    Button("동작 미리보기") { model.previewMotion() }
                    Button("마우스 따라보기 미리보기") { model.previewPointer() }
                }
                .settingsAnchor(.preview)
                Button("펫 위치 초기화") { model.resetPosition() }
                    .settingsAnchor(.resetPet)
            }
        }
        .onAppear { nameText = model.name }
    }
}

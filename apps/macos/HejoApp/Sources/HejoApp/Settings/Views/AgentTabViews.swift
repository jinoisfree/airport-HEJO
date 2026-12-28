import SwiftUI

struct AgentReasoningOption {
    let tag: String
    var title: String { tag.isEmpty ? ReasoningName.hermesDefault : ReasoningName.display(tag) }

    static func options(current: String?) -> [Self] {
        var values = ReasoningChoices.all
        let selected = current ?? ""
        if !values.contains(selected) { values.insert(selected, at: 0) }
        return values.map { Self(tag: $0) }
    }
}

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
            if result.fallbackReason == "internal_profile_unavailable" {
                Text("고용 전용 프로필을 사용할 수 없어 기본 프로필을 복제했어요.")
                    .font(.callout).foregroundStyle(.orange)
            }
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

// 포커스가 있는 선택기에서만 방향키를 처리한다. 텍스트 편집과 다른 설정의 키는 가로채지 않는다.
private final class StudioSegments: NSSegmentedControl {
    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              event.keyCode == 123 || event.keyCode == 124 else {
            super.keyDown(with: event)
            return
        }
        let next = selectedSegment + (event.keyCode == 124 ? 1 : -1)
        guard (0..<segmentCount).contains(next), isEnabled(forSegment: next) else { return }
        selectedSegment = next
        sendAction(action, to: target)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }
}

private struct StudioTabs<Item: Equatable>: NSViewRepresentable {
    let name: String
    let identifier: String
    let items: [Item]
    let title: (Item) -> String
    @Binding var selection: Item
    @Environment(\.isEnabled) private var enabled

    @MainActor final class Coordinator: NSObject {
        var select: ((Int) -> Void)?
        @objc func changed(_ sender: NSSegmentedControl) { select?(sender.selectedSegment) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> StudioSegments {
        let control = StudioSegments(labels: items.map(title), trackingMode: .selectOne,
                                     target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.setAccessibilityLabel(name)
        control.setAccessibilityIdentifier(identifier)
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: StudioSegments, context: Context) {
        control.isEnabled = enabled
        control.selectedSegment = items.firstIndex(of: selection) ?? -1
        context.coordinator.select = { index in
            if items.indices.contains(index) { selection = items[index] }
        }
    }
}

private enum AgentSection: String, CaseIterable {
    case basic = "기본 설정"
    case library = "공유 라이브러리"
    case accounts = "계정 연결"
    case development = "AI 개발실"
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
    @EnvironmentObject private var navigation: SettingsNavigation
    @SettingsLocal private var section = AgentSection.basic
    @SettingsLocal private var showingDevelopment = false
    @ObservedObject var model: AgentSettingsModel
    @ObservedObject var hire: AgentHireModel
    @ObservedObject var activity: EmployeeSettingsActivity
    @SettingsLocal private var provider = ""
    @SettingsLocal private var modelID = ""
    @SettingsLocal private var timeoutText = ""
    @SettingsLocal private var questionTimeoutText = ""
    @SettingsLocal private var requestedHire = false
    @SettingsLocal private var pendingHire: String?
    /// 관제실 설정(고용 템플릿·직원의 '관제탑 관리'). 없으면 두 카드를 그리지 않는다.
    let controlRoom: ControlRoomSettingsModel?

    init(model: AgentSettingsModel, hire: AgentHireModel, activity: EmployeeSettingsActivity = EmployeeSettingsActivity(),
         controlRoom: ControlRoomSettingsModel? = nil) {
        self.model = model
        self.hire = hire
        self.activity = activity
        self.controlRoom = controlRoom
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let compact = width < 890
            VStack(spacing: 0) {
                if compact {
                    StudioTabs(name: "작업 화면", identifier: "settings.agents.pane", items: [false, true],
                               title: { $0 ? "AI 개발실" : SettingsTab.agents.menuTitle },
                               selection: Binding(get: { showingDevelopment }, set: { value in
                                   showingDevelopment = value
                                   navigation.target = nil
                               }))
                        .padding(12)
                }
                if !compact {
                    // 에이전트 관리 / AI 개발실 주제 / 채팅의 3분할. 두 경계는 각각 따로 움직인다.
                    StudioWorkspace(model: model, client: SettingsStudioSessionClient(model: model),
                                    push: SettingsPushReviewClient(model: model),
                                    runner: StudioDevelopmentHost.runner(for: model), hire: hire) { management }
                        .settingsAnchor(.studioDevelopment)
                } else {
                    // 탭 전환 중에도 두 화면의 입력 상태는 유지한다.
                    HStack(spacing: 0) {
                        management
                            .frame(width: width)
                            .studioPaneHidden(showingDevelopment)
                        StudioWorkspace(model: model, client: SettingsStudioSessionClient(model: model),
                                        push: SettingsPushReviewClient(model: model),
                                        runner: StudioDevelopmentHost.runner(for: model), hire: hire) { EmptyView() }
                            .settingsAnchor(.studioDevelopment)
                            .frame(width: width)
                            .studioPaneHidden(!showingDevelopment)
                    }
                }
            }
        }
        .onChange(of: navigation.revision, initial: true) {
            showingDevelopment = navigation.target == .studioDevelopment
            switch navigation.target {
            case .tools, .skills: section = .library
            case .studioAccounts: section = .accounts
            case .studioDevices, .studioDefaults: section = .development
            case .studioDevelopment: break
            default: section = .basic
            }
        }
        .onAppear {
            activity.run { await model.refreshOnOpen() }
        }
        .onChange(of: model.profile, initial: true) {
            provider = ""
            modelID = ""
            timeoutText = model.config.map { String($0.approvals.timeout) } ?? ""
            questionTimeoutText = QuestionTimeoutRule.fieldText(model.config?.approvals.questionTimeout)
        }
        .onChange(of: model.config?.approvals.timeout) { _, seconds in
            timeoutText = seconds.map { String($0) } ?? ""
        }
        .onChange(of: model.config?.approvals.questionTimeout) { _, seconds in
            questionTimeoutText = QuestionTimeoutRule.fieldText(seconds)
        }
        .background {
            HireSheetPresenter(hire: hire, requested: $requestedHire) {
                pendingHire = hire.result?.profile
                showHiredAgent()
            }
        }
        .onChange(of: hire.busy) { _, busy in
            if !busy { showHiredAgent() }
        }
        .onChange(of: model.studioServerGeneration) { pendingHire = nil }
    }

    private func showHiredAgent() {
        guard let pendingHire, !hire.busy else { return }
        self.pendingHire = nil
        guard HireRules.shouldShowModel(hired: pendingHire, selected: model.profile),
              hire.result?.profile == pendingHire else { return }
        showingDevelopment = false
        section = .basic
        navigation.select(.agents, target: .model)
    }

    private var management: some View {
        SettingsPage {
            SettingsCard("Hermes 프로필") {
                HStack {
                    if model.agents.isEmpty {
                        Text(activity.busy ? "불러오는 중이에요." : "선택할 수 있는 에이전트가 없어요.")
                            .foregroundStyle(.secondary)
                            .studioControl("settings.agents.empty", activity.busy ? "불러오는 중이에요." : "선택할 수 있는 에이전트가 없어요.")
                    } else {
                        Picker("에이전트 선택", selection: Binding(
                            get: { model.profile ?? "" },
                            set: { value in activity.run { await model.select(value) } })) {
                            ForEach(model.agents) { Text($0.displayName).tag($0.profile) }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("settings.agents.profile")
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
                        .studioControl("settings.agents.hire", "에이전트 추가, 새 직원 고용")
                }
                .settingsAnchor(.employee)
                if let notice = hire.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                Text(AgentSettingsText.otherPathsNotice).font(.caption).foregroundStyle(.secondary)
            }
            if let controlRoom {
                HireTemplateCard(model: controlRoom, agents: model.agents) {
                    activity.run { await model.loadAgents() }
                }
            }
            if let profile = model.profile {
                SettingsCard("직원 사진") {
                    AgentPhotoEditor(model: model)
                        .id(profile)
                        .id(model.studioServerGeneration)
                }
            }
            StudioTabs(name: "관리 항목", identifier: "settings.agents.section", items: AgentSection.allCases,
                       title: { $0.rawValue }, selection: Binding(get: { section }, set: { value in
                           section = value
                           navigation.target = nil
                       }))
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
            switch section {
            case .basic:
                if !model.agents.isEmpty, let config = model.config {
                    defaults(config)
                    approval(config)
                } else if let profile = model.profile, !activity.busy, !hire.busy {
                    Button("기본 설정 다시 불러오기") {
                        activity.run { await model.select(profile) }
                    }
                    .settingsAnchor(.model)
                } else if model.agents.isEmpty, !activity.busy, model.message != nil {
                    Button("에이전트 목록 다시 불러오기") {
                        activity.run { await model.loadAgents() }
                    }
                } else if !activity.busy, let target = navigation.target,
                          [.approval, .timeout, .model, .reasoning, .agentFormat].contains(target) {
                    Text("에이전트를 선택하면 ‘\(target.title)’ 항목을 확인할 수 있어요.")
                        .settingsAnchor(target)
                }
                if let controlRoom, let profile = model.profile, !model.agents.isEmpty {
                    HeadManagedCard(model: controlRoom, profile: profile)
                } else if controlRoom != nil, !activity.busy, navigation.target == .agentHeadManaged {
                    Text("에이전트를 선택하면 ‘\(SettingsAnchor.agentHeadManaged.title)’ 항목을 확인할 수 있어요.")
                        .settingsAnchor(.agentHeadManaged)
                }
            case .library:
                if !model.agents.isEmpty, let config = model.config {
                    capabilities(config)
                } else if !activity.busy {
                    Text("에이전트를 선택하면 도구를 관리할 수 있어요.").settingsAnchor(.tools)
                    Text("에이전트를 선택하면 스킬을 관리할 수 있어요.").settingsAnchor(.skills)
                }
                StudioLibraryView(model: model).id(model.profile)
            case .accounts:
                Text("선택한 에이전트에 허용할 서비스와 권한을 확인하세요.")
                    .font(.callout).settingsAnchor(.studioAccounts)
                StudioAccountsView(model: model).id(model.profile)
            case .development:
                StudioDevicesCard(agents: model)
                StudioDefaultsSettingsView(agents: model)
            }
        }
        .disabled(activity.busy || model.busy || hire.busy)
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
                    .accessibilityIdentifier("settings.agents.approvalTimeout")
                Text("초 (\(ApprovalTimeoutRule.hint))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("저장") { activity.run { _ = await model.setApprovalTimeout(timeoutText) } }
            }
            .settingsAnchor(.timeout)
            Text("지금: \(config.approvals.timeout)초").font(.caption).foregroundStyle(.secondary)
            if let seconds = config.approvals.questionTimeout {
                HStack {
                    Text("질문 대기 시간")
                    TextField(seconds > 0 ? "초" : QuestionTimeoutRule.unlimited, text: $questionTimeoutText).frame(width: 90)
                        .studioControl("settings.agents.questionTimeout", "질문 대기 시간(초)")
                    Text("초 (\(QuestionTimeoutRule.hint))").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("저장") { activity.run { _ = await model.setQuestionTimeout(questionTimeoutText) } }
                        .studioControl("settings.agents.questionTimeout.save", "질문 대기 시간 저장")
                }
                Text("지금: \(QuestionTimeoutRule.display(seconds)) · 직원이 물어본 뒤 답을 기다리는 시간이에요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            AgentGrantsSection(model: model, activity: activity)
            if let profile = model.profile {
                Divider()
                DeviceAccessSettings(profile: profile)
            }
        }
    }

    @ViewBuilder private func defaults(_ config: SettingsAgentConfig) -> some View {
        SettingsCard("기본 모델") {
            Text(AgentModelChoiceText.currentLine(config.model))
            let choice = AgentModelChoice(options: model.modelOptions, current: config.model)
            VStack(alignment: .leading) {
                switch model.modelOptionsState {
                case .idle, .loading:
                    ProgressView("모델 목록을 불러오는 중이에요.").controlSize(.small)
                case .failed(let reason):
                    Text(reason).foregroundStyle(.orange)
                    Button("모델 목록 다시 불러오기") {
                        activity.run { await model.select(model.profile) }
                    }
                case .loaded:
                    modelPicker(choice)
                }
            }
            .settingsAnchor(.model)
            Text(AgentSettingsText.modelNotClearableNotice).font(.caption).foregroundStyle(.secondary)
            Text("새 세션부터 적용돼요.").font(.caption).foregroundStyle(.secondary)
        }
        sessionDefaults(config)
    }

    @ViewBuilder private func modelPicker(_ choice: AgentModelChoice) -> some View {
        switch choice.mode {
        case .picker:
            Picker("모델 고르기", selection: Binding(
                get: { choice.selection },
                set: { tag in
                    guard let tag, let ref = choice.reference(for: tag) else { return }
                    activity.run { await model.setModel(ref) }
                })) {
                if choice.selection == nil {
                    Text("기본 모델을 선택하세요").tag(nil as AgentModelChoice.Tag?).selectionDisabled()
                }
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
            Button("모델 목록 다시 불러오기") {
                activity.run { await model.select(model.profile) }
            }
        case .directEntry:
            HStack {
                TextField("제공자", text: $provider)
                TextField("모델 id", text: $modelID)
                Button("적용") { activity.run { await model.setModel(AgentModelRef(provider: provider, id: modelID)) } }
                    .disabled(provider.isEmpty || modelID.isEmpty)
            }
        }
    }

    @ViewBuilder private func sessionDefaults(_ config: SettingsAgentConfig) -> some View {
        SettingsCard("기본 추론") {
            Picker("추론 단계", selection: Binding(
                get: { config.reasoning ?? "" },
                set: { value in activity.run { await model.setReasoning(value) } })) {
                ForEach(AgentReasoningOption.options(current: config.reasoning), id: \.tag) { option in
                    Text(option.title).tag(option.tag)
                }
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
                .toolsetHelp(toolset.help)
            }
        }
        SettingsCard("스킬") {
            SettingsListRows(items: config.skills, anchor: .skills, empty: "사용할 수 있는 스킬이 없어요.") { skill in
                Toggle(skill.name, isOn: Binding(get: { skill.enabled }, set: { on in activity.run { await model.setSkill(skill.name, enabled: on) } }))
            }
        }
    }
}

extension View {
    func studioControl(_ id: String, _ label: String) -> some View {
        accessibilityLabel(Text(label)).accessibilityIdentifier(id)
    }
}

private extension View {
    /// 도움말이 있을 때만 마우스오버 도움말(`.help`)을 단다.
    @ViewBuilder func toolsetHelp(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }

    func studioPaneHidden(_ hidden: Bool) -> some View {
        frame(width: hidden ? 0 : nil)
            .clipped()
            .allowsHitTesting(!hidden)
            .disabled(hidden)
            .accessibilityHidden(hidden)
    }
}

/// 작업 승인 카드의 '항상 허용한 도구'(계약 6절 **직원 단위 허용**). 읽는 중이거나 읽지 못해도 이 부분만 바뀐다.
private struct AgentGrantsSection: View {
    @ObservedObject var model: AgentSettingsModel
    let activity: EmployeeSettingsActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("항상 허용한 도구")
            switch model.grants {
            case .loading:
                ProgressView("허용 목록을 불러오는 중이에요.").controlSize(.small)
            case .unsupported:
                Text(AgentSettingsText.grantsUnsupported).font(.caption).foregroundStyle(.secondary)
            case .failed(let reason):
                Text(reason).font(.caption).foregroundStyle(.orange)
                Button("허용 목록 다시 불러오기") { Task { await model.loadGrants() } }
            case .loaded(let grants) where grants.isEmpty:
                Text(AgentSettingsText.grantsEmpty).font(.caption).foregroundStyle(.secondary)
            case .loaded(let grants):
                Text(AgentSettingsText.grantsNote).font(.caption).foregroundStyle(.secondary)
                ForEach(grants) { grant in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(grant.tool)
                            Text("\(grant.server) · \(ControlRoomSettingsText.time(grant.createdAt))에 허용")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("허용 취소") { activity.run { await model.removeGrant(grant.id) } }
                            .studioControl("settings.agents.grant.\(grant.id).remove", "\(grant.server)의 \(grant.tool) 허용 취소")
                    }
                }
            }
            if let message = model.grantsMessage { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .task(id: [model.selection, model.studioServerGeneration]) { await model.loadGrants() }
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

/// 직원 탭 '고용 템플릿': 새 직원의 복제 원본 프로필(`PUT /hire-template`). 계약 V7.5.
private struct HireTemplateCard: View {
    @ObservedObject var model: ControlRoomSettingsModel
    let agents: [SettingsAgentSummary]
    /// 정한 뒤(직원 목록에서 그 프로필이 빠진다) 직원 목록을 다시 읽는다.
    let onChanged: () -> Void

    var body: some View {
        SettingsCard("고용 템플릿 · 새 직원의 원본") {
            Group {
                if let current = model.hireTemplate {
                    HStack {
                        Picker("고용 템플릿", selection: Binding(
                            get: { current },
                            set: { value in
                                let name = agents.first { $0.profile == value }?.displayName
                                Task { if await model.setHireTemplate(value, displayName: name) { onChanged() } }
                            })) {
                            ForEach(model.hireTemplateCandidates(agents: agents)) { Text($0.title).tag($0.profile) }
                        }
                        .accessibilityIdentifier("settings.agents.hireTemplate")
                        Spacer()
                        Button("비우기") { Task { if await model.setHireTemplate("") { onChanged() } } }
                            .disabled(current.isEmpty)
                            .accessibilityIdentifier("settings.agents.hireTemplate.clear")
                    }
                } else {
                    HStack {
                        Text(model.hireTemplateMessage ?? "불러오는 중이에요.").foregroundStyle(.secondary)
                        Spacer()
                        Button("다시 불러오기") { Task { await model.loadHireTemplate() } }
                    }
                }
            }
            .settingsAnchor(.hireTemplate)
            Text(ControlRoomSettingsText.hireTemplateNote).font(.caption).foregroundStyle(.secondary)
            Text(ControlRoomSettingsText.hiddenRolesNote).font(.caption).foregroundStyle(.secondary)
            if model.hireTemplate != nil, let message = model.hireTemplateMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .disabled(model.busy)
        .task { await model.loadHireTemplate() }
    }
}

/// 직원 탭 '관제탑 관리': 고른 직원의 헤드 관리 켬/끔(`PUT /head/scope/{profile}`). 헤드 자신은 끌 수 없다.
private struct HeadManagedCard: View {
    @ObservedObject var model: ControlRoomSettingsModel
    let profile: String

    var body: some View {
        SettingsCard("관제탑 관리") {
            Group {
                if let row = model.scopeRow(profile) {
                    Toggle(ControlRoomSettingsText.agentManagedToggle, isOn: Binding(
                        get: { row.managed },
                        set: { on in Task { await model.setManaged(profile, managed: on) } }))
                        .disabled(row.head)
                        .accessibilityIdentifier("settings.agents.headManaged")
                } else {
                    Text(model.scopeMessage ?? "관리 상태를 불러오는 중이에요.").foregroundStyle(.secondary)
                }
            }
            .settingsAnchor(.agentHeadManaged)
            if model.scopeRow(profile)?.head == true {
                Text(ControlRoomSettingsText.agentManagedHeadNote).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(ControlRoomSettingsText.agentManagedOffNote).font(.caption).foregroundStyle(.secondary)
            }
            if model.scopeRow(profile) != nil, let message = model.scopeMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .disabled(model.busy)
        .task(id: profile) { await model.loadScope() }
    }
}

/// 펫 탭 '관제실 칸'(이 Mac 설정): 첫 화면 왼쪽 위 관제실 칸의 보이기와 누르면 갈 곳.
private struct ControlRoomBoxCard: View {
    @ObservedObject var model: ControlRoomBoxSettingsModel

    var body: some View {
        SettingsCard("관제실 칸") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("첫 화면에 관제실 칸 보이기", isOn: Binding(get: { model.visible }, set: { model.setVisible($0) }))
                    .accessibilityIdentifier("settings.pet.controlRoom.visible")
                Picker("누르면 갈 곳", selection: Binding(get: { model.clickTarget }, set: { model.setClickTarget($0) })) {
                    ForEach(ControlRoomClickTarget.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!model.visible)
                .accessibilityIdentifier("settings.pet.controlRoom.clickTarget")
            }
            .settingsAnchor(.controlRoomBox)
            Text("이 Mac에만 저장돼요. 관제실 칸을 숨겨도 헤드와 기억은 그대로예요.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PetTabView: View {
    @ObservedObject var model: PetSettingsModel
    /// 관제실 칸 화면 설정. 없으면 카드를 그리지 않는다.
    var controlRoomBox: ControlRoomBoxSettingsModel?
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
            if let controlRoomBox { ControlRoomBoxCard(model: controlRoomBox) }
        }
        .onAppear { nameText = model.name }
    }
}

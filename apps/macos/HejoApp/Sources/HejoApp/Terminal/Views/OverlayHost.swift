// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 새 프로젝트·새 주제 질문창·확인 카드(시안의 어두운 스크림 위 카드). 시트 대신 화면 안 겹침으로 띄워
/// 포커스를 빼앗지 않는 패널에서도 동작한다.
struct OverlayHost: View {
    @Bindable var model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        if let overlay = model.overlay, model.phase.isConnected {
            ZStack {
                Color(hex: 0x060A12, opacity: 0.6).ignoresSafeArea().onTapGesture { model.submit(.tapOverlayBackground) }
                Group {
                    switch overlay {
                    case .newProject: NewProjectCard(model: model)
                    case .changeWorkspace(let id):
                        WorkspaceCard(
                            model: model, projectName: model.projects.items.first { $0.id == id }?.name ?? "",
                            initialPath: model.projects.items.first { $0.id == id }?.workspacePath ?? ""
                        ) { await model.perform(.changeWorkspace(id: id, path: $0)) }
                    case .newTopic: TopicStartCardView(model: model)
                    case .customerChannel(let id): CustomerChannelCard(model: model, projectID: id)
                    case .renameProject(let id):
                        NameCard(
                            title: "프로젝트 이름 바꾸기", prompt: "프로젝트 이름", limit: ContractConstants.projectNameMaxChars, model: model,
                            initialName: model.projects.items.first { $0.id == id }?.name ?? "", confirmTitle: "바꾸기"
                        ) { await model.perform(.renameProject(id: id, name: $0)) }
                    case .renameTopic(let id):
                        NameCard(
                            title: "주제 제목 바꾸기", prompt: "주제 제목", limit: ContractConstants.topicTitleMaxChars, model: model,
                            initialName: model.selectedTopic?.id == id ? (model.selectedTopic?.title ?? "") : "", confirmTitle: "바꾸기"
                        ) { await model.perform(.renameTopic(id: id, title: $0)) }
                    case .confirmDeleteProject(let id):
                        ConfirmCard(
                            title: "프로젝트 삭제",
                            message: "'\(model.projects.items.first { $0.id == id }?.name ?? "")' 프로젝트와 그 주제·대화를 지워요. 되돌릴 수 없어요. \(TopicBulkText.secretDeleteNote)",
                            confirmTitle: "삭제", model: model, note: { await model.keptArtifactsText(projectID: id) }
                        ) { await model.perform(.deleteProject(id: id)) }
                    case .confirmDeleteTopics(let count):
                        ConfirmCard(
                            title: TopicBulkText.deleteConfirmTitle,
                            message: TopicBulkText.deleteConfirmMessage(count),
                            confirmTitle: "\(count)개 삭제", model: model,
                            note: { await model.keptArtifactsText(topicIDs: model.topicBulk?.checked ?? []) }
                        ) { await model.perform(.deleteCheckedTopics) }
                    case .confirmRemoveMember(let profile):
                        ConfirmCard(
                            title: "프로젝트에서 빼기",
                            message: CrewManagerText.leaveConfirmMessage(
                                profile: profile, name: model.crew.first { $0.profile == profile }?.displayNameOrProfile ?? profile,
                                in: model.selectedProject),
                            confirmTitle: "빼기", model: model
                        ) { await model.perform(.removeMember(profile: profile)) }
                    }
                }
                .padding(24)
                .frame(width: overlay == .newTopic ? TopicStartCardView.width : 380)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 18))
                .foregroundStyle(palette.cardInk)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
            }
            .padding(.top, 56)
        }
    }
}

/// 이름 하나를 받는 카드(프로젝트 이름 바꾸기·주제 제목 바꾸기 공용).
private struct NameCard: View {
    let title: String
    let prompt: String
    let limit: Int
    let model: TerminalModel
    var initialName = ""
    var confirmTitle = "만들기"
    let create: (String) async -> String?
    @Local private var name = ""
    @Local private var seeded = false
    @Local private var failure: String?
    @Local private var busy = false
    @FocusState private var focused: Bool

    private var trimmed: String { NameRules.trimmed(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 17, weight: .bold))
            TextField(prompt, text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(submit)
            Text("\(trimmed.count) / \(limit)").font(.system(size: 11)).foregroundStyle(.secondary)
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: submit).keyboardShortcut(.defaultAction)
                    .disabled(busy || !NameRules.canSubmit(name, limit: limit))
            }
        }
        .onAppear {
            if !seeded { name = initialName; seeded = true }
            focused = true
        }
    }

    private func submit() {
        guard !busy, !trimmed.isEmpty, trimmed.count <= limit else { return }
        busy = true
        Task {
            failure = await create(trimmed)
            busy = false
            if failure == nil { model.submit(.dismissOverlay) }
        }
    }
}

/// 작업 폴더 입력칸(G3+·G8): 서버 경로를 입력하면 `GET /fs/complete`로 폴더 후보를 보여 주고, 고르면 채운다.
private struct FolderField: View {
    let model: TerminalModel
    let placeholder: String
    @Binding var text: String
    @Local private var suggestions: [FSEntry] = []
    @Local private var completionFailure: String?
    @Local private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("workspace.field")
                .onChange(of: text) { _, value in complete(value) }
            if let completionFailure { Text(completionFailure).font(.system(size: 11)).foregroundStyle(TerminalPalette.error) }
            ForEach(suggestions.prefix(6), id: \.path) { entry in
                Button { text = entry.path.hasSuffix("/") ? entry.path : entry.path + "/"; suggestions = [] } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(.system(size: 11))
                        Text(entry.name).font(.system(size: 12, weight: .medium))
                        Text(entry.path).font(.mono(10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).frame(height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.hejo(.row))
            }
        }
    }

    private func complete(_ value: String) {
        generation += 1
        let mine = generation
        guard WorkspaceText.shouldComplete(value) else { suggestions = []; completionFailure = nil; return }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard mine == generation else { return }
            let result = await model.completeFolder(value)
            guard mine == generation else { return }
            switch result {
            case .success(let completion): suggestions = completion.items; completionFailure = nil
            case .failure(let error): suggestions = []; completionFailure = TerminalErrorText.text(error)
            }
        }
    }
}

/// 새 프로젝트 카드(G3·G3+·G3m): 이름, 참여 직원(체크·담당), 작업 폴더. 폴더를 비우면 기본 폴더를 미리 보여 주고 서버가 만든다.
private struct NewProjectCard: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var name = ""
    @Local private var folder = ""
    @Local private var failure: String?
    @Local private var busy = false
    @Local private var agents: [AgentSummary] = []
    @Local private var agentsLoaded = false
    @Local private var agentsFailure: String?
    @Local private var crew = NewProjectCrewDraft()
    @FocusState private var focused: Bool

    private var limit: Int { ContractConstants.projectNameMaxChars }
    private var preview: String { NewProjectText.folderPreview(name: name) }
    private var canCreate: Bool { !busy && NameRules.canSubmit(name, limit: limit) && crew.canCreate }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("새 프로젝트").font(.system(size: 17, weight: .bold))
            TextField("프로젝트 이름", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(submit)
            Text("\(NameRules.trimmed(name).count) / \(limit)").font(.system(size: 11)).foregroundStyle(.secondary)
            membersSection
            VStack(alignment: .leading, spacing: 4) {
                Text("작업 폴더").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                FolderField(model: model, placeholder: preview, text: $folder)
                Text(folder.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "비워 두면 \(preview) 폴더를 만들어요 (서버 Mac 기준)"
                    : "서버 Mac의 폴더예요. 홈 폴더 안의 있는 폴더여야 해요")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("newproject.folderHelp")
            }
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                Button(NewProjectText.createTitle, action: submit).keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
                    .accessibilityIdentifier("newproject.create")
            }
        }
        .onAppear { focused = true }
        .task { await loadAgents() }
    }

    // MARK: 참여 직원

    private var membersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(NewProjectText.membersTitle).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(NewProjectText.leadTitle).font(.system(size: 11)).foregroundStyle(.secondary).padding(.trailing, 6)
            }
            membersList
            if let hint = crew.hint, agentsLoaded, agentsFailure == nil {
                Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("newproject.hint")
            }
        }
    }

    @ViewBuilder private var membersList: some View {
        if !agentsLoaded {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(NewProjectText.loading).font(.system(size: 12)) }
        } else if let agentsFailure {
            HStack(spacing: 8) {
                Text(agentsFailure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                Button(NewProjectText.retryTitle) { Task { await loadAgents() } }.controlSize(.small)
                    .accessibilityIdentifier("newproject.retryAgents")
            }
        } else if agents.isEmpty {
            Text(CrewManagerText.empty).font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            ScrollView {
                VStack(spacing: 0) { ForEach(agents) { memberRow($0) } }
            }
            .frame(height: NewProjectCrewLayout.listHeight(rowCount: agents.count))
            .accessibilityIdentifier("newproject.members")
        }
    }

    private func memberRow(_ agent: AgentSummary) -> some View {
        let display = agent.displayName.isEmpty ? agent.profile : agent.displayName
        let chosen = crew.isSelected(agent.profile)
        let isLead = crew.isLead(agent.profile)
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { crew.isSelected(agent.profile) }, set: { _ in crew.toggle(agent.profile) })) {
                HStack(spacing: 8) {
                    AvatarView(profile: agent.profile, name: display, size: 22)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(display).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(RoleLabel.text(for: agent.role)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(NewProjectText.memberAccessibilityName(display))
            .accessibilityIdentifier("newproject.member.\(agent.profile)")
            Button { crew.setLead(agent.profile) } label: {
                Image(systemName: isLead ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14)).foregroundStyle(isLead ? palette.accent : .secondary)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.hejo)
            .disabled(!chosen)
            .opacity(chosen ? 1 : 0.35)
            .accessibilityLabel(NewProjectText.leadAccessibilityName(display))
            .accessibilityValue(isLead ? "선택됨" : "선택 안 됨")
            .accessibilityAddTraits(isLead ? .isSelected : [])
            .accessibilityIdentifier("newproject.lead.\(agent.profile)")
        }
        .frame(height: NewProjectCrewLayout.rowHeight)
    }

    private func loadAgents() async {
        agentsLoaded = false
        agentsFailure = nil
        switch await model.loadProjectAgents() {
        case .success(let list):
            agents = list
            crew.prune(keeping: Set(list.map(\.profile)))
        case .failure(let error): agentsFailure = TerminalErrorText.text(error)
        }
        agentsLoaded = true
    }

    private func submit() {
        guard canCreate else { return }
        busy = true
        let trimmed = NameRules.trimmed(name)
        let request = (members: crew.selected, lead: crew.lead)
        Task {
            failure = await model.perform(.createProject(name: trimmed, workspacePath: folder, members: request.members, lead: request.lead))
            busy = false
            if failure == nil { model.submit(.dismissOverlay) }
        }
    }
}

/// 작업 폴더 바꾸기 카드(G8).
private struct WorkspaceCard: View {
    let model: TerminalModel
    let projectName: String
    let initialPath: String
    let apply: (String) async -> String?
    @Local private var path = ""
    @Local private var seeded = false
    @Local private var failure: String?
    @Local private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("작업 폴더 바꾸기").font(.system(size: 17, weight: .bold))
            Text(projectName).font(.system(size: 12)).foregroundStyle(.secondary)
            FolderField(model: model, placeholder: "~/폴더 경로", text: $path)
            Text("직원들이 새 대화부터 이 폴더에서 일해요. 진행 중인 일이 있으면 바꿀 수 없어요.").font(.system(size: 11)).foregroundStyle(.secondary)
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                Button("바꾸기") {
                    guard !busy else { return }
                    busy = true
                    Task {
                        failure = await apply(path)
                        busy = false
                        if failure == nil { model.submit(.dismissOverlay) }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || path.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { if !seeded { path = initialPath; seeded = true } }
    }
}

/// 되돌릴 수 없는 동작을 한 번 더 묻는 카드(프로젝트 삭제·직원 빼기). 실패하면 이유를 카드에 보이고 닫지 않는다.
private struct ConfirmCard: View {
    let title: String
    let message: String
    let confirmTitle: String
    let model: TerminalModel
    /// 누르기 전에 읽어 문구 뒤에 붙이는 줄(남는 고정 아티팩트). 읽는 동안에는 지우지 못한다.
    var note: (() async -> String?)?
    let action: () async -> String?
    @Local private var failure: String?
    @Local private var busy = false
    @Local private var noteText: String?
    @Local private var noteRead = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 17, weight: .bold))
            Text(noteText.map { message + "\n\n" + $0 } ?? message).font(.system(size: 13)).foregroundStyle(.secondary)
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                Button(confirmTitle, role: .destructive) {
                    guard !busy else { return }
                    busy = true
                    Task {
                        failure = await action()
                        busy = false
                        if failure == nil { model.submit(.dismissOverlay) }
                    }
                }
                .disabled(busy || (note != nil && !noteRead))
            }
        }
        .task {
            guard let note, !noteRead else { return }
            noteText = await note()
            noteRead = true
        }
    }
}

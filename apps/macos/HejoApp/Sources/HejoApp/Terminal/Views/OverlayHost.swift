// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 새 프로젝트·새 주제·직원 고용 카드(시안의 어두운 스크림 위 카드). 시트 대신 화면 안 겹침으로 띄워
/// 포커스를 빼앗지 않는 패널에서도 동작한다.
struct OverlayHost: View {
    @Bindable var model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        if let overlay = model.overlay, model.phase.isConnected {
            ZStack {
                Color(hex: 0x060A12, opacity: 0.6).ignoresSafeArea().onTapGesture { model.submit(.dismissOverlay) }
                Group {
                    switch overlay {
                    case .newProject: NewProjectCard(model: model)
                    case .changeWorkspace(let id):
                        WorkspaceCard(
                            model: model, projectName: model.projects.items.first { $0.id == id }?.name ?? "",
                            initialPath: model.projects.items.first { $0.id == id }?.workspacePath ?? ""
                        ) { await model.perform(.changeWorkspace(id: id, path: $0)) }
                    case .newTopic: NameCard(title: "새 주제", prompt: "주제 제목", limit: ContractConstants.topicTitleMaxChars, model: model) { await model.perform(.createTopic(title: $0)) }
                    case .hire: HireCard(model: model)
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
                            message: "'\(model.projects.items.first { $0.id == id }?.name ?? "")' 프로젝트와 그 주제·대화를 지워요. 되돌릴 수 없어요.",
                            confirmTitle: "삭제", model: model
                        ) { await model.perform(.deleteProject(id: id)) }
                    case .confirmRemoveMember(let profile):
                        ConfirmCard(
                            title: "프로젝트에서 빼기",
                            message: "\(model.crew.first { $0.profile == profile }?.displayNameOrProfile ?? profile) 님을 이 프로젝트에서 빼요. 직원 자체는 지워지지 않아요.",
                            confirmTitle: "빼기", model: model
                        ) { await model.perform(.removeMember(profile: profile)) }
                    }
                }
                .padding(24)
                .frame(width: overlay == .hire ? 520 : 380)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 18))
                .foregroundStyle(palette.cardInk)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
            }
            .padding(.top, 56)
        }
    }
}

/// 이름 하나를 받는 카드(새 프로젝트·새 주제 공용).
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
                .buttonStyle(.plain)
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

/// 새 프로젝트 카드(G3·G3+): 이름과 작업 폴더. 폴더를 비우면 기본 폴더를 미리 보여 주고 서버가 만든다.
private struct NewProjectCard: View {
    let model: TerminalModel
    @Local private var name = ""
    @Local private var folder = ""
    @Local private var failure: String?
    @Local private var busy = false
    @FocusState private var focused: Bool

    private var limit: Int { ContractConstants.projectNameMaxChars }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("새 프로젝트").font(.system(size: 17, weight: .bold))
            TextField("프로젝트 이름", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(submit)
            Text("\(NameRules.trimmed(name).count) / \(limit)").font(.system(size: 11)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("작업 폴더").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                FolderField(model: model, placeholder: WorkspaceText.defaultPreview(forProjectName: name), text: $folder)
                Text(folder.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "비워 두면 \(WorkspaceText.defaultPreview(forProjectName: name)) 폴더를 만들어요 (서버 Mac 기준)"
                    : "서버 Mac의 폴더예요. 홈 폴더 안의 있는 폴더여야 해요")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                Button("만들기", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(busy || !NameRules.canSubmit(name, limit: limit))
            }
        }
        .onAppear { focused = true }
    }

    private func submit() {
        guard !busy, NameRules.canSubmit(name, limit: limit) else { return }
        busy = true
        let trimmed = NameRules.trimmed(name)
        Task {
            failure = await model.perform(.createProject(name: trimmed, workspacePath: folder))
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
    let action: () async -> String?
    @Local private var failure: String?
    @Local private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 17, weight: .bold))
            Text(message).font(.system(size: 13)).foregroundStyle(.secondary)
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
                .disabled(busy)
            }
        }
    }
}

/// 직원 고용 카드: 역할 템플릿 고르기 → 이름 → 고용. 연결이 필요한 도구는 목록으로만 보여 준다.
private struct HireCard: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var templates: [HireTemplate] = []
    @Local private var loaded = false
    @Local private var selected: String?
    @Local private var name = ""
    @Local private var displayName = ""
    @Local private var failure: String?
    @Local private var result: HireResult?
    @Local private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("직원 고용").font(.system(size: 17, weight: .bold))
            if let result { hired(result) } else { form }
        }
        .task {
            switch await model.loadHireTemplates() {
            case .success(let list): templates = list; selected = list.first?.id
            case .failure(let error): failure = error.description
            }
            loaded = true
        }
    }

    @ViewBuilder private var form: some View {
        if !loaded {
            ProgressView().controlSize(.small)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(templates) { template in
                    Button { selected = template.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(template.label).font(.system(size: 13, weight: .bold))
                            Text(template.description).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected == template.id ? Color(hex: 0xF2A900) : palette.cardInk.opacity(0.12), lineWidth: selected == template.id ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            if let template = templates.first(where: { $0.id == selected }), !template.toolsets.isEmpty {
                Text("기본 도구: " + template.toolsets.map { $0.name + ($0.configured ? "" : " (연결 필요)") }.joined(separator: ", "))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            TextField("이름 (영문 프로필 이름)", text: $name).textFieldStyle(.roundedBorder)
            TextField("표시 이름 (선택)", text: $displayName).textFieldStyle(.roundedBorder)
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                Button("고용", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(busy || selected == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func hired(_ result: HireResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(result.profile.displayName) 님을 고용했어요").font(.system(size: 14, weight: .semibold))
            if !result.needsConnection.isEmpty {
                Text("연결이 필요한 도구: " + result.needsConnection.map(\.toolset).joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("닫기") { model.submit(.dismissOverlay) }.keyboardShortcut(.defaultAction) }
        }
    }

    private func submit() {
        guard let selected else { return }
        busy = true
        failure = nil
        let display = displayName.trimmingCharacters(in: .whitespaces)
        Task {
            switch await model.hire(template: selected, name: name.trimmingCharacters(in: .whitespaces), displayName: display.isEmpty ? nil : display) {
            case .success(let hired): result = hired
            case .failure(let error): failure = error.description
            }
            busy = false
        }
    }
}

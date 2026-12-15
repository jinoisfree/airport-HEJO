import HejoCore
import SwiftUI

/// AI 개발실: 왼쪽 에이전트 관리 본문(content) · 가운데 주제 · 오른쪽 개발 채팅. 금융의 FinanceWorkspace와 같은 틀을 쓴다.
struct StudioWorkspace<Content: View>: View {
    @ObservedObject var model: AgentSettingsModel
    let client: any StudioSessionClient
    let push: any PushReviewClient
    /// 기존 고용 시트의 모델. 있으면 팀장 안내의 "개발팀장 고용"이 그 시트를 템플릿 dev_lead로 연다.
    let hire: AgentHireModel?
    @ViewBuilder let content: () -> Content
    @Local private var workspace: StudioWorkspaceModel
    @AppStorage("studio.chat.width") private var chatWidth = 0.0
    @AppStorage("studio.topic.width") private var topicWidth = 0.0

    /// runner가 있으면 확정된 파일 범위의 작업을 격리 실행한다(없으면 격리 실행 없이 동작한다).
    init(model: AgentSettingsModel, client: any StudioSessionClient, push: any PushReviewClient,
         runner: StudioDevelopmentRunner? = nil, hire: AgentHireModel? = nil, content: @escaping () -> Content) {
        self.init(model: model, client: client, push: push,
                  workspace: StudioWorkspaceModel(client: client, runner: runner, notifier: StudioSystemAttentionNotifier()),
                  hire: hire, content: content)
    }

    /// 시험에서 미리 채운 화면 모델을 넣을 때 쓴다.
    init(model: AgentSettingsModel, client: any StudioSessionClient, push: any PushReviewClient,
         workspace: StudioWorkspaceModel, hire: AgentHireModel? = nil, content: @escaping () -> Content) {
        self.model = model
        self.client = client
        self.push = push
        self.hire = hire
        self.content = content
        _workspace = Local(wrappedValue: workspace)
    }

    private var selection: TopicSelection {
        let workspace = workspace
        return TopicSelection(
            rows: workspace.rows, selectedID: workspace.selectedID,
            search: Binding(get: { workspace.search }, set: { workspace.search = $0 }),
            filter: Binding(get: { workspace.filter }, set: { workspace.filter = $0 }),
            select: { id in Task { await workspace.select(id) } },
            create: { workspace.newProject() },
            toggleCompletion: { Task { await workspace.toggleCompletion() } })
    }

    private var contextKey: String {
        (model.studioAssignment.profile ?? "") + "|" + model.studioServerGeneration.uuidString
    }

    var body: some View {
        TopicSplit(title: "AI 개발실", selection: selection, topicWidth: $topicWidth, chatWidth: $chatWidth) {
            content()
        } chat: {
            StudioWorkspaceChat(model: model, workspace: workspace, push: push, hire: hire)
        }
        .onAppear { workspace.visible = true }
        .onDisappear { workspace.visible = false }
        // 일반 채팅의 "개발실에 맡기기" 초안: 담당·목록을 맞춘 뒤 새 프로젝트 입력창에 넣는다(보내지 않는다).
        .onChange(of: workspace.inbox.draft) { _, draft in
            if draft != nil { receiveInbox() }
        }
        .onChange(of: model.agents, initial: true) {
            workspace.agents = model.agents
            model.studioAssignment.reconcile(serverID: model.studioServerGeneration.uuidString,
                                             profiles: model.agents.map(\.profile), preferred: model.profile)
        }
        .onChange(of: model.studioServerGeneration) {
            model.studioAssignment.reconcile(serverID: model.studioServerGeneration.uuidString,
                                             profiles: model.agents.map(\.profile), preferred: model.profile)
        }
        .task(id: contextKey) {
            await workspace.configure(developer: model.studioAssignment.profile,
                                      server: model.studioServerGeneration.uuidString, client: client)
            if !Task.isCancelled { receiveInbox() }
        }
        .task(id: workspace.selectedID.map { $0 + workspace.generation.uuidString }) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { break }
                await workspace.tick()
            }
        }
    }

    /// 팀장이 있으면 먼저 담당을 팀장으로 바꾸고(바뀐 뒤 다시 불림), 바꿀 수 없으면 지금 담당의 새 프로젝트에 넣는다.
    private func receiveInbox() {
        guard let profile = workspace.receiveInbox() else { return }
        let before = model.studioAssignment.profile
        model.studioAssignment.assign(profile)
        if model.studioAssignment.profile == before { _ = workspace.receiveInbox(allowSwitch: false) }
    }
}

/// 오른쪽 채팅 칸: 위 Push 하나, 진행 기록, 입력창 바로 위 오른쪽 완료 처리, 공통 입력창.
struct StudioWorkspaceChat: View {
    @ObservedObject var model: AgentSettingsModel
    let workspace: StudioWorkspaceModel
    let push: any PushReviewClient
    var hire: AgentHireModel? = nil
    @Local private var pendingDeveloper: String? = nil
    @Local private var requestedHire = false
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            header.padding(12)
            Divider()
            if workspace.readinessNotice != nil {
                StudioReadinessNotice(workspace: workspace)
                Divider()
            }
            // 팀장이 없으면 고용·지정을 권하는 작은 안내(그동안은 Paseo 직접으로 동작한다).
            if workspace.leadSetup != .hidden {
                StudioLeadSetupNotice(workspace: workspace, agents: model.agents,
                                      hire: hire == nil ? nil : { beginHire() },
                                      designated: { talk(to: $0) })
                Divider()
            }
            // Paseo 작업은 흐름 상태 한 줄과 흐름 안내를 채팅 위에 둔다.
            if let job = workspace.paseoJob, job.flow != nil || job.flowNote?.isEmpty == false {
                StudioPaseoFlowHeader(job: job)
                Divider()
            }
            StudioTimelineView(workspace: workspace)
            Divider()
            controls.padding(12)
        }
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder))
        .padding(.vertical, 10)
        .padding(.trailing, 10)
        .sheet(item: Binding(get: { workspace.reviewing }, set: { workspace.reviewing = $0 })) { job in
            VStack(alignment: .trailing, spacing: 0) {
                StudioPushReviewView(job: job, client: push, onDone: { _ in
                    workspace.reviewing = nil
                    Task { await workspace.refreshStatus() }
                })
                Button("닫기") {
                    workspace.reviewing = nil
                    Task { await workspace.refreshStatus() }
                }
                .keyboardShortcut(.cancelAction)
                .padding([.horizontal, .bottom])
            }
        }
        .background {
            if let hire {
                HireSheetPresenter(hire: hire, requested: $requestedHire) {
                    // 팀장이 없을 때 처음 고용된 dev_lead 직원은 서버가 팀장으로 정한다. 목록을 다시 받아 확인한다.
                    Task {
                        await workspace.reload()
                        if let lead = workspace.lead { talk(to: lead) }
                    }
                }
            }
        }
        .alert("개발 담당자를 바꿀까요?", isPresented: Binding(
            get: { pendingDeveloper != nil }, set: { if !$0 { pendingDeveloper = nil } })) {
            Button("바꾸기", role: .destructive) {
                if let next = pendingDeveloper { model.studioAssignment.assign(next) }
                pendingDeveloper = nil
            }
            Button("취소", role: .cancel) { pendingDeveloper = nil }
        } message: {
            Text("보내지 않은 초안은 사라져요. 서버의 작업은 그대로 남아요.")
        }
    }

    private var developerName: String {
        let profile = model.studioAssignment.profile
        return model.agents.first { $0.profile == profile }?.displayName ?? "개발 담당 선택"
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let profile = model.studioAssignment.profile {
                AvatarView(profile: profile, name: developerName, size: 28)
            }
            Menu {
                ForEach(model.agents) { agent in
                    Button(agent.displayName) { chooseDeveloper(agent.profile) }
                }
            } label: {
                Text(developerName).lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(model.agents.isEmpty)
            .accessibilityLabel("개발 담당")
            .accessibilityIdentifier("studio.developer")
            Spacer(minLength: 4)
            Button {
                workspace.openPushReview()
            } label: {
                Label("Push", systemImage: "arrow.up.circle")
            }
            .disabled(workspace.pushBlocker != nil)
            .help(workspace.pushBlocker ?? "변경 내용을 검토한 뒤 푸시해요")
            .accessibilityIdentifier("studio.push")
        }
    }

    private func chooseDeveloper(_ profile: String) {
        guard profile != model.studioAssignment.profile else { return }
        if workspace.hasUnsentWork { pendingDeveloper = profile } else { model.studioAssignment.assign(profile) }
    }

    /// 팀장과 대화: 담당을 팀장으로 바꾼다(보내지 않은 글이 있으면 기존 확인을 거친다).
    private func talk(to lead: StudioDevLead) {
        chooseDeveloper(lead.profile)
    }

    /// 기존 고용 시트를 열고, 템플릿 목록에 dev_lead가 있으면 그것을 미리 고른다(고용은 사용자가 누른다).
    private func beginHire() {
        guard let hire else { return }
        requestedHire = true
        Task {
            await hire.begin()
            if hire.templates.contains(where: { $0.id == StudioWorkspaceModel.leadTemplate }) {
                hire.selectedTemplate = StudioWorkspaceModel.leadTemplate
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 세션이 기다리는 질문·권한 요청은 입력창 바로 위에 쌓인다(Paseo 작업만).
            if let job = workspace.paseoJob, !job.questions.isEmpty {
                StudioPaseoQuestions(workspace: workspace, job: job)
            }
            // 파일 범위는 새 칸이 아니라 입력창 위 이 자리에만 보인다(격리 작업만).
            if workspace.scopeDisplay != nil { StudioScopeCard(workspace: workspace) }
            if let error = workspace.error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let notice = workspace.notice {
                Text(notice).font(.caption).foregroundStyle(palette.dim)
            }
            HStack(spacing: 8) {
                if let draft = workspace.selectedDraft { draftControls(draft) }
                Spacer(minLength: 0)
                if workspace.canResume {
                    Button("재개", systemImage: "play.fill") { Task { await workspace.resume() } }
                        .accessibilityIdentifier("studio.topic.resume")
                }
                completion
            }
            .font(.caption).controlSize(.small)
            Group {
                // 대화 모드도 같은 공통 입력창이고, 모델·추론·권한 칩만 고를 수 없다.
                if workspace.chatMode {
                    StudioChatComposer(workspace: workspace)
                } else if workspace.paseoJob != nil {
                    // Paseo 작업은 권한 칩을 고르지 않는다(그 서버 Paseo 세션 설정 그대로).
                    StudioPaseoComposer(workspace: workspace)
                } else {
                    StudioAccessComposer(workspace: workspace)
                }
            }
            .id(workspace.selectedID)
        }
        // grant 제안 수락 뒤: 기존 공유 라이브러리 부여(일회 동의) 화면을 개발실 안 시트로 연다.
        .sheet(item: Binding(get: { workspace.granting }, set: { workspace.granting = $0 })) { proposal in
            StudioGrantSheet(model: model, proposal: proposal) {
                workspace.granting = nil
                Task { await workspace.refreshStatus() }
            }
        }
    }

    @ViewBuilder private func draftControls(_ draft: StudioDraftTopic) -> some View {
        Picker("쓸 직원", selection: Binding(
            get: { draft.beneficiary ?? "" }, set: { workspace.setBeneficiary($0) })) {
            if draft.beneficiary == nil { Text("쓸 직원 선택").tag("") }
            ForEach(workspace.agents) { Text($0.displayName).tag($0.profile) }
        }
        .labelsHidden().fixedSize()
        .help("만든 결과를 쓸 직원")
        .accessibilityLabel("쓸 직원")
        .accessibilityIdentifier("studio.beneficiary")
        Picker("종류", selection: Binding(get: { draft.target }, set: { workspace.setTarget($0) })) {
            ForEach(StudioWorkspaceModel.targets, id: \.id) { Text($0.label).tag($0.id) }
        }
        .labelsHidden().fixedSize()
        .accessibilityLabel("만들 종류")
        .accessibilityIdentifier("studio.target")
    }

    private var completion: some View {
        let completed = workspace.selectedJob?.completed == true
        return Button(completed ? "다시 열기" : "완료 처리",
                      systemImage: completed ? "arrow.uturn.backward" : "checkmark.circle") {
            Task { await workspace.toggleCompletion() }
        }
        .disabled(workspace.completionBlocker != nil)
        .help(workspace.completionBlocker ?? (completed ? "작업을 다시 열어요" : "작업을 완료로 표시해요"))
        .accessibilityIdentifier("studio.topic.completion")
    }
}

/// status의 표시용 항목만 그린다. 대화 원문·경로·자격은 서버가 넣지 않는다.
struct StudioTimelineView: View {
    let workspace: StudioWorkspaceModel
    @Environment(\.palette) private var palette

    var body: some View {
        let paseo = workspace.paseoJob
        // lead 작업은 팀장 대화·진행 알림·접힌 Paseo 메시지를 합친 기록, 다른 Paseo 작업은 v8 그대로다.
        let rows = paseo.map {
            $0.isLead ? StudioWorkspaceModel.leadRows(workspace.timeline) : StudioWorkspaceModel.paseoRows(workspace.timeline)
        } ?? []
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if workspace.timeline.isEmpty {
                        Text(emptyText).font(.callout).foregroundStyle(palette.dim)
                            .frame(maxWidth: .infinity, alignment: .center).padding(.top, 24)
                    }
                    if let paseo {
                        // Paseo 작업: 메시지 전문·접힌 생각·한 줄 도구 호출·흐름 카드.
                        StudioPaseoRows(workspace: workspace, job: paseo, rows: rows)
                    } else {
                        ForEach(workspace.timeline) { item($0) }
                    }
                    if let changes = workspace.changes, !(changes.files.isEmpty && changes.commits.isEmpty) {
                        summary(changes)
                    }
                    Color.clear.frame(height: 1).id("studio-end")
                }
                .padding(14)
            }
            // 새 줄이 오거나 마지막 줄이 자라면(전문·도구 상태) 맨 아래로 내린다.
            .onChange(of: growth(rows), initial: true) { _, signature in
                if !signature.isEmpty { proxy.scrollTo("studio-end", anchor: .bottom) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func growth(_ rows: [StudioChatRow]) -> String {
        guard let last = workspace.timeline.last else { return "" }
        let tail = rows.last?.signature ?? ""
        return "\(last.seq)|\(tail)|\(workspace.paseoJob?.questions.count ?? 0)"
    }

    private var emptyText: String {
        if workspace.developer == nil { return "개발 담당 직원을 고르면 작업 목록이 보여요." }
        if workspace.selectedDraft != nil {
            if workspace.talksToLead { return "첫 메시지를 보내면 개발팀장과 대화가 시작돼요." }
            return workspace.chatMode ? "첫 메시지를 보내면 개발 담당과 대화가 시작돼요." : "첫 메시지를 보내면 개발 작업이 만들어져요."
        }
        if workspace.selectedJob == nil { return "주제를 고르거나 새 프로젝트를 시작하세요." }
        return "아직 표시할 진행 기록이 없어요."
    }

    @ViewBuilder private func item(_ item: StudioDevTimelineItem) -> some View {
        let kind = item.kind.lowercased()
        if kind.contains("compact") {
            Label("대화 압축 · " + item.summary, systemImage: "arrow.down.right.and.arrow.up.left")
                .font(.caption).foregroundStyle(palette.dim)
                .frame(maxWidth: .infinity, alignment: .center)
        } else if kind.contains("tool") {
            Label((item.actor == "child" ? "하위 작업 · " : "") + item.summary, systemImage: "wrench.and.screwdriver")
                .font(.caption).foregroundStyle(palette.cardSubtle)
                .lineLimit(3)
        } else {
            let mine = item.actor == "user"
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: 15, bottomLeadingRadius: mine ? 15 : 4,
                bottomTrailingRadius: mine ? 4 : 15, topTrailingRadius: 15)
            VStack(alignment: .leading, spacing: 4) {
                if !mine {
                    Text(item.actor == "child" ? "하위 작업" : "개발 담당")
                        .font(.caption.bold()).foregroundStyle(palette.cardSubtle)
                }
                Text(verbatim: item.summary).textSelection(.enabled)
                    .font(.system(size: 14)).lineSpacing(4)
                    .foregroundStyle(mine ? palette.userBubbleInk : palette.cardInk)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(mine ? palette.userBubble : palette.agentBubble, in: shape)
                    .overlay { if !mine { shape.strokeBorder(palette.agentBubbleBorder) } }
            }
            .padding(mine ? .leading : .trailing, 30)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        }
    }

    private func summary(_ changes: StudioDevChanges) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("변경 파일 \(changes.files.count)개 · 커밋 \(changes.commits.count)개").font(.caption.bold())
            ForEach(Array(changes.commits.suffix(3).enumerated()), id: \.offset) { _, commit in
                Text(verbatim: commit).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            }
        }
        .foregroundStyle(palette.cardSubtle)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 10))
    }
}

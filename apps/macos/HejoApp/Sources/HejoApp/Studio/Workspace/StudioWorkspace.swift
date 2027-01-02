import HejoCore
import SwiftUI

/// 개발팀장: 왼쪽 에이전트 관리 본문(content) · 가운데 주제 · 오른쪽 개발 채팅. 금융의 FinanceWorkspace와 같은 틀을 쓴다.
struct StudioWorkspace<Content: View>: View {
    @ObservedObject var model: AgentSettingsModel
    let client: any StudioSessionClient
    let push: any PushReviewClient
    /// 기존 고용 시트의 모델. 있으면 팀장 안내의 "개발팀장 고용"이 그 시트를 템플릿 dev_lead로 연다.
    let hire: AgentHireModel?
    @ViewBuilder let content: () -> Content
    let workspace: StudioWorkspaceModel
    /// 이 서버의 팀장 조회 결과(첫 배정 후보). 서버가 바뀌면 다시 조회하고 그동안은 조회 중이다.
    @Local private var leadLookup: StudioLeadLookup? = nil
    @AppStorage("studio.chat.width") private var chatWidth = 0.0
    @AppStorage("studio.topic.width") private var topicWidth = 0.0

    /// runner가 있으면 확정된 파일 범위의 작업을 격리 실행한다(없으면 격리 실행 없이 동작한다).
    init(model: AgentSettingsModel, client: any StudioSessionClient, push: any PushReviewClient,
         runner: StudioDevelopmentRunner? = nil, hire: AgentHireModel? = nil, content: @escaping () -> Content) {
        let workspace = model.studioWorkspace(client: client, runner: runner)
        self.init(model: model, client: client, push: push, workspace: workspace, hire: hire, content: content)
    }

    /// 시험에서 미리 채운 화면 모델을 넣을 때 쓴다.
    init(model: AgentSettingsModel, client: any StudioSessionClient, push: any PushReviewClient,
         workspace: StudioWorkspaceModel, hire: AgentHireModel? = nil, content: @escaping () -> Content) {
        self.model = model
        self.client = client
        self.push = push
        self.hire = hire
        self.content = content
        self.workspace = workspace
    }

    private var selection: TopicSelection {
        let workspace = workspace
        return TopicSelection(
            rows: workspace.rows, selectedID: workspace.selectedID,
            search: Binding(get: { workspace.search }, set: { workspace.search = $0 }),
            filter: Binding(get: { workspace.filter }, set: { workspace.filter = $0 }),
            filters: StudioWorkspaceModel.topicFilters, shortLabels: true,
            select: { id in Task { await workspace.select(id) } },
            create: { workspace.newProject() },
            toggleCompletion: { Task { await workspace.toggleCompletion() } },
            deletionTarget: { id in
                let assignment = model.studioAssignment.generation
                return workspace.deletionTarget(for: id) {
                    assignment == model.studioAssignment.generation &&
                        model.studioAssignment.profile == workspace.developer &&
                        model.studioServerGeneration.uuidString == workspace.server
                }
            })
    }

    private var contextKey: String {
        (model.studioAssignment.profile ?? "") + "|" + model.studioServerGeneration.uuidString
    }

    /// 지금 서버의 팀장 조회 결과. 다른 서버의 결과거나 아직 없으면 조회 중이다.
    private var leadCandidate: StudioLeadCandidate {
        guard let leadLookup, leadLookup.server == model.studioServerGeneration else { return .unknown }
        return leadLookup.candidate
    }

    /// 고정 표시와 고정 메뉴의 선택 표시에 쓰는 팀장. 목록 응답의 팀장이 먼저이고, 없으면 조회 결과다.
    private var leadProfile: String? {
        if let lead = workspace.lead { return lead.profile }
        if case .profile(let profile) = leadCandidate { return profile }
        return nil
    }

    /// 직원 목록이 생긴 뒤에 서버마다 한 번 팀장을 조회한다.
    private var leadLookupKey: String {
        model.studioServerGeneration.uuidString + (model.confirmedAgents.isEmpty ? "|empty" : "|agents")
    }

    /// 첫 배정 후보인 팀장 조회(기존 lead 명령). 실패·이전 서버는 팀장 없음으로 보고 지금 규칙을 따른다.
    private func lookUpLead() async {
        let server = model.studioServerGeneration
        guard !model.confirmedAgents.isEmpty, leadLookup?.server != server else { return }
        let candidate: StudioLeadCandidate
        do {
            candidate = try await client.lead().map { .profile($0.profile) } ?? .none
        } catch {
            candidate = .none
        }
        guard !Task.isCancelled, server == model.studioServerGeneration else { return }
        leadLookup = StudioLeadLookup(server: server, candidate: candidate)
        model.reconcileStudioAssignment(lead: leadCandidate)
    }

    var body: some View {
        TopicSplit(title: "개발팀장", selection: selection, topicWidth: $topicWidth, chatWidth: $chatWidth) {
            content()
        } chat: {
            StudioWorkspaceChat(model: model, workspace: workspace, push: push, hire: hire, leadProfile: leadProfile)
        }
        .onAppear { workspace.visible = true }
        .onDisappear { workspace.visible = false }
        // 일반 채팅의 "개발실에 맡기기" 초안: 담당·목록을 맞춘 뒤 새 프로젝트 입력창에 넣는다(보내지 않는다).
        .onChange(of: workspace.inbox.draft) { _, draft in
            if draft != nil { receiveInbox() }
        }
        .onChange(of: model.confirmedAgents, initial: true) {
            workspace.agents = model.confirmedAgents
            model.reconcileStudioAssignment(lead: leadCandidate)
        }
        .onChange(of: model.studioServerGeneration) { model.reconcileStudioAssignment(lead: leadCandidate) }
        .task(id: leadLookupKey) { await lookUpLead() }
        // 팀장을 바꾸면 조회 결과도 새 팀장이다(고정 표시가 옮겨 간다).
        .onChange(of: workspace.pinned) { _, pin in
            if let pin { leadLookup = StudioLeadLookup(server: model.studioServerGeneration, candidate: .profile(pin.lead.profile)) }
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
                await poll()
            }
        }
    }

    /// 첫 조회에서 DB 번호를 확인하지 못해 남겨 둔 인용도 다시 받는다.
    func poll() async {
        await workspace.tick()
        if !Task.isCancelled, workspace.inbox.draft != nil { receiveInbox() }
    }

    /// 팀장이 있으면 먼저 담당을 팀장으로 바꾸고(바뀐 뒤 다시 불림), 바꿀 수 없으면 지금 담당의 새 프로젝트에 넣는다.
    private func receiveInbox() {
        guard let profile = workspace.receiveInbox() else { return }
        let before = model.studioAssignment.profile
        model.studioAssignment.assign(profile)
        if model.studioAssignment.profile == before { _ = workspace.receiveInbox(allowSwitch: false) }
    }
}

/// 오른쪽 채팅 칸: 위 Push 하나, 세션 탭 줄, 진행 기록, 입력창 바로 위 오른쪽 완료 처리·보관, 공통 입력창.
struct StudioWorkspaceChat: View {
    @ObservedObject var model: AgentSettingsModel
    let workspace: StudioWorkspaceModel
    let push: any PushReviewClient
    var hire: AgentHireModel? = nil
    /// 이 서버의 개발팀장. 담당이 팀장이면 이름 옆에 고정 표시가 선다.
    var leadProfile: String? = nil
    /// 헤드 채팅 카드 안에 들어간 화면인가. 담당은 leadProfile로 고정이고 `model.studioAssignment`를 읽지도 쓰지도 않는다.
    /// 담당 바꾸기·팀장 고정·고용·새 주제 조작·보관과 자체 카드 바탕이 없고, 나머지는 개발실과 같다.
    var hosted: Bool = false
    var flightLink: DevLink? = nil
    @Local private var pendingDeveloper: String? = nil
    @Local private var requestedHire = false
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if hosted {
                hostedHeader
                Divider()
            } else {
                header.padding(12)
                Divider()
                // 주제(작업 공간)의 세션 탭. 이전 서버이거나 탭이 하나뿐이고 새 탭을 만들 수 없으면 없다.
                if workspace.showsTabs {
                    StudioTabBar(workspace: workspace)
                    Divider()
                }
            }
            if workspace.readinessNotice != nil {
                StudioReadinessNotice(workspace: workspace)
                Divider()
            }
            // 팀장이 없으면 직원 선택·고용을 권하는 작은 안내. 개발 준비가 안 됐어도 보인다.
            if !hosted, workspace.leadSetup != .hidden {
                StudioLeadSetupNotice(workspace: workspace,
                                      hire: hire == nil ? nil : { beginHire() },
                                      designated: { talk(to: $0) })
                Divider()
            }
            if hosted, let flightLink, let job = workspace.flightJob(for: flightLink) {
                StudioFlightLog(workspace: workspace, job: job, link: flightLink, rows: workspace.flightEntries,
                                loaded: workspace.hasReadTimeline, failure: workspace.statusError)
                    .id(job.jobID)
            } else {
                if workspace.otherTab == nil, let job = workspace.paseoJob {
                    StudioPaseoFlowHeader(job: job, evidence: workspace.currentModelEvidence)
                    Divider()
                }
                StudioTimelineView(workspace: workspace)
            }
            Divider()
            controls.padding(12)
        }
        .foregroundStyle(palette.cardInk)
        .modifier(StudioChatCard(hosted: hosted))
        .sheet(item: Binding(get: { workspace.reviewing }, set: { workspace.reviewing = $0 })) { job in
            StudioPushReviewView(job: job, client: push, openDevices: { model.openStudioDevices() }, close: {
                workspace.reviewing = nil
                Task { await workspace.refreshStatus() }
            }, hold: { workspace.roomReadBlocker })
        }
        .background {
            if !hosted, let hire {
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
        .modifier(StudioPinAlert(workspace: workspace, hasLead: leadProfile != nil, hosted: hosted))
        .modifier(StudioArchiveAlert(workspace: workspace, hosted: hosted))
        // 팀장 고정이 성공하면 담당도 새 팀장으로 바꾼다(보내지 않은 글이 있으면 위 확인을 거친다).
        .onChange(of: workspace.pinned) { _, pin in
            if let pin { talk(to: pin.lead) }
        }
    }

    private var developerName: String {
        let profile = model.studioAssignment.profile
        return model.confirmedAgents.first { $0.profile == profile }?.displayName ?? "개발 담당 선택"
    }

    /// 담당이 이 서버의 개발팀장인가.
    private var pinned: Bool {
        guard let profile = model.studioAssignment.profile else { return false }
        return profile == leadProfile
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let profile = model.studioAssignment.profile {
                AvatarView(profile: profile, name: developerName, size: 28)
            }
            Menu {
                ForEach(model.agents) { agent in
                    Button(agent.displayName + (agent.profile == leadProfile ? StudioWorkspaceModel.pinSuffix : "")) {
                        chooseDeveloper(agent.profile)
                    }
                }
                Divider()
                Menu("개발팀장으로 고정") {
                    ForEach(model.agents) { agent in
                        Button {
                            if agent.profile != leadProfile { workspace.requestPin(agent.profile) }
                        } label: {
                            if agent.profile == leadProfile {
                                Label(agent.displayName, systemImage: "checkmark")
                            } else {
                                Text(agent.displayName)
                            }
                        }
                        .disabled(workspace.leadBusy)
                    }
                }
                .disabled(workspace.leadBusy)
            } label: {
                Text(developerName).lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(model.agents.isEmpty)
            .accessibilityLabel("개발 담당")
            .accessibilityIdentifier("studio.developer")
            if pinned {
                // 담당 이름이 길어 글자까지 들어가지 않으면 핀만 둔다. Push는 줄이지 않는다.
                ViewThatFits(in: .horizontal) {
                    leadMark
                    pinMark
                }
                .layoutPriority(1)
            }
            Spacer(minLength: 4)
            pushButton.fixedSize()
        }
    }

    /// 개발실 머리의 고정 표시: 핀과 "개발팀장" 글자. 접근성에서는 한 요소로 읽는다.
    private var leadMark: some View {
        pinLabeled(HStack(spacing: 3) {
            Image(systemName: "pin.fill")
            Text("개발팀장").lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore))
    }

    /// 핀만 있는 고정 표시: 헤드 채팅 안, 또는 개발실 머리에 글자 자리가 없을 때.
    private var pinMark: some View { pinLabeled(Image(systemName: "pin.fill")) }

    private func pinLabeled(_ mark: some View) -> some View {
        mark
            .font(.caption).foregroundStyle(palette.accent)
            .help("개발팀장으로 고정된 담당이에요")
            .accessibilityLabel("개발팀장 고정")
            .accessibilityIdentifier("studio.developer.pinned")
    }

    /// 푸시는 주 탭에만 있다.
    @ViewBuilder private var pushButton: some View {
        if workspace.otherTab == nil {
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

    /// 헤드 채팅 안의 머리: 팀장 이름 줄과 그 아래 탭 줄(오른쪽 끝 Push). 탭이 없으면 Push는 이름 줄에 선다.
    /// 좁은 칸에서도 이름·탭·Push가 한 줄에서 자리를 다투지 않게 두 줄로 쌓는다.
    private var hostedHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let leadProfile {
                    let name = workspace.leadName(leadProfile)
                    AvatarView(profile: leadProfile, name: name, size: 20)
                    Text(verbatim: name).font(.callout).lineLimit(1).truncationMode(.tail)
                        .accessibilityIdentifier("studio.developer")
                    pinMark
                }
                Spacer(minLength: 4)
                if !workspace.showsTabs { pushButton.fixedSize() }
            }
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, workspace.showsTabs ? 0 : 8)
            if workspace.showsTabs {
                HStack(spacing: 0) {
                    StudioTabBar(workspace: workspace)
                    pushButton.fixedSize().padding(.trailing, 12)
                }
            }
        }
        .controlSize(.small)
    }

    /// 헤드 채팅 안에서는 담당을 바꾸지 않는다. 팀장 고정·고용·팀장 안내가 모두 이 길로 담당을 쓴다.
    private func chooseDeveloper(_ profile: String) {
        guard !hosted, profile != model.studioAssignment.profile else { return }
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
            // 세션이 기다리는 질문·권한 요청은 입력창 바로 위에 쌓인다(Paseo 작업만). 다른 탭은 그 세션의 요청이다.
            if workspace.otherTab != nil {
                if !workspace.visibleTabQuestions.isEmpty { StudioTabQuestions(workspace: workspace) }
            } else if let job = workspace.paseoJob, !job.questions.isEmpty {
                StudioPaseoQuestions(workspace: workspace, job: job)
            }
            if workspace.composingNewTab { StudioNewTabNotice(workspace: workspace) }
            // 파일 범위는 새 칸이 아니라 입력창 위 이 자리에만 보인다(격리 작업만).
            if workspace.scopeDisplay != nil { StudioScopeCard(workspace: workspace) }
            if let error = workspace.error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let notice = workspace.notice {
                Text(notice).font(.caption).foregroundStyle(palette.dim)
            }
            HStack(spacing: 8) {
                if !hosted, let draft = workspace.selectedDraft { draftControls(draft) }
                Spacer(minLength: 0)
                if workspace.canResume {
                    Button("재개", systemImage: "play.fill") { Task { await workspace.resume() } }
                        .accessibilityIdentifier("studio.topic.resume")
                }
                completion
                if !hosted { archive }
            }
            .font(.caption).controlSize(.small)
            Group {
                // 대화 모드도 같은 공통 입력창이고, 모델·추론·권한 칩만 고를 수 없다.
                if workspace.chatMode {
                    StudioChatComposer(workspace: workspace)
                } else if workspace.composingNewTab || workspace.otherTab != nil {
                    // 다른 탭·새 탭은 글만 보낸다(그 세션 설정 그대로).
                    StudioTabComposer(workspace: workspace)
                } else if workspace.paseoJob != nil {
                    // Paseo 작업은 권한 칩을 고르지 않는다(그 서버 Paseo 세션 설정 그대로).
                    StudioPaseoComposer(workspace: workspace)
                } else {
                    StudioAccessComposer(workspace: workspace)
                }
            }
            .id(workspace.textKey)
        }
        // grant 제안 수락 뒤: 기존 공유 라이브러리 부여 화면을 개발실 안 시트로 연다.
        .sheet(item: Binding(get: { workspace.granting }, set: { workspace.granting = $0 })) { proposal in
            StudioGrantSheet(model: model, proposal: proposal) {
                workspace.granting = nil
                Task { await workspace.refreshStatus() }
            }
            // 설정 화면을 연 적이 없으면 직원 목록이 비어 받는 직원을 찾지 못한다.
            .task { if hosted, model.agents.isEmpty { await model.loadAgents() } }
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

    private var archive: some View {
        let archived = workspace.selectedJob?.isArchived == true
        return Button(archived ? "보관 해제" : "보관 처리", systemImage: archived ? "tray.and.arrow.up" : "archivebox") {
            Task { await workspace.toggleArchive() }
        }
        .disabled(workspace.archiveBlocker != nil)
        .help(workspace.archiveBlocker ?? (archived ? "보관을 풀고 이어서 할 수 있게 해요" : "작업을 보관해요. Paseo에서도 보관돼요."))
        .accessibilityIdentifier("studio.topic.archive")
    }
}

extension StudioWorkspaceModel {
    /// 팀장의 표시 이름: 직원 목록, 고른 작업의 팀장, 목록 응답의 팀장 순서로 찾고 없으면 프로필이다.
    func leadName(_ profile: String) -> String {
        let listed = agents.filter { $0.profile == profile }.map(\.displayName)
        let served = [selectedJob?.lead, lead].compactMap { $0 }.filter { $0.profile == profile }.map(\.displayName)
        return (listed + served).first { !$0.isEmpty } ?? profile
    }
}

/// 채팅 칸의 자체 카드 바탕·모서리·바깥 여백. 헤드 채팅 카드 안에서는 그리지 않는다.
private struct StudioChatCard: ViewModifier {
    let hosted: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        if hosted {
            content
        } else {
            content
                .background(palette.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder))
                .padding(.vertical, 10)
                .padding(.trailing, 10)
        }
    }
}

/// "개발팀장으로 고정" 확인 알림. 팀장이 이미 있으면 이전 팀장 대화의 도구가 꺼진다고 알린다.
private struct StudioPinAlert: ViewModifier {
    let workspace: StudioWorkspaceModel
    let hasLead: Bool
    let hosted: Bool

    func body(content: Content) -> some View {
        let candidate = workspace.pinCandidate
        content.alert(StudioWorkspaceModel.pinTitle(candidate?.displayName ?? ""), isPresented: Binding(
            get: { !hosted && workspace.pinCandidate != nil }, set: { if !$0 { workspace.pinCandidate = nil } })) {
            Button("바꾸기") {
                if let profile = candidate?.profile { Task { await workspace.confirmPin(profile) } }
            }
            .accessibilityIdentifier("studio.pin.confirm")
            Button("취소", role: .cancel) { workspace.pinCandidate = nil }
        } message: {
            if hasLead { Text(StudioWorkspaceModel.pinWarning) }
        }
    }
}

/// 진행 중인 주제의 보관 확인 알림. 취소하면 아무것도 보내지 않는다.
private struct StudioArchiveAlert: ViewModifier {
    let workspace: StudioWorkspaceModel
    let hosted: Bool

    func body(content: Content) -> some View {
        let pending = workspace.archiveConfirmation
        content.alert("진행 중인 작업을 멈추고 보관할까요?", isPresented: Binding(
            get: { !hosted && workspace.archiveConfirmation != nil }, set: { if !$0 { workspace.cancelArchive() } })) {
            Button("멈추고 보관", role: .destructive) {
                if let pending { Task { await workspace.confirmArchive(pending) } }
            }
            Button("취소", role: .cancel) { workspace.cancelArchive() }
        } message: {
            Text("멈춘 실행은 보관 해제해도 다시 이어지지 않아요. 작업 폴더는 지우지 않아요.")
        }
    }
}

/// status의 표시용 항목만 그린다. 대화 원문·경로·자격은 서버가 넣지 않는다.
struct StudioTimelineView: View {
    let workspace: StudioWorkspaceModel
    @Environment(\.palette) private var palette

    var body: some View {
        let paseo = workspace.paseoJob
        let tab = workspace.otherTab
        let items = tab == nil ? workspace.timeline : workspace.visibleTabTimeline
        // lead 작업은 팀장 대화·진행 알림·접힌 Paseo 메시지를 합친 기록, 다른 Paseo 작업은 v8 그대로다.
        // 다른 탭은 그 세션의 기록을 Paseo 작업과 같게 그리되 흐름 카드는 없다.
        let rows: [StudioChatRow] = if tab != nil {
            StudioWorkspaceModel.paseoRows(items).filter { if case .card = $0 { false } else { true } }
        } else {
            paseo.map {
                $0.isLead ? StudioWorkspaceModel.leadRows(items) : StudioWorkspaceModel.paseoRows(items)
            } ?? []
        }
        let empty = (paseo != nil || tab != nil) ? rows.isEmpty : items.isEmpty
        let failure = workspace.statusError ?? (workspace.selectedID == nil ? workspace.listError : nil)
        StudioHistoryScroll(rows: rows, row: \.self, paged: tab == nil && paseo?.isLead == true,
                            growth: growth(items, rows),
                            position: workspace.readingPositions.position(generation: workspace.generation,
                                job: workspace.selectedID, tab: workspace.selectedTab)) { visible in
            if empty && failure == nil {
                Text(emptyText).font(.callout).foregroundStyle(palette.dim)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.top, 24)
            }
            if let job = tab == nil ? paseo : workspace.selectedJob {
                // Paseo 작업: 메시지 전문·접힌 생각·한 줄 도구 호출·흐름 카드(주 탭만).
                StudioPaseoRows(workspace: workspace, job: job, rows: Array(visible))
            } else {
                ForEach(items) { item($0) }
            }
            // 변경 요약은 주 탭에만 있다.
            if tab == nil, let changes = workspace.changes, !(changes.files.isEmpty && changes.commits.isEmpty) {
                summary(changes)
            }
        }
        .id(HistoryKey(generation: workspace.readGeneration, job: workspace.selectedID, tab: workspace.selectedTab))
        .overlay {
            if empty, let failure {
                VStack(spacing: 10) {
                    Text(failure)
                    Button("다시 읽기") {
                        Task {
                            if workspace.selectedJob == nil { await workspace.reload() }
                            else { await workspace.refreshStatus() }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !empty, let failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxHeight: .infinity)
    }

    private struct HistoryKey: Hashable {
        let generation: UUID
        let job: String?
        let tab: String?
    }

    private func growth(_ items: [StudioDevTimelineItem], _ rows: [StudioChatRow]) -> String {
        guard let last = items.last else { return "" }
        let tail = rows.last?.signature ?? ""
        let waiting = workspace.otherTab == nil ? workspace.paseoJob?.questions.count ?? 0 : workspace.visibleTabQuestions.count
        return "\(workspace.selectedTab ?? "")|\(last.seq)|\(tail)|\(waiting)"
    }

    private var emptyText: String {
        if workspace.developer == nil { return "개발 담당 직원을 고르면 작업 목록이 보여요." }
        if workspace.selectedDraft != nil {
            if workspace.talksToLead { return "첫 메시지를 보내면 개발팀장과 대화가 시작돼요." }
            return workspace.chatMode ? "첫 메시지를 보내면 개발 담당과 대화가 시작돼요." : "첫 메시지를 보내면 개발 작업이 만들어져요."
        }
        if workspace.selectedJob == nil { return "주제를 고르거나 새 프로젝트를 시작하세요." }
        return workspace.hasReadTimeline ? "아직 표시할 진행 기록이 없어요." : "대화를 읽는 중이에요."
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

import SwiftUI
import HejoCore

extension StudioReadiness {
    var limitation: String? {
        switch environment {
        case .unavailable: return "이 환경에서는 개발실의 격리 실행을 사용할 수 없어요."
        case .imageUnapproved: return "이 앱에는 승인된 개발실 이미지 정보가 없어요."
        case .available:
            if models.isEmpty && reasoningLevels.isEmpty { return "개발실에서 지원하는 모델과 추론 단계가 없어요." }
            if models.isEmpty { return "개발실에서 지원하는 모델이 없어요." }
            if reasoningLevels.isEmpty { return "개발실에서 지원하는 추론 단계가 없어요." }
            return nil
        }
    }
}

enum StudioOptionLabel {
    static func model(_ id: String, among sources: [ModelRef]) -> String {
        ModelCatalog.displayName(for: ModelRef(provider: "", id: id), among: sources)
    }
    static func reasoning(_ value: String) -> String { ReasoningName.display(value) }
}

struct StudioDevelopmentView: View {
    @ObservedObject var model: AgentSettingsModel
    private let helper = StudioHelperExecutor()
    @SettingsLocal private var room = StudioDevelopment(executor: StudioHelperExecutor())

    private struct Change {
        let name: String
        let generation: UUID
    }
    @SettingsLocal private var pending: Change?
    @SettingsLocal private var configuration: AgentConfig?
    @SettingsLocal private var preparation = UUID()
    @SettingsLocal private var assigned: AgentSettingsModel?
    @SettingsLocal private var baseline: StudioDevelopmentBase?
    @SettingsLocal private var attachments = StudioAttachments()

    private var profile: String? { model.studioAssignment.profile }
    private var generation: UUID { model.studioAssignment.generation }

    var body: some View {
        let readiness = helper.readiness
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("AI 개발실", systemImage: "sparkles").font(.headline)
                            .studioControl("settings.studio.header", "AI 개발실")
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("새 대화", systemImage: "plus") {
                            resetRoom()
                        }
                        .studioControl("settings.studio.new", "새 대화")
                    }
                    Picker("개발 담당", selection: Binding(
                        get: { profile ?? "" }, set: requestAssignment
                    )) {
                        if profile == nil { Text("담당자 선택").tag("") }
                        ForEach(model.agents) { agent in
                            Text(agent.displayName).tag(agent.profile)
                        }
                    }
                    .disabled(model.agents.isEmpty)
                    .accessibilityIdentifier("settings.studio.assignee")
                    if profile == nil {
                        Text("개발 요청을 보내려면 담당 에이전트를 선택해 주세요.").foregroundStyle(.secondary)
                    }
                }
                Divider()
                if room.stage != .idle && StudioDevelopment.safe(room.prompt) {
                    Text(verbatim: room.prompt).padding(10)
                        .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                Label("HEJO 개발실", systemImage: "sparkle").font(.headline)
                if room.stage != .unavailable || readiness.canDevelop {
                    Text(room.stage.rawValue).fontWeight(.medium)
                }
                if let reason = readiness.limitation {
                    Text("\(reason) 직원의 기본 모델 설정과는 별개로, 여기서는 기존 기능만 검색할 수 있어요.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if room.stage == .idle {
                    Text("이미 쓸 수 있는 도구부터 확인하고, 필요한 기능을 함께 만들게요.")
                    ViewThatFits(in: .horizontal) {
                        HStack { suggestions }
                        VStack(alignment: .leading) { suggestions }
                    }
                }
                ForEach(room.details.indices, id: \.self) { index in
                    Text(verbatim: room.details[index]).textSelection(.enabled)
                }
                if room.busy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Button("취소") { room.cancel() }
                    }
                } else if room.stage == .ready {
                    HStack {
                        Button(room.options.parallel ? "병렬개발 시작" : "단독개발 시작") { room.implement() }
                            .disabled(!readiness.canDevelop || room.options.mode == "read-only")
                            .buttonStyle(.borderedProminent)
                        Button("계획 수정") { room.cancel() }
                    }
                }
                Divider()
                if room.stage == .reviewed, let assigned, let baseline {
                    StudioPublishingView(model: assigned, files: room.files, baseline: baseline)
                }
                composer(readiness)
            }
            .padding(8)
        }
        .onChange(of: model.agents, initial: true) { reconcile() }
        .onChange(of: model.studioServerGeneration) { reconcile() }
        .task(id: generation) { await prepareAgent() }
        .alert("개발 담당자를 교체할까요?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { next in
            Button("교체", role: .destructive) {
                if generation == next.generation { assign(next.name) }
            }
            Button("취소", role: .cancel) { pending = nil }
        } message: { _ in
            Text("진행 중인 작업을 중단하고 초안, 첨부와 결과를 비워요. 새 담당자에게 기존 대화와 권한은 전달되지 않아요.")
        }
        .onDisappear { if room.busy { room.cancel() } }
    }

    private func reconcile() {
        let previous = generation
        model.studioAssignment.reconcile(serverID: model.studioServerGeneration.uuidString,
            profiles: model.agents.map(\.profile), preferred: model.profile)
        if previous != generation { resetRoom(changingAgent: true) }
    }

    private func requestAssignment(_ next: String) {
        guard next != profile, model.agents.contains(where: { $0.profile == next }) else { return }
        if room.stage != .idle || !room.prompt.isEmpty || !attachments.names.isEmpty {
            pending = Change(name: next, generation: generation)
        }
        else { assign(next) }
    }

    private func assign(_ next: String) {
        guard model.agents.contains(where: { $0.profile == next }), profile != next else { return }
        model.studioAssignment.assign(next)
        resetRoom(changingAgent: true)
    }

    private func resetRoom(changingAgent: Bool = false) {
        room.cancel()
        room = StudioDevelopment(executor: helper)
        if changingAgent {
            assigned = nil
            configuration = nil
        }
        attachments = StudioAttachments()
        baseline = nil
        pending = nil
        defaults()
    }

    private func prepareAgent() async {
        let token = generation
        let request = UUID()
        preparation = request
        assigned = nil
        configuration = nil
        defaults()
        guard let profile, let server = await model.studioClient()?.studioServerID,
              token == generation, !Task.isCancelled,
              let agent = model.studioAgent(profile, server: server),
              let config = await agent.studioDefaults(),
              await agent.studioClient() != nil, token == generation, request == preparation,
              !Task.isCancelled, !room.busy, room.stage != .ready else { return }
        assigned = agent
        configuration = config
        let readiness = helper.readiness
        if let id = config.model?.id, readiness.models.contains(id) { room.options.model = id }
        if let level = config.reasoning, readiness.reasoningLevels.contains(level) { room.options.reasoning = level }
    }

    private func send(_ current: StudioDevelopment) {
        guard current === room, !room.busy, room.stage != .ready, !attachments.blocked,
              let assigned, let configuration, assigned.profile == profile else { return }
        let token = generation
        baseline = nil
        current.bind(AssignedStudioExecutor(base: helper, generation: token) {
            await assigned.studioDefaults() == configuration
        })
        guard let payload = attachments.payload else { return }
        current.options.attachments = payload.isEmpty ? nil : payload
        current.search(available: helper.readiness.canDevelop) { prompt in
            let base = try? await StudioPublisher.developmentBase()
            try Task.checkCancellation()
            guard current === room, token == generation else { throw CancellationError() }
            let found = try await assigned.studioMatches(prompt, baseline: base)
            try Task.checkCancellation()
            guard current === room, token == generation else { throw CancellationError() }
            baseline = base
            return found
        }
    }

    private func defaults() {
        let readiness = helper.readiness
        if room.options.model.isEmpty { room.options.model = readiness.models.first ?? "" }
        if room.options.reasoning.isEmpty { room.options.reasoning = readiness.reasoningLevels.first ?? "" }
    }

    @ViewBuilder private var suggestions: some View {
        Button("새 도구 만들기", systemImage: "plus") { room.prompt = "새 도구 만들기 " }
        Button("스킬 만들기", systemImage: "plus") { room.prompt = "새 스킬 만들기 " }
    }

    @ViewBuilder private var reviews: some View {
        @Bindable var room = room
        Toggle("계획 검증", isOn: $room.options.planReview)
            .studioControl("settings.studio.planReview", "계획 검증")
        Toggle("결과 검증", isOn: $room.options.resultReview)
            .studioControl("settings.studio.resultReview", "결과 검증")
    }

    private func composer(_ readiness: StudioReadiness) -> some View {
        @Bindable var room = room
        return VStack(alignment: .leading, spacing: 10) {
            Group {
                Picker("개발 방식", selection: $room.options.parallel) {
                    Text("병렬개발").tag(true)
                    Text("단독개발").tag(false)
                }
                .pickerStyle(.segmented)
                .studioControl("settings.studio.parallel", "개발 방식")
                ViewThatFits(in: .horizontal) {
                    HStack {
                        reviews
                        Spacer()
                        Text("Paseo").foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading) {
                        reviews
                        Text("Paseo").foregroundStyle(.secondary)
                    }
                }
            }.disabled(room.busy || room.stage == .ready)
            if profile != nil && assigned == nil {
                Text("서버와 담당 설정이 확인될 때까지 요청을 보낼 수 없어요.").font(.caption)
            }
            if profile != nil && !room.busy && room.stage != .ready {
                Button("담당 설정 다시 확인") { Task { await prepareAgent() } }
            }
            if attachments.blocked {
                Text("검사할 수 없는 첨부를 제거해 주세요. 검증된 텍스트 파일만 전송할 수 있어요.")
                    .font(.caption).foregroundStyle(.orange)
            }
            let current = room
            StudioComposerView(room: current, models: readiness.models, reasoning: readiness.reasoningLevels,
                available: readiness.canDevelop, agents: model.agents, profile: assigned?.profile,
                preferences: model.studioPreferences, attachmentNames: attachments.names,
                onAttach: { urls in
                    if current === self.room && !current.busy && current.stage != .ready { attachments.add(urls) }
                }, onImage: { image in
                    if current === self.room && !current.busy && current.stage != .ready { attachments.add(image) }
                }, onRemove: { index in
                    if current === self.room && !current.busy && current.stage != .ready { attachments.remove(index) }
                }, onAssign: { if current === self.room { requestAssignment($0) } },
                onSend: { send(current) }, blocked: attachments.blocked)
                .id(ObjectIdentifier(current))
                .disabled(current.stage == .ready)
        }
    }
}

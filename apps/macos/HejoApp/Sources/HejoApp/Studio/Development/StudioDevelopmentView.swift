import SwiftUI

enum StudioOptionLabel {
    static func model(_ id: String) -> String { ModelCatalog.displayName(for: id) }
    static func reasoning(_ value: String) -> String { ReasoningName.display(value) }
}

struct StudioDevelopmentView: View {
    @ObservedObject var model: AgentSettingsModel
    private let helper = StudioHelperExecutor()
    @SettingsLocal private var room = StudioDevelopment(executor: StudioHelperExecutor())

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("AI 개발실", systemImage: "sparkles").font(.headline)
                            .studioControl("settings.studio.header", "AI 개발실")
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("새 대화", systemImage: "plus") {
                            room.cancel()
                            room = StudioDevelopment(executor: helper)
                            defaults()
                        }
                        .studioControl("settings.studio.new", "새 대화")
                    }
                    Text(model.profile.map { "\($0) · 도구 및 스킬 개발" } ?? "개발 요청을 보내려면 에이전트를 선택해 주세요.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                if room.stage != .idle && StudioDevelopment.safe(room.prompt) {
                    Text(verbatim: room.prompt).padding(10)
                        .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                Label("HEJO 개발실", systemImage: "sparkle").font(.headline)
                Text(room.stage.rawValue).fontWeight(.medium)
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
                            .disabled(room.options.mode == "read-only")
                            .buttonStyle(.borderedProminent)
                        Button("계획 수정") { room.cancel() }
                    }
                }
                Divider()
                if room.stage == .reviewed {
                    StudioPublishingView(model: model, files: room.files)
                }
                composer.disabled(room.busy || room.stage == .ready)
                if !helper.isAvailable || helper.models.isEmpty || helper.reasoningLevels.isEmpty {
                    Text("격리 환경과 지원 모델을 확인하기 전에는 기존 기능 검색만 사용할 수 있어요.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
        .onAppear { defaults() }
        .onDisappear { if room.busy { room.cancel() } }
    }

    private func defaults() {
        if room.options.model.isEmpty { room.options.model = helper.models.first ?? "" }
        if room.options.reasoning.isEmpty { room.options.reasoning = helper.reasoningLevels.first ?? "" }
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

    private var composer: some View {
        @Bindable var room = room
        return VStack(alignment: .leading, spacing: 10) {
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
            TextField("만들거나 연결할 도구와 스킬을 설명해 주세요", text: $room.prompt, axis: .vertical)
                .lineLimit(3...8).autocorrectionDisabled()
                .studioControl("settings.studio.prompt", "도구 및 스킬 개발 요청")
            Text("비밀번호, 인증 정보, 고객 정보는 입력하지 마세요.").font(.caption)
            Picker("개발 모델", selection: $room.options.model) {
                if helper.models.isEmpty { Text("연동 불가").tag("") }
                ForEach(helper.models, id: \.self) { Text(StudioOptionLabel.model($0)).tag($0) }
            }
            .studioControl("settings.studio.model", "개발 모델")
            Picker("추론 단계", selection: $room.options.reasoning) {
                if helper.reasoningLevels.isEmpty { Text("연동 불가").tag("") }
                ForEach(helper.reasoningLevels, id: \.self) { Text(StudioOptionLabel.reasoning($0)).tag($0) }
            }
            .studioControl("settings.studio.reasoning", "추론 단계")
            Picker("개발 권한", selection: $room.options.mode) {
                Text("읽기 전용").tag("read-only")
                Text("승인 후 실행").tag("approval")
                Text("Full Access").tag("full-access").disabled(!helper.isAvailable)
            }
            .studioControl("settings.studio.mode", "개발 권한")
            .disabled(!helper.isAvailable)
            Button("검색 후 계획 작성", systemImage: "arrow.up.circle.fill") {
                room.search(available: helper.isAvailable) { try await model.studioMatches($0) }
            }
            .buttonStyle(.borderedProminent)
            .studioControl("settings.studio.send", "개발 요청 보내기")
            .accessibilityHint("기존 기능을 검색한 뒤 계획을 작성합니다.")
            .disabled(room.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.profile == nil)
        }
    }
}

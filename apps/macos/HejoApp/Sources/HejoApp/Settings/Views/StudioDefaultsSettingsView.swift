import HejoCore
import SwiftUI

/// 설정 > 에이전트 관리 > AI 개발실의 '개발 기본값' 카드(`GET`·`PUT /studio/defaults`).
struct StudioDefaultsSettingsView: View {
    @ObservedObject private var agents: AgentSettingsModel
    @StateObject private var model: StudioDefaultsSettingsModel

    init(agents: AgentSettingsModel) {
        self.agents = agents
        _model = StateObject(wrappedValue: StudioDefaultsSettingsModel(agents: agents))
    }

    var body: some View {
        SettingsCard("개발 기본값") {
            Text("헤드에게 맡긴 개발은 이 값으로 바로 시작하고, 시작 카드에는 이 값이 먼저 골라져 있어요.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .settingsAnchor(.studioDefaults)
            if let draft = model.draft {
                method(draft)
                ForEach(StudioDefaultsRole.allCases, id: \.self) { role in
                    Divider()
                    worker(role, draft)
                }
                Divider()
                Text(status).font(.caption).foregroundStyle(.secondary)
            } else if model.busy {
                Text("모델 목록까지 불러오는 중이에요. 몇 초 걸릴 수 있어요.").foregroundStyle(.secondary)
            }
            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("새로고침") { Task { await model.load() } }
                    .studioControl("settings.studio.defaults.reload", "개발 기본값 새로고침")
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("저장") { Task { await model.save() } }
                    .disabled(!model.canSave)
                    .studioControl("settings.studio.defaults.save", "개발 기본값 저장")
            }
        }
        .disabled(model.busy)
        .task(id: agents.studioServerGeneration) { await model.load() }
    }

    private var status: String {
        if !model.changed { return "저장된 값이에요. 다음 개발부터 이 값을 써요." }
        return model.complete ? "바꾼 값이 있어요. 저장을 눌러야 적용돼요." : "아직 고르지 않은 항목이 있어요."
    }

    @ViewBuilder private func method(_ draft: StudioDevDefaults.Values) -> some View {
        Picker("진행 방식", selection: Binding(get: { draft.method }, set: { model.choose(method: $0) })) {
            ForEach(["solo", "parallel", "cross"], id: \.self) { Text(StudioFlowNames.methods[$0] ?? $0).tag($0) }
        }
        .studioControl("settings.studio.defaults.method", "진행 방식")
        note(["solo": "개발 대화 하나가 계획부터 구현까지 해요.",
              "parallel": "개발 대화가 계획하고, 하위 에이전트들이 동시에 구현해요.",
              "cross": "계획 대화와 구현 대화가 주고받으며 개발해요."][draft.method])
        if draft.method == "cross" {
            Picker("구현 방식", selection: Binding(get: { draft.build ?? "" }, set: { model.choose(build: $0) })) {
                if draft.build == nil { Text("골라 주세요").tag("") }
                ForEach(["single", "parallel"], id: \.self) { Text(StudioFlowNames.builds[$0] ?? $0).tag($0) }
            }
            .studioControl("settings.studio.defaults.build", "구현 방식")
            note(["single": "구현 대화가 직접 구현해요.",
                  "parallel": "구현 대화가 하위 에이전트들과 동시에 구현해요."][draft.build ?? ""])
        }
    }

    @ViewBuilder private func worker(_ role: StudioDefaultsRole, _ draft: StudioDevDefaults.Values) -> some View {
        let unused = draft.method == "solo" && role != .plan
        VStack(alignment: .leading, spacing: 8) {
            Text(role.title).font(.headline)
            if unused { note("단독개발은 쓰지 않아요. 정해 둔 값은 그대로 남아 있어요.") }
            Group {
                provider(role, draft)
                if let worker = draft[role], !worker.provider.isEmpty {
                    options("모델", role, "model", model.modelOptions(role), selected: worker.model) {
                        model.choose(model: $0, for: role)
                    }
                    if let thinking = worker.thinking {
                        options("추론", role, "thinking", model.thinkingOptions(role), selected: thinking) {
                            model.choose(thinking: $0, for: role)
                        }
                    }
                }
            }
            .disabled(unused)
            if !unused, let problem = model.problem(role) {
                Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 계획은 늘 Claude이고, 병렬개발은 구현도 계획과 같은 제품을 쓴다. 검증만 끌 수 있다.
    @ViewBuilder private func provider(_ role: StudioDefaultsRole, _ draft: StudioDevDefaults.Values) -> some View {
        if role == .plan || role == .implement && draft.method == "parallel" {
            HStack {
                Text("제품")
                Text(StudioFlowNames.provider(StudioDevDefaults.Values.planProvider))
            }
            .accessibilityElement(children: .combine)
            if role == .implement { note("병렬개발은 계획과 같은 제품으로 구현해요.") }
        } else {
            Picker("제품", selection: Binding(
                get: { draft[role]?.provider ?? "" },
                set: { model.choose(provider: $0.isEmpty ? nil : $0, for: role) })) {
                if role == .review { Text("검증 안 함").tag("") }
                ForEach(StudioFlowNames.providerOrder, id: \.self) { Text(StudioFlowNames.provider($0)).tag($0) }
            }
            .studioControl("settings.studio.defaults.\(role.rawValue).provider", "\(role.title) 제품")
        }
    }

    private func options(_ title: String, _ role: StudioDefaultsRole, _ id: String, _ options: [StudioDefaultsOption],
                         selected: String, choose: @escaping @MainActor (String) -> Void) -> some View {
        Picker(title, selection: Binding(get: { selected }, set: { choose($0) })) {
            ForEach(options) { Text($0.label).tag($0.id) }
        }
        .studioControl("settings.studio.defaults.\(role.rawValue).\(id)", "\(role.title) \(title)")
    }

    @ViewBuilder private func note(_ text: String?) -> some View {
        if let text {
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

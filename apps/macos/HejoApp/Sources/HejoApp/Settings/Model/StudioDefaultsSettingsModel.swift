import Foundation
import HejoCore

/// 개발 기본값에서 모델을 고르는 세 자리.
enum StudioDefaultsRole: String, CaseIterable {
    case plan, implement, review

    var title: String {
        switch self {
        case .plan: "계획"
        case .implement: "구현"
        case .review: "검증"
        }
    }
}

struct StudioDefaultsOption: Identifiable, Equatable {
    let id, label: String
}

extension StudioDevDefaults.Values {
    /// 계획은 제공자가 Claude로 고정이라 값에 없다.
    static let planProvider = "claude"

    subscript(role: StudioDefaultsRole) -> StudioDevWorker? {
        get {
            switch role {
            case .plan: StudioDevWorker(provider: Self.planProvider, model: plan.model, thinking: plan.thinking)
            case .implement: implement
            case .review: review
            }
        }
        set {
            switch (role, newValue) {
            case (.plan, let worker?): plan = .init(model: worker.model, thinking: worker.thinking)
            case (.implement, let worker?): implement = worker
            case (.review, let worker): review = worker
            case (_, nil): break
            }
        }
    }
}

/// 설정 > 에이전트 관리 > AI 개발실의 개발 기본값. 고르는 동안에는 `draft`만 바뀌고, 저장할 때 달라진 항목만 서버로 간다.
@MainActor
final class StudioDefaultsSettingsModel: ObservableObject {
    /// 서버에서 읽은 값과 고를 수 있는 모델 목록.
    @Published private(set) var saved: StudioDevDefaults?
    /// 화면에 보이는 값. 아직 고르지 않은 모델은 빈 글이다.
    @Published private(set) var draft: StudioDevDefaults.Values? {
        didSet { if draft != oldValue { message = nil } }
    }
    @Published private(set) var message: String?
    @Published private(set) var busy = false

    private let agents: AgentSettingsModel
    /// `saved`를 읽은 서버. 다른 서버로 바뀐 뒤에는 이 값으로 저장하지 않는다.
    private var serverID: String?
    private var request = UUID()

    init(agents: AgentSettingsModel) { self.agents = agents }

    var changed: Bool { draft != saved?.values }
    var complete: Bool {
        guard let draft, draft.method != "cross" || draft.build != nil else { return false }
        return StudioDefaultsRole.allCases.allSatisfy { draft[$0]?.model.isEmpty != true }
    }
    var canSave: Bool { !busy && changed && complete }

    func load(notice: String? = nil) async {
        let turn = begin()
        var read: StudioDevDefaults?, server: String?, problem = notice
        if let client = await agents.studioClient() {
            server = client.studioServerID
            do { read = try await client.studioDefaults(choices: true) }
            catch { problem = "개발 기본값을 불러오지 못했어요. 서버 연결과 서버의 HEJO 버전을 확인해 주세요." }
        } else {
            problem = "서버에 연결하면 개발 기본값을 정할 수 있어요."
        }
        guard turn == request else { return }
        busy = false
        saved = read
        draft = read?.values
        serverID = server
        message = problem
    }

    func save() async {
        guard canSave, let saved, let draft, let serverID else { return }
        let turn = begin()
        do {
            guard let client = await agents.studioClient(), client.studioServerID == serverID else {
                return await load(notice: "연결된 서버가 바뀌어 저장하지 않았어요. 이 서버의 값에서 다시 골라 주세요.")
            }
            let result = try await client.changeStudioDefaults(from: saved, to: draft)
            guard turn == request else { return }
            self.saved = StudioDevDefaults(values: result.values, revision: result.revision, choices: saved.choices)
            self.draft = result.values
        } catch {
            guard turn == request else { return }
            switch error {
            case HejoError.conflict:
                return await load(notice: "그사이 다른 곳에서 기본값이 바뀌었어요. 새 값을 불러왔으니 다시 골라 주세요.")
            case HejoError.invalidRequest(let reason):
                message = reason.message ?? "쓸 수 없는 값이라 저장하지 않았어요."
            case HejoError.http(status: 503, _):
                message = "지금은 모델 목록을 읽지 못해 바꿀 수 없어요. 잠시 뒤 다시 시도해 주세요."
            default:
                message = "저장됐는지 확인하지 못했어요. 새로고침해서 지금 값을 확인해 주세요."
            }
        }
        busy = false
    }

    private func begin() -> UUID {
        request = UUID()
        busy = true
        message = nil
        return request
    }

    // MARK: 고르기

    func choose(method: String) {
        guard let saved, var next = draft, next.method != method else { return }
        next.method = method
        next.build = method == "cross" ? saved.values.build : nil
        // 단독개발은 구현과 검증을 쓰지 않으니 저장된 값을 남긴다. 고르다 만 구현도 저장된 값에서 다시 시작한다.
        if method == "solo" || next.implement.model.isEmpty { next.implement = saved.values.implement }
        if method == "solo" { next.review = saved.values.review }
        draft = next
        // 병렬개발은 계획과 같은 제공자로만 구현한다.
        if method == "parallel" { choose(provider: StudioDevDefaults.Values.planProvider, for: .implement) }
    }

    func choose(build: String) { draft?.build = build }

    /// 제공자를 바꾸면 모델을 다시 고른다. 저장된 제공자로 돌아오면 저장된 모델부터 보인다. nil은 검증 끔이다.
    func choose(provider: String?, for role: StudioDefaultsRole) {
        guard draft?[role]?.provider != provider else { return }
        guard let provider else { draft?[role] = nil; return }
        let kept = saved?.values[role].flatMap { $0.provider == provider ? $0 : nil }
        draft?[role] = kept ?? StudioDevWorker(provider: provider, model: "", thinking: nil)
    }

    /// 지금 추론을 새 모델도 지원하면 그대로 두고, 아니면 그 모델의 기본값으로 바꾼다.
    func choose(model id: String, for role: StudioDefaultsRole) {
        guard let worker = draft?[role], worker.model != id,
              let row = models(worker.provider).first(where: { $0.id == id }) else { return }
        let kept = StudioFlowThinkingOptions.choices(row).first { $0.id == worker.thinking }?.id
        draft?[role] = StudioDevWorker(provider: worker.provider, model: id,
                                       thinking: kept ?? StudioFlowThinkingOptions.defaultID(row))
    }

    func choose(thinking id: String, for role: StudioDefaultsRole) {
        guard let worker = draft?[role] else { return }
        draft?[role] = StudioDevWorker(provider: worker.provider, model: worker.model, thinking: id)
    }

    // MARK: 고를 수 있는 것(서버의 실제 목록)

    private func models(_ provider: String) -> [StudioDevFlowModel] {
        saved?.choices?.first { $0.provider == provider }?.models ?? []
    }

    /// 목록을 읽지 못한 까닭, 또는 지금 값을 쓸 수 없다는 안내.
    func problem(_ role: StudioDefaultsRole) -> String? {
        guard let worker = draft?[role],
              let choice = saved?.choices?.first(where: { $0.provider == worker.provider }) else { return nil }
        if let error = choice.error { return error }
        if worker.model.isEmpty { return nil }
        guard let row = choice.models.first(where: { $0.id == worker.model }) else {
            return "지금 쓸 수 없는 모델이에요. 다른 모델을 골라 주세요."
        }
        let usable = StudioFlowThinkingOptions.choices(row).contains { $0.id == worker.thinking }
        return usable ? nil : "이 모델에서 지금 쓸 수 없는 추론이에요. 다른 추론을 골라 주세요."
    }

    func modelOptions(_ role: StudioDefaultsRole) -> [StudioDefaultsOption] {
        guard let worker = draft?[role] else { return [] }
        return Self.including(worker.model, name: worker.model.isEmpty ? "골라 주세요" : worker.model,
                              in: models(worker.provider).map { StudioDefaultsOption(id: $0.id, label: $0.label) })
    }

    func thinkingOptions(_ role: StudioDefaultsRole) -> [StudioDefaultsOption] {
        guard let worker = draft?[role], let thinking = worker.thinking else { return [] }
        return Self.including(thinking, name: thinking.isEmpty ? "추론 없음" : thinking,
                              in: StudioFlowThinkingOptions.choices(models(worker.provider).first { $0.id == worker.model })
                                  .map { StudioDefaultsOption(id: $0.id, label: $0.label) })
    }

    /// 지금 값이 목록에 없으면 다른 것으로 바꾸지 않고 그 이름 그대로 맨 앞에 보인다.
    private static func including(_ id: String, name: String, in options: [StudioDefaultsOption]) -> [StudioDefaultsOption] {
        options.contains { $0.id == id } ? options : [StudioDefaultsOption(id: id, label: name)] + options
    }
}

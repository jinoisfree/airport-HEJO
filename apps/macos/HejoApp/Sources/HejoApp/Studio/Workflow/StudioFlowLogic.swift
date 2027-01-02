import Foundation
import HejoCore
import Observation

// Paseo 개발 흐름 플러그인(role-workflow) 카드의 화면 밖 논리. 서버가 준 선택지와 플러그인의 명령 입력을 쓴다.
// 원본: client/development-start-12.tsx, executor-picker.tsx, placement-picker.tsx, follow-up-card.tsx, wait-cards.tsx,
// general-agent-card.tsx, executor-coordination-card.tsx, workflow-card.tsx와 shared/development-start.ts,
// development-start-focus.ts, executor-picker.ts, plan-review.ts, follow-up.ts, general-agent.ts, workflow-list.ts.

// MARK: - 이름

enum StudioFlowNames {
    static let methods: [String: String] = ["solo": "단독개발", "parallel": "병렬개발", "cross": "교차개발"]
    static let builds: [String: String] = ["single": "단일모델구현", "parallel": "병렬모델구현"]
    static let providers: [String: String] = ["claude": "Claude Code", "codex": "Codex"]
    /// 시작 화면 순서(codex, claude)는 플러그인 그대로다.
    static let providerOrder = ["codex", "claude"]
    static let executionModelUnknown = "실제 실행 제공자·모델·추론 미확인"
    static let placements: [String: String] = ["worktree": "별도 폴더에서 바로 시작", "wait": "앞 작업이 끝나면 시작"]
    static let methodNotes: [String: String] = [
        "solo": "이 대화가 한 모델로 끝까지 합니다",
        "parallel": "이 대화가 계획하고, 고른 모델의 하위 에이전트들이 동시에 구현합니다",
        "cross": "계획 대화와 구현 대화가 주고받습니다",
    ]
    static let buildNotes: [String: String] = [
        "single": "구현 대화가 직접 구현합니다",
        "parallel": "구현 대화가 자기와 같은 모델의 하위 에이전트로 동시에 구현합니다",
    ]
    static let reportLabels: [String: String] = [
        "plan": "실행 계획", "result": "실행 결과 · 검토 대기", "continue": "계속 진행",
        "complete": "완료", "input": "답변 필요", "note": "안내",
    ]

    static func provider(_ id: String) -> String { providers[id] ?? id }

    /// "교차개발 · 병렬모델구현", "병렬개발", …
    static func choiceLabel(_ choice: StudioDevFlowChoice) -> String {
        if choice.method == "cross", let build = choice.build, let name = builds[build] { return "교차개발 · " + name }
        return methods[choice.method] ?? choice.method
    }

    /// "Claude Code · 모델 · 추론"(general-agent.ts generalAgentLabel).
    static func workerLabel(provider: String, model: String, thinking: String?) -> String {
        let product = Self.provider(provider)
        let model = model.isEmpty ? "기존 세션 설정" : model
        let thinking = thinking.flatMap { $0.isEmpty ? nil : $0 } ?? "모델 기본값"
        return "\(product) · \(model) · \(thinking)"
    }
    static func workerLabel(_ worker: StudioDevWorker) -> String {
        workerLabel(provider: worker.provider, model: worker.model, thinking: worker.thinking)
    }

    /// 상태 줄 앞머리: 방식(단독개발·병렬개발·교차개발·브레인스토밍·방식 미정).
    static func methodLabel(_ flow: StudioDevFlow) -> String {
        if let choice = flow.start.choice { return choiceLabel(choice) }
        if let method = flow.method, let name = methods[method] { return name }
        if flow.brainstorm { return "브레인스토밍" }
        switch flow.mode {
        case "general": return "일반개발"
        case "federated": return "연합개발"
        default: return "방식 미정"
        }
    }

    /// workflow-list.ts workflowLabel에서 이 계약이 싣는 값으로 정할 수 있는 부분. 푸시 완료는 흐름의 말이 아니라 `push`로 정한다.
    static func stateLabel(_ flow: StudioDevFlow, push: StudioPushProgress) -> String {
        if flow.status == "needs_input" { return "답변 필요" }
        if flow.status == "error" { return "확인 필요" }
        if flow.status == "paused" { return "일시정지" }
        if flow.progress == "no_push" { return "완료 · 푸시 불필요" }
        if push == .checking { return "푸시 결과 확인 중" }
        if flow.progress == "pushed" || flow.status == "completed" || (flow.mode == "general" && flow.progress == "done") {
            return push == .pushed ? "푸시 완료" : "구현 완료 · 미푸시"
        }
        if flow.mode == "undecided" { return flow.brainstorm ? "논의 중" : "방식 선택 전" }
        if flow.progress == "plan" { return "계획" }
        if flow.mode == "federated" {
            return ["plan": "기획·설계", "execute": "구현", "review": "검증"][flow.phase] ?? "진행 중"
        }
        return "진행 중"
    }

    /// 상태 줄 한 줄: "방식 · 단계 · 설명". 푸시 결과를 확인하는 동안에는 흐름의 설명이 완료를 말할 수 있어 붙이지 않는다.
    static func statusLine(_ flow: StudioDevFlow, push: StudioPushProgress) -> String {
        var parts = [methodLabel(flow), stateLabel(flow, push: push)]
        let detail = flow.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty, push != .checking { parts.append(detail) }
        return parts.joined(separator: " · ")
    }
}

struct StudioModelEvidenceText {
    let execution: String
    let usage: String

    init(evidence: StudioModelEvidence) {
        if let observed = evidence.execution, observed.source == "primary_turn",
           !observed.provider.isEmpty, !observed.model.isEmpty {
            let provider = StudioFlowNames.provider(observed.provider)
            let reasoning = observed.reasoning.flatMap { $0.isEmpty ? nil : $0 } ?? "추론 미확인"
            execution = "주 실행에서 관측 · \(provider) · \(observed.model) · \(reasoning)"
        } else {
            execution = StudioFlowNames.executionModelUnknown
        }

        if let gauge = evidence.usageGauge {
            let product = StudioFlowNames.provider(gauge.product)
            let percent = gauge.remainingPercent.formatted(.number)
            usage = "\(product) 잔여 한도 \(percent)% · 관측 \(gauge.observedAt) · 초기화 \(gauge.resetsAt)"
        } else {
            usage = "구독 잔여 한도 미확인"
        }
    }
}

// MARK: - 푸시 완료의 근거

/// 화면이 말하는 푸시의 진행. 상태 줄·카드·검토 창이 이것 하나를 쓴다.
enum StudioPushProgress: Equatable, Sendable { case none, checking, pushed }

extension StudioDevJob {
    /// 푸시 완료는 서버가 원격에서 확인한 값(`pushed`)뿐이다. 보냈거나 흐름이 올렸다고 보고했으면 확인하는 중이다.
    /// 흐름의 `pushState`는 보지 않는다. 다시 연 작업에는 옛 값이 남는다.
    var pushProgress: StudioPushProgress {
        if pushed { return .pushed }
        return isCheckingPush || flow?.progress == "pushed" ? .checking : .none
    }
}

// MARK: - 추론 선택지(executor-picker.ts pickerThinking)

struct StudioFlowThinkingChoice: Equatable, Sendable {
    let id, label: String
    let isDefault: Bool
}

enum StudioFlowThinkingOptions {
    /// 모델의 모든 추론 선택지. 선택지가 없는 모델에만 빈 id "추론 없음"을 낸다.
    static func choices(_ model: StudioDevFlowModel?) -> [StudioFlowThinkingChoice] {
        guard let model else { return [] }
        if model.thinking.isEmpty { return [.init(id: "", label: "추론 없음", isDefault: true)] }
        return model.thinking.map { .init(id: $0.id, label: $0.label + ($0.isDefault ? " (기본)" : ""), isDefault: $0.isDefault) }
    }
    /// 미리 고를 기본값(pickerDefaultThinking).
    static func defaultID(_ model: StudioDevFlowModel?) -> String? {
        let all = choices(model)
        return (all.first { $0.isDefault } ?? all.first)?.id
    }
}

// MARK: - 계획 검증 선택(PlanReviewPicker)

/// flow_options what models 한 제품의 결과.
struct StudioFlowCatalog: Equatable, Sendable {
    let provider: String
    let models: [StudioDevFlowModel]
    let error: String?
    var ready: Bool { error == nil && !models.isEmpty }
}

struct StudioReviewDraft: Equatable, Sendable {
    var enabled: Bool?
    var provider: String?
    var model = ""
    var thinking: String?

    /// 검증할 수 있는 제품이 하나라도 있는지(꺼진 이유가 없고 모델이 있는 제품).
    static func available(_ providers: [StudioDevReviewProvider]?) -> Bool {
        providers?.contains { $0.reason == nil && !$0.models.isEmpty } ?? false
    }

    /// 검증 모델 상자가 다 골라졌는지. 검증 안 함은 바로 끝난다.
    func complete(_ providers: [StudioDevReviewProvider]?) -> Bool {
        if enabled == false { return true }
        guard enabled == true, let provider, let row = providers?.first(where: { $0.provider == provider }),
              row.reason == nil, let selected = row.models.first(where: { $0.id == model }), let thinking
        else { return false }
        return StudioFlowThinkingOptions.choices(selected).contains { $0.id == thinking }
    }

    /// begin_development·select_executor의 review 값. 켜져 있지 않으면 nil(JSON null).
    var worker: JSONValue {
        guard enabled == true, let provider else { return .null }
        return .object(["provider": .string(provider), "model": .string(model), "thinking": .string(thinking ?? "")])
    }
}

// MARK: - 계약 12 시작 화면(StartForm12)

struct StudioModelDraft: Equatable, Sendable {
    var provider: String
    var model: String
    /// nil은 아직 고르지 않음, ""은 추론 선택지가 없는 모델.
    var thinking: String?
}

struct StudioStartDraft: Equatable, Sendable {
    var method: String?
    var scope: String
    var build: String?
    /// 교차개발의 구현 제품, 병렬개발의 이 대화 제품.
    var provider: String?
    var model: StudioModelDraft?
    var review = StudioReviewDraft()
    var placement: String?

    init(scope: String) { self.scope = scope }

    /// 아직 시작을 고르는 중인 흐름인가(브레인스토밍 중에도 개발로 전환해 이어서 고른다).
    static func accepts(_ flow: StudioDevFlow) -> Bool {
        flow.start.choice == nil && flow.mode == "undecided" && flow.status != "completed"
    }

    var trimmedScope: String { scope.trimmingCharacters(in: .whitespacesAndNewlines) }
    var scopeTooLong: Bool { trimmedScope.count > 16000 }
    var scopeOk: Bool { !trimmedScope.isEmpty && !scopeTooLong }
    var delegated: Bool { method == "parallel" || method == "cross" }
    /// 모델 목록을 읽을 제품(단독개발은 없음).
    var activeProvider: String? { delegated ? provider : nil }

    /// 새 방식을 고르면 그 아래 선택은 모두 지운다. 적은 요청 범위는 남긴다.
    mutating func choose(_ value: String?) {
        method = value; build = nil; provider = nil; model = nil; review = StudioReviewDraft(); placement = nil
    }
    mutating func chooseProvider(_ value: String) {
        guard value != provider else { return }
        provider = value; model = nil
    }

    private func current(_ catalog: StudioFlowCatalog?) -> StudioFlowCatalog? {
        guard let catalog, catalog.provider == activeProvider else { return nil }
        return catalog
    }
    /// 고른 모델이 지금 목록의 행이면 그 행.
    func listed(_ catalog: StudioFlowCatalog?) -> StudioDevFlowModel? {
        guard let model, model.provider == activeProvider, let current = current(catalog), current.error == nil else { return nil }
        return current.models.first { $0.id == model.model }
    }
    func modelValid(_ catalog: StudioFlowCatalog?) -> Bool {
        guard let thinking = model?.thinking else { return false }
        return StudioFlowThinkingOptions.choices(listed(catalog)).contains { $0.id == thinking }
    }

    /// 위 상자(진행 방식·구현 방식·구현 모델·검증)가 다 골라졌는지.
    func before(_ catalog: StudioFlowCatalog?, _ reviews: [StudioDevReviewProvider]?) -> Bool {
        guard method != nil, scopeOk else { return false }
        if method == "solo" { return true }
        return modelValid(catalog) && review.complete(reviews) && (method != "cross" || build != nil)
    }
    func ready(_ catalog: StudioFlowCatalog?, _ reviews: [StudioDevReviewProvider]?) -> Bool {
        before(catalog, reviews) && (method != "cross" || placement != nil)
    }

    /// '개발 시작' 전에 남은 상자 이름(startMissing12).
    func missing(_ catalog: StudioFlowCatalog?, _ reviews: [StudioDevReviewProvider]?) -> [String] {
        var out: [String] = []
        if method == nil { out.append("진행 방식") }
        if !scopeOk { out.append("요청 범위") }
        guard let method, method != "solo" else { return out }
        if method == "cross" && build == nil { out.append("구현 방식") }
        if method == "parallel" && provider == nil { out.append("구현 제품") }
        if provider == nil || !(current(catalog)?.ready ?? false) || !modelValid(catalog) { out.append("구현 모델") }
        if review.enabled == nil { out.append("검증") }
        else if !review.complete(reviews) { out.append("검증 모델") }
        if method == "cross" && placement == nil { out.append("다른 작업과 겹칠 때") }
        return out
    }

    /// begin_development 입력(플러그인 startChoiceSchema에서 version·requestId를 뺀 것). 준비되지 않았으면 nil.
    func input(_ catalog: StudioFlowCatalog?, _ reviews: [StudioDevReviewProvider]?) -> [String: JSONValue]? {
        guard let method, ready(catalog, reviews) else { return nil }
        var picked: JSONValue = .null
        if delegated, let model, modelValid(catalog) {
            picked = .object(["provider": .string(model.provider), "model": .string(model.model), "thinking": .string(model.thinking ?? "")])
        }
        return [
            "method": .string(method),
            "build": method == "cross" ? (build.map(JSONValue.string) ?? .null) : .null,
            "model": picked,
            "review": delegated ? review.worker : .null,
            "placement": .string(method == "cross" ? (placement ?? "wait") : "wait"),
            "scope": .string(trimmedScope),
        ]
    }

    /// 시작 화면의 처음 값. 개발 기본값에서만 오고, 기본값이 없으면 사용자가 방식부터 고른다.
    /// 기본값에 없는 '다른 작업과 겹칠 때'는 비워 둔다. 지금 목록에 없는 모델·추론은 고른 것으로 치지 않는다(modelValid, complete).
    static func initial(scope: String, defaults: StudioDevDefaults.Values?) -> StudioStartDraft {
        var draft = StudioStartDraft(scope: scope)
        guard let defaults else { return draft }
        draft.method = defaults.method
        guard draft.delegated else { return draft }
        let implement = defaults.implement, review = defaults.review
        draft.build = defaults.build
        draft.provider = implement.provider
        draft.model = StudioModelDraft(provider: implement.provider, model: implement.model, thinking: implement.thinking)
        draft.review = StudioReviewDraft(enabled: review != nil, provider: review?.provider, model: review?.model ?? "",
                                         thinking: review?.thinking)
        return draft
    }

    /// 병렬개발에서 이 대화의 제품을 짐작한다(세션 모델 이름으로만). 모르면 nil이고 사용자가 고른다.
    static func guessProvider(model: String?) -> String? {
        guard let id = model?.lowercased(), !id.isEmpty else { return nil }
        if ["claude", "opus", "sonnet", "haiku"].contains(where: id.contains) { return "claude" }
        if ["gpt", "codex"].contains(where: id.contains) || id.hasPrefix("o3") || id.hasPrefix("o4") { return "codex" }
        return nil
    }
}

// MARK: - 저장된 시작 선택의 검증 진행(Started12)

enum StudioPlanReviewLogic {
    private static let stages = [
        "off": "검증 안 함", "waiting_choice": "검증 설정 필요", "reviewing": "검증 중", "revising": "계획 담당이 반영 중",
        "passed": "통과", "limit": "횟수 소진", "unverified_approved": "통과 없이 승인", "done": "구현에 넘김",
    ]
    private static let outcomes = ["passed": "통과", "unverified_approved": "통과 없이 승인", "off": "검증 안 함"]
    /// 이 단계 뒤에는 건너뛸 검증이 없다.
    static let unskippable = ["done", "off", "unverified_approved"]

    /// plan-review.ts reviewProgress에서 이 계약이 싣는 값(기록 파일 경로·차단 지적 수 제외).
    static func progress(_ review: StudioDevFlowPlanReview, selection: StudioDevFlowSelection?, hasPlan: Bool) -> String {
        var stage = stages[review.stage] ?? review.stage
        var guidance = ""
        if review.stage == "waiting_choice" {
            if selection?.enabled == false { stage = "검증 안 함" }
            else if selection?.enabled == true && selection?.stage == "ready" {
                stage = hasPlan ? "검증 시작 대기" : "첫 계획 기다리는 중"
                if !hasPlan { guidance = " · 검증 설정이 저장되었습니다. 계획 담당이 첫 계획을 제출하면 자동으로 검증합니다." }
            }
        }
        let verdict: String
        switch review.verdict {
        case nil: verdict = "아직 없음"
        case "APPROVED"?: verdict = "통과"
        default: verdict = "고칠 점 있음"
        }
        let outcome = review.outcome.flatMap { outcomes[$0] } ?? "아직 없음"
        return "검증 \(review.round)/\(review.maxRounds)회 · \(stage) · 판정: \(verdict)\(guidance)\n최종 결과: \(outcome)"
    }

    /// 계획 검증을 켠 교차·병렬 선택에서만 진행을 보인다.
    static func review(_ flow: StudioDevFlow, choice: StudioDevFlowChoice) -> StudioDevFlowPlanReview? {
        choice.method != "solo" && choice.review != nil ? flow.planReview : nil
    }
    static func open(_ flow: StudioDevFlow) -> Bool { flow.status != "completed" }
    /// '검증 건너뛰기'를 낼 수 있는지.
    static func skippable(_ flow: StudioDevFlow, choice: StudioDevFlowChoice) -> Bool {
        guard let review = review(flow, choice: choice), open(flow) else { return false }
        return !unskippable.contains(review.stage) && review.stage != "passed"
    }
    /// 횟수를 다 썼거나 확정하지 못해 멈춘 상태.
    static func limit(_ flow: StudioDevFlow) -> Bool { flow.planReview?.stage == "limit" && open(flow) }

    /// select_plan_review 입력. kind는 extra, unverified, renew, skip.
    static func input(kind: String, held: StudioDevFlowHeld?) -> [String: JSONValue] {
        var input: [String: JSONValue] = ["enabled": .bool(true), kind: .bool(true)]
        if let held { input["holdId"] = .number(Double(held.id)) }
        return input
    }
}

// MARK: - 이전 계약의 구현 담당 선택(SinglePicker)

struct StudioExecutorDraft: Equatable, Sendable {
    var provider: String
    var model = ""
    var thinking: String?
    var placement: String?
    var review = StudioReviewDraft()

    init(selection: StudioDevFlowSelection?, reviewSelection: StudioDevFlowSelection?) {
        provider = selection?.provider ?? "codex"
        model = selection?.model ?? ""
        thinking = model.isEmpty ? nil : selection?.thinking
        review = StudioReviewDraft(enabled: reviewSelection?.enabled, provider: reviewSelection?.provider,
                                   model: reviewSelection?.model ?? "", thinking: reviewSelection?.thinking)
    }

    func listed(_ catalog: StudioFlowCatalog?) -> StudioDevFlowModel? {
        guard let catalog, catalog.provider == provider, catalog.ready else { return nil }
        return catalog.models.first { $0.id == model }
    }

    func modelValid(_ catalog: StudioFlowCatalog?) -> Bool {
        guard let selected = listed(catalog), let thinking else { return false }
        return StudioFlowThinkingOptions.choices(selected).contains { $0.id == thinking }
    }

    /// 실행자 선택 카드를 그리는 흐름인가. 계약 11 이상은 시작 화면이 정한다.
    static func accepts(_ flow: StudioDevFlow) -> Bool {
        flow.contract < 11 && flow.mode == "federated" && flow.status != "completed"
    }

    /// 보관했던 초안의 모델이 지금 목록에 없으면 모델·추론을, 추론만 없으면 추론을 비워 다시 고르게 한다.
    /// 흐름에 저장된 선택(selection)과 같은 모델은 지금처럼 그대로 둔다.
    func fitted(_ catalog: StudioFlowCatalog?, selection: StudioDevFlowSelection?) -> StudioExecutorDraft {
        guard let catalog, catalog.ready, catalog.provider == provider, !model.isEmpty,
              provider != selection?.provider || model != selection?.model else { return self }
        var next = self
        guard let row = catalog.models.first(where: { $0.id == model }) else {
            next.model = ""; next.thinking = nil
            return next
        }
        if !StudioFlowThinkingOptions.choices(row).contains(where: { $0.id == thinking }) { next.thinking = nil }
        return next
    }

    /// 계약 7 이상은 '검증 통과 시 구현 시작' 한 버튼으로 검증·배치를 함께 보낸다.
    static func startCard(_ flow: StudioDevFlow) -> Bool { flow.contract >= 7 }
    static let reviewLocked = ["reviewing", "revising", "passed", "limit", "unverified_approved", "done"]

    /// 먼저 고를 것(startChooses·pickerBlockers).
    func chooses(_ flow: StudioDevFlow, reviews: [StudioDevReviewProvider]?) -> [String] {
        var out: [String] = []
        let stage = flow.planReview?.stage ?? ""
        if Self.startCard(flow) && !Self.reviewLocked.contains(stage) {
            if review.enabled == nil { out.append("계획 검증 받을지") }
            else if review.enabled == true && !review.complete(reviews) { out.append("검증할 AI(제품·모델·추론)") }
        }
        if Self.startCard(flow) && stage == "limit" { out.append("검증 횟수 소진 — '검증 통과 없이 구현' 또는 '검증 1회 더'") }
        if model.isEmpty { out.append("구현 모델") } else if thinking == nil { out.append("구현 추론 수준") }
        if Self.startCard(flow) && placement == nil { out.append("다른 작업과 겹칠 때 방법") }
        return out
    }

    /// select_executor 입력(플러그인 selectExecutor 입력에서 id를 뺀 것).
    func input(_ flow: StudioDevFlow, unverified: Bool = false) -> [String: JSONValue] {
        var input: [String: JSONValue] = ["provider": .string(provider), "model": .string(model), "thinking": .string(thinking ?? "")]
        if let held = flow.held { input["holdId"] = .number(Double(held.id)) }
        if unverified { input["unverified"] = .bool(true); return input }
        if Self.startCard(flow) {
            input["start"] = .bool(true)
            input["placement"] = placement.map(JSONValue.string) ?? .null
            let locked = Self.reviewLocked.contains(flow.planReview?.stage ?? "")
            if !locked, let enabled = review.enabled {
                var value: [String: JSONValue] = ["enabled": .bool(enabled)]
                if enabled {
                    value["provider"] = .string(review.provider ?? ""); value["model"] = .string(review.model)
                    value["thinking"] = .string(review.thinking ?? "")
                }
                input["review"] = .object(value)
            }
        }
        return input
    }
}

// MARK: - 후속 계획 검토(FollowUpCard·FollowUpWaitCard)

struct StudioFollowUpPin: Equatable, Sendable {
    let generation: Int
    let stage, hash: String

    init?(data: [String: JSONValue]) {
        guard let generation = data["generation"]?.flowInt, let stage = data["stage"]?.stringValue else { return nil }
        self.generation = generation; self.stage = stage; hash = data["hash"]?.stringValue ?? ""
    }

    func matches(_ view: StudioDevFlowFollowUp?) -> Bool {
        guard let view else { return false }
        return view.generation == generation && view.stage == stage && view.hash == hash
    }
}

enum StudioFollowUpLogic {
    struct Button: Equatable, Sendable { let label, action: String; let bold: Bool }

    static let skipWarning = "검증하지 않은 계획을 구현 담당에게 전달합니다. 미검증으로 기록됩니다. 범위가 바뀌었으면 승인을 한 번 더 묻습니다."
    static let blockedPrefix = "검토자가 차단한 계획입니다."
    static let waitingText = "계획 담당의 새 계획을 기다리는 중입니다. 계획 담당 대화에서 보완 계획을 내게 하거나 아래에서 고르세요."
    private static let offered: [String: (String, String)] = [
        "scope": ("이 변경 승인", "approve"), "limit": ("검증 1회 더", "extra"), "blocked": ("다시 시도", "retry"),
    ]
    static let ended = [
        "delivered": "후속 계획이 구현 담당에게 전달됐습니다.",
        "canceled": "후속 계획 검토가 취소됐습니다.",
        "expired": "후속 계획 검토가 만료됐습니다.",
    ]

    static func title(_ view: StudioDevFlowFollowUp) -> String {
        "후속 계획 검토 · 세대 \(view.generation) · \(view.round)/\(view.maxRounds)회" + (view.hash.isEmpty ? "" : " · " + String(view.hash.prefix(12)))
    }

    /// 확인 없이 바로 보내는 버튼들(검증 없이 전달은 확인을 거치므로 skippable로 따로 본다).
    static func buttons(_ view: StudioDevFlowFollowUp) -> [Button] {
        var out: [Button] = []
        let offer = offered[view.stage]
        if let offer { out.append(.init(label: offer.0, action: offer.1, bold: true)) }
        if view.stage == "scope" { out.append(.init(label: "거절", action: "reject", bold: false)) }
        if view.waiting && offer?.1 != "retry" { out.append(.init(label: "다시 시도", action: "retry", bold: offer == nil)) }
        if view.renewable { out.append(.init(label: "새 검증 대화로 다시", action: "renew", bold: false)) }
        if !["delivered", "canceled", "expired"].contains(view.stage) { out.append(.init(label: "검토 취소", action: "cancel", bold: false)) }
        return out
    }

    /// 카드의 대기가 끝났을 때의 한 줄.
    static func result(_ flow: StudioDevFlow?, pin: StudioFollowUpPin?) -> String? {
        guard let flow else { return "작업을 찾을 수 없습니다." }
        guard let view = flow.followUp else { return "후속 계획 검토가 끝났습니다." }
        if let pin, pin.matches(view) { return nil }
        return ended[view.stage] ?? "이 카드의 대기는 끝났습니다(현재 세대 \(view.generation)). 최신 카드나 자동 작업 화면에서 확인하세요."
    }

    /// follow_up 입력. expect는 카드가 걸린 대기다.
    static func input(action: String, pin: StudioFollowUpPin) -> [String: JSONValue] {
        ["action": .string(action),
         "expect": .object(["generation": .number(Double(pin.generation)), "stage": .string(pin.stage), "hash": .string(pin.hash)])]
    }
}

// MARK: - 카드 data 읽기

struct StudioFlowReport: Equatable, Sendable {
    let status, summary, next: String
    let checks: [String]

    init(data: [String: JSONValue]) {
        status = data["status"]?.stringValue ?? "note"
        summary = data["summary"]?.stringValue ?? ""
        next = data["next"]?.stringValue ?? ""
        if case .array(let rows)? = data["checks"] { checks = rows.compactMap(\.stringValue) } else { checks = [] }
    }

    var label: String { StudioFlowNames.reportLabels[status] ?? "안내" }
    /// 카드에 바로 보이는 검증 요약(처음 세 건).
    var checksPreview: String? {
        guard !checks.isEmpty else { return nil }
        var text = "검증 \(checks.count)건\n" + checks.prefix(3).joined(separator: "\n")
        if checks.count > 3 { text += "\n나머지 검증은 상세에서 확인" }
        return text
    }
}

struct StudioGeneralAgentCard: Equatable, Sendable {
    let choice: String
    let planner: String?
    let message: String

    init(data: [String: JSONValue]) {
        choice = Self.label(data["choice"]) ?? "미확인"
        planner = Self.label(data["planner"])
        message = data["message"]?.stringValue ?? ""
    }

    private static func label(_ value: JSONValue?) -> String? {
        guard let value, case .object = value, let provider = value["provider"]?.stringValue else { return value?.stringValue }
        return StudioFlowNames.workerLabel(provider: provider, model: value["model"]?.stringValue ?? "", thinking: value["thinking"]?.stringValue)
    }

    var lines: [String] {
        var out: [String] = []
        if let planner { out.append("기획·설계·검증 설정 · " + planner) }
        out.append((planner == nil ? "일반개발 설정" : "구현 설정") + " · " + choice)
        return out
    }
}

struct StudioPlacementCard: Equatable, Sendable {
    let number: Int?
    let title: String
    init(data: [String: JSONValue]) {
        number = data["number"]?.flowInt
        title = data["title"]?.stringValue ?? ""
    }
    var head: String { number.map { "#\($0)" } ?? "앞" }
}

// MARK: - 질문 답(AskUserQuestion 모양)

struct StudioQuestionDraft: Equatable, Sendable {
    static let otherLabel = "기타"
    /// 질문 순서대로 고른 label.
    var picked: [Set<String>]
    var other: [String]

    init(count: Int) { picked = Array(repeating: [], count: count); other = Array(repeating: "", count: count) }

    mutating func toggle(_ index: Int, label: String, multi: Bool) {
        guard picked.indices.contains(index) else { return }
        if multi {
            if picked[index].contains(label) { picked[index].remove(label) } else { picked[index].insert(label) }
        } else {
            picked[index] = picked[index] == [label] ? [] : [label]
        }
    }

    /// 한 질문의 답. 고른 label을 선택지 순서로, 기타는 적은 글로 잇는다. 비면 nil.
    func answer(_ index: Int, _ question: StudioDevQuestion) -> String? {
        guard picked.indices.contains(index) else { return nil }
        var parts = question.options.map(\.label).filter { picked[index].contains($0) && $0 != Self.otherLabel }
        if picked[index].contains(Self.otherLabel) {
            let text = other[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }
            parts.append(text)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// 계약 question의 answers(질문 문장 → 답). 답하지 않은 질문이 있으면 nil.
    func answers(_ questions: [StudioDevQuestion]) -> [String: String]? {
        var out: [String: String] = [:]
        for (index, question) in questions.enumerated() {
            guard let answer = answer(index, question) else { return nil }
            out[question.question] = answer
        }
        return out.isEmpty ? nil : out
    }
}

enum StudioQuestionNames {
    static func title(_ request: StudioDevQuestionRequest) -> String {
        if let title = request.title, !title.isEmpty { return title }
        switch request.kind {
        case "question": return "질문"
        case "tool": return "도구 사용 권한"
        case "plan": return "계획 승인"
        case "mode": return "모드 전환"
        default: return "확인 요청"
        }
    }
}

// MARK: - 개발팀장(계약 "개발팀장과 외주")

enum StudioLeadNames {
    /// job.attention 값의 이름. 모르는 값은 nil(그리지 않는다).
    static let attentions: [String: String] = [
        "start": "시작 선택 필요", "question": "질문 답변 필요", "review": "검토 선택 필요", "push": "푸시 승인 대기",
    ]
    static func attention(_ value: String?) -> String? { value.flatMap { attentions[$0] } }
}

/// 팀장 제안 카드의 화면 밖 논리. 카드는 수락·닫기만 보내고, 등록·부여는 기존 화면이 사용자 동의로 한다.
enum StudioProposalLogic {
    struct Detail: Equatable, Sendable { let label, value: String }

    /// 카드 data.proposal_id로 job.proposals에서 찾는다. 없으면 nil.
    static func find(_ card: StudioDevCard, in job: StudioDevJob) -> StudioDevProposal? {
        guard let id = card.data["proposal_id"]?.stringValue, !id.isEmpty else { return nil }
        return job.proposals.first { $0.id == id }
    }

    static func kindLabel(_ proposal: StudioDevProposal) -> String {
        switch proposal.kind {
        case "grant": return "등록·부여 제안"
        case "trial": return "시험 과제 제안"
        default: return "제안"
        }
    }

    /// 보여 줄 내용(비어 있는 값은 뺀다).
    static func details(_ proposal: StudioDevProposal) -> [Detail] {
        let keys: [(String, String)]
        switch proposal.kind {
        case "grant": keys = [("beneficiary", "받는 직원"), ("target", "대상"), ("summary", "요약")]
        case "trial": keys = [("beneficiary", "받는 직원"), ("task", "과제")]
        default: keys = []
        }
        return keys.compactMap { key, label in
            guard let value = proposal.data[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return Detail(label: label, value: value)
        }
    }

    /// 열린 제안의 수락 버튼 이름. 모르는 종류는 수락할 수 없다(닫기만).
    static func acceptLabel(_ proposal: StudioDevProposal) -> String? {
        guard proposal.isOpen else { return nil }
        switch proposal.kind {
        case "grant": return "등록·부여 진행"
        case "trial": return "시험 과제 보내기"
        default: return nil
        }
    }

    /// 끝난 제안의 한 줄. 열린 제안은 nil.
    static func stateLine(_ proposal: StudioDevProposal) -> String? {
        switch proposal.state {
        case "open": return nil
        case "accepted":
            switch proposal.kind {
            case "grant": return "수락함 · 등록·부여는 등록·부여 화면에서 진행해요."
            case "trial": return "수락함 · 시험 과제를 보냈어요. 답은 팀장 대화로 전해져요."
            default: return "수락함"
            }
        case "dismissed": return "닫은 제안"
        default: return "처리된 제안"
        }
    }
}

// MARK: - 카드의 쓰다 만 입력

/// 쓰다 만 카드 입력의 자리. 작업과 카드를 함께 가려 다른 작업·다른 카드의 초안과 섞이지 않는다.
struct StudioCardDraftKey: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case start, executor, question }
    let job: String
    let kind: Kind
    /// 카드 항목 id. 질문은 요청 id다.
    let card: String
    /// 시작·실행자 카드의 흐름 id.
    var workflow: String?
    /// 질문이 뜬 탭. 주 탭은 nil이다.
    var tab: String?
}

/// 카드 뷰가 내려가도 남는 초안함. 개발실 모델이 하나씩 들고, 메모리에만 있다.
/// 연결을 관리하는 화면은 비어 있는지만 관찰한다. 개별 초안은 카드가 올라올 때 읽고 입력 중에는 그 카드가 그린다.
@MainActor
@Observable
final class StudioCardDrafts {
    @ObservationIgnored private var values: [StudioCardDraftKey: Any] = [:] {
        didSet {
            if oldValue.isEmpty != values.isEmpty { isEmpty = values.isEmpty }
        }
    }
    private(set) var isEmpty = true

    func value<Draft>(_ key: StudioCardDraftKey?, as type: Draft.Type) -> Draft? {
        guard let key else { return nil }
        return values[key] as? Draft
    }

    func keep<Draft>(_ draft: Draft, for key: StudioCardDraftKey?) {
        if let key { values[key] = draft }
    }

    /// 같은 요청 id가 여러 탭에 있을 수 있으므로 처리한 카드의 초안만 지운다.
    func clear(_ key: StudioCardDraftKey?) {
        guard let key else { return }
        values[key] = nil
    }

    func clear(job: String) { drop(job) { _ in true } }
    func clear() { values = [:] }

    /// 새로 받은 작업에 더는 없는 카드의 초안을 지운다. 서버는 흐름·질문을 잠깐 읽지 못해도 null·빈 목록을 주므로
    /// 그때는 두고, 다른 흐름·다른 질문이 온 것이 확실할 때만 지운다.
    func settle(_ job: StudioDevJob) {
        if job.completed || job.isArchived || job.state == "cancelled" { return clear(job: job.jobID) }
        if let flow = job.flow {
            drop(job.jobID) { key in
                switch key.kind {
                case .start: key.workflow != flow.workflowID || !StudioStartDraft.accepts(flow)
                case .executor: key.workflow != flow.workflowID || !StudioExecutorDraft.accepts(flow)
                case .question: false
                }
            }
        }
        settle(job.questions, job: job.jobID, tab: nil)
    }

    /// 한 탭의 대기 질문이 다른 질문으로 바뀌었으면 앞 질문의 초안을 지운다.
    func settle(_ questions: [StudioDevQuestionRequest], job: String, tab: String?) {
        guard !questions.isEmpty else { return }
        drop(job) { key in key.kind == .question && key.tab == tab && !questions.contains { $0.id == key.card } }
    }

    private func drop(_ job: String, _ gone: (StudioCardDraftKey) -> Bool) {
        for key in Array(values.keys) where key.job == job && gone(key) { values[key] = nil }
    }
}

extension StudioFlowActions {
    /// 카드 초안을 드는 곳. 개발실 모델이 아닌 조작 경계(시험 대역)는 들지 않고, 초안은 뷰에만 남는다.
    var cardDraftStore: StudioCardDrafts? { (self as? StudioWorkspaceModel)?.cardDrafts }

    /// 버튼을 누른 뒤 작업이나 흐름이 바뀌면 예전 카드의 배정을 새 대상에 보내지 않는다.
    func matchesFlowCard(_ key: StudioCardDraftKey) -> Bool {
        guard let model = self as? StudioWorkspaceModel else { return true }
        guard let job = model.selectedJob, let flow = job.flow else { return false }
        return job.jobID == key.job && flow.workflowID == key.workflow
    }

    /// 지금 보고 있는 작업·탭에 뜬 질문의 초안 자리.
    func questionDraftKey(_ id: String) -> StudioCardDraftKey? {
        guard let model = self as? StudioWorkspaceModel, let job = model.selectedJob else { return nil }
        return StudioCardDraftKey(job: job.jobID, kind: .question, card: id, tab: model.otherTab?.id)
    }
}

// MARK: - 카드 조작(뷰와 시험이 같은 경로를 쓴다)

@MainActor
enum StudioFlowCommands {
    static func brainstorm(_ actions: StudioFlowActions) async -> StudioDevFlowResult? {
        await actions.flow("select_mode", input: ["mode": .string("brainstorm")])
    }
    static func begin(_ input: [String: JSONValue], _ actions: StudioFlowActions) async -> StudioDevFlowResult? {
        await actions.flow("begin_development", input: input)
    }
    static func placement(_ placement: String, _ actions: StudioFlowActions) async -> StudioDevFlowResult? {
        await actions.flow("select_placement", input: ["placement": .string(placement)])
    }
    static func planReview(_ kind: String, held: StudioDevFlowHeld?, _ actions: StudioFlowActions) async -> StudioDevFlowResult? {
        await actions.flow("select_plan_review", input: StudioPlanReviewLogic.input(kind: kind, held: held))
    }
    static func executor(_ input: [String: JSONValue], _ actions: StudioFlowActions) async -> StudioDevFlowResult? {
        await actions.flow("select_executor", input: input)
    }
    static func followUp(_ action: String, pin: StudioFollowUpPin, _ actions: StudioFlowActions) async -> StudioDevFlowResult? {
        await actions.flow("follow_up", input: StudioFollowUpLogic.input(action: action, pin: pin))
    }
    static func models(_ provider: String, _ actions: StudioFlowActions) async -> StudioFlowCatalog {
        guard let options = await actions.flowOptions(what: "models", provider: provider) else {
            return StudioFlowCatalog(provider: provider, models: [], error: "모델 목록을 불러오지 못했습니다. 다시 시도하세요.")
        }
        return StudioFlowCatalog(provider: provider, models: options.models ?? [], error: options.error)
    }
    static func reviewOptions(_ actions: StudioFlowActions) async -> [StudioDevReviewProvider]? {
        await actions.flowOptions(what: "review_options", provider: nil)?.providers
    }
    /// 푸시 승인 카드: 검토 화면만 연다. 카드는 푸시하지 않는다.
    static func openPush(_ actions: StudioFlowActions) { actions.openPushReview() }
    static func answer(_ request: StudioDevQuestionRequest, draft: StudioQuestionDraft, _ actions: StudioFlowActions) async -> Bool {
        guard let answers = draft.answers(request.questions) else { return false }
        return await actions.answer(questionID: request.id, answers: answers, actionID: nil)
    }
    static func act(_ request: StudioDevQuestionRequest, action: String, _ actions: StudioFlowActions) async -> Bool {
        guard request.actions.contains(where: { $0.id == action }) else { return false }
        return await actions.answer(questionID: request.id, answers: nil, actionID: action)
    }
    /// 제안 수락. 수락이 성공한 grant만 기존 등록·부여 화면을 연다(카드는 직접 부여하지 않는다).
    static func acceptProposal(_ proposal: StudioDevProposal, _ actions: StudioFlowActions) async -> Bool {
        guard StudioProposalLogic.acceptLabel(proposal) != nil else { return false }
        let ok = await actions.proposal(proposal.id, action: "accept")
        if ok && proposal.kind == "grant" { actions.openGrant(proposal) }
        return ok
    }
    static func dismissProposal(_ proposal: StudioDevProposal, _ actions: StudioFlowActions) async -> Bool {
        guard proposal.isOpen else { return false }
        return await actions.proposal(proposal.id, action: "dismiss")
    }
}

extension JSONValue {
    /// 정수로 읽히는 수(카드 data의 번호·세대).
    var flowInt: Int? {
        switch self {
        case .number(let value) where value.rounded() == value && abs(value) < 1e15: return Int(value)
        case .string(let value): return Int(value)
        default: return nil
        }
    }
}

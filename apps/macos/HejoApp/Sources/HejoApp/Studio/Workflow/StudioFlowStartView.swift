import HejoCore
import SwiftUI

// 계약 12 개발 시작 화면(development-start-12.tsx). 번호 상자 진행 방식·구현 방식·구현 모델·검증·검증 모델·시작을
// 한 번에 workflow.begin-development로 보낸다(앱은 flow begin_development).

/// mode-picker 카드: 계약 11 이상이면 시작 화면, 저장된 선택이 있으면 그 요약, 그 전 계약은 이전 방식 선택.
struct StudioFlowStartCard: View {
    let job: StudioDevJob
    let actions: StudioFlowActions
    /// 타임라인 카드 항목 id. 초안의 자리를 가린다.
    var card = ""
    @Local private var saved: (key: StudioCardDraftKey, choice: StudioDevFlowChoice)? = nil

    var body: some View {
        if let flow = job.flow {
            let key = StudioCardDraftKey(job: job.jobID, kind: .start, card: card, workflow: flow.workflowID)
            if saved?.key != key && flow.progress == "no_push" && StudioStartDraft.accepts(flow) {
                StudioFinishedStart { start(flow, key: key) }
                    .id(key)
            } else {
                start(flow, key: key)
            }
        } else {
            StudioFlowBox(identifier: "studio.flow.start.missing") {
                StudioFlowNote(text: "개발 흐름 상태를 불러오는 중…")
            }
        }
    }

    @ViewBuilder private func start(_ flow: StudioDevFlow, key: StudioCardDraftKey) -> some View {
        if flow.contract < 11 {
            StudioLegacyModePicker(flow: flow, actions: actions)
        } else if let choice = flow.start.choice ?? (saved?.key == key ? saved?.choice : nil) {
            StudioStartedView(choice: choice, flow: flow, actions: actions)
        } else if flow.mode != "undecided" || flow.status == "completed" {
            StudioFlowBox(identifier: "studio.flow.start.closed") {
                StudioFlowNote(text: "진행 방식 · " + StudioFlowNames.methodLabel(flow))
            }
        } else {
            StudioStartForm(job: job, flow: flow, actions: actions, key: key) { saved = (key, $0) }
                .id(key)
        }
    }
}

/// 시작을 고르지 않고 확인만으로 끝난 작업의 카드. 단추를 누르면 그 자리에 시작 화면을 펼친다(보내는 것은 없다).
/// 펼침은 이 뷰에만 있어, 작업이 바뀌거나 다시 진행 중이 되면 뷰와 함께 사라진다.
struct StudioFinishedStart<Start: View>: View {
    @ViewBuilder let start: () -> Start
    @Local private var resuming = false

    var body: some View {
        if resuming {
            start()
        } else {
            StudioFlowBox(identifier: "studio.flow.start.finished") {
                Text("확인 완료 · 푸시할 것이 없어요")
                StudioFlowChip(label: "이어서 개발 시작", identifier: "studio.flow.start.resume") { resuming = true }
            }
        }
    }
}

/// 계약 12 이전 흐름의 방식 선택. 개발실은 브레인스토밍만 고를 수 있고 나머지는 Paseo 앱에서 고른다.
struct StudioLegacyModePicker: View {
    let flow: StudioDevFlow
    let actions: StudioFlowActions
    @Local private var busy = false
    @Local private var message = ""
    @Local private var done = false

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.mode") {
            Text("진행 방식을 선택하세요")
            if !done && flow.mode == "undecided" && flow.contract >= 6 && !flow.brainstorm {
                StudioFlowChip(label: "브레인스토밍", disabled: busy, identifier: "studio.flow.mode.brainstorm") {
                    guard !busy else { return }
                    busy = true
                    Task {
                        let result = await StudioFlowCommands.brainstorm(actions)
                        message = result?.detail ?? ""; done = result?.ok ?? false; busy = false
                    }
                }
            }
            StudioFlowNote(text: "이 작업은 이전 방식이라 연합개발·일반개발은 Paseo 앱에서 고를 수 있어요.")
            if !message.isEmpty { StudioFlowNote(text: message) }
        }
    }
}

/// 시작 입력 화면(StartForm12).
struct StudioStartForm: View {
    let job: StudioDevJob
    let flow: StudioDevFlow
    let actions: StudioFlowActions
    let key: StudioCardDraftKey
    let onSaved: (StudioDevFlowChoice) -> Void

    @Environment(\.palette) private var palette
    /// 화면에 보이는 값. 올라올 때 초안함의 값으로 시작하고, 바꿀 때마다 초안함에도 적는다.
    @Local private var draft: StudioStartDraft?
    @Local private var defaults: StudioDevDefaults.Values? = nil
    @Local private var defaultsNote = "개발 기본값을 불러오는 중…"
    @Local private var catalog: StudioFlowCatalog? = nil
    @Local private var attempt = 0
    @Local private var reviews: [StudioDevReviewProvider]? = nil
    @Local private var reviewError = ""
    @Local private var busy = false
    @Local private var message = ""
    @Local private var discussing = false
    @Local private var transition = false

    init(job: StudioDevJob, flow: StudioDevFlow, actions: StudioFlowActions, key: StudioCardDraftKey,
         onSaved: @escaping (StudioDevFlowChoice) -> Void) {
        self.job = job; self.flow = flow; self.actions = actions; self.key = key; self.onSaved = onSaved
        _draft = Local(wrappedValue: actions.cardDraftStore?.value(key, as: StudioStartDraft.self))
    }

    /// 사용자가 아직 아무것도 바꾸지 않았으면(draft nil) 개발 기본값이다. 바꾼 뒤에 온 기본값은 쓰지 않는다. 시작은 사용자가 누른다.
    var value: StudioStartDraft {
        draft ?? StudioStartDraft.initial(scope: flow.start.scope, defaults: defaults)
    }
    func edit(_ change: (inout StudioStartDraft) -> Void) {
        let before = value
        var next = before
        change(&next)
        draft = next
        message = ""
        if next != before { actions.cardDraftStore?.keep(next, for: key) }
    }

    var body: some View {
        if (flow.brainstorm || discussing) && !transition {
            StudioFlowBox(identifier: "studio.flow.start.brainstorm") {
                Text("브레인스토밍 중")
                StudioFlowChip(label: "개발로 전환", disabled: busy, identifier: "studio.flow.start.transition") { transition = true }
            }
        } else {
            form
        }
    }

    private var form: some View {
        let d = value
        let discussion = flow.brainstorm || discussing
        let numbers = boxNumbers(d)
        let before = d.before(catalog, reviews)
        let ready = StudioStartBegin.enabled(d, catalog, reviews, busy: false)
        let missing = d.missing(catalog, reviews)
        return StudioFlowBox(identifier: "studio.flow.start") {
            StudioFlowZone(number: numbers.method, title: "진행 방식", done: d.method != nil && d.scopeOk,
                           status: d.method != nil && d.scopeOk ? "선택됨" : "선택 필요", identifier: "studio.flow.start.method") {
                StudioFlowWrap {
                    if !discussion {
                        StudioFlowChip(label: "브레인스토밍", disabled: busy, identifier: "studio.flow.start.method.brainstorm") { brainstorm() }
                    }
                    ForEach(["solo", "parallel", "cross"], id: \.self) { method in
                        VStack(alignment: .leading, spacing: 2) {
                            StudioFlowChip(label: StudioFlowNames.methods[method] ?? method, on: d.method == method, disabled: busy,
                                           identifier: "studio.flow.start.method." + method) {
                                guard d.method != method else { return }
                                edit { $0.choose(method) }
                                if method == "parallel" { edit { $0.provider = StudioStartDraft.guessProvider(model: job.model) } }
                            }
                            StudioFlowNote(text: StudioFlowNames.methodNotes[method] ?? "").frame(maxWidth: 200, alignment: .leading)
                        }
                    }
                }
                if draft == nil && !defaultsNote.isEmpty {
                    StudioFlowNote(text: defaultsNote, identifier: "studio.flow.start.defaults")
                }
                if d.method != nil {
                    Text("요청 범위").foregroundStyle(palette.cardInk)
                    TextEditor(text: Binding(get: { value.scope }, set: { text in edit { $0.scope = text } }))
                        .font(.caption)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .frame(minHeight: 54, maxHeight: 110)
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.cardBorder) }
                        .disabled(busy)
                        .accessibilityLabel("요청 범위")
                        .accessibilityIdentifier("studio.flow.start.scope")
                    if d.scopeTooLong { StudioFlowNote(text: "요청 범위를 16,000자 이내로 줄여 주세요.", warning: true) }
                }
            }
            if d.method == "cross" {
                StudioFlowZone(number: numbers.build, title: "구현 방식", done: d.build != nil, status: d.build != nil ? "선택됨" : "선택 필요",
                               identifier: "studio.flow.start.build") {
                    StudioFlowWrap {
                        ForEach(["single", "parallel"], id: \.self) { build in
                            VStack(alignment: .leading, spacing: 2) {
                                StudioFlowChip(label: StudioFlowNames.builds[build] ?? build, on: d.build == build, disabled: busy,
                                               identifier: "studio.flow.start.build." + build) { edit { $0.build = build } }
                                StudioFlowNote(text: StudioFlowNames.buildNotes[build] ?? "").frame(maxWidth: 200, alignment: .leading)
                            }
                        }
                    }
                }
            }
            if d.delegated {
                modelZone(d, number: numbers.model)
                reviewToggleZone(d, number: numbers.review)
                if d.review.enabled == true { reviewModelZone(d, number: numbers.reviewModel) }
            }
            startZone(d, number: numbers.start, before: before, ready: ready, missing: missing)
        }
        .task { if draft == nil { await loadDefaults() } }
        .task(id: d.activeProvider.map { "\($0)#\(attempt)" }) { await loadModels() }
        .task(id: d.delegated ? attempt : nil) { if d.delegated && reviews == nil { await loadReviews() } }
    }

    // MARK: 상자

    private func modelZone(_ d: StudioStartDraft, number: Int) -> some View {
        let current = catalog?.provider == d.activeProvider ? catalog : nil
        let listed = d.listed(catalog)
        return StudioFlowZone(number: number, title: "다음 구현 모델", done: d.modelValid(catalog), status: d.modelValid(catalog) ? "선택됨" : "선택 필요",
                              identifier: "studio.flow.start.model") {
            StudioFlowLine(label: "제품") {
                ForEach(StudioFlowNames.providerOrder, id: \.self) { provider in
                    StudioFlowChip(label: StudioFlowNames.provider(provider), on: d.provider == provider, disabled: busy,
                                   identifier: "studio.flow.start.provider." + provider) { edit { $0.chooseProvider(provider) } }
                }
            }
            if d.method == "parallel" {
                StudioFlowNote(text: "이 대화와 같은 제품을 고르세요. 하위 에이전트 모델·추론을 하나 고르면 모든 갈래에 적용합니다.")
            } else if d.build == "parallel" {
                StudioFlowNote(text: "구현 대화의 하위 에이전트도 같은 모델·추론을 씁니다.")
            }
            if let provider = d.activeProvider {
                if current == nil {
                    StudioFlowNote(text: "모델 목록을 불러오는 중…")
                } else if let current, !current.ready {
                    StudioFlowNote(text: current.error ?? "선택할 수 있는 모델이 없습니다.")
                    StudioFlowChip(label: "목록 다시 읽기", disabled: busy, identifier: "studio.flow.start.catalog-retry") { attempt += 1 }
                } else if let current {
                    StudioFlowOptionList(title: "모델") {
                        ForEach(current.models) { row in
                            StudioFlowOption(label: row.label, selected: d.model?.model == row.id, disabled: busy,
                                           identifier: "studio.flow.start.model." + row.id) {
                                edit { $0.model = StudioModelDraft(provider: provider, model: row.id, thinking: row.thinking.isEmpty ? "" : nil) }
                            }
                        }
                    }
                    if let listed {
                        StudioFlowOptionList(title: "추론") {
                            ForEach(StudioFlowThinkingOptions.choices(listed), id: \.id) { option in
                                StudioFlowOption(label: option.label, selected: d.model?.thinking == option.id, disabled: busy,
                                               identifier: "studio.flow.start.thinking." + (option.id.isEmpty ? "none" : option.id)) {
                                    edit { $0.model?.thinking = option.id }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func reviewToggleZone(_ d: StudioStartDraft, number: Int) -> some View {
        StudioReviewToggle(review: Binding(get: { value.review }, set: { review in edit { $0.review = review } }),
                           providers: reviews, error: reviewError, maxRounds: flow.planReview?.maxRounds ?? 20,
                           number: number, disabled: busy) { attempt += 1 }
    }

    private func reviewModelZone(_ d: StudioStartDraft, number: Int) -> some View {
        StudioReviewModelPicker(review: Binding(get: { value.review }, set: { review in edit { $0.review = review } }),
                                providers: reviews, loading: reviews == nil && reviewError.isEmpty, number: number, disabled: busy)
    }

    private func startZone(_ d: StudioStartDraft, number: Int, before: Bool, ready: Bool, missing: [String]) -> some View {
        let choosing = d.method == "cross" && d.placement == nil
        let status = choosing ? "선택 필요" : before ? "준비됨" : "앞 상자를 먼저 고르세요"
        return StudioFlowZone(number: number, title: "시작", done: !choosing && before, status: status, identifier: "studio.flow.start.start") {
            if d.method == "cross" {
                StudioFlowLine(label: "다른 작업과 겹칠 때") {
                    ForEach(["worktree", "wait"], id: \.self) { placement in
                        StudioFlowChip(label: StudioFlowNames.placements[placement] ?? placement, on: d.placement == placement, disabled: busy,
                                       identifier: "studio.flow.start.placement." + placement) { edit { $0.placement = placement } }
                    }
                }
            } else if d.method != nil {
                StudioFlowNote(text: "같은 폴더에서 다른 대화가 쓰는 중이면 끝난 뒤 시작합니다.")
            }
            if !busy && !missing.isEmpty {
                StudioFlowNote(text: "먼저 고를 것: " + missing.joined(separator: ", "), warning: true, identifier: "studio.flow.start.missing")
            }
            HStack(spacing: 6) {
                StudioFlowPrimary(label: busy ? "확인 중…" : "개발 시작", disabled: busy || !ready, identifier: "studio.flow.start.begin") { begin() }
                if d.method != nil {
                    StudioFlowChip(label: "취소", disabled: busy, identifier: "studio.flow.start.cancel") {
                        edit { $0.choose(nil) }; transition = false
                    }
                }
            }
            if !message.isEmpty { StudioFlowNote(text: message, identifier: "studio.flow.start.message") }
        }
    }

    // MARK: 번호·동작

    private struct Numbers { var method = 0, build = 0, model = 0, review = 0, reviewModel = 0, start = 0 }
    /// 보이지 않는 상자는 번호를 갖지 않는다.
    private func boxNumbers(_ d: StudioStartDraft) -> Numbers {
        var n = 0
        var out = Numbers()
        n += 1; out.method = n
        if d.method == "cross" { n += 1; out.build = n }
        if d.delegated { n += 1; out.model = n; n += 1; out.review = n }
        if d.delegated && d.review.enabled == true { n += 1; out.reviewModel = n }
        n += 1; out.start = n
        return out
    }

    /// 카드가 열릴 때 한 번 읽는다. 읽지 못해도 사용자가 골라 시작할 수 있다.
    private func loadDefaults() async {
        defaults = await actions.startDefaults()
        defaultsNote = defaults == nil ? "개발 기본값을 불러오지 못했어요. 직접 골라 시작할 수 있어요." : ""
    }

    private func loadModels() async {
        guard let provider = value.activeProvider else { return }
        catalog = nil
        let result = await StudioFlowCommands.models(provider, actions)
        if !Task.isCancelled && value.activeProvider == provider { catalog = result }
    }

    private func loadReviews() async {
        reviewError = ""
        if let providers = await StudioFlowCommands.reviewOptions(actions) {
            reviews = providers
        } else {
            reviewError = "검증 후보를 불러오지 못했습니다."
        }
    }

    private func brainstorm() {
        guard !busy else { return }
        busy = true
        Task {
            let result = await StudioFlowCommands.brainstorm(actions)
            message = result?.detail ?? ""
            if result?.ok == true { discussing = true }
            busy = false
        }
    }

    func begin() {
        guard StudioStartBegin.enabled(value, catalog, reviews, busy: busy) else { return }
        let d = value, catalog = catalog, reviews = reviews
        busy = true
        Task {
            defer { busy = false }
            guard actions.matchesFlowCard(key) else { return }
            let outcome = await StudioStartBegin.send(d, catalog, reviews, actions)
            message = outcome?.message ?? ""
            if let choice = outcome?.choice {
                actions.cardDraftStore?.clear(key)
                onSaved(choice)
            }
        }
    }
}

/// 계약 12 '개발 시작' 단추. flow.start.wait는 이전 카드(구현 담당 선택)용 판정이라 보지 않는다.
/// 시작해도 되는지는 플러그인이 begin_development 결과(ok·detail)로 판정한다.
@MainActor
enum StudioStartBegin {
    /// 앞 상자를 다 골랐고 보내는 중이 아니면 켜진다.
    static func enabled(_ d: StudioStartDraft, _ catalog: StudioFlowCatalog?, _ reviews: [StudioDevReviewProvider]?, busy: Bool) -> Bool {
        !busy && d.ready(catalog, reviews)
    }

    /// begin_development를 한 번 보낸다. 받아들여지면 저장할 선택을, 거절이면 사유만 돌려준다(단추는 다시 켜진다).
    static func send(_ d: StudioStartDraft, _ catalog: StudioFlowCatalog?, _ reviews: [StudioDevReviewProvider]?,
                     _ actions: StudioFlowActions) async -> (message: String, choice: StudioDevFlowChoice?)? {
        guard let input = d.input(catalog, reviews) else { return nil }
        let result = await StudioFlowCommands.begin(input, actions)
        let message = result?.detail ?? ""
        guard result?.ok == true, let method = d.method else { return (message, nil) }
        let model = d.delegated ? d.model.map { StudioDevWorker(provider: $0.provider, model: $0.model, thinking: $0.thinking) } : nil
        let review = d.delegated && d.review.enabled == true
            ? StudioDevWorker(provider: d.review.provider ?? "", model: d.review.model, thinking: d.review.thinking) : nil
        return (message, StudioDevFlowChoice(method: method, build: method == "cross" ? d.build : nil, model: model, review: review,
                                             placement: method == "cross" ? (d.placement ?? "wait") : "wait"))
    }
}

/// 검증 상자: 받을지 여부(PlanReviewPicker part toggle).
struct StudioReviewToggle: View {
    @Binding var review: StudioReviewDraft
    let providers: [StudioDevReviewProvider]?
    let error: String
    let maxRounds: Int
    let number: Int
    let disabled: Bool
    /// 후보를 읽지 못했을 때(error) 다시 읽는다.
    var retry: () -> Void = {}

    var body: some View {
        let available = StudioReviewDraft.available(providers)
        StudioFlowZone(number: number, title: "검증", done: review.enabled != nil, status: review.enabled != nil ? "선택됨" : "선택 필요",
                       identifier: "studio.flow.start.review") {
            StudioFlowNote(text: "구현 전에 다른 AI가 계획을 읽고 문제를 찾습니다. 최대 \(maxRounds)회.")
            StudioFlowWrap {
                StudioFlowChip(label: "검증 안 함", on: review.enabled == false, disabled: disabled, identifier: "studio.flow.review.off") {
                    review.enabled = false
                }
                StudioFlowChip(label: "검증 받기", on: review.enabled == true, disabled: disabled || !available, identifier: "studio.flow.review.on") {
                    review.enabled = true
                }
            }
            if providers != nil && !available {
                StudioFlowNote(text: "검증할 수 있는 AI가 없습니다. 계획 담당과 다른 모델을 켜고 읽기 전용 모드를 확인하세요.")
            }
            if !error.isEmpty {
                StudioFlowNote(text: error)
                StudioFlowChip(label: "목록 다시 읽기", disabled: disabled, identifier: "studio.flow.review.retry", action: retry)
            }
        }
    }
}

/// 검증 모델 상자: 제품·모델·추론(PlanReviewPicker part model).
struct StudioReviewModelPicker: View {
    @Binding var review: StudioReviewDraft
    let providers: [StudioDevReviewProvider]?
    let loading: Bool
    let number: Int
    let disabled: Bool

    var body: some View {
        let done = review.complete(providers)
        let models = providers?.first { $0.provider == review.provider }?.models ?? []
        let selected = models.first { $0.id == review.model }
        StudioFlowZone(number: number, title: "계획 검증 모델 설정", done: done, status: done ? "선택됨" : "선택 필요", identifier: "studio.flow.start.review-model") {
            if loading { StudioFlowNote(text: "검증 후보를 불러오는 중…") }
            StudioFlowOptionList(title: "제품") {
                ForEach(providers ?? [], id: \.provider) { row in
                    StudioFlowOption(label: StudioFlowNames.provider(row.provider), detail: row.reason,
                                   selected: review.provider == row.provider && row.reason == nil, disabled: disabled || row.reason != nil,
                                   identifier: "studio.flow.review.provider." + row.provider) {
                        review.provider = row.provider; review.model = ""; review.thinking = nil
                    }
                }
            }
            if !models.isEmpty {
                StudioFlowOptionList(title: "모델") {
                    ForEach(models) { row in
                        StudioFlowOption(label: row.label, selected: review.model == row.id, disabled: disabled,
                                       identifier: "studio.flow.review.model." + row.id) {
                            review.model = row.id; review.thinking = StudioFlowThinkingOptions.defaultID(row)
                        }
                    }
                }
            }
            if let selected {
                StudioFlowOptionList(title: "추론") {
                    ForEach(StudioFlowThinkingOptions.choices(selected), id: \.id) { option in
                        StudioFlowOption(label: option.label, selected: review.thinking == option.id, disabled: disabled,
                                       identifier: "studio.flow.review.thinking." + (option.id.isEmpty ? "none" : option.id)) {
                            review.thinking = option.id
                        }
                    }
                }
            }
        }
    }
}

/// 저장된 계약 12 선택(Started12). 검증을 켰으면 진행·오류·멈춤 출구와 '검증 건너뛰기'를 보인다.
struct StudioStartedView: View {
    let choice: StudioDevFlowChoice
    let flow: StudioDevFlow
    let actions: StudioFlowActions
    @Local private var busy = false
    @Local private var message = ""
    @Local private var confirmSkip = false

    var body: some View {
        let review = StudioPlanReviewLogic.review(flow, choice: choice)
        let limit = StudioPlanReviewLogic.limit(flow)
        let hold = flow.held
        StudioFlowBox(identifier: "studio.flow.start.saved") {
            Text(verbatim: StudioFlowNames.choiceLabel(choice) + " · 시작 설정").font(.caption.bold())
            if !flow.start.scope.isEmpty { StudioFlowNote(text: flow.start.scope) }
            if let model = choice.model {
                let role = choice.method == "parallel" ? "하위 에이전트" : choice.build == "parallel" ? "구현 담당·하위 에이전트" : "구현 담당"
                StudioFlowNote(text: role + " · " + StudioFlowNames.workerLabel(model))
            }
            if choice.method != "solo" {
                StudioFlowNote(text: "계획 검증 · " + (choice.review.map(StudioFlowNames.workerLabel) ?? "검증 안 함"))
            }
            if choice.method == "cross" {
                StudioFlowNote(text: "다른 작업과 겹칠 때 · " + (StudioFlowNames.placements[choice.placement] ?? choice.placement))
            }
            if let review {
                StudioFlowNote(text: StudioPlanReviewLogic.progress(review, selection: flow.reviewSelection, hasPlan: hold != nil),
                               identifier: "studio.flow.start.review-progress")
            }
            if StudioPlanReviewLogic.skippable(flow, choice: choice) {
                if confirmSkip {
                    StudioFlowNote(text: "검증 없이 진행합니다. 푸시 승인 화면에 '검증 기록 없음'이 표시됩니다.", warning: true)
                    HStack(spacing: 6) {
                        StudioFlowChip(label: "건너뛰기 확인", disabled: busy, identifier: "studio.flow.review.skip-confirm") { decide("skip") }
                        StudioFlowChip(label: "취소", disabled: busy, identifier: "studio.flow.review.skip-cancel") { confirmSkip = false }
                    }
                } else {
                    StudioFlowChip(label: "검증 건너뛰기", disabled: busy, identifier: "studio.flow.review.skip") { message = ""; confirmSkip = true }
                }
            }
            if let review, let error = review.error, !error.isEmpty, !limit {
                Text(verbatim: error).font(.caption).foregroundStyle(TerminalPalette.error).textSelection(.enabled)
            }
            if limit {
                if let error = flow.planReview?.error, !error.isEmpty {
                    StudioFlowNote(text: "계획 검증을 확정하지 못했습니다: " + error, warning: true)
                } else {
                    StudioFlowNote(text: "계획 검증 횟수를 모두 썼습니다. 검증을 한 번 더 받거나, 새 검증 대화로 다시 받거나, 검증 없이 계속할 수 있습니다.", warning: true)
                }
                if hold == nil { StudioFlowNote(text: "보관된 계획을 확인하는 중…") }
                StudioFlowWrap {
                    StudioFlowChip(label: "검증 1회 더", disabled: busy || hold == nil, identifier: "studio.flow.review.extra") { decide("extra") }
                    StudioFlowChip(label: "새 검증 대화로 다시", disabled: busy || hold == nil, identifier: "studio.flow.review.renew") { decide("renew") }
                    StudioFlowChip(label: "검증 없이 계속", disabled: busy || hold == nil, identifier: "studio.flow.review.unverified") { decide("unverified") }
                }
            }
            if busy { StudioFlowNote(text: "요청을 처리하는 중…") }
            if !message.isEmpty { StudioFlowNote(text: message) }
        }
    }

    private func decide(_ kind: String) {
        guard !busy, kind == "skip" || flow.held != nil else { return }
        busy = true
        Task {
            let result = await StudioFlowCommands.planReview(kind, held: flow.held, actions)
            message = result?.detail ?? ""
            busy = false; confirmSkip = false
        }
    }
}

import SwiftUI
import HejoCore

// 아래 세 이름과 초기화 인자는 갈래 V(Studio/Workspace)가 쓰는 고정 경계다.
// 서버가 공개한 Paseo role-workflow 카드와 선택지를 SwiftUI로 그린다.

/// 타임라인의 플러그인 카드 하나(kind card 항목).
struct StudioFlowCardView: View {
    let card: StudioDevCard
    let job: StudioDevJob
    let actions: StudioFlowActions

    init(card: StudioDevCard, job: StudioDevJob, actions: StudioFlowActions) {
        self.card = card; self.job = job; self.actions = actions
    }

    var body: some View {
        switch card.kind {
        case "mode-picker": StudioFlowStartCard(job: job, actions: actions, card: card.id)
        case "executor-picker": StudioExecutorPickerCard(job: job, actions: actions, card: card.id)
        case "placement-picker": StudioPlacementPickerCard(card: StudioPlacementCard(data: card.data), actions: actions)
        case "follow-up-wait": StudioFollowUpWaitCard(pin: StudioFollowUpPin(data: card.data), flow: job.flow, actions: actions)
        case "push-approval": StudioPushApprovalCard(job: job, actions: actions)
        case "general-agent": StudioGeneralAgentView(card: StudioGeneralAgentCard(data: card.data))
        case "executor-coordination": StudioCoordinationNotice()
        case "report": StudioReportCard(report: StudioFlowReport(data: card.data))
        case "proposal": StudioProposalCard(card: card, job: job, actions: actions)
        default:
            StudioFlowNote(text: "개발실에서 그리지 않는 카드 · " + (card.data["plugin_kind"]?.stringValue ?? card.kind),
                           identifier: "studio.flow.card.unknown")
        }
    }
}

enum StudioQuestionPresentation {
    static func descriptionInk(_ palette: TerminalPalette) -> Color {
        palette.cardInk
    }
}

/// 세션이 기다리는 질문·권한 요청 하나.
struct StudioQuestionCardView: View {
    let request: StudioDevQuestionRequest
    let actions: StudioFlowActions

    init(request: StudioDevQuestionRequest, actions: StudioFlowActions) {
        self.request = request; self.actions = actions
    }

    var body: some View {
        let key = actions.questionDraftKey(request.id)
        StudioQuestionForm(request: request, actions: actions, key: key)
            .id(key)
    }
}

/// 질문 카드의 내용. 작업·탭·질문이 바뀌면 새 카드다(key가 정체성이다).
struct StudioQuestionForm: View {
    let request: StudioDevQuestionRequest
    let actions: StudioFlowActions
    let key: StudioCardDraftKey?

    @Environment(\.palette) private var palette
    /// 화면에 보이는 값. 올라올 때 초안함의 값으로 시작하고, 바꿀 때마다 초안함에도 적는다.
    @Local private var draft: StudioQuestionDraft?
    @Local private var busy = false
    @Local private var failed = false

    init(request: StudioDevQuestionRequest, actions: StudioFlowActions, key: StudioCardDraftKey?) {
        self.request = request; self.actions = actions; self.key = key
        // 질문 수가 달라졌으면 지금 질문과 맞지 않는 초안이라 쓰지 않는다. 없어진 선택지는 answers가 거른다.
        let kept = actions.cardDraftStore?.value(key, as: StudioQuestionDraft.self)
        _draft = Local(wrappedValue: kept?.picked.count == request.questions.count ? kept : nil)
    }

    var value: StudioQuestionDraft { draft ?? StudioQuestionDraft(count: request.questions.count) }
    func edit(_ change: (inout StudioQuestionDraft) -> Void) {
        let before = value
        var next = before
        change(&next)
        draft = next
        // 답한 뒤 입력칸이 닫히며 같은 글을 다시 적어도 지운 초안이 되살아나지 않는다.
        if next != before { actions.cardDraftStore?.keep(next, for: key) }
    }

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.question") {
            Text(verbatim: StudioQuestionNames.title(request)).font(.caption.bold())
            if request.kind == "question" && !request.questions.isEmpty {
                ForEach(Array(request.questions.enumerated()), id: \.offset) { index, question in
                    questionView(index, question)
                }
                HStack {
                    Spacer(minLength: 0)
                    StudioFlowPrimary(label: busy ? "보내는 중…" : "답변 보내기",
                                      disabled: busy || value.answers(request.questions) == nil,
                                      identifier: "studio.flow.question.submit") {
                        let answer = value
                        Task { await submit(answer) }
                    }
                }
            } else {
                StudioFlowWrap {
                    ForEach(request.actions, id: \.id) { action in
                        StudioFlowChip(label: action.label, on: false, disabled: busy, identifier: "studio.flow.question.action." + action.id) {
                            Task { await act(action.id) }
                        }
                    }
                }
            }
            if failed { StudioFlowNote(text: "답을 보내지 못했어요. 다시 시도해 주세요.", warning: true) }
        }
    }

    @ViewBuilder private func questionView(_ index: Int, _ question: StudioDevQuestion) -> some View {
        let picked = value.picked.indices.contains(index) ? value.picked[index] : []
        VStack(alignment: .leading, spacing: 5) {
            if let header = question.header, !header.isEmpty {
                Text(verbatim: header).font(.caption2.bold()).foregroundStyle(palette.cardSubtle)
            }
            Text(verbatim: question.question).fixedSize(horizontal: false, vertical: true)
            if question.multiSelect { StudioFlowNote(text: "여러 개를 고를 수 있어요.") }
            StudioFlowOptionViewport(heightLimit: StudioFlowOptionLayout.questionLimit) {
                ForEach(question.options, id: \.label) { option in
                    optionRow(index, label: option.label, description: option.description, on: picked.contains(option.label), multi: question.multiSelect)
                }
                if !question.options.contains(where: { $0.label == StudioQuestionDraft.otherLabel }) {
                    optionRow(index, label: StudioQuestionDraft.otherLabel, description: nil,
                              on: picked.contains(StudioQuestionDraft.otherLabel), multi: question.multiSelect)
                }
                if picked.contains(StudioQuestionDraft.otherLabel) {
                    TextField("직접 입력", text: Binding(
                        get: { value.other.indices.contains(index) ? value.other[index] : "" },
                        set: { text in edit { if $0.other.indices.contains(index) { $0.other[index] = text } } }))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: max(StudioPickerLayout.bodySize, optionSize)))
                        .accessibilityIdentifier("studio.flow.question.other.\(index)")
                }
            }
        }
    }

    @ScaledMetric(relativeTo: .body) private var optionSize = StudioPickerLayout.bodySize
    @ScaledMetric(relativeTo: .body) private var detailSize = StudioPickerLayout.descriptionSize

    private func optionRow(_ index: Int, label: String, description: String?, on: Bool, multi: Bool) -> some View {
        Button {
            edit { $0.toggle(index, label: label, multi: multi) }
            failed = false
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: max(16, optionSize)))
                    .foregroundStyle(on ? palette.accent : palette.cardSubtle)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: label)
                        .font(.system(size: max(StudioPickerLayout.bodySize, optionSize)))
                        .foregroundStyle(palette.cardInk)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description, !description.isEmpty {
                        Text(verbatim: description)
                            .font(.system(size: max(StudioPickerLayout.descriptionSize, detailSize)))
                            .foregroundStyle(StudioQuestionPresentation.descriptionInk(palette))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: StudioPickerLayout.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .studioChoice(selected: on)
        .disabled(busy)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier("studio.flow.question.option.\(index).\(label)")
    }

    func submit(_ draft: StudioQuestionDraft) async {
        guard !busy, key == actions.questionDraftKey(request.id) else { return }
        busy = true
        defer { busy = false }
        let sent = await StudioFlowCommands.answer(request, draft: draft, actions)
        if sent { actions.cardDraftStore?.clear(key) }
        failed = !sent
    }

    func act(_ id: String) async {
        guard !busy, key == actions.questionDraftKey(request.id) else { return }
        busy = true
        defer { busy = false }
        failed = !(await StudioFlowCommands.act(request, action: id, actions))
    }
}

/// 채팅 상단에 한 줄로 보이는 흐름 상태(방식·단계·상태). flow가 nil이면 그리지 않는다.
struct StudioFlowStatusLine: View {
    let flow: StudioDevFlow
    let push: StudioPushProgress
    @Environment(\.palette) private var palette

    init(flow: StudioDevFlow, push: StudioPushProgress) {
        self.flow = flow
        self.push = push
    }

    var body: some View {
        let line = StudioFlowNames.statusLine(flow, push: push)
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: line).lineLimit(1).truncationMode(.tail)
        }
        .font(.caption)
        .foregroundStyle(palette.cardSubtle)
        .help(line)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("studio.flow.status")
    }

    private var color: Color {
        switch flow.status {
        case "needs_input", "paused": return palette.accent
        case "error": return TerminalPalette.error
        case "completed" where push != .checking: return palette.ok
        default: return palette.dim
        }
    }
}

// MARK: - 카드 종류별

/// 구현 담당 선택(executor-picker.tsx). 계약 11 이상은 시작 화면이 정하므로 그리지 않는다(플러그인 ExecutorPicker와 같다).
struct StudioExecutorPickerCard: View {
    let job: StudioDevJob
    let actions: StudioFlowActions
    /// 타임라인 카드 항목 id. 초안의 자리를 가린다.
    var card = ""

    var body: some View {
        if let flow = job.flow, StudioExecutorDraft.accepts(flow) {
            let key = StudioCardDraftKey(job: job.jobID, kind: .executor, card: card, workflow: flow.workflowID)
            StudioExecutorPicker(flow: flow, actions: actions, key: key)
                .id(key)
        }
    }
}

struct StudioExecutorPicker: View {
    let flow: StudioDevFlow
    let actions: StudioFlowActions
    let key: StudioCardDraftKey
    /// 화면에 보이는 값. 올라올 때 초안함의 값으로 시작하고, 바꿀 때마다 초안함에도 적는다.
    @Local private var draft: StudioExecutorDraft?
    @Local private var catalog: StudioFlowCatalog? = nil
    @Local private var reviews: [StudioDevReviewProvider]? = nil
    @Local private var busy = false
    @Local private var message = ""

    init(flow: StudioDevFlow, actions: StudioFlowActions, key: StudioCardDraftKey) {
        self.flow = flow; self.actions = actions; self.key = key
        _draft = Local(wrappedValue: actions.cardDraftStore?.value(key, as: StudioExecutorDraft.self))
    }

    var value: StudioExecutorDraft { draft ?? StudioExecutorDraft(selection: flow.selection, reviewSelection: flow.reviewSelection) }
    func edit(_ change: (inout StudioExecutorDraft) -> Void) {
        let before = value
        var next = before
        change(&next)
        draft = next
        if next != before { actions.cardDraftStore?.keep(next, for: key) }
    }

    var body: some View {
        let d = value
        let startCard = StudioExecutorDraft.startCard(flow)
        let locked = StudioExecutorDraft.reviewLocked.contains(flow.planReview?.stage ?? "")
        let chooses = d.chooses(flow, reviews: reviews)
        let wait = startCard ? flow.start.wait : []
        let modelValid = d.modelValid(catalog)
        let blocked = busy || !modelValid || !chooses.isEmpty || !wait.isEmpty
        let limit = startCard && flow.planReview?.stage == "limit"
        let selected = d.listed(catalog)
        let reviewModelShown = startCard && !locked && d.review.enabled == true
        let executorNumber = startCard ? (reviewModelShown ? 3 : 2) : 1
        let numbers = (review: 1, reviewModel: 2, executor: executorNumber, placement: executorNumber + 1)
        StudioFlowBox(identifier: "studio.flow.executor") {
            Text(verbatim: startCard
                 ? "검증 설정과 구현 담당을 고르고 '검증 통과 시 구현 시작'을 누르세요. 검증이 진행 중이거나 끝났어도 누를 수 있습니다."
                 : "다음 구현 담당 선택")
            if let held = flow.held { StudioFlowNote(text: "보관 계획 #\(held.id)\n" + held.summary) }
            if let error = flow.selection?.error, !error.isEmpty { StudioFlowNote(text: error) }
            if startCard {
                if locked {
                    StudioFlowZone(number: numbers.review, title: "계획 검증", done: true, status: "진행 중·완료") {
                        if let review = flow.planReview {
                            StudioFlowNote(text: StudioPlanReviewLogic.progress(review, selection: flow.reviewSelection, hasPlan: flow.held != nil))
                        }
                    }
                } else {
                    StudioReviewToggle(review: Binding(get: { value.review }, set: { r in edit { $0.review = r } }), providers: reviews, error: "",
                                       maxRounds: flow.planReview?.maxRounds ?? 20, number: numbers.review, disabled: busy)
                    if d.review.enabled == true {
                        StudioReviewModelPicker(review: Binding(get: { value.review }, set: { r in edit { $0.review = r } }),
                                                providers: reviews, loading: reviews == nil, number: numbers.reviewModel, disabled: busy)
                    }
                }
            }
            StudioFlowZone(number: numbers.executor, title: "다음 구현 담당", done: modelValid,
                           status: modelValid ? "선택 완료" : "선택 필요") {
                StudioFlowLine(label: "제품") {
                    ForEach(StudioFlowNames.providerOrder, id: \.self) { provider in
                        StudioFlowChip(label: StudioFlowNames.provider(provider), on: d.provider == provider, disabled: busy) {
                            edit { $0.provider = provider; $0.model = ""; $0.thinking = nil }
                        }
                    }
                }
                if catalog?.provider != d.provider { StudioFlowNote(text: "모델 목록을 불러오는 중…") }
                if let error = catalog?.error { StudioFlowNote(text: error) }
                if let catalog, catalog.provider == d.provider, catalog.ready {
                    StudioFlowOptionList(title: "모델") {
                        ForEach(catalog.models) { row in
                            StudioFlowOption(label: row.label, selected: d.model == row.id, disabled: busy,
                                             identifier: "studio.flow.executor.model." + row.id) {
                                edit { $0.model = row.id; $0.thinking = StudioFlowThinkingOptions.defaultID(row) }
                            }
                        }
                    }
                } else if catalog?.provider == d.provider && catalog?.error == nil {
                    StudioFlowNote(text: "선택할 수 있는 모델이 없습니다.")
                }
                if let selected {
                    StudioFlowOptionList(title: "추론") {
                        ForEach(StudioFlowThinkingOptions.choices(selected), id: \.id) { option in
                            StudioFlowOption(label: option.label, selected: d.thinking == option.id, disabled: busy,
                                             identifier: "studio.flow.executor.thinking." + (option.id.isEmpty ? "none" : option.id)) {
                                edit { $0.thinking = option.id }
                            }
                        }
                    }
                }
            }
            if startCard {
                StudioFlowZone(number: numbers.placement, title: "다른 작업과 겹칠 때", done: d.placement != nil,
                               status: d.placement != nil ? "선택 완료" : "선택 필요") {
                    StudioFlowNote(text: "같은 저장소에서 다른 작업이 진행 중일 때만 적용합니다.")
                    StudioFlowWrap {
                        ForEach(["worktree", "wait"], id: \.self) { placement in
                            StudioFlowChip(label: StudioFlowNames.placements[placement] ?? placement, on: d.placement == placement, disabled: busy) {
                                edit { $0.placement = placement }
                            }
                        }
                    }
                }
            }
            if !busy && !chooses.isEmpty { StudioFlowNote(text: "먼저 고를 것: " + chooses.joined(separator: ", "), warning: true) }
            if !busy && !wait.isEmpty { StudioFlowNote(text: "기다리는 중: " + wait.joined(separator: ", ")) }
            let reviewOff = (locked ? flow.reviewSelection?.enabled : d.review.enabled) == false
            StudioFlowPrimary(label: busy ? "확인 중…" : startCard ? (reviewOff ? "구현 시작" : "검증 통과 시 구현 시작") : "이 담당에게 구현 맡기기",
                              disabled: blocked, identifier: "studio.flow.executor.start") { submit(using: catalog, unverified: false) }
            if limit {
                StudioFlowChip(label: "검증 통과 없이 구현", disabled: busy || flow.held == nil || !modelValid) {
                    submit(using: catalog, unverified: true)
                }
            }
            if !message.isEmpty { StudioFlowNote(text: message) }
        }
        .task(id: d.provider) {
            catalog = nil
            let result = await StudioFlowCommands.models(d.provider, actions)
            guard !Task.isCancelled, value.provider == d.provider else { return }
            catalog = result
            // 보관했던 초안의 모델이 그사이 목록에서 없어졌으면 비운다.
            if let draft {
                let fitted = draft.fitted(catalog, selection: flow.selection)
                if fitted != draft { edit { $0 = fitted } }
            }
        }
        .task { if startCard && reviews == nil { reviews = await StudioFlowCommands.reviewOptions(actions) } }
    }

    func submit(using catalog: StudioFlowCatalog?, unverified: Bool) {
        guard !busy, value.modelValid(catalog) else { return }
        if unverified {
            guard StudioExecutorDraft.startCard(flow), flow.planReview?.stage == "limit", flow.held != nil else { return }
        } else {
            guard value.chooses(flow, reviews: reviews).isEmpty,
                  !StudioExecutorDraft.startCard(flow) || flow.start.wait.isEmpty else { return }
        }
        let input = value.input(flow, unverified: unverified)
        busy = true
        Task {
            defer { busy = false }
            guard actions.matchesFlowCard(key) else { return }
            let result = await StudioFlowCommands.executor(input, actions)
            message = result?.detail ?? ""
            if result?.ok == true { actions.cardDraftStore?.clear(key) }
        }
    }
}

/// 같은 폴더의 앞 작업과 겹칠 때(placement-picker.tsx).
struct StudioPlacementPickerCard: View {
    let card: StudioPlacementCard
    let actions: StudioFlowActions
    @Local private var busy = false
    @Local private var done = false
    @Local private var message = ""

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.placement") {
            Text("같은 폴더에서 다른 작업이 아직 진행 중이에요").font(.caption.bold())
            StudioFlowNote(text: "\(card.head) \(card.title) 작업이 이 폴더의 파일을 고치고 있어요. 두 작업이 같은 파일을 동시에 고치면 서로의 변경이 섞일 수 있어서, 어떻게 진행할지 골라 주세요.")
            if !done {
                StudioFlowChip(label: "따로 작업 공간 만들어 바로 시작", disabled: busy, identifier: "studio.flow.placement.worktree") { pick("worktree") }
                StudioFlowNote(text: "이 폴더의 복사본(Git worktree)을 따로 만들어 지금 바로 구현을 시작해요. 서로 섞이지 않지만, 사이드바에 줄이 하나 더 생기고, 끝나면 원래 폴더로 합치는 단계가 있어요. 그사이 앞 작업이 먼저 끝났다면 구현 담당이 그 변경까지 합쳐 겹친 곳을 정리하고, 다시 검증한 뒤 푸시해요. 어느 쪽 의도를 살릴지 판단이 필요할 때만 물어봐요.")
                StudioFlowChip(label: "앞 작업이 끝나면 시작", disabled: busy, identifier: "studio.flow.placement.wait") { pick("wait") }
                StudioFlowNote(text: "지금 화면(같은 작업 공간)에서 그대로 진행해요. \(card.head) 작업이 끝나면 자동으로 시작해요. 섞일 걱정은 없지만 그동안 기다려야 해요.")
            }
            if !message.isEmpty { StudioFlowNote(text: message) }
        }
    }

    private func pick(_ placement: String) {
        guard !busy else { return }
        busy = true
        Task {
            let result = await StudioFlowCommands.placement(placement, actions)
            message = result?.detail ?? ""; done = result?.ok ?? false; busy = false
        }
    }
}

/// 후속 계획 검토 · 사용자 결정 대기(wait-cards.tsx FollowUpWaitCard와 follow-up-card.tsx).
struct StudioFollowUpWaitCard: View {
    let pin: StudioFollowUpPin?
    let flow: StudioDevFlow?
    let actions: StudioFlowActions
    @Local private var busy = false
    @Local private var message = ""
    @Local private var confirmSkip = false

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.follow-up") {
            Text("후속 계획 검토 · 사용자 결정 대기").font(.caption.bold())
            if let pin, let view = flow?.followUp, pin.matches(view) {
                current(view, pin: pin)
            } else if let result = StudioFollowUpLogic.result(flow, pin: pin) {
                Text(verbatim: result).textSelection(.enabled).accessibilityIdentifier("studio.flow.follow-up.result")
            }
            if !message.isEmpty { StudioFlowNote(text: message) }
        }
    }

    @ViewBuilder private func current(_ view: StudioDevFlowFollowUp, pin: StudioFollowUpPin) -> some View {
        Text(verbatim: StudioFollowUpLogic.title(view)).textSelection(.enabled)
        StudioFlowWrap {
            ForEach(Array(view.steps.enumerated()), id: \.offset) { index, label in
                let reached = index <= view.step && view.stage != "canceled"
                Text(verbatim: (reached ? "● " : "○ ") + label)
                    .fontWeight(index == view.step ? .bold : .regular)
                    .opacity(reached ? 1 : 0.4)
            }
        }
        if !view.reason.isEmpty { Text(verbatim: view.reason).textSelection(.enabled) }
        if view.blockedVerdict { Text(verbatim: StudioFollowUpLogic.blockedPrefix + " 위 사유를 보완하거나 아래에서 고르세요.") }
        if !view.action.isEmpty { Text(verbatim: view.action).textSelection(.enabled) }
        if view.waiting { Text(verbatim: StudioFollowUpLogic.waitingText) }
        if confirmSkip {
            Text(verbatim: view.blockedVerdict ? StudioFollowUpLogic.blockedPrefix + " " + StudioFollowUpLogic.skipWarning : StudioFollowUpLogic.skipWarning)
            HStack(spacing: 6) {
                StudioFlowPrimary(label: "확인", disabled: busy, identifier: "studio.flow.follow-up.skip-confirm") { run("skip", pin) }
                StudioFlowChip(label: "취소", disabled: busy) { confirmSkip = false }
            }
        } else {
            StudioFlowWrap {
                ForEach(StudioFollowUpLogic.buttons(view), id: \.action) { button in
                    if button.bold {
                        StudioFlowPrimary(label: button.label, disabled: busy, identifier: "studio.flow.follow-up." + button.action) { run(button.action, pin) }
                    } else {
                        StudioFlowChip(label: button.label, disabled: busy, identifier: "studio.flow.follow-up." + button.action) { run(button.action, pin) }
                    }
                }
                if view.skippable {
                    StudioFlowChip(label: "검증 없이 전달", disabled: busy, identifier: "studio.flow.follow-up.skip") { confirmSkip = true }
                }
            }
        }
    }

    private func run(_ action: String, _ pin: StudioFollowUpPin) {
        guard !busy else { return }
        busy = true
        Task {
            let result = await StudioFlowCommands.followUp(action, pin: pin, actions)
            message = result.map { $0.ok ? "" : $0.detail } ?? ""
            busy = false; confirmSkip = false
        }
    }
}

/// 푸시 승인 대기(wait-cards.tsx PushApprovalCard). 카드는 검토 화면만 열고 직접 푸시하지 않는다.
struct StudioPushApprovalCard: View {
    let job: StudioDevJob
    let actions: StudioFlowActions
    @Local private var opened = false

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.push") {
            Text("푸시 승인 대기").font(.caption.bold())
            switch job.pushProgress {
            case .checking:
                StudioFlowNote(text: StudioPushReviewModel.checkingNote)
            case .pushed:
                Text("이 대상의 푸시를 마쳤습니다.").accessibilityIdentifier("studio.flow.push.result")
            case .none:
                StudioFlowNote(text: "확인을 누르면 대상을 준비하고 승인 화면을 엽니다. 푸시는 승인 화면에서 승인해야 실행됩니다.")
                StudioFlowChip(label: "푸시 검토", identifier: "studio.flow.push.review") {
                    StudioFlowCommands.openPush(actions); opened = true
                }
                if opened { StudioFlowNote(text: "검토 화면에서 표시된 대상을 확인한 뒤 승인하세요.") }
            }
        }
    }
}

/// 일반개발 담당 안내(general-agent-card.tsx).
struct StudioGeneralAgentView: View {
    let card: StudioGeneralAgentCard

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.general") {
            ForEach(card.lines, id: \.self) { Text(verbatim: $0) }
            if !card.message.isEmpty { StudioFlowNote(text: card.message) }
        }
    }
}

/// 구현 담당·계획 담당 조정 항목. 플러그인은 이 경로의 조정 답변을 받지 않으므로 읽기 전용 안내만 보인다.
struct StudioCoordinationNotice: View {
    var body: some View {
        StudioFlowBox(identifier: "studio.flow.coordination") {
            Text("구현 담당 질문").font(.caption.bold())
            StudioFlowNote(text: "이 질문은 Paseo 앱에서 답해 주세요. 개발실에서는 조정 질문에 답할 수 없어요.")
            StudioFlowNote(text: "이 질문에 답변할 때까지 업데이트와 답변이 필요한 작업은 대기합니다. 답변이 필요 없는 작업은 계속할 수 있습니다.")
        }
    }
}

enum StudioReportContext: Equatable { case standard, record, historical }

/// `<paseo-workflow>` 상태 블록 보고(workflow-card.tsx).
struct StudioReportCard: View {
    let report: StudioFlowReport
    var context: StudioReportContext = .standard
    @Environment(\.palette) private var palette
    @Local private var details = false

    var body: some View {
        StudioFlowBox(identifier: "studio.flow.report") {
            Text(verbatim: label).font(.caption.bold())
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background((context == .standard ? palette.accent : palette.cardSubtle).opacity(0.18), in: Capsule())
                .accessibilityIdentifier("studio.flow.report.status")
            if !report.summary.isEmpty {
                Text(verbatim: report.summary).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let preview = report.checksPreview { StudioFlowNote(text: preview) }
            if report.status == "input" && !report.next.isEmpty {
                Text(verbatim: report.next).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            let hasDetails = (!report.next.isEmpty && report.status != "input") || !report.checks.isEmpty
            if hasDetails {
                Button(details ? "상세 접기" : "인계·검증·다음 단계 보기") { details.toggle() }
                    .buttonStyle(.plain).foregroundStyle(palette.cardInk).underline()
                    .accessibilityIdentifier("studio.flow.report.details")
                if details {
                    if !report.next.isEmpty && report.status != "input" { StudioFlowNote(text: "다음 단계\n" + report.next) }
                    if !report.checks.isEmpty { StudioFlowNote(text: "검증\n" + report.checks.joined(separator: "\n")) }
                }
            }
        }
    }

    private var label: String {
        guard context != .standard else { return report.label }
        switch report.status {
        case "result": return context == .historical ? "지난 실행 결과" : "실행 결과"
        case "input": return context == .historical ? "지난 답변 요청" : "답변 요청 기록"
        default: return report.label
        }
    }
}

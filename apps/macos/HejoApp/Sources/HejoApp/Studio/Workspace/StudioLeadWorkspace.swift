import HejoCore
import SwiftUI

// 개발팀장 대화(계약 "개발팀장과 외주", 사용자 결정 U11·U12)의 개발실 쪽.
// 팀장은 요청서 작성·발주·설명만 하고, 시작 선택·질문 답·검토·푸시·부여는 모두 사용자가 카드와 기존 화면으로 한다.
// 헤드가 맡긴 개발의 시작만 서버가 개발 기본값으로 한다.

// MARK: 주의 알림

/// 사용자 결정이 필요해진 작업 하나의 알림 내용.
struct StudioAttentionNotice: Equatable, Sendable {
    let jobID: String
    let title: String
    let attention: String
    let label: String
}

/// 주의 알림을 내보내는 경계. 시험은 기록용 대역을, 앱은 macOS 알림을 쓴다.
@MainActor
protocol StudioAttentionNotifier: AnyObject {
    func notify(_ notice: StudioAttentionNotice)
}

/// 아무것도 하지 않는 알림(기본값). 화면 모델만 따로 만들 때 실제 알림 센터를 건드리지 않는다.
@MainActor
final class StudioSilentAttentionNotifier: StudioAttentionNotifier {
    func notify(_ notice: StudioAttentionNotice) {}
}

/// 앱 알림 경로. 기존 `NotificationDispatcher`를 거쳐 사용자 알림 설정(종류·표시 방식·소리)과
/// 펫 말풍선·앱 안 표시·macOS 알림 경로를 그대로 따른다(아이디어 6: 결정이 필요할 때만 알림).
@MainActor
final class StudioSystemAttentionNotifier: StudioAttentionNotifier {
    /// 사용자가 터미널 창을 보고 있는가. 개발실 화면은 터미널 모델을 모르므로 `App/`가 시작할 때 한 번 잇는다.
    static var windowSeen: @MainActor () -> Bool = { true }

    private let dispatcher: () -> NotificationDispatcher?

    init(dispatcher: @escaping () -> NotificationDispatcher? = { NotificationDispatcher.current }) { self.dispatcher = dispatcher }

    func notify(_ notice: StudioAttentionNotice) {
        guard let dispatcher = dispatcher() else { return }
        let item = NotificationNotice(id: "studio-attention-\(notice.jobID)-\(notice.attention)-\(UUID().uuidString)",
                                      kind: notice.attention == "question" ? .question : .approval,
                                      title: "AI 개발실 · " + notice.label, body: notice.title, topicID: nil)
        Task { await dispatcher.deliver(item) }
    }
}

extension StudioWorkspaceModel {
    /// attention 값의 이름. 모르는 값은 nil이다.
    nonisolated static func attentionLabel(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return StudioLeadNames.attention(value)
    }

    /// 작업의 attention을 기록하고, 바뀌어 새 값이 생겼으면 한 번 알린다.
    /// 처음 본 작업은 기준만 잡고, 지금 보고 있는 주제와 보관된 주제는 알리지 않는다.
    func observeAttention(_ job: StudioDevJob) {
        let current = job.attention ?? ""
        let before = attentions[job.jobID]
        attentions[job.jobID] = current
        guard let before, before != current, !current.isEmpty, !job.completed, !job.isArchived else { return }
        if visible && selectedID == job.jobID && windowSeen() { return }
        notifier.notify(StudioAttentionNotice(jobID: job.jobID, title: job.title, attention: current,
                                              label: Self.attentionLabel(current) ?? "확인이 필요해요"))
    }
}

// MARK: 받는 쪽(팀장·Paseo)

extension StudioWorkspaceModel {
    static let recipientOptions: [(id: String, label: String, help: String)] = [
        ("lead", "팀장", "개발팀장에게 보내요"),
        ("paseo", "Paseo", "Paseo 세션에 직접 보내요"),
    ]
    static let recipientNoSession = "Paseo 세션이 만들어진 뒤에 직접 보낼 수 있어요."

    /// 고른 작업이 개발팀장 작업인가.
    var leadJob: StudioDevJob? { selectedJob.flatMap { $0.isLead ? $0 : nil } }

    /// 작업의 받는 쪽. 세션이 없으면 Paseo를 골랐어도 팀장이다.
    func recipient(for job: StudioDevJob) -> String {
        let chosen = recipients[job.jobID] ?? "lead"
        return chosen == "paseo" && job.session != nil ? "paseo" : "lead"
    }

    var selectedRecipient: String? { leadJob.map(recipient(for:)) }

    func recipientBlocker(_ id: String) -> String? {
        guard let job = leadJob else { return "개발팀장 작업에서만 고를 수 있어요." }
        if id == "paseo", job.session == nil { return Self.recipientNoSession }
        return nil
    }

    func chooseRecipient(_ id: String) {
        guard let job = leadJob, Self.recipientOptions.contains(where: { $0.id == id }), recipientBlocker(id) == nil else { return }
        recipients[job.jobID] = id
    }

    /// lead 작업 입력창: 권한 칩 자리가 받는 쪽 칩이다. 팀장에게 보낼 때는 모델·추론을 고르지 않는다.
    func leadComposerBindings(open: @escaping (StudioPickerKind) -> Void, chooseRecipient: @escaping () -> Void) -> ComposerBindings {
        var bindings = paseoComposerBindings(open: open)
        let toLead = selectedRecipient != "paseo"
        let name = leadJob?.lead?.displayName ?? lead?.displayName ?? "개발팀장"
        bindings.permission = Self.recipientOptions.first { $0.id == (toLead ? "lead" : "paseo") }?.label ?? "팀장"
        bindings.choosePermission = chooseRecipient
        bindings.placeholder = toLead ? name + "에게 요청하기" : "Paseo 세션에 직접 보내기"
        if toLead {
            bindings.model = "기본 모델"
            bindings.reasoning = "기본 추론"
            bindings.chooseModel = nil
            bindings.chooseReasoning = nil
        }
        return bindings
    }
}

// MARK: 팀장 만들기·지정, 제안, 일반 채팅 초안

extension StudioWorkspaceModel {
    enum LeadSetup: Equatable {
        /// 안내 없음(팀장이 담당이거나, 이전 서버이거나, 닫았다).
        case hidden
        /// 팀장이 없다: 기존 직원을 고르거나 새로 고용하게 한다.
        /// 그동안 개발실은 Paseo 직접(v8)으로, 준비되지 않았으면 일반 대화로 동작한다.
        case offer
        /// 팀장은 있지만 지금 담당이 아니다.
        case elsewhere(StudioDevLead)
    }

    /// 채팅 칸의 팀장 안내. 팀장 지정에는 준비 조건이 없으므로 준비되지 않아도 보이고, readiness를 모르면(이전 서버) 숨긴다.
    var leadSetup: LeadSetup {
        guard developer != nil, readiness != nil, !leadSetupDismissed else { return .hidden }
        guard let lead else { return .offer }
        return lead.profile == developer ? .hidden : .elsewhere(lead)
    }

    /// 개발팀장 고용 템플릿 id(계약 "개발팀장과 외주").
    static let leadTemplate = "dev_lead"

    /// 팀장과 대화하는 담당인가(새 프로젝트가 lead 작업이 된다. 서버가 developer == lead로 정한다).
    var talksToLead: Bool { lead.map { $0.profile == developer } ?? false }

    /// grant 제안 수락 뒤 기존 등록·부여 화면을 개발실 안 시트로 연다. 아무것도 보내지 않는다.
    func openGrant(_ proposal: StudioDevProposal) {
        guard proposal.kind == "grant" else { return }
        granting = proposal
    }

    /// 일반 채팅의 "개발실에 맡기기" 초안을 받는다. 보내지 않고 새 프로젝트 입력창에만 넣는다.
    /// 팀장이 있는데 담당이 아니고 보내지 않은 글이 없으면, 초안은 두고 바꿀 담당(팀장)을 돌려준다.
    func receiveInbox(allowSwitch: Bool = true) -> String? {
        guard let draft = inbox.draft, developer != nil, let dbEpoch else { return nil }
        guard draft.dbEpoch == dbEpoch else {
            inbox.clear()
            return nil
        }
        if allowSwitch, let lead, lead.profile != developer, !hasUnsentWork,
           agents.contains(where: { $0.profile == lead.profile }) {
            return lead.profile
        }
        inbox.clear()
        newProject()
        text = draft.text
        return nil
    }
}

// MARK: 화면

/// 채팅 칸 위쪽의 작은 팀장 안내. 고용은 기존 고용 시트(템플릿 dev_lead)로 하고, 이미 있는 직원은 "개발팀장 선택" 메뉴로 정한다.
/// 메뉴는 담당 메뉴의 "개발팀장으로 고정"과 같은 확인 알림을 띄울 뿐 스스로 지정하지 않는다.
struct StudioLeadSetupNotice: View {
    let workspace: StudioWorkspaceModel
    /// 기존 고용 시트를 여는 동작. 없으면(고용 모델이 연결되지 않음) 버튼을 끄고 이유를 보인다.
    let hire: (() -> Void)?
    let designated: (StudioDevLead) -> Void
    @Environment(\.palette) private var palette

    static let hireUnavailable = "설정의 직원 탭에서 '개발팀장' 템플릿으로 고용할 수 있어요."
    static let offerText = "개발팀장을 두면 요청서 작성과 진행 설명을 맡길 수 있어요. "
        + "기존 직원을 고르거나 새로 고용하세요."

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "person.badge.key").foregroundStyle(palette.accent).accessibilityHidden(true)
            switch workspace.leadSetup {
            case .hidden:
                EmptyView()
            case .offer:
                // 좁은 칸에서도 문구와 두 단추가 자리를 다투지 않게 두 줄로 쌓는다.
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.offerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("studio.lead.offer")
                    HStack(spacing: 8) {
                        designate
                        Button("개발팀장 고용") { hire?() }
                            .disabled(hire == nil || workspace.leadBusy)
                            .help(hire == nil ? Self.hireUnavailable : "기존 고용 화면을 '개발팀장' 템플릿으로 열어요")
                            .accessibilityIdentifier("studio.lead.hire")
                    }
                }
            case .elsewhere(let lead):
                Text("개발팀장은 \(lead.displayName)이에요. 팀장과 대화하려면 담당을 바꾸세요.")
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("studio.lead.elsewhere")
                Button("팀장과 대화") { designated(lead) }
                    .accessibilityIdentifier("studio.lead.switch")
            }
            Button {
                workspace.leadSetupDismissed = true
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("팀장 안내 닫기")
            .accessibilityIdentifier("studio.lead.dismiss")
        }
        .font(.caption).controlSize(.small)
        .foregroundStyle(palette.cardSubtle)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// 고르면 확인 알림만 뜬다. 확인·지정·담당 이동은 담당 메뉴의 고정과 같은 길이다.
    private var designate: some View {
        Menu("개발팀장 선택") {
            ForEach(workspace.agents) { agent in
                Button(agent.displayName) { workspace.requestPin(agent.profile) }
            }
        }
        .fixedSize()
        .disabled(workspace.leadBusy)
        .help("이미 있는 직원을 개발팀장으로 정해요")
        .accessibilityIdentifier("studio.lead.designate")
    }
}

/// grant 제안을 수락한 뒤의 등록·부여 시트. 실제 부여는 기존 공유 라이브러리 화면에서 사용자가 확인하고 이 Mac이 서명해야만 된다.
struct StudioGrantSheet: View {
    @ObservedObject var model: AgentSettingsModel
    let proposal: StudioDevProposal
    let close: () -> Void
    @Environment(\.palette) private var palette

    static let registerNote = "아직 공유 라이브러리에 없으면 푸시 검토 화면의 등록 단계에서 먼저 등록해 주세요."

    private func value(_ key: String) -> String? {
        proposal.data[key]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    var body: some View {
        let beneficiary = value("beneficiary")
        let name = beneficiary.flatMap { profile in model.agents.first { $0.profile == profile }?.displayName } ?? beneficiary
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: proposal.title).font(.title3.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                if let name { row("받는 직원", name) }
                if let target = value("target") { row("대상", StudioTargets.label(for: target) ?? target) }
                if let summary = value("summary") { row("요약", summary) }
            }
            .font(.callout)
            Text(Self.registerNote).font(.caption).foregroundStyle(.secondary)
            Divider()
            if let beneficiary, model.profile == beneficiary {
                ScrollView { StudioLibraryView(model: model, closeSheet: close) }
                    .frame(minHeight: 260)
            } else if let beneficiary, model.agents.contains(where: { $0.profile == beneficiary }) {
                Button("\(name ?? beneficiary)의 공유 라이브러리 열기") { Task { await model.select(beneficiary) } }
                    .accessibilityIdentifier("studio.grant.select")
            } else {
                Text("받는 직원을 찾지 못했어요. 직원 목록을 확인해 주세요.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("닫기", action: close).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("studio.grant.close")
            }
        }
        .padding(20)
        .frame(width: 560)
        .accessibilityIdentifier("studio.grant")
    }

    private func row(_ label: String, _ text: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

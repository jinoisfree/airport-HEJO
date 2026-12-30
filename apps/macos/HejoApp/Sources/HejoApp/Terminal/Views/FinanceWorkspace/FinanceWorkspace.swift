import HejoCore
import SwiftUI

/// 금융 창의 화면 여덟 개(탭 줄 순서 그대로). 값은 탭 제목이자 `FinanceModel.section`에 드는 글자다.
enum FinancePage: String, CaseIterable {
    case home = "금융 홈", ledger = "가계부", assets = "자산 · 부채", goals = "목표 · 결산"
    case inbox = "받은편지함", accounts = "계좌 · 카드 관리", connections = "데이터 연결"
    case changes = "변경 기록"

    var icon: String {
        switch self {
        case .home: "square.grid.2x2"
        case .ledger: "list.bullet.rectangle"
        case .assets: "wallet.pass"
        case .goals: "target"
        case .inbox: "envelope"
        case .accounts: "gearshape"
        case .connections: "iphone"
        case .changes: "clock.arrow.circlepath"
        }
    }

    /// 금융 주제로 보내는 글의 `finance_context.page`에 싣는 탭 식별자(계약 6절).
    var contextPage: FinanceContext.Page {
        switch self {
        case .home: .home
        case .ledger: .ledger
        case .assets: .assets
        case .goals: .goals
        case .inbox: .inbox
        case .accounts: .accounts
        case .connections: .connections
        case .changes: .changes
        }
    }
}

/// 머리말 아래 탭 줄이 그리는 값: 탭 목록(순서 고정), 지금 탭, 받은편지함의 확인할 질문 수 배지.
struct FinanceTabBar: Equatable {
    struct Tab: Identifiable, Equatable {
        let page: FinancePage
        let selected: Bool
        /// 받은편지함 탭에만, 확인할 질문이 있을 때만 그 수.
        let badge: Int?

        var id: FinancePage { page }
        var title: String { page.rawValue }
    }

    let tabs: [Tab]

    init(selected: FinancePage, questions: Int) {
        tabs = FinancePage.allCases.map {
            Tab(page: $0, selected: $0 == selected, badge: $0 == .inbox && questions > 0 ? questions : nil)
        }
    }
}

extension FinanceModel {
    /// 지금 열린 탭. 탭을 누르면 여기에 넣는다.
    var page: FinancePage {
        get { FinancePage(rawValue: section) ?? .home }
        set { section = newValue.rawValue }
    }

    var tabBar: FinanceTabBar { FinanceTabBar(selected: page, questions: items("question").count) }
}

/// 거래·자금 이동·받은편지함 줄의 "금융 총괄에게 묻기"가 부르는 동작. 금융 창이 환경으로 건다.
struct FinanceAsk: Sendable {
    let ask: @MainActor @Sendable (FinanceFocus) -> Void
}

private struct FinanceAskKey: EnvironmentKey {
    static let defaultValue: FinanceAsk? = nil
}

extension EnvironmentValues {
    var financeAsk: FinanceAsk? {
        get { self[FinanceAskKey.self] }
        set { self[FinanceAskKey.self] = newValue }
    }
}

/// 줄 메뉴 항목 "금융 총괄에게 묻기": 그 항목을 대화 입력창 위에 붙인다. 금융 창 밖에서는 그려지지 않는다.
struct FinanceAskButton: View {
    static let title = "금융 총괄에게 묻기"
    let kind: FinanceContext.FocusKind
    let id: String?
    let label: String
    @Environment(\.financeAsk) private var action

    var body: some View {
        if let action, let id, !id.isEmpty {
            Button(Self.title) { action.ask(FinanceFocus(kind: kind, id: id, label: label)) }
        }
    }
}

/// 따로 줄 메뉴가 없는 줄에 두는 `…` 메뉴(항목은 "금융 총괄에게 묻기" 하나).
struct FinanceAskMenu: View {
    let kind: FinanceContext.FocusKind
    let id: String?
    let label: String
    @Environment(\.financeAsk) private var action

    var body: some View {
        if action != nil, let id, !id.isEmpty {
            Menu {
                FinanceAskButton(kind: kind, id: id, label: label)
            } label: { Image(systemName: "ellipsis") }
            .fixedSize()
            .accessibilityLabel("더 보기")
        }
    }
}

struct FinanceWorkspace: View {
    let desk: FinanceDesk
    let terminal: TerminalModel
    let hire: AgentHireModel?
    @AppStorage("finance.chat.width") private var chatWidth = 0.0
    @AppStorage("finance.topic.width") private var topicWidth = 0.0
    @Local private var topicSearch = ""
    @Local private var topicFilter = TopicListFilter.all
    @Environment(\.palette) private var palette
    @Local private var billingRequested = false

    private var model: FinanceModel { desk.ledger }
    private var page: FinancePage { model.page }

    private var selection: TopicSelection { desk.topicSelection(search: $topicSearch, filter: $topicFilter) }

    var body: some View {
        TopicSplit(title: "금융 채팅", selection: selection, topicWidth: $topicWidth, chatWidth: $chatWidth) {
            VStack(spacing: 14) {
                header
                if let error = model.error { Text(error).foregroundStyle(.red) }
                if model.overBudget {
                    Label("선택한 달의 원화 지출이 예산을 초과했습니다.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                Group {
                    if !model.loaded {
                        Spacer()
                    } else if page == .home {
                        content
                    } else {
                        GeometryReader { bounds in
                            ScrollView(.horizontal) {
                                content.frame(width: max(560, bounds.size.width), height: bounds.size.height)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(18)
            .background(palette.background)
            .disabled(model.busy)
            .environment(\.financeAsk, FinanceAsk { [desk] focus in desk.ask(focus) })
        } chat: {
            FinanceLeadChat(desk: desk, terminal: terminal, hire: hire)
        }
        .alert("쓰던 글을 보고서 질문으로 바꿀까요?", isPresented: Binding(
            get: { desk.pendingReport != nil },
            set: { if !$0 { desk.pendingReport = nil } }
        ), presenting: desk.pendingReport) { report in
            Button("취소", role: .cancel) {}
            Button("바꾸기", role: .destructive) { desk.applyReport(report) }
        } message: { _ in
            Text("기존 글과 첨부를 지우고 보고서 질문을 넣어요. 바로 보내지는 않아요.")
        }
        .onChange(of: desk.lead?.profile) {
            topicSearch = ""
            topicFilter = .all
        }
        // 주제 목록 칸은 줄이 보일 때 다음 쪽을 부르지 않으므로, 마지막 줄이 바뀔 때마다 이어서 읽어 끝까지 채운다.
        .task(id: terminal.topics.items.last?.id) {
            if desk.chatReady, terminal.topics.hasMoreBelow, let last = terminal.topics.items.last?.id {
                terminal.topicRowAppeared(last)
            }
        }
        .background(palette.room)
        .foregroundStyle(palette.ink)
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Text(page.rawValue).font(.title2.bold())
                Spacer()
                addButton
            }
            tabStrip
            HStack(spacing: 12) {
                Spacer()
                Button { Task { await model.move(-1) } } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("이전 달")
                Text(model.month).monospacedDigit()
                Button { Task { await model.move(1) } } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("다음 달")
                Button { Task { await model.run() } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("새로고침")
            }
        }.buttonStyle(.plain)
    }

    /// 화면 여덟 개의 탭 줄. 항상 보이고, 창이 좁으면 이 줄만 가로로 스크롤된다.
    private var tabStrip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.tabBar.tabs) { tab in
                        Button { model.page = tab.page } label: {
                            HStack(spacing: 6) {
                                Image(systemName: tab.page.icon)
                                Text(tab.title).lineLimit(1).fixedSize()
                                if let badge = tab.badge {
                                    Text("\(badge)").font(.caption.bold())
                                        .padding(.horizontal, 6).background(palette.accent, in: Capsule())
                                        .foregroundStyle(TerminalPalette.amberInk)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .foregroundStyle(tab.selected ? palette.accent : palette.ink)
                            .background(tab.selected ? palette.accent.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(tab.selected ? .isSelected : [])
                        .accessibilityIdentifier("finance.tab.\(tab.page.contextPage.rawValue)")
                        .id(tab.page)
                    }
                }
            }
            .onChange(of: page) { _, page in withAnimation { reader.scrollTo(page) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("금융 화면 탭")
    }

    private var addButton: some View {
        Button {
            if model.items("account").contains(where: { $0["archived"] != "true" }) {
                model.page = .ledger
                model.showAddTransaction = true
            } else {
                model.page = .accounts
            }
        } label: {
            Label("거래 추가", systemImage: "plus").font(.headline).padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(TerminalPalette.amberInk)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 9))
        }.disabled(!model.loaded)
    }

    private func openBilling() {
        model.page = .ledger
        billingRequested = true
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .home: FinanceOverview(model: model, openBilling: openBilling)
        case .assets: FinanceAssets(model: model)
        case .ledger:
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        FinanceDashboardView(model: model)
                        FinanceBillingView(model: model).id("billing")
                        FinanceTransactionsView(model: model)
                    }
                }
                .onChange(of: billingRequested, initial: true) { _, requested in
                    if requested {
                        reader.scrollTo("billing", anchor: .top)
                        billingRequested = false
                    }
                }
            }
        case .goals:
            VStack(alignment: .leading, spacing: 14) {
                FinanceInvestmentGoal(model: model)
                FinanceReportsView(model: model) { desk.draft($0) }
            }
        case .inbox: FinanceInboxView(model: model)
        case .accounts: FinanceAccountsView(model: model)
        case .connections: FinanceDevicesView(model: model)
        case .changes: FinanceChangesView(desk: desk)
        }
    }
}

/// 금융 창 칸의 구성 요소. 금융 홈 화면(`FinanceOverview`, 요약 카드 아래)과 오른쪽 대화 칸(`FinanceLeadChat`)이 이 목록대로 그린다.
enum FinanceBlock: Hashable {
    /// 답변 대기 질문과 금융 브리핑(`FinanceMoaView`).
    case briefing
    /// 금융 총괄 지정 줄.
    case leadPicker
    /// 금융 총괄 확인 실패·도구 미지원 안내.
    case leadNotices
    /// 일반 채팅 화면(`ChatView`)과 미지정 안내.
    case conversation
}

enum FinanceComposition {
    static let home: [FinanceBlock] = [.briefing]
    static let chat: [FinanceBlock] = [.leadPicker, .leadNotices, .conversation]
}

/// 금융 창 오른쪽 칸: 금융 총괄 지정 줄과, 내장 금융 공간의 주제를 보여 주는 일반 채팅 화면(`ChatView` 그대로).
struct FinanceLeadChat: View {
    let desk: FinanceDesk
    let terminal: TerminalModel
    let hire: AgentHireModel?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(FinanceComposition.chat, id: \.self) { block in
                switch block {
                case .leadPicker: picker
                case .leadNotices: notices
                case .conversation: conversation
                case .briefing: FinanceMoaView(model: desk.ledger)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.trailing, 10)
        .environment(\.agentPhotoClient, desk.ledger.client)
    }

    private var picker: some View {
        HStack(spacing: 8) {
            if let name = desk.leadName, let profile = desk.lead?.profile {
                AvatarView(profile: profile, name: name, size: 24)
            }
            FinanceAgentPicker(desk: desk, hire: hire)
            Spacer(minLength: 4)
            Button("새로고침", systemImage: "arrow.clockwise") { Task { await desk.refreshLead() } }
                .labelStyle(.iconOnly).buttonStyle(.plain).disabled(desk.leadBusy)
        }
    }

    @ViewBuilder private var notices: some View {
        if let error = desk.leadError {
            Text(error).font(.caption).foregroundStyle(.red)
        }
        if let notice = desk.toolNotice {
            Label(notice, systemImage: "wrench.and.screwdriver").font(.caption).foregroundStyle(palette.dim)
                .accessibilityIdentifier("finance.tool.notice")
        }
    }

    @ViewBuilder private var conversation: some View {
        if desk.chatReady {
            // 주제가 열려 있으면 같은 안내가 입력창 위(`ChatComposerSlot.lock`)에 보인다.
            if terminal.selectedTopic == nil, let lock = desk.composerLock {
                Text(lock).font(.callout.bold())
            }
            ChatView(model: terminal, composerSlot: ChatComposerSlot(lock: desk.composerLock, accessory: focusChip))
        } else {
            VStack(spacing: 8) {
                Spacer()
                if desk.leadError == nil { ProgressView().controlSize(.small) }
                Text(desk.leadError == nil ? "금융 대화를 여는 중…" : "금융 대화를 열 수 없어요").foregroundStyle(palette.dim)
                Spacer()
            }.frame(maxWidth: .infinity)
        }
    }

    /// 입력창 위에 붙은 "금융 총괄에게 묻기" 항목(지우기 단추 포함).
    private var focusChip: AnyView? {
        guard let focus = desk.focus else { return nil }
        return AnyView(
            HStack(spacing: 6) {
                Image(systemName: "pin").font(.system(size: 10))
                Text(focus.label).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Button { desk.clearFocus() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).help("붙인 항목 지우기").accessibilityLabel("붙인 항목 지우기")
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(palette.agentBubble, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("finance.focus.chip"))
    }
}

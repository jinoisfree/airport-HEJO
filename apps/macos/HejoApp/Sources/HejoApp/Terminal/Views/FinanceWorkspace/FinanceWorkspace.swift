import SwiftUI

enum FinancePage: String, CaseIterable {
    case home = "금융 홈", ledger = "가계부", assets = "자산 · 부채", goals = "목표 · 결산"
    case inbox = "받은편지함", accounts = "계좌 · 카드 관리", connections = "데이터 연결"

    var icon: String {
        switch self {
        case .home: "square.grid.2x2"
        case .ledger: "list.bullet.rectangle"
        case .assets: "wallet.pass"
        case .goals: "target"
        case .inbox: "envelope"
        case .accounts: "gearshape"
        case .connections: "iphone"
        }
    }

    func matches(_ query: String) -> Bool {
        let key = query.filter { !$0.isWhitespace && $0 != "·" }
        let keywords = switch self {
        case .ledger: " 거래 예산 소비 결제 일정 실적"
        case .accounts: " 금융기관 보관함"
        case .connections: " 기기 파일 대조"
        case .goals: " 투자 배분 보고서"
        default: ""
        }
        return key.isEmpty || (rawValue + keywords).filter { !$0.isWhitespace && $0 != "·" }.contains(key)
    }
}

struct FinanceWorkspace: View {
    let model: FinanceModel
    let chat: FinanceChatModel
    let hire: AgentHireModel?
    @AppStorage("finance.chat.width") private var chatWidth = 0.0
    @AppStorage("finance.topic.width") private var topicWidth = 0.0
    @Local private var topicSearch = ""
    @Local private var topicFilter = TopicListFilter.all
    @Local private var showMenu = false
    @Environment(\.palette) private var palette
    @Local private var search = ""
    @Local private var billingRequested = false

    private var page: FinancePage { FinancePage(rawValue: model.section) ?? .home }

    private var selection: TopicSelection {
        TopicSelection(rows: chat.topics.map {
            TopicRowData(id: $0.id, title: $0.title, preview: $0.preview, completed: $0.completed,
                         busy: $0.selected && chat.sending)
        }, selectedID: chat.selectedTopic?.id, search: $topicSearch, filter: $topicFilter,
        select: { id in Task { await chat.select(id) } },
        create: {
            topicSearch = ""
            topicFilter = .all
            Task { await chat.newChat() }
        }, toggleCompletion: { Task { await chat.toggleCompletion() } })
    }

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
        } chat: {
            FinanceChatView(model: model, chat: chat, hire: hire)
                .environment(\.agentPhotoClient, model.client)
        }
        .onChange(of: chat.profile) {
            topicSearch = ""
            topicFilter = .all
        }
        .background(palette.room)
        .foregroundStyle(palette.ink)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("금융").font(.title2.bold()).padding(.horizontal, 8)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.dim)
                TextField("메뉴 검색", text: $search).textFieldStyle(.plain)
            }
            .padding(8).background(palette.line2, in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    let matches = FinancePage.allCases.filter { $0.matches(search) }
                    if matches.isEmpty { Text("검색 결과가 없어요").foregroundStyle(palette.dim) }
                    ForEach(matches, id: \.self) { item in
                        Button {
                            showMenu = false
                            search = ""
                            model.section = item.rawValue
                        } label: {
                            HStack {
                                Image(systemName: item.icon).frame(width: 18)
                                Text(item.rawValue)
                                Spacer(minLength: 0)
                                if item == .inbox, !model.items("question").isEmpty {
                                    Text("\(model.items("question").count)").font(.caption.bold())
                                        .padding(.horizontal, 6).background(palette.accent, in: Capsule())
                                        .foregroundStyle(TerminalPalette.amberInk)
                                }
                            }
                            .padding(10)
                            .foregroundStyle(page == item ? palette.accent : palette.ink)
                            .background(page == item ? palette.accent.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if search.isEmpty {
                        Divider().padding(.vertical, 10)
                        Text("바로가기").font(.caption).foregroundStyle(palette.dim)
                        Button { openBilling() } label: {
                            Label("결제 일정", systemImage: "clock")
                        }.buttonStyle(.plain).padding(8)
                    }
                }
            }
        }.padding(.horizontal, 12).padding(.vertical, 20)
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Button { showMenu.toggle() } label: { Image(systemName: "sidebar.left") }
                    .accessibilityLabel("금융 메뉴")
                    .popover(isPresented: $showMenu) { sidebar.frame(width: 220, height: 420) }
                Text(page.rawValue).font(.title2.bold())
                Spacer()
                addButton
            }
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

    private var addButton: some View {
        Button {
            if model.items("account").contains(where: { $0["archived"] != "true" }) {
                model.section = FinancePage.ledger.rawValue
                model.showAddTransaction = true
            } else {
                model.section = FinancePage.accounts.rawValue
            }
        } label: {
            Label("거래 추가", systemImage: "plus").font(.headline).padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(TerminalPalette.amberInk)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 9))
        }.disabled(!model.loaded)
    }

    private func openBilling() {
        model.section = FinancePage.ledger.rawValue
        showMenu = false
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
                FinanceReportsView(model: model) { chat.draft = $0 }
            }
        case .inbox: FinanceInboxView(model: model)
        case .accounts: FinanceAccountsView(model: model)
        case .connections: FinanceDevicesView(model: model)
        }
    }
}

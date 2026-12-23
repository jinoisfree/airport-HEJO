import SwiftUI

struct SettingsRootView: View {
    static let sidebarWidth: CGFloat = 216
    @Environment(\.palette) private var palette
    let context: SettingsContext
    @ObservedObject var navigation: SettingsNavigation
    @FocusState private var searching: Bool
    /// 질문·확인 카드가 화면을 막고 있다. 그동안 ESC는 그 카드의 것이다.
    private let blocked: Bool
    /// 설정을 닫고 보던 채팅으로 돌아간다. 없으면 ESC를 받지 않는다.
    private let close: (() -> Void)?

    init(context: SettingsContext, blocked: Bool = false, close: (() -> Void)? = nil) {
        self.context = context
        navigation = context.navigation
        self.blocked = blocked
        self.close = close
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("설정").font(.title2.bold()).padding(.leading, 6)
                searchField
                ScrollView {
                    if navigation.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sections
                    } else {
                        searchResults
                    }
                }
                Divider()
                Button { navigation.closeTerminal() } label: {
                    Label("터미널 닫기", systemImage: "xmark.rectangle")
                }
                .accessibilityIdentifier("settings.closeTerminal")
                Button { navigation.quit() } label: {
                    Label("HEJO 종료", systemImage: "power")
                        .foregroundStyle(.red)
                }
                .accessibilityIdentifier("settings.quit")
            }
            .buttonStyle(.plain)
            .padding(16)
            .frame(width: Self.sidebarWidth)
            .background(palette.room)
            Divider()
            page.environmentObject(navigation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            if let close {
                SettingsEscapeCatcher(blocked: blocked, searching: searching, query: navigation.query,
                                      clearSearch: { navigation.query = "" }, close: close)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("설정 검색", text: $navigation.query)
                .textFieldStyle(.plain)
                .focused($searching)
                .accessibilityIdentifier("settings.search")
                .onSubmit {
                    if let first = SettingsSearch.results(for: navigation.query).first {
                        select(first.tab, target: first)
                    }
                }
            if !navigation.query.isEmpty {
                Button {
                    navigation.query = ""
                    searching = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("검색어 지우기")
                .accessibilityIdentifier("settings.clearSearch")
            }
        }
        .padding(7)
        .background(.background, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(searching ? Color.accentColor : .secondary.opacity(0.25)))
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsSearch.groups, id: \.title) { group in
                Text(group.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
                    .padding(.top, 10)
                ForEach(group.tabs) { tab in
                    item(tab)
                        .accessibilityIdentifier("settings.section.\(tab.rawValue)")
                }
            }
        }
    }

    private var searchResults: some View {
        let results = SettingsSearch.results(for: navigation.query)
        return VStack(alignment: .leading, spacing: 3) {
            if results.isEmpty {
                Text("검색 결과가 없습니다").foregroundStyle(.secondary).padding(.top, 12)
            }
            ForEach(results, id: \.self) { target in
                item(target.tab, target: target)
                    .accessibilityIdentifier("settings.result.\(target.rawValue)")
            }
        }
    }

    private func item(_ tab: SettingsTab, target: SettingsAnchor? = nil) -> some View {
        let selected = navigation.selected == tab && (target == nil || target == navigation.target)
        return Button {
            select(tab, target: target)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.symbol).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(target?.title ?? tab.menuTitle)
                    if target != nil {
                        Text(tab.menuTitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(selected ? palette.accent : palette.ink)
            .padding(8)
            .background(palette.accent.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? palette.accent : .clear))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func select(_ tab: SettingsTab, target: SettingsAnchor? = nil) {
        searching = false
        navigation.select(tab, target: target)
    }

    @ViewBuilder private var page: some View {
        switch navigation.selected {
        case .chat: ChatTabView(store: context.store, model: context.chat)
        case .notifications: NotificationsTabView(model: context.notifications, store: context.store)
        case .pet: PetTabView(model: context.pet, controlRoomBox: context.controlRoomBox)
        case .agents, .safety:
            AgentsTabView(model: context.agents, hire: context.hire, activity: context.employeeActivity,
                          controlRoom: context.controlRoom)
        case .vault: VaultTabView(session: context.vault, approvals: context.vaultApprovals?())
        case .headMemory: HeadMemoryTabView(panel: context.headMemoryPanel?())
        case .projects: ProjectsTabView(model: context.projects)
        case .controlRoom: ControlRoomTabView(context: context)
        case .general: GeneralTabView(model: context.general, store: context.store)
        case .connection: ConnectionTabView(model: context.connection)
        case .about: AboutTabView(model: context.about, updater: context.updater)
        }
    }
}

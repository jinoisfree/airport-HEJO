// HEJO v1 7단계 신규(갈래 S). 설정 창 최상위 화면: 탭 9개.
import SwiftUI

struct SettingsRootView: View {
    let context: SettingsContext
    @ObservedObject var navigation: SettingsNavigation

    init(context: SettingsContext) {
        self.context = context
        navigation = context.navigation
    }

    var body: some View {
        TabView(selection: $navigation.selected) {
            tab(.general) { GeneralTabView(model: context.general, store: context.store) }
            tab(.connection) { ConnectionTabView(model: context.connection) }
            tab(.notifications) { NotificationsTabView(model: context.notifications, store: context.store) }
            tab(.chat) { ChatTabView(store: context.store, model: context.chat) }
            tab(.pet) { PetTabView(model: context.pet) }
            tab(.agents) { AgentsTabView(model: context.agents, hire: context.hire) }
            tab(.safety) { SafetyTabView(model: context.agents) }
            tab(.projects) { ProjectsTabView(model: context.projects) }
            tab(.about) { AboutTabView(model: context.about, updater: context.updater) }
        }
        .frame(minWidth: 620, minHeight: 460)
    }

    private func tab<Content: View>(_ tab: SettingsTab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .tabItem { Label(tab.title, systemImage: tab.symbol) }
            .tag(tab)
    }
}

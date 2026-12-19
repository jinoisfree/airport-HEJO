import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
func navigationFixture(_ defaults: UserDefaults) -> SettingsContext {
    let rig = SettingsRig(defaults: defaults)
    return SettingsContext(SettingsEnvironment(
        store: rig.store, services: rig.services,
        api: FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()]),
        switching: rig.switching, credentialStoreFor: { [credentials = rig.credentials] in credentials.storeFor($0) },
        petSettings: PetSettings(defaults: defaults), toggleTerminal: {}, homeDirectory: { fakeHome }))
}

@MainActor
@Suite(.serialized) struct SettingsNavigationTests {
    @Test func destinationsAndVisibility() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let route = TerminalNavigation()
        route.context = context
        for shown in [false, true] { #expect(!route.settingsVisible(terminalVisible: shown)) }
        route.openSettings()
        #expect(context.navigation.selected == .chat)
        #expect(route.settingsVisible(terminalVisible: true))
        #expect(!route.settingsVisible(terminalVisible: false))
        for tab in [SettingsTab.pet, .agents, .vault, .general, .connection] {
            route.openSettings(tab)
            #expect(context.navigation.selected == tab)
            context.navigation.query = "검색"
            route.showChat()
            route.openSettings()
            #expect(context.navigation.selected == tab && context.navigation.query.isEmpty)
        }
        route.openSettings(.safety)
        #expect(context.navigation.selected == .agents && context.navigation.target == .approval)
        route.showChat()
        route.prepareSettings = { false }
        route.openSettings()
        #expect(!route.showingSettings)
        var actions: [String] = []
        context.navigation.closeTerminal = { actions.append("close") }
        context.navigation.quit = { actions.append("quit") }
        context.navigation.closeTerminal()
        #expect(actions == ["close"])
        context.navigation.quit()
        #expect(actions == ["close", "quit"])
    }

    private final class Rendered {
        var rows: [SettingsAnchor: [CGRect]] = [:]
        var highlight: SettingsAnchor?
    }

    @Test func searchShowsOneVisibleHighlightedRowPerResult() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let rendered = Rendered()
        let view = SettingsRootView(context: context)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .onPreferenceChange(SettingsRows.self) { rendered.rows = $0 }
            .onPreferenceChange(HighlightedSetting.self) { rendered.highlight = $0 }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1024, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for item in SettingsAnchor.allCases {
            let result = try #require(SettingsSearch.results(for: item.title).first(where: { $0 == item }))
            context.navigation.select(result.tab, target: result)
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                if rendered.highlight == item, let frame = rendered.rows[item]?.first,
                   frame.midY >= 0, frame.midY <= 540 { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            let frames = try #require(rendered.rows[item], "누락된 행 \(item)")
            #expect(frames.count == 1)
            #expect(rendered.highlight == item)
            #expect((0...540).contains(frames[0].midY), "\(item) \(frames[0])")
        }
    }
}

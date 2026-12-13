import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct StudioNavigationTests {
    private final class Rendered {
        var rows: [SettingsAnchor: [CGRect]] = [:]
        var highlight: SettingsAnchor?

        func visible(_ target: SettingsAnchor, in size: CGSize, compact: Bool) -> Bool {
            guard highlight == target, let frames = rows[target], frames.count == 1,
                  let frame = frames.first, !frame.isEmpty,
                  frame.minX >= 0, frame.maxX <= size.width,
                  (0...size.height).contains(frame.midY) else { return false }
            // 좁은 창에서 숨긴 패널도 행을 보고하므로 개발실이 차지하는 위치까지 확인한다.
            let studio = rows[.studioDevelopment]?.first
            if compact {
                if target == .studioDevelopment { return frame.minX < size.width / 2 }
                return studio.map { $0.maxX > size.width } ?? true
            }
            guard let studio, studio.midX > size.width / 2, studio.maxX <= size.width else { return false }
            return target == .studioDevelopment || frame.maxX < studio.minX
        }
    }

    static func fixture(_ defaults: UserDefaults, hasProfile: Bool) -> (SettingsContext, FakeSettingsAPI) {
        let rig = SettingsRig(defaults: defaults)
        let api = FakeSettingsAPI(configs: hasProfile ? ["writer": FakeSettingsAPI.sampleConfig()] : [:])
        let context = SettingsContext(SettingsEnvironment(
            store: rig.store, services: rig.services, api: api, switching: rig.switching,
            credentialStoreFor: { [credentials = rig.credentials] in credentials.storeFor($0) },
            petSettings: PetSettings(defaults: defaults), toggleTerminal: {}, homeDirectory: { fakeHome }))
        return (context, api)
    }

    @Test(arguments: [true, false], [true, false])
    func searchSwitchesManagementSectionsAndDevelopment(compact: Bool, hasProfile: Bool) async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let (context, api) = Self.fixture(defaults, hasProfile: hasProfile)
        let navigation = context.navigation
        navigation.select(.agents)
        let rendered = Rendered()
        let view = AgentsTabView(model: context.agents, hire: context.hire, activity: context.employeeActivity)
            .environmentObject(navigation)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .coordinateSpace(name: "settings.viewport")
            .onPreferenceChange(SettingsRows.self) { rendered.rows = $0 }
            .onPreferenceChange(HighlightedSetting.self) { rendered.highlight = $0 }
        let size = CGSize(width: compact ? 720 : 1152, height: 600)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        let searches: [(String, SettingsAnchor)] = [
            ("기본 설정", .employee), ("공유 라이브러리", .tools), ("계정 연결", .studioAccounts),
            ("개발실", .studioDevelopment), ("기술", .skills), ("안전", .approval),
            ("승인 시간 제한", .timeout), ("기본 모델", .model), ("기본 추론", .reasoning),
            ("직원별 답 서식", .agentFormat)
        ]
        for (query, target) in searches {
            let result = try #require(SettingsSearch.results(for: query).first)
            try #require(result == target && result.tab == .agents)
            navigation.select(result.tab, target: result)
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                if !context.employeeActivity.busy, api.requests.contains("GET /agents"),
                   rendered.visible(target, in: size, compact: compact) { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(host.bounds.size == size)
            #expect(rendered.visible(target, in: size, compact: compact),
                    "\(target) 강조 \(String(describing: rendered.highlight)), 행 \(rendered.rows)")
        }
        #expect(api.requests.contains("GET /agents"))
        #expect(context.agents.profile == (hasProfile ? "writer" : nil))
        #expect((context.agents.config != nil) == hasProfile)
    }
}

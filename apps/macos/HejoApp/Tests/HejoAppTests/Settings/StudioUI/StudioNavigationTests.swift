import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct StudioNavigationTests {
    private final class Rendered {
        var rows: [SettingsAnchor: [CGRect]] = [:]
        var highlight: SettingsAnchor?

        /// 넓은 창은 에이전트 관리·주제·채팅의 3분할이고 개발실 영역이 전체를 감싼다.
        /// 좁은 창은 탭으로 나뉘며 숨긴 쪽은 화면 밖에 놓인다.
        func visible(_ target: SettingsAnchor, in size: CGSize, compact: Bool) -> Bool {
            guard highlight == target, let frames = rows[target], frames.count == 1,
                  let frame = frames.first, !frame.isEmpty,
                  (0...size.height).contains(frame.midY) else { return false }
            let studio = rows[.studioDevelopment]?.first
            if target == .studioDevelopment {
                return compact ? frame.minX < size.width / 2 : frame.minX >= 0 && frame.maxX <= size.width
            }
            guard frame.minX >= 0, frame.maxX <= size.width else { return false }
            if compact { return studio.map { $0.maxX > size.width } ?? true }
            // 관리 본문은 왼쪽 창 안에 있어야 한다.
            return studio != nil && frame.maxX <= size.width / 2
        }

        /// 좁은 창에서 개발실 화면이 창 폭 안에 들어오는지. 지금은 주제·채팅 최소 폭 때문에 넘친다.
        func studioFits(in size: CGSize) -> Bool {
            guard let frame = rows[.studioDevelopment]?.first else { return false }
            return frame.minX >= 0 && frame.maxX <= size.width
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
        if compact {
            navigation.select(.agents, target: .studioDevelopment)
            host.layoutSubtreeIfNeeded()
            withKnownIssue("좁은 창(890 미만)에서 개발실 주제·채팅이 창 폭을 넘는다") {
                #expect(rendered.studioFits(in: size))
            }
        }
        #expect(api.requests.contains("GET /agents"))
        #expect(context.agents.profile == (hasProfile ? "writer" : nil))
        #expect((context.agents.config != nil) == hasProfile)
    }
}

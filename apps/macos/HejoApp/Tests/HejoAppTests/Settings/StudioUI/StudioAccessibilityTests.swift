import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct StudioAccessibilityTests {
    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func collect(_ root: AXUIElement, into labels: inout [String: String], depth: Int = 0) {
        guard depth < 30 else { return }
        let children = attribute(root, kAXChildrenAttribute as String) as? [AXUIElement] ?? []
        if let id = attribute(root, kAXIdentifierAttribute as String) as? String,
           id.hasPrefix("settings.") {
            let names = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute]
            labels[id] = names.compactMap { attribute(root, $0 as String) as? String }.first { !$0.isEmpty } ?? ""
        }
        for child in children { collect(child, into: &labels, depth: depth + 1) }
    }

    @Test(arguments: [true, false])
    func panesExposeOnlyVisibleControls(hasProfile: Bool) async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let (context, api) = StudioNavigationTests.fixture(defaults, hasProfile: hasProfile)
        context.navigation.select(.agents, target: .employee)
        let palette = TerminalPalette.make(isDark: true)
        let host = NSHostingView(rootView: SettingsRootView(context: context)
            .environment(\.palette, palette)
            .background(palette.background))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 720),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.title = UUID().uuidString
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        defer { window.close() }
        for (width, target) in [(1280, SettingsAnchor.employee), (900, .studioDevelopment),
                                (900, .studioAccounts), (900, .tools), (1107, .approval)] {
            window.setContentSize(CGSize(width: width, height: 720))
            context.navigation.select(.agents, target: target)
            let compact = width == 900
            let management = !compact || target != .studioDevelopment
            let studio = !compact || target == .studioDevelopment
            var labels: [String: String] = [:]
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
                let app = AXUIElementCreateApplication(getpid())
                let windows = attribute(app, kAXWindowsAttribute as String) as? [AXUIElement] ?? []
                labels.removeAll()
                if let own = windows.first(where: { attribute($0, kAXTitleAttribute as String) as? String == window.title }) {
                    collect(own, into: &labels)
                }
                if !context.employeeActivity.busy, api.requests.contains("GET /agents"),
                   (labels["settings.agents.hire"] != nil) == management,
                   (labels["settings.studio.send"] != nil) == studio { break }
            }
            #expect(labels["settings.agents.pane"] == (compact ? "작업 화면" : nil))
            #expect(labels["settings.agents.section"] == (management ? "관리 항목" : nil))
            #expect(labels["settings.agents.profile"] == (management && hasProfile ? "에이전트 선택" : nil))
            #expect(labels["settings.agents.empty"] == (management && !hasProfile ? "선택할 수 있는 에이전트가 없어요." : nil))
            #expect(labels["settings.agents.hire"] == (management ? "에이전트 추가, 새 직원 고용" : nil))
            for (key, label) in ["prompt": "도구 및 스킬 개발 요청", "send": "개발 요청 보내기",
                                 "model": "개발 모델", "reasoning": "추론 단계", "mode": "개발 권한",
                                 "planReview": "계획 검증", "resultReview": "결과 검증",
                                 "parallel": "개발 방식", "header": "AI 개발실", "new": "새 대화"] {
                #expect(labels["settings.studio." + key] == (studio ? label : nil))
            }
            if let path = ProcessInfo.processInfo.environment["HEJO_STUDIO_SNAPSHOTS"] {
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let data = try #require(rep.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(target.rawValue)-\(hasProfile).png"))
            }
        }
    }
}

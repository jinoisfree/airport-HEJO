import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 띄운 창의 접근성 트리(AX)에서 이름표·식별자·사용 가능 여부를 모은다. 이 프로세스 자신의 창만 읽는다.
@MainActor
enum StudioViewLabels {
    struct Node {
        let label: String
        let identifier: String
        let enabled: Bool
        let element: AXUIElement
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func nodes(_ window: NSWindow) -> [Node] {
        let app = AXUIElementCreateApplication(getpid())
        let windows = attribute(app, kAXWindowsAttribute as String) as? [AXUIElement] ?? []
        guard let own = windows.first(where: { attribute($0, kAXTitleAttribute as String) as? String == window.title })
        else { return [] }
        var out: [Node] = []
        visit(own, depth: 0, into: &out)
        return out
    }

    static func collect(_ window: NSWindow) -> [String] { nodes(window).map(\.label).filter { !$0.isEmpty } }

    private static func visit(_ element: AXUIElement, depth: Int, into out: inout [Node]) {
        guard depth < 60 else { return }
        let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute]
            .compactMap { attribute(element, $0 as String) as? String }.first { !$0.isEmpty } ?? ""
        out.append(Node(label: label,
                        identifier: attribute(element, kAXIdentifierAttribute as String) as? String ?? "",
                        enabled: (attribute(element, kAXEnabledAttribute as String) as? Bool) ?? true,
                        element: element))
        for child in attribute(element, kAXChildrenAttribute as String) as? [AXUIElement] ?? [] {
            visit(child, depth: depth + 1, into: &out)
        }
    }

    /// 요소의 화면 좌표(왼쪽 위 원점) 사각형.
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute as String),
              let size = attribute(element, kAXSizeAttribute as String),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        // swiftlint:disable force_cast
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        // swiftlint:enable force_cast
        return CGRect(origin: point, size: extent)
    }
}

struct FakePushReviewClient: PushReviewClient {
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioDevPrepared {
        throw HejoError.forbidden(ServerMessage())
    }
    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) async throws -> StudioDevPushResult {
        throw HejoError.forbidden(ServerMessage())
    }
    func recheck(job: StudioDevJob) async throws -> StudioDevPushResult {
        throw HejoError.forbidden(ServerMessage())
    }
}

/// 실제 창에 띄운 개발실. 담당 "dev"의 합성 목록(전체 4, 진행 중 2, 완료 2)을 쓴다.
@MainActor
final class StudioHost {
    static let sample = [
        StudioFixture.job("a", title: "엑셀 분석 도구", state: "running", busy: true, capabilities: StudioFixture.running),
        StudioFixture.job("b", title: "회의록 요약 스킬"),
        StudioFixture.job("c", title: "일정 정리 도구", state: "completed", completed: true, capabilities: ["status", "reopen"]),
        StudioFixture.job("d", title: "메일 분류 스킬", state: "completed", completed: true, capabilities: ["status", "reopen"])
    ]

    let window: NSWindow
    let host: NSView
    let workspace: StudioWorkspaceModel
    let fake: FakeStudioSessionClient
    let defaults: UserDefaults
    let settings: AgentSettingsModel
    private let cleanup: () -> Void

    init(width: CGFloat = 1520, jobs: [StudioDevJob] = StudioHost.sample, stored: [String: Double] = [:],
         prepare: (FakeStudioSessionClient) async -> Void = { _ in }) async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let (defaults, cleanup) = makeDefaults()
        for (key, value) in stored { defaults.set(value, forKey: key) }
        self.defaults = defaults
        self.cleanup = cleanup
        let api = FakeSettingsAPI(configs: ["dev": FakeSettingsAPI.sampleConfig(), "helper": FakeSettingsAPI.sampleConfig()])
        settings = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await settings.loadAgents()
        fake = FakeStudioSessionClient()
        await fake.setJobs(jobs)
        await prepare(fake)
        workspace = StudioWorkspaceModel(client: fake)
        let view = StudioWorkspace(model: settings, client: fake, push: FakePushReviewClient(), workspace: workspace) {
            Text("에이전트 관리 본문")
        }
        .environment(\.palette, TerminalPalette.make(isDark: true))
        .environment(\.hejoReduceMotion, true)
        .defaultAppStorage(defaults)
        let hosting = NSHostingView(rootView: view)
        host = hosting
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 720),
                          styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        let loaded = await settle { [workspace] in workspace.jobs.count == jobs.count && (jobs.isEmpty || workspace.selectedID != nil) }
        if !loaded { Issue.record("개발실 목록을 불러오지 못함") }
    }

    func close() {
        window.close()
        cleanup()
    }

    @discardableResult
    func settle(_ condition: @MainActor () -> Bool = { true }) async -> Bool {
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            if condition() { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        return condition()
    }

    var labels: [String] { StudioViewLabels.collect(window) }
    var nodes: [StudioViewLabels.Node] { StudioViewLabels.nodes(window) }

    func descendants(_ view: NSView? = nil) -> [NSView] {
        let root = view ?? host
        return root.subviews + root.subviews.flatMap { descendants($0) }
    }

    var editor: ComposerNSTextView? { descendants().compactMap { $0 as? ComposerNSTextView }.first }
}

/// openURL로 연 주소의 기록. 실제 브라우저를 열지 않는다.
final class StudioOpenedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URL] = []
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return items }
    func append(_ url: URL) { lock.lock(); items.append(url); lock.unlock() }
}

/// 이 갈래 소스 파일 읽기(금지 요소·옛 경로 검사).
enum StudioSources {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }   // Workspace → Studio → HejoAppTests → Tests → HejoApp
        return url.appendingPathComponent("Sources/HejoApp")
    }()

    static func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// 개발실 갈래가 소유한 소스 전체.
    static func owned() throws -> [String: String] {
        var files: [String: String] = [:]
        for folder in ["Studio/Composer", "Studio/Development", "Studio/Workspace"] {
            let url = root.appendingPathComponent(folder)
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) where name.hasSuffix(".swift") {
                files[folder + "/" + name] = try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
            }
        }
        return files
    }
}

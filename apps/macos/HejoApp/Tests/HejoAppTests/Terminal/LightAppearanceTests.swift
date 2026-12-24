import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite("실제 터미널 패널의 라이트 화면", .oneWindow)
struct LightAppearanceTests {
    @Test func accessibleButtonsAndActionsOnTheSameVisiblePanel() async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let (defaults, _, cleanup) = TestDefaults.make("light-actions")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let server = MockHejoServer()
        Fixture.installStandard(server)
        ControlRoomScene.install(server)
        let connector = HejoConnector(baseURL: try #require(URL(string: "http://127.0.0.1")),
                                      transport: server, credentialStore: InMemoryCredentialStore(.sessionCookie("test")))
        let window = TerminalWindowController(dependencies: TerminalDependencies(
            connect: { await connector.connect() }, login: { _, _, _ in fatalError("로그인 금지") }).memoryPhotos(),
            sizeSettings: settings)
        window.coverage = { _ in false }
        let panel = window.panel
        panel.title = UUID().uuidString
        window.show()
        defer { window.hide(); window.model.shutdown() }
        try #require(await waitUntil { window.model.headProject != nil && window.model.selectedTopic != nil })

        // 자기 프로세스에 AXPress를 보내면 시험 실행기가 종료될 수 있다(ChatWidthHandleAXTests).
        // 실제 트리의 이름·누르기 지원을 확인하고 화면 버튼이 쓰는 submit 경로를 실행한다.
        func checkButton(_ identifier: String, _ label: String, action: TerminalAction) async throws {
            var buttons: [StudioViewLabels.Node] = []
            try #require(await waitUntil(timeout: .seconds(3)) {
                panel.contentView?.layoutSubtreeIfNeeded()
                buttons = StudioViewLabels.nodes(panel).filter { $0.identifier == identifier && $0.enabled }
                return buttons.count == 1 && buttons[0].label.contains(label)
            })
            let button = try #require(buttons.first)
            let frame = try #require(StudioViewLabels.frame(button.element))
            #expect(frame.width > 0 && frame.height > 0)
            var names: CFArray?
            try #require(AXUIElementCopyActionNames(button.element, &names) == .success)
            try #require((names as? [String])?.contains(kAXPressAction as String) == true)
            window.model.submit(action)
        }
        try await checkButton("terminal.mode", "라이트 모드로 전환", action: .switchTerminalMode)
        try #require(await waitUntil { settings.lastTerminalMode == .light && panel.level == .normal })
        try await checkButton("terminal.light.pin", "항상 위에 표시", action: .toggleLightPin)
        try #require(await waitUntil { settings.lightPinned && panel.level == .floating })
        try await checkButton("terminal.light.pin", "항상 위에 표시", action: .toggleLightPin)
        try #require(await waitUntil { !settings.lightPinned && panel.level == .normal })
        try await checkButton("terminal.mode", "전체 모드로 전환", action: .switchTerminalMode)
        try #require(await waitUntil { settings.lastTerminalMode == .full && panel.level == .normal })
        #expect(window.panel === panel && window.isVisible)
        #expect(await waitUntil {
            let nodes = StudioViewLabels.nodes(panel)
            return nodes.contains { $0.label == "라이트 모드로 전환" }
                && !nodes.contains { $0.identifier == "terminal.light.pin" }
        })
    }

    @Test func renderBothThemesAndRestore() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let (defaults, _, cleanup) = TestDefaults.make("light-appearance")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let server = MockHejoServer()
        Fixture.installStandard(server)
        ControlRoomScene.install(server)
        let id = ControlRoomScene.topicID
        server.plugin("GET", "/topics/\(id)/agents/default/settings", .ok(Fixture.settings(topic: id, profile: "default")))
        server.plugin("GET", "/topics/\(id)/agents/default/context", .ok(Fixture.context(topic: id, profile: "default")))

        server.plugin("GET", "/topics/\(id)/messages", .ok(Fixture.page([
            Fixture.message("msg_l1", topic: id, seq: 1, user: true, text: "오늘 할 일을 정리해 줘."),
            Fixture.message("msg_l2", topic: id, seq: 2, profile: "default", text: "오전에 주문 내역을 확인하고 오후에는 배송 일정을 정리할게요.")
        ])))
        let connector = HejoConnector(baseURL: try #require(URL(string: "http://127.0.0.1")),
                                      transport: server, credentialStore: InMemoryCredentialStore(.sessionCookie("test")))
        let window = TerminalWindowController(dependencies: TerminalDependencies(
            connect: { await connector.connect() },
            login: { _, _, _ in fatalError("로그인 경로 사용 금지") }).memoryPhotos(), sizeSettings: settings, startsModel: false)
        window.coverage = { _ in false }
        let model = window.model
        defer { window.hide(); model.shutdown() }
        window.show()
        model.start()
        try #require(await waitUntil { model.headProject != nil && model.selectedTopic != nil })
        try #require(await model.enterHead())
        try #require(await waitUntil { model.selectedTopicID == id && model.messages.items.count == 2 })
        let root = try #require(window.panel.contentView)
        func capture(_ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["HEJO_LIGHT_EVIDENCE"] else { return }
            let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
            print(name, root.bounds.size, window.windowLevel.rawValue)
        }
        window.panel.appearance = NSAppearance(named: .darkAqua)
        root.layoutSubtreeIfNeeded()
        try capture("full-dark.png")
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.messages.items.count == 2 })
        try #require(await waitUntil { model.composer.settings != nil && model.composer.context != nil })
        let viewport = screen.visibleFrame
        for dark in [true, false] {
            window.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for size in [CGSize(width: 380, height: 600), CGSize(width: 420, height: 800), CGSize(width: 600, height: 800)] {
                let frame = TerminalWindowPolicy.defaultFrame(visibleFrame: viewport, preferred: size)
                window.setFrame(frame)
                await Task.yield()
                root.layoutSubtreeIfNeeded()
                window.panel.displayIfNeeded()
                #expect(root.bounds.size == frame.size)
                #expect(model.lightReady)
                let fit = ViewProbe.reportedSize(of: LightHeader(model: model), proposedWidth: size.width - 24, height: 138, dark: dark)
                #expect(fit.width <= size.width - 24)
                #expect(fit.height == 138)
                let body = ViewProbe.reportedSize(of: ChatView(model: model).environment(\.isLightTerminal, true).memoryPhotos(),
                                                  proposedWidth: size.width - 24, height: size.height - 230, dark: dark)
                #expect(body.width <= size.width - 24)
                #expect(body.height <= size.height - 230)
                try capture("light-\(dark ? "dark" : "paper")-\(Int(size.width)).png")
            }
        }
        #expect(window.windowLevel == .normal)
        model.toggleLightPin()
        #expect(window.windowLevel == .floating)
        window.setFrame(TerminalWindowPolicy.defaultFrame(visibleFrame: viewport, preferred: LightWindowLayout.minimumSize))
        model.setDraftText((1...8).map { "다음 업무를 확인해 주세요. \($0)" }.joined(separator: "\n"))
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        try capture("light-multiline-380.png")
        let fit = ViewProbe.reportedSize(of: ChatView(model: model).environment(\.isLightTerminal, true).memoryPhotos(),
                                         proposedWidth: 356, height: 370)
        #expect(fit.width <= 356 && fit.height <= 370)
        let original = model.draft.text
        model.startLightTopic()
        model.setTopicStartText("새로운 업무를 정리해 주세요.")
        try await Task.sleep(for: .milliseconds(120))
        root.layoutSubtreeIfNeeded()
        try capture("light-topic-380.png")
        #expect(!model.switchTerminalMode())
        #expect(model.topicStart != nil && model.draft.text == original)
        model.overlay = nil
        model.toggleLightPin()
        #expect(window.windowLevel == .normal)
        try #require(model.switchTerminalMode())
        #expect(window.windowLevel == .normal)
        #expect(model.presentation.mode == .full)
        #expect(model.selectedTopicID == id && model.draft.text == original)
        model.setDraftText("")
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        try capture("full-paper.png")
    }

    @Test func largeTextAndLongLabelsAtMinimumWidth() async throws {
        let name = String(repeating: "헤드 이름이 긴 경우 ", count: 8)
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let project = ControlRoomScene.projectID
            let topic = ControlRoomScene.topicID
            server.plugin("GET", "/projects/\(project)", .ok(
                ControlRoomScene.project.replacingOccurrences(of: "Hermes", with: name)))
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([
                Fixture.topic(topic, project: project, title: String(repeating: "오래된 업무 주제 ", count: 12), no: 1, recipient: "default")
            ])))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let store = SettingsStore(defaults: h.settings, center: h.center)
        store.reduceMotion = .alwaysOn
        store.bodyTextSize = .extraLarge
        model.presentation.onSwitch = { _ in true }
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopic != nil })
        #expect(model.isMotionReduced(system: false))
        #expect(model.headProject?.members.first?.displayNameOrProfile == name)
        let size = ViewProbe.reportedSize(of: LightHeader(model: model), proposedWidth: 356, height: 138)
        #expect(size.width <= 356 && size.height == 138)
        let source = BodyTextSizeSource(defaults: h.settings)
        #expect(source.size == .extraLarge)
        let text = FormattedMessageText(source: String(repeating: "**중요**한 업무를 정리해 주세요. ", count: 6),
                                        style: MessageTextStyle(), sizeSource: source, onMention: { _ in }, onFlight: { _ in })
        let body = ViewProbe.reportedSize(of: text, proposedWidth: 268)
        #expect(body.width <= 268 && body.height > 60)
    }
}

import AppKit
import SwiftUI
import Testing

@testable import HejoApp

/// 앱 자신의 시험 창에서 실제로 노출된 조작과 활성 상태를 읽는다.
@MainActor
func composerNodes(_ view: some View, width: CGFloat) async throws -> [StudioViewLabels.Node] {
    if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 240),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = UUID().uuidString
    window.contentView = NSHostingView(rootView: view.frame(width: width))
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { window.close() }
    var nodes: [StudioViewLabels.Node] = []
    try #require(await waitUntil(timeout: .seconds(3)) {
        window.contentView?.layoutSubtreeIfNeeded()
        nodes = StudioViewLabels.nodes(window)
        return nodes.contains { $0.identifier == "composer.attach" }
    })
    return nodes
}

@MainActor
struct SharedComposerTests {
    private func bindings() -> ComposerBindings {
        ComposerBindings(
            text: .constant("질문"), placeholder: "입력", running: false, canSend: true,
            model: "기본", reasoning: "기본", permission: "제한", disabledReason: "금융 담당 전용",
            send: {}, stop: {})
    }

    @Test func restrictedEditorRoutesOnlySendAndStop() {
        var sends = 0
        var stops = 0
        var value = bindings()
        value.send = { sends += 1 }
        value.stop = { stops += 1 }
        let idle = SharedComposer(bindings: value).editor
        #expect(idle.preferences == nil)
        #expect(idle.onPasteURLs == nil)
        #expect(idle.onPasteImage == nil)
        idle.onKeyAction(.acceptMention)
        idle.onKeyAction(.cyclePermission)
        idle.onKeyAction(.stop)
        #expect(stops == 0 && sends == 0)
        idle.onKeyAction(.send(.queue))
        value.running = true
        let busy = SharedComposer(bindings: value).editor
        busy.onKeyAction(.send(.queue))
        busy.onKeyAction(.send(.steer))
        busy.onKeyAction(.stop)
        value.running = false
        value.canSend = false
        SharedComposer(bindings: value).editor.onKeyAction(.send(.queue))
        #expect(sends == 1 && stops == 1)
    }

    @Test func unknownUsageIsNeverShownAsZero() {
        var value = bindings()
        #expect(value.usageLabel == "알 수 없음")
        value.usage = .nan
        #expect(value.usageLabel == "알 수 없음")
        value.usage = 0
        #expect(value.usageLabel == "0%")
        value.usage = 0.25
        #expect(value.usageLabel == "25%")
    }

    @Test func studioKeepsAllPickerChipsAtBothWidths() async throws {
        let fake = FakeStudioSessionClient()
        await fake.setJobs([StudioFixture.job("j1", reasoning: "low", access: "approve")])
        let workspace = StudioWorkspaceModel(client: fake)
        workspace.agents = StudioFixture.agents
        await workspace.configure(developer: "dev", server: "s")
        workspace.text = "시험 초안"
        let views: [(AnyView, [String], [Bool])] = [
            (AnyView(StudioComposer(workspace: workspace)), ["Model A", "Low", "격리 실행"], [true, true, false]),
            (AnyView(StudioTabComposer(workspace: workspace)), ["세션 설정", "세션 설정", "Paseo 권한"], [false, false, false]),
            (AnyView(StudioChatComposer(workspace: workspace)), ["기본 모델", "기본 추론", "격리 실행"], [false, false, false]),
            (AnyView(StudioAccessComposer(workspace: workspace)), ["Model A", "Low", "사용자 승인"], [true, true, true]),
            (AnyView(StudioPaseoComposer(workspace: workspace)), ["Model A", "Low", "Paseo 권한"], [true, true, false]),
        ]
        for (view, labels, enabled) in views {
            for width: CGFloat in [316, 720] {
                let nodes = try await composerNodes(view, width: width)
                let controls = ["model", "reasoning", "permission", "attach", "send"]
                let buttons = try controls.map { name in
                    try #require(nodes.first { $0.identifier == "composer." + name })
                }
                #expect(buttons.prefix(3).map(\.label) == labels)
                #expect(buttons.map(\.enabled) == enabled + [false, true])
                #expect(!nodes.contains { ["composer.settings", "composer.stop"].contains($0.identifier) })
            }
        }
        var picked: [String] = []
        let bindings = workspace.accessComposerBindings(open: { picked.append($0.rawValue) },
                                                       chooseAccess: { picked.append("access") })
        bindings.chooseModel?()
        bindings.chooseReasoning?()
        bindings.choosePermission?()
        #expect(picked == ["model", "reasoning", "access"])
    }

    @Test func studioRunningRetainsSingleStopButton() async throws {
        let fake = FakeStudioSessionClient()
        await fake.setJobs([StudioFixture.job("j1", state: "running", busy: true, capabilities: StudioFixture.running)])
        let workspace = StudioWorkspaceModel(client: fake)
        workspace.agents = StudioFixture.agents
        await workspace.configure(developer: "dev", server: "s")
        workspace.text = "보낼 초안"
        for width: CGFloat in [316, 720] {
            let nodes = try await composerNodes(StudioComposer(workspace: workspace), width: width)
            #expect(nodes.filter { $0.identifier == "composer.stop" && $0.enabled }.count == 1)
            #expect(!nodes.contains { $0.identifier == "composer.send" || $0.identifier == "composer.settings" })
        }
    }
}

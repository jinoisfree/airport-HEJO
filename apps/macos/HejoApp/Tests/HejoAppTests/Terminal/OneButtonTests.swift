import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor
struct OneButtonTests {
    private func composer(_ text: String, running: Bool = true, ready: Bool = true,
                          queues: Bool = true, attached: Bool = false) -> some View {
        let value = ComposerBindings(
            text: .constant(text), placeholder: "이어서 대화하기", running: running, canSend: ready,
            model: "기본", reasoning: "High", permission: "Ask", disabledReason: "",
            send: {}, stop: {}, usage: 0.25, attach: {}, chooseModel: {}, chooseReasoning: {}, choosePermission: {},
            photos: attached ? [ComposerPhoto(id: "sample", name: "sample.png", preview: nil)] : [])
        var view = SharedComposer(bindings: value)
        view.allowsQueuedSend = queues
        view.side = .chat
        return view
    }

    @Test func actionDependsOnTextAndQueueSupport() async throws {
        for (view, name, enabled) in [
            (composer("", attached: true), "stop", true),
            (composer(" \n\t"), "stop", true),
            (composer("그리고", ready: false), "send", false),
            (composer("그리고"), "send", true),
            (composer("그리고", queues: false), "stop", true),
            (composer("", running: false, ready: false), "send", false)
        ] {
            let nodes = try await composerNodes(view, width: 480).filter {
                ["composer.send", "composer.stop"].contains($0.identifier)
            }
            #expect(nodes.map(\.identifier) == ["composer." + name])
            #expect(nodes.first?.label == (name == "stop" ? "정지" : "보내기"))
            #expect(nodes.first?.enabled == enabled)
        }
    }

    @Test func firstMarkedCharacterPreservesFocusAndFrame() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.model.shutdown(); h.cleanup() }
        await h.loadComposer()
        let topic = try #require(h.model.selectedTopic)
        let window = RowInteraction.show(ComposerView(model: h.model, topic: topic).frame(width: 540, height: 240),
                                         size: CGSize(width: 540, height: 240))
        defer { RowInteraction.close(window) }
        func editor(_ view: NSView) -> ComposerNSTextView? {
            if let field = view as? ComposerNSTextView { return field }
            for child in view.subviews { if let field = editor(child) { return field } }
            return nil
        }
        let content = try #require(window.contentView)
        let field = try #require(editor(content))
        try #require(window.makeFirstResponder(field))
        let stop = try #require(RowInteraction.find(window, identifier: "composer.stop").first).frame
        field.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(await waitUntil {
            RowInteraction.find(window, identifier: "composer.send").first?.frame == stop
        })
        #expect(RowInteraction.find(window, identifier: "composer.stop").isEmpty)
        #expect(window.firstResponder === field && field.hasMarkedText())
        field.insertText("", replacementRange: field.markedRange())
        #expect(await waitUntil { RowInteraction.find(window, identifier: "composer.stop").first?.frame == stop })
    }

    @MainActor @Observable final class Draft {
        var text = "그리고"
        var sends = 0
        var stops = 0
        @ObservationIgnored var now = ContinuousClock.now
    }

    private struct FixtureView: View {
        let draft: Draft

        var body: some View {
            let bindings = ComposerBindings(
                text: Binding(get: { draft.text }, set: { draft.text = $0 }),
                placeholder: "입력", running: true, canSend: !draft.text.isEmpty,
                model: "기본", reasoning: "High", permission: "Ask", disabledReason: "",
                send: { draft.sends += 1; draft.text = "" }, stop: { draft.stops += 1 })
            return SharedComposer(bindings: bindings, editor: bindings.basicEditor, allowsQueuedSend: true,
                                  pressTime: { draft.now }, contextHelp: "", sendHelp: "대기 보내기",
                                  header: {}, attachment: {}, context: {})
        }
    }

    @Test func pressCannotCrossActionsOrStopImmediatelyAfterSending() async throws {
        let draft = Draft()
        let window = RowInteraction.show(FixtureView(draft: draft).frame(width: 480, height: 160),
                                         size: CGSize(width: 480, height: 160))
        defer { RowInteraction.close(window) }
        func visible(_ id: String) -> Bool { RowInteraction.find(window, identifier: id).count == 1 }
        try #require(await waitUntil { visible("composer.send") })
        let button = try #require(RowInteraction.find(window, identifier: "composer.send").first)
        #expect(button.help == "대기 보내기")
        let point = CGPoint(x: button.frame.midX, y: button.frame.midY)
        func mouse(_ type: NSEvent.EventType, offset: CGFloat = 0) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: window.convertPoint(fromScreen: CGPoint(x: point.x + offset, y: point.y)), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        await RowInteraction.click(window, screenPoint: point)
        try #require(await waitUntil { visible("composer.stop") })
        // 접근성 트리 조회에 걸린 실제 시간과 관계없이 경계 양쪽을 확인한다.
        draft.now += .milliseconds(499)
        await RowInteraction.click(window, screenPoint: point)
        #expect(draft.sends == 1 && draft.stops == 0)
        try mouse(.leftMouseDown)
        try await Task.sleep(for: .milliseconds(60))
        draft.now += .milliseconds(1)
        try mouse(.leftMouseUp)
        #expect(draft.sends == 1 && draft.stops == 0)
        await RowInteraction.click(window, screenPoint: point)
        #expect(draft.stops == 1)

        try mouse(.leftMouseDown)
        try await Task.sleep(for: .milliseconds(60))
        draft.now += .milliseconds(1)
        draft.text = "다음"
        try #require(await waitUntil { visible("composer.send") })
        try mouse(.leftMouseUp)
        #expect(draft.sends == 1 && draft.stops == 1)
        await Task.yield()
        try mouse(.leftMouseDown)
        try await Task.sleep(for: .milliseconds(60))
        draft.now += .milliseconds(1)
        draft.text = ""
        try #require(await waitUntil { visible("composer.stop") })
        draft.now += .milliseconds(550)
        try mouse(.leftMouseUp)
        #expect(draft.sends == 1 && draft.stops == 1)

        draft.text = "다시"
        try #require(await waitUntil { visible("composer.send") })
        try mouse(.leftMouseDown)
        try await Task.sleep(for: .milliseconds(60))
        draft.now += .milliseconds(1)
        draft.text = ""
        try #require(await waitUntil { visible("composer.stop") })
        draft.now += .milliseconds(550)
        try mouse(.leftMouseDragged, offset: -100)
        try await Task.sleep(for: .milliseconds(60))
        try mouse(.leftMouseDragged)
        try await Task.sleep(for: .milliseconds(60))
        try mouse(.leftMouseUp)
        #expect(draft.sends == 1 && draft.stops == 1)
        await RowInteraction.click(window, screenPoint: point)
        #expect(draft.sends == 1 && draft.stops == 2)
    }

    @Test func renderActions() async throws {
        guard let path = ProcessInfo.processInfo.environment["HEJO_ONE_BUTTON_PNG"] else { return }
        let grid = VStack(spacing: 0) {
            ForEach([true, false], id: \.self) { dark in
                HStack(spacing: 16) {
                    composer("", ready: false).frame(width: 440)
                    composer("그리고").frame(width: 440)
                }
                .environment(\.palette, TerminalPalette.make(isDark: dark))
                .environment(\.colorScheme, dark ? .dark : .light)
                .padding(16).background(dark ? Color.black : Color.white)
            }
        }
        let window = RowInteraction.show(grid, size: CGSize(width: 928, height: 288))
        defer { RowInteraction.close(window) }
        let view = try #require(window.contentView)
        try #require(await waitUntil { RowInteraction.find(window, identifier: "composer.send").count == 2 })
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path))
    }
}

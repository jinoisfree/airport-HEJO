import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct StudioKeyboardTests {
    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants($0) }
    }

    private func arrow(_ window: NSWindow, right: Bool) throws {
        let key = right ? "\u{f703}" : "\u{f702}"
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: right ? 124 : 123))
        window.sendEvent(event)
    }

    @Test func switchesAndSearchKeepDraft() async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let (context, _) = StudioNavigationTests.fixture(defaults, hasProfile: true)
        let navigation = context.navigation
        navigation.select(.agents, target: .tools)
        let host = NSHostingView(rootView: SettingsRootView(context: context)
            .environment(\.palette, TerminalPalette.make(isDark: true)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 720),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        let controls = descendants(host).compactMap { $0 as? NSSegmentedControl }
        let tabs = try #require(controls.first { $0.segmentCount == 3 })
        #expect(tabs.selectedSegment == 1)
        try #require(window.makeFirstResponder(tabs))
        try arrow(window, right: true)
        try await settle()
        #expect(tabs.selectedSegment == 2)
        #expect(navigation.target == nil)
        let panes = try #require(controls.first { $0.label(forSegment: 1) == "AI 개발실" })
        try #require(window.makeFirstResponder(panes))
        try arrow(window, right: true)
        try await settle()
        #expect(panes.selectedSegment == 1)
        let prompt = try #require(descendants(host).compactMap { $0 as? ComposerNSTextView }
            .first { $0.accessibilityIdentifier() == "settings.studio.prompt" })
        try #require(window.makeFirstResponder(prompt))
        prompt.insertText("모의 도구 초안", replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(window.makeFirstResponder(panes))
        try arrow(window, right: false)
        try await settle()
        #expect(tabs.selectedSegment == 2)
        navigation.select(.agents, target: .approval)
        try await settle()
        #expect(tabs.selectedSegment == 0)
        navigation.select(.agents, target: .studioDevelopment)
        try await settle()
        #expect(panes.selectedSegment == 1)
        #expect(prompt.string == "모의 도구 초안")
        #expect(prompt.window === window)
    }
}

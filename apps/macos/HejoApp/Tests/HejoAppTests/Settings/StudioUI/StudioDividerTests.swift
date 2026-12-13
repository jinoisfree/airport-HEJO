import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct StudioDividerTests {
    private final class Selection {
        var highlight: SettingsAnchor?
    }

    private func divider(in view: NSView) -> ResizeCursorView? {
        if let handle = view as? ResizeCursorView,
           handle.accessibilityLabel() == "에이전트 관리 너비" { return handle }
        for child in view.subviews {
            if let handle = divider(in: child) { return handle }
        }
        return nil
    }

    @Test func adjustsManagementWidthAndKeepsItAcrossSearchAndCompactLayout() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let (context, api) = StudioNavigationTests.fixture(defaults, hasProfile: true)
        context.navigation.select(.agents, target: .employee)
        let selection = Selection()
        let host = NSHostingView(rootView: SettingsRootView(context: context)
            .onPreferenceChange(HighlightedSetting.self) { selection.highlight = $0 }
            .environment(\.palette, TerminalPalette.make(isDark: true)))
        let wide = CGSize(width: 1280, height: 720)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: wide),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func rendered(_ condition: () -> Bool) async throws {
            let ready = await waitUntil(timeout: .seconds(2)) {
                host.layoutSubtreeIfNeeded()
                return condition()
            }
            try #require(ready)
        }
        try await rendered {
            api.requests.contains("GET /agents") && !context.employeeActivity.busy && divider(in: host) != nil
        }
        let handle = try #require(divider(in: host))
        #expect(handle.isAccessibilityElement())
        #expect(handle.accessibilityRole() == .slider)
        #expect((handle.accessibilityMinValue() as? NSNumber)?.intValue == 425)
        let maximum = try #require((handle.accessibilityMaxValue() as? NSNumber)?.intValue)
        // 216pt 사이드바 옆 구분선은 화면 배율에 따라 0.5pt 또는 1pt다.
        #expect((599...600).contains(maximum))
        let initial = try #require((handle.accessibilityValue() as? NSNumber)?.intValue)
        let origin = handle.convert(handle.bounds, to: host).minX

        // 접근성 값은 즉시 갱신되므로 실제 손잡이도 그만큼 이동했는지 함께 확인한다.
        func verify(_ width: Int) async throws {
            try await rendered {
                guard let current = divider(in: host),
                      (current.accessibilityValue() as? NSNumber)?.intValue == width else { return false }
                let displacement = current.convert(current.bounds, to: host).minX - origin
                return abs(displacement - CGFloat(width - initial)) <= 1
            }
        }
        let center = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        let receiver = try #require(host.hitTest(host.convert(center, from: nil)))
        #expect(receiver !== host)
        func mouse(_ type: NSEvent.EventType, offset: CGFloat) throws {
            let event = try #require(NSEvent.mouseEvent(with: type,
                location: NSPoint(x: center.x + offset, y: center.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: receiver.mouseDown(with: event)
            case .leftMouseDragged: receiver.mouseDragged(with: event)
            case .leftMouseUp: receiver.mouseUp(with: event)
            default: Issue.record("예상하지 못한 마우스 입력")
            }
        }
        try mouse(.leftMouseDown, offset: 0)
        try mouse(.leftMouseDragged, offset: 12)
        try mouse(.leftMouseDragged, offset: 32)
        try mouse(.leftMouseUp, offset: 32)
        try await verify(initial + 32)
        func key(_ code: UInt16, _ text: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        try key(124, "\u{f703}")
        try await verify(initial + 56)
        try key(123, "\u{f702}")
        try await verify(initial + 32)
        try key(36, "\r")
        try await verify(initial)
        try #require(handle.accessibilityPerformIncrement())
        try await verify(initial + 24)
        try #require(handle.accessibilityPerformDecrement())
        try await verify(initial)
        for _ in 0...((initial - 425) / 24 + 1) { try #require(handle.accessibilityPerformDecrement()) }
        try await verify(425)
        for _ in 0...((maximum - 425) / 24 + 1) { try #require(handle.accessibilityPerformIncrement()) }
        try await verify(maximum)
        try #require(handle.accessibilityPerformDecrement())
        try await verify(maximum - 24)

        let result = try #require(SettingsSearch.results(for: "개발실").first)
        context.navigation.select(result.tab, target: result)
        try await rendered { selection.highlight == .studioDevelopment }
        try await verify(maximum - 24)
        window.setContentSize(CGSize(width: 900, height: wide.height))
        try await rendered { host.bounds.width == 900 && divider(in: host) == nil }
        window.setContentSize(wide)
        try await verify(maximum - 24)
    }
}

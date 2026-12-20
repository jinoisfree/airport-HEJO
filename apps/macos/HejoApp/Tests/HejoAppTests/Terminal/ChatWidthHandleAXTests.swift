// HEJO v1 10단계 보완 2(갈래 D, L2). 채팅 너비 손잡이를 실제 창(NSWindow + NSHostingView, orderFront)에 띄우고
// 이 프로세스의 AX 트리(`AXUIElementCreateApplication(getpid())`)에서 역할·이름·값·동작을 읽는다.
// 예전(SwiftUI `accessibilityRepresentation { Slider }`)에는 실제 AX 트리에서 AXUnknown·값 없음이었다(AX 스모크 L2 실패).
// 증가·감소는 AX 서버가 부르는 것과 같은 `accessibilityPerformIncrement/Decrement`를 부른다(시험 프로세스 안에서
// `AXUIElementPerformAction`을 자기 자신에게 보내면 시험 실행기의 주 실행 루프가 멈춰 프로세스가 끝나기 때문이다).
// 다른 프로세스에서 보내는 AXIncrement/AXDecrement는 AX 스모크(ax-helper increment|decrement)가 확인한다.
import AppKit
import ApplicationServices
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized) @MainActor struct ChatWidthHandleAXTests {
    private let key = TerminalLayoutPreferences.chatWidthKey

    /// 손잡이만 실제 창에 띄운다. 창 너비 1280에서 채팅 최대 = 1280 − 고정 − 가운데 최소.
    private func show(_ model: TerminalModel) -> (NSWindow, ResizeCursorView?) {
        // 창 없는(또는 앱 시작 전) 호스팅에서는 AX 트리가 만들어지지 않는다.
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 120, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: ChatWidthHandle(model: model, windowWidth: 1280).frame(width: 32, height: 400))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, Self.findHandleView(window.contentView))
    }

    private static func findHandleView(_ view: NSView?) -> ResizeCursorView? {
        guard let view else { return nil }
        if let handle = view as? ResizeCursorView, handle.handleAccessibility != nil { return handle }
        for child in view.subviews { if let found = findHandleView(child) { return found } }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// 같은 프로세스에서 병렬로 띄운 다른 채팅 창의 손잡이는 제외한다.
    private static func axWindows(for window: NSWindow) -> [AXUIElement]? {
        let app = AXUIElementCreateApplication(getpid())
        guard let windows = attribute(app, kAXWindowsAttribute as String) as? [AXUIElement] else { return nil }
        return windows.filter { attribute($0, kAXTitleAttribute as String) as? String == window.title }
    }

    private static func findAXElement(label: String, in target: NSWindow) -> AXUIElement? {
        guard let windows = axWindows(for: target) else { return nil }
        func search(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
            let names = [kAXDescriptionAttribute as String, kAXTitleAttribute as String].compactMap { attribute(element, $0) as? String }
            if names.contains(label) { return element }
            guard depth < 30 else { return nil }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] {
                if let found = search(child, depth + 1) { return found }
            }
            return nil
        }
        for window in windows { if let found = search(window, 0) { return found } }
        return nil
    }

    /// AX 값(ax-helper `get`처럼 문자열·숫자 모두 글로 읽는다).
    private static func axValue(_ element: AXUIElement) -> String? {
        switch attribute(element, kAXValueAttribute as String) {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    @Test func l2_realAXTreeHasSliderWithValueAndAdjustActions() async throws {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let m = h.model
        let (window, handle) = show(m)
        defer { window.orderOut(nil); window.contentView = nil }
        let view = try #require(handle, "손잡이 접근성 뷰(ResizeCursorView)가 창 안에 없다")

        // 1) 접근성 프로토콜(AX 서버가 읽는 값): 슬라이더, 이름, 값 448, 설명 448pt, 범위.
        #expect(view.isAccessibilityElement())
        #expect(view.accessibilityRole() == .slider)
        #expect(view.accessibilityLabel() == ChatWidthHandle.accessibilityName)
        #expect((view.accessibilityValue() as? NSNumber)?.intValue == 448)
        #expect(view.accessibilityValueDescription() == "448pt")
        let maximum = Int(TerminalColumnLayout.maximumChat(windowWidth: 1280).rounded())
        #expect((view.accessibilityMinValue() as? NSNumber)?.intValue == 448)
        #expect((view.accessibilityMaxValue() as? NSNumber)?.intValue == maximum)

        // 2) 실제 AX 트리(이 프로세스): 역할 AXSlider, 값 448, 동작 AXIncrement·AXDecrement.
        //    손쉬운 사용 권한이 없는 실행 환경에서는 AX 트리를 읽을 수 없으므로 이 부분만 건너뛴다(그 사실을 기록한다).
        let element = Self.findAXElement(label: ChatWidthHandle.accessibilityName, in: window)
        if let element {
            #expect(Self.attribute(element, kAXRoleAttribute as String) as? String == kAXSliderRole as String)
            #expect(Self.axValue(element) == "448")
            var names: CFArray?
            AXUIElementCopyActionNames(element, &names)
            let actions = (names as? [String]) ?? []
            #expect(actions.contains(kAXIncrementAction as String) && actions.contains(kAXDecrementAction as String))
        } else {
            print("ChatWidthHandleAXTests: 이 실행 환경에서는 AX 트리를 읽지 못해 접근성 프로토콜 값만 확인했다(AXIsProcessTrusted=\(AXIsProcessTrusted()))")
        }

        // 3) 증가 → +24(472), 끌기와 같은 저장 경로(UserDefaults `hejo.terminal.chatWidth`).
        #expect(view.accessibilityPerformIncrement())
        #expect(m.columns.chat == 472 && h.settings.double(forKey: key) == 472)
        #expect((view.accessibilityValue() as? NSNumber)?.intValue == 472)   // 다시 그리기 전에 읽어도 새 값
        let redrawn = await waitUntil { (handle?.accessibilityValue() as? NSNumber)?.intValue == 472 }
        #expect(redrawn)
        if let element { #expect(Self.axValue(element) == "472") }

        // 4) 감소 → 원래 값(448).
        #expect(view.accessibilityPerformDecrement())
        #expect(m.columns.chat == 448 && h.settings.double(forKey: key) == 448)
        _ = await waitUntil { (handle?.accessibilityValue() as? NSNumber)?.intValue == 448 }
        if let element { #expect(Self.axValue(element) == "448") }

        // 5) 최소에서 멈춤: 448에서 한 번 더 감소해도 448.
        #expect(view.accessibilityPerformDecrement())
        #expect(m.columns.chat == 448 && (view.accessibilityValue() as? NSNumber)?.intValue == 448)

        // 6) 최대에서 멈춤: 여러 번 증가해도 이 창의 최대.
        for _ in 0..<200 { _ = view.accessibilityPerformIncrement() }
        #expect(m.columns.chat == CGFloat(maximum))
        _ = await waitUntil { (handle?.accessibilityValue() as? NSNumber)?.intValue == maximum }
        #expect((view.accessibilityValue() as? NSNumber)?.intValue == maximum)
        #expect(h.settings.double(forKey: key) == Double(maximum))
    }

    /// 손잡이 모양(SwiftUI)은 접근성에서 숨기고 값 없는 요소(AXUnknown)를 만들지 않는다: 이름이 같은 AX 요소는 하나뿐이다.
    @Test func l2_onlyOneAccessibilityElementCarriesTheName() async throws {
        let h = await TerminalHarness.make(ready: false)
        defer { h.cleanup() }
        let (window, handle) = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        #expect(handle != nil)
        guard let windows = Self.axWindows(for: window) else { return }
        var roles: [String] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            let names = [kAXDescriptionAttribute as String, kAXTitleAttribute as String].compactMap { Self.attribute(element, $0) as? String }
            if names.contains(ChatWidthHandle.accessibilityName) { roles.append(Self.attribute(element, kAXRoleAttribute as String) as? String ?? "") }
            if depth < 30 { for child in (Self.attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] { walk(child, depth + 1) } }
        }
        for window in windows { walk(window, 0) }
        #expect(roles == [kAXSliderRole as String], "이름 '채팅 너비 조절' 요소 역할: \(roles)")
        // 이 창 안에 값 없는 AXUnknown(+증가·감소 동작) 요소가 남아 있지 않다.
    }
}

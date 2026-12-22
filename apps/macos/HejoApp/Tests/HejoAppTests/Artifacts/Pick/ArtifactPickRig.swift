import AppKit
import SwiftUI
import Testing

@testable import HejoApp

/// 화면을 실제 창(앱의 터미널과 같은 패널)에 띄우고 마우스·키를 앱의 정상 경로로 보낸다. 클립보드는 이름 있는 시험용만 쓴다.
@MainActor
final class ArtifactPickRig {
    let window: TerminalPanel
    let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.artifact.pick." + UUID().uuidString))
    private let previousMenu: NSMenu?

    init(_ view: some View, size: CGSize = CGSize(width: 900, height: 640), dark: Bool = true) {
        board.clearContents()
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        window = TerminalPanel(
            contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: size), styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let palette = TerminalPalette.make(isDark: dark)
        let hosting = NSHostingView(rootView: view
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(palette.background)
            .environment(\.palette, palette)
            .environment(\.hejoReduceMotion, true)
            .environment(\.artifactPickPasteboard, board))
        hosting.sizingOptions = []
        window.contentView = hosting
        keepTestLoopRunning()
        window.makeKeyAndOrderFront(nil)
        spin()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        NSApp.mainMenu = previousMenu
        board.releaseGlobally()
    }

    func spin(_ seconds: TimeInterval = 0.03) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// 조건이 맞을 때까지 화면을 돌리며 기다린다.
    @discardableResult
    func until(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            spin(0.01)
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        } while ContinuousClock.now < deadline
        return false
    }

    // MARK: 찾기

    private func views<T: NSView>(_ type: T.Type) -> [T] {
        func walk(_ view: NSView) -> [T] { [view as? T].compactMap { $0 } + view.subviews.flatMap(walk) }
        return window.contentView.map(walk) ?? []
    }

    func field(_ id: String) -> ArtifactPickTextView? { views(ArtifactPickTextView.self).first { $0.accessibilityIdentifier() == id } }
    func dialogButton(_ id: String) -> ArtifactDialogKeyView? { views(ArtifactDialogKeyView.self).first { $0.accessibilityIdentifier() == id } }
    var dialogButtons: [String] { views(ArtifactDialogKeyView.self).map { $0.accessibilityIdentifier() } }

    func node(_ id: String) -> StudioViewLabels.Node? { StudioViewLabels.nodes(window).first { $0.identifier == id } }
    func ax(_ id: String) -> AXNode? { node(id).map { AXNode(element: $0.element) } }

    /// 커서가 있는 곳의 식별자.
    var focused: String? { (window.firstResponder as? NSView)?.accessibilityIdentifier() }

    // MARK: 누르기

    /// 함께 도는 다른 시험의 창이 키 창을 가져갔으면 되찾는다. 키 창이 아니면 첫 누르기는 창을 깨우는 데만 쓰이고 사라진다.
    private func takeKey() -> Bool {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        if NSApp.keyWindow === window { return true }
        Issue.record("시험 창이 키 창이 아니다")
        return false
    }

    func click(at point: NSPoint) {
        guard takeKey() else { return }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
            spin()
        }
    }

    /// 창의 단추를 그 자리에서 마우스로 누른다.
    func clickDialog(_ id: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let button = dialogButton(id) else {
            Issue.record("창에 \(id) 단추가 없다. 있는 것: \(dialogButtons)", sourceLocation: sourceLocation)
            return
        }
        let frame = button.convert(button.bounds, to: nil)
        click(at: NSPoint(x: frame.midX, y: frame.midY))
    }

    /// 접근성 트리에서 찾은 단추를 그 자리에서 마우스로 누른다.
    func press(_ id: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        _ = await until { node(id) != nil }
        guard let found = ax(id) else {
            Issue.record("화면에 \(id)가 없다", sourceLocation: sourceLocation)
            return
        }
        let frame = window.convertFromScreen(found.frame)
        click(at: NSPoint(x: frame.midX, y: frame.midY))
    }

    // MARK: 키

    func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) {
        guard takeKey() else { return }
        let shown = flags.contains(.shift) ? characters.uppercased() : characters
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: shown,
            isARepeat: repeated, keyCode: code)!
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        spin()
    }

    func enter(repeated: Bool = false) { key("\r", code: 36, repeated: repeated) }
    func escape() { key("\u{1b}", code: 53) }
    func tab(back: Bool = false) { key("\t", code: 48, back ? .shift : []) }
    func space() { key(" ", code: 49) }

    /// 지금 칸의 글을 모두 이것으로 바꿔 쓴다.
    func write(_ text: String, in id: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let field = field(id) else {
            Issue.record("\(id) 칸이 없다", sourceLocation: sourceLocation)
            return
        }
        window.makeFirstResponder(field)
        field.selectAll(nil)
        field.insertText(text, replacementRange: field.selectedRange())
        spin()
    }

    /// 눈으로 볼 그림. 폴더를 정했을 때만 남긴다.
    func render(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["HEJO_TEST_RENDER_DIR"], let view = window.contentView else { return }
        spin()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}

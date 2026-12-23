// 공용 입력칸 시험 틀(핸드오프 5절, T4). `ComposerEditCommandTests`와 같은 방식이다:
// 실제 `TerminalPanel` 창을 키 창으로 만들고 키는 `NSApplication.sendEvent`로 보낸다. 입력칸에는 이름 있는 시험용 클립보드만 넣고,
// 동작 하나하나의 앞뒤로 일반 클립보드의 바뀐 횟수가 같음을 확인한다(일반 클립보드는 읽지도 쓰지도 않는다).
// 보안 입력은 실제 시스템 스위치 대신 세는 함수를 넣어 켜고 끈 횟수만 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
final class SkillInputStore: ObservableObject {
    @Published var name = ""
    @Published var body = ""
    @Published var secret = ""
    @Published var folder = ""
    /// 바깥 값이 한 박자 늦게 따라오는 칸(값을 `send`로 보내는 화면과 같은 모양).
    @Published var lagged = ""
    @Published var tick = 0
    @Published var error: String?
    @Published var enabled = true
    @Published var dark = true
    @Published var typeSize: DynamicTypeSize = .large
    @Published var showsSecret = true
    /// 모든 칸(비밀 칸도)에 `onLiveText`를 넣는가. 꺼져 있으면 nil이다.
    let reportsLive: Bool
    /// 알림을 받을 때마다 화면을 다시 그린다(검색 화면처럼).
    var rerendersOnLive = false
    /// 칸이 알린 글. `tick`은 불린 closure가 만들어진 때의 값이다.
    var lives: [(id: String, text: String, tick: Int)] = []
    var submits: [String] = []
    var cancels: [String] = []

    init(reportsLive: Bool = false) { self.reportsLive = reportsLive }

    func liveTexts(_ id: String) -> [String] { lives.filter { $0.id == id }.map(\.text) }
}

enum SkillInputID {
    static let name = "skill.test.name"
    static let body = "skill.test.body"
    static let secret = "skill.test.key"
    static let folder = "skill.test.folder"
    static let lagged = "skill.test.lagged"
}

private struct SkillInputHost: View {
    @ObservedObject var store: SkillInputStore
    let board: NSPasteboard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("갱신 \(store.tick)")
            SkillInputField(
                kind: .singleLine, label: "이름", text: $store.name, placeholder: "스킬 이름", help: "스킬 이름이에요", error: store.error,
                limit: 64, accessibilityID: SkillInputID.name, pasteboard: board,
                onSubmit: { store.submits.append("name") }, onCancel: { store.cancels.append("name") }, onLiveText: live(SkillInputID.name))
            SkillInputField(
                kind: .multiLine(minHeight: 60), label: "본문", text: $store.body, limit: 100_000, accessibilityID: SkillInputID.body,
                pasteboard: board, onSubmit: { store.submits.append("body") }, onCancel: { store.cancels.append("body") },
                onLiveText: live(SkillInputID.body))
            if store.showsSecret {
                SkillInputField(
                    kind: .secret, label: "키", text: $store.secret, help: "저장한 값은 다시 볼 수 없어요", accessibilityID: SkillInputID.secret,
                    pasteboard: board, onSubmit: { store.submits.append("secret") }, onCancel: { store.cancels.append("secret") },
                    onLiveText: live(SkillInputID.secret))
            }
            SkillInputField(
                kind: .singleLine, label: "폴더", text: $store.folder, accessibilityID: SkillInputID.folder, acceptsFolder: true,
                pasteboard: board, onLiveText: live(SkillInputID.folder))
            SkillInputField(
                kind: .singleLine, label: "늦는 칸",
                text: Binding(get: { store.lagged }, set: { value in DispatchQueue.main.async { store.lagged = value } }),
                accessibilityID: SkillInputID.lagged, pasteboard: board, onLiveText: live(SkillInputID.lagged))
        }
        .padding(12)
        .frame(width: 400, alignment: .leading)
        .environment(\.palette, TerminalPalette.make(isDark: store.dark))
        .dynamicTypeSize(store.typeSize)
        .disabled(!store.enabled)
    }

    private func live(_ id: String) -> ((String) -> Void)? {
        guard store.reportsLive else { return nil }
        return { [tick = store.tick] text in
            store.lives.append((id, text, tick))
            if store.rerendersOnLive { store.tick += 1 }
        }
    }
}

/// 끌어 놓기 정보 흉내(실제 끌기는 사람 손이 있어야 하므로, 놓는 순간 뷰가 받는 것만 만든다).
@MainActor
final class SkillInputFakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    var draggingSource: Any? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(board: NSPasteboard, location: NSPoint, window: NSWindow?) {
        draggingPasteboard = board
        draggingLocation = location
        draggingDestinationWindow = window
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
}

/// 글 뷰가 기다리는 마우스 뗌을 시험이 준비한 것으로 돌려주는 창.
final class SkillInputWindow: TerminalPanel {
    var waitingUp: NSEvent?

    override func nextEvent(matching mask: NSEvent.EventTypeMask) -> NSEvent? {
        takeUp(mask) ?? super.nextEvent(matching: mask)
    }

    override func nextEvent(
        matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode, dequeue deqFlag: Bool
    ) -> NSEvent? {
        takeUp(mask) ?? super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: deqFlag)
    }

    private func takeUp(_ mask: NSEvent.EventTypeMask) -> NSEvent? {
        guard mask.contains(.leftMouseUp), let up = waitingUp else { return nil }
        waitingUp = nil
        return up
    }
}

@MainActor
final class SkillInputRig {
    let window: SkillInputWindow
    let board: NSPasteboard
    let dragBoard: NSPasteboard
    let store: SkillInputStore
    /// 창 안의 다른 종류 입력칸(Tab이 공용 입력칸 밖으로도 나가는지 본다).
    let plainField: NSTextField
    private(set) var secureOn = 0
    private(set) var secureOff = 0
    private let previousMenu: NSMenu?
    private let menu: NSMenu?
    private let hosting: NSView

    init(reportsLive: Bool = false) {
        store = SkillInputStore(reportsLive: reportsLive)
        board = NSPasteboard(name: NSPasteboard.Name("hejo.test.skillinput." + UUID().uuidString))
        board.clearContents()
        dragBoard = NSPasteboard(name: NSPasteboard.Name("hejo.test.skillinput.drag." + UUID().uuidString))
        dragBoard.clearContents()
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        menu = NSApp.mainMenu

        window = SkillInputWindow(
            contentRect: NSRect(x: 140, y: 140, width: 440, height: 520), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 520))
        let host = NSHostingView(rootView: SkillInputHost(store: store, board: board))
        host.frame = NSRect(x: 10, y: 60, width: 420, height: 450)
        container.addSubview(host)
        hosting = host
        plainField = NSTextField(frame: NSRect(x: 20, y: 16, width: 360, height: 24))
        container.addSubview(plainField)
        window.contentView = container

        SkillSecureInput.shared.turnOff()
        SkillSecureInput.shared.enable = { [weak self] in self?.secureOn += 1 }
        SkillSecureInput.shared.disable = { [weak self] in self?.secureOff += 1 }

        window.makeKeyAndOrderFront(nil)
        spin()
    }

    func tearDown() {
        window.orderOut(nil)
        window.close()
        SkillSecureInput.shared.turnOff()
        // 다른 시험이 실제 시스템 스위치를 건드리지 않게 세는 함수를 빈 함수로 남긴다(시험 프로세스는 보안 입력을 켜지 않는다).
        SkillSecureInput.shared.enable = {}
        SkillSecureInput.shared.disable = {}
        // 그사이 다른 시험이 제 메뉴를 달았으면 건드리지 않는다.
        if NSApp.mainMenu === menu { NSApp.mainMenu = previousMenu }
        board.releaseGlobally()
        dragBoard.releaseGlobally()
    }

    func spin(_ seconds: TimeInterval = 0.02) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }

    /// `DispatchQueue.main.async`로 미룬 일까지 끝나게 한다(시험 자신이 메인 큐에서 도는 동안에는 `spin`으로 처리되지 않는다).
    func settle() async {
        for _ in 0..<3 { try? await Task.sleep(for: .milliseconds(30)) }
        spin()
    }

    func field(_ id: String, sourceLocation: SourceLocation = #_sourceLocation) -> SkillInputNSTextView {
        func search(_ view: NSView) -> SkillInputNSTextView? {
            if let text = view as? SkillInputNSTextView, text.accessibilityIdentifier() == id { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        guard let found = search(window.contentView!) else {
            Issue.record("입력칸 \(id)이 창에 없다", sourceLocation: sourceLocation)
            return SkillInputNSTextView(usingTextLayoutManager: false)
        }
        return found
    }

    func maybeField(_ id: String) -> SkillInputNSTextView? {
        func search(_ view: NSView) -> SkillInputNSTextView? {
            if let text = view as? SkillInputNSTextView, text.accessibilityIdentifier() == id { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView!)
    }

    @discardableResult
    func focus(_ id: String) -> SkillInputNSTextView {
        let view = field(id)
        _ = ensureKey()
        window.makeFirstResponder(view)
        spin()
        return view
    }

    func ensureKey() -> Bool {
        if NSApp.mainMenu !== menu { NSApp.mainMenu = menu }
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        let isKey = NSApp.keyWindow === window
        #expect(isKey, "시험 창이 키 창이 아니다")
        return isKey
    }

    /// 앱의 정상 경로로 keyDown 하나를 보낸다.
    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) {
        guard ensureKey() else { return }
        let shown = modifiers.contains(.shift) && modifiers.contains(.command) ? characters.uppercased() : characters
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: shown,
            isARepeat: isRepeat, keyCode: code)!
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        spin()
    }

    func returnKey(isRepeat: Bool = false) { key("\r", code: SkillKey.returnKey, isRepeat: isRepeat) }
    func tab() { key("\t", code: SkillKey.tab) }
    func backtab() { key("\u{19}", code: SkillKey.tab, .shift) }
    func escape() { key("\u{1B}", code: SkillKey.escape) }

    /// 클립보드를 채우고 ⌘V.
    func paste(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
        key("v", code: KeyCode.v, .command)
    }

    /// 글을 넣고 되돌리기 기록을 비운다(시험 준비).
    func setText(_ id: String, _ text: String) {
        let view = field(id)
        view.insertText(text, replacementRange: NSRange(location: 0, length: (view.string as NSString).length))
        view.ownUndoManager.removeAllActions()
        spin()
    }

    /// 마우스로 칸을 한 번 누른다(누름과 뗌을 앱의 정상 경로로 보낸다).
    func click(_ view: NSView) {
        guard ensureKey() else { return }
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        click(at: point)
    }

    func click(at point: NSPoint) {
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // 글 뷰는 누른 뒤 뗄 때까지 창에서 이벤트를 기다린다. 뗌을 `NSApp.postEvent`로 줄에 넣으면 실행 루프를 멈추는 신호도 함께 남는데,
        // 그 신호가 바깥 루프에 닿으면 시험 프로세스가 종료 코드 0으로 끝나 버린다. 그래서 창이 뗌을 바로 돌려주게 한다.
        window.waitingUp = mouse(.leftMouseUp)
        expectGeneralPasteboardUnchanged {
            NSApp.sendEvent(mouse(.leftMouseDown))
            if let up = window.waitingUp {
                window.waitingUp = nil
                NSApp.sendEvent(up)
            }
        }
        spin()
    }

    /// 비밀 칸의 눈 버튼을 누른다. 눈 버튼은 글 칸 바로 오른쪽에 있다(칸 사이 6pt, 버튼 22pt).
    func pressReveal() {
        guard let scroll = field(SkillInputID.secret).enclosingScrollView else { return }
        let frame = scroll.convert(scroll.bounds, to: nil)
        click(at: NSPoint(x: frame.maxX + 6 + 11, y: frame.midY))
    }

    func drop(on view: SkillInputNSTextView, at point: NSPoint? = nil) -> (operation: NSDragOperation, accepted: Bool) {
        let location = view.convert(point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let drag = SkillInputFakeDrag(board: dragBoard, location: location, window: window)
        return expectGeneralPasteboardUnchanged {
            let operation = view.draggingEntered(drag)
            let accepted = view.acceptableDragTypes.contains { dragBoard.types?.contains($0) == true }
                && view.prepareForDragOperation(drag) && view.performDragOperation(drag)
            view.draggingExited(drag)
            spin()
            return (operation, accepted)
        }
    }

    func rerender() {
        store.tick += 1
        spin()
    }
}

enum SkillKey {
    static let returnKey: UInt16 = 36, tab: UInt16 = 48, escape: UInt16 = 53, quote: UInt16 = 39, minus: UInt16 = 27
}

extension SkillInputNSTextView {
    /// 첫 글자가 실제로 무엇으로 그려지는지(가린 칸은 점).
    @MainActor var firstGlyphIsBullet: Bool {
        guard let layoutManager, let font, !string.isEmpty else { return false }
        layoutManager.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: 1))
        var character: [UniChar] = [0x2022]
        var glyph: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(font as CTFont, &character, &glyph, 1)
        return layoutManager.cgGlyph(at: 0) == glyph[0]
    }

    /// 한글 입력기의 조합 흐름(자모가 쌓이는 동안 `setMarkedText`).
    @MainActor func compose(_ steps: [String]) {
        for step in steps {
            setMarkedText(step, selectedRange: NSRange(location: (step as NSString).length, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// 입력기가 조합을 확정하는 호출(`insertText`).
    @MainActor func commitComposition(_ text: String) {
        insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}

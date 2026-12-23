// 입력칸의 편집 명령(⌘C·⌘X·⌘V·⌘A·⌘Z·⇧⌘Z, 오른쪽 클릭 메뉴)이 앱 주 메뉴(`MainMenu`)를 거쳐 동작하는가.
// 실제 창을 키 창으로 만들고, 키는 앱의 정상 경로(`NSApplication.sendEvent`로 그 창에 보내는 keyDown)로 넣는다.
// 주 메뉴의 `performKeyEquivalent`는 직접 부르지 않는다(키가 메뉴까지 가지 않는 회귀를 놓치지 않게).
// 입력칸에는 이름 있는 시험용 클립보드만 주입하고, 키 입력·메뉴 동작 하나하나의 바로 앞뒤로 일반 클립보드의 `changeCount`가
// 같음을 확인한다(사용자의 실제 클립보드는 읽지도 쓰지도 않는다). 측정 구간을 동작 앞뒤로 좁힌 까닭: 전체 시험을 함께 돌릴 때
// 이 프로세스 밖(같은 장비의 다른 프로그램)이 일반 클립보드를 바꾸는 일이 있었고, 그때 이 프로세스의 쓰기는 하나도 없었다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

/// 입력칸이 바깥으로 알린 일(키 동작·첨부).
@MainActor
final class ComposerEditRecorder {
    var actions: [ComposerKeyAction] = []
    var pastedURLs: [[URL]] = []
    var pastedImages: [PendingFile] = []
}

/// 시험 창에 올릴 입력칸(글은 이 뷰가 들고 있다).
private struct ComposerEditHost: View {
    let recorder: ComposerEditRecorder
    let pasteboard: NSPasteboard
    @Local private var text = ""

    var body: some View {
        ComposerTextView(
            text: text, isEditable: true, keyContext: ComposerKeyContext(), caretRequest: CaretRequest(),
            onTextChange: { value, _ in text = value },
            onCaretChange: { _ in },
            onKeyAction: { recorder.actions.append($0) },
            onPasteImage: { recorder.pastedImages.append($0) },
            onPasteURLs: { recorder.pastedURLs.append($0) },
            pasteboard: pasteboard)
            .frame(width: 360, height: 80)
    }
}

@MainActor
final class ComposerEditRig {
    let window: NSWindow
    let field: NSTextField
    let board: NSPasteboard
    let recorder = ComposerEditRecorder()
    private let previousMenu: NSMenu?

    init() {
        board = NSPasteboard(name: NSPasteboard.Name("hejo.test.edit." + UUID().uuidString))
        board.clearContents()
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)

        // 실제 터미널 창과 같은 패널(포커스를 빼앗지 않는 `.nonactivatingPanel`). 앱을 활성화하지 않고도 키 창이 된다.
        window = TerminalPanel(
            contentRect: NSRect(x: 120, y: 120, width: 420, height: 200), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        let hosting = NSHostingView(rootView: ComposerEditHost(recorder: recorder, pasteboard: board))
        hosting.frame = NSRect(x: 20, y: 100, width: 360, height: 80)
        container.addSubview(hosting)
        field = NSTextField(frame: NSRect(x: 20, y: 40, width: 360, height: 24))
        container.addSubview(field)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        spin()
    }

    /// 입력칸(`ComposerNSTextView`).
    var composer: ComposerNSTextView {
        func search(_ view: NSView) -> ComposerNSTextView? {
            if let text = view as? ComposerNSTextView { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView!)!
    }

    func focusComposer() {
        window.makeFirstResponder(composer)
        spin()
    }

    /// 이 창이 키 창인지 확인한다. 다른 시험의 창이 키 창이면 단축키가 그 창(일반 클립보드를 쓰는 입력칸)으로 가므로 보내지 않는다.
    func ensureKey() -> Bool {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        let isKey = NSApp.keyWindow === window
        #expect(isKey, "시험 창이 키 창이 아니다")
        return isKey
    }

    /// 앱의 정상 경로로 keyDown 하나를 보낸다.
    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        guard ensureKey() else { return }
        let shown = modifiers.contains(.shift) ? characters.uppercased() : characters
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: shown,
            isARepeat: false, keyCode: code)!
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        spin()
    }

    func spin() {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    func setComposerText(_ text: String) {
        composer.selectAll(nil)
        composer.insertText(text, replacementRange: composer.selectedRange())
        composer.undoManager?.removeAllActions()
        spin()
    }

    func tearDown() {
        window.orderOut(nil)
        window.close()
        NSApp.mainMenu = previousMenu
        board.releaseGlobally()
    }
}

/// 동작 하나(키 입력·메뉴 동작·놓기)의 바로 앞뒤로 일반 클립보드가 바뀌지 않았음을 확인한다(바뀐 횟수만 보고 내용은 읽지 않는다).
@MainActor
func expectGeneralPasteboardUnchanged<T>(sourceLocation: SourceLocation = #_sourceLocation, _ action: () -> T) -> T {
    let before = NSPasteboard.general.changeCount
    let result = action()
    #expect(NSPasteboard.general.changeCount == before, "일반 클립보드가 바뀌었다", sourceLocation: sourceLocation)
    return result
}

enum KeyCode {
    static let a: UInt16 = 0, b: UInt16 = 11, c: UInt16 = 8, v: UInt16 = 9, x: UInt16 = 7, z: UInt16 = 6
    static let returnKey: UInt16 = 36, slash: UInt16 = 44
}

@Suite(.serialized, .oneWindow) @MainActor struct ComposerEditCommandTests {
    @Test func windowIsKeyAndComposerIsFirstResponder() {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.focusComposer()
        #expect(rig.window.isKeyWindow)
        #expect(rig.window.firstResponder === rig.composer)
    }

    // ① ⌘V → 시험용 클립보드의 글이 커서 자리에 들어감
    @Test func pasteInsertsTextAtCaret() {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.focusComposer()
        rig.setComposerText("앞뒤")
        rig.composer.setSelectedRange(NSRange(location: 1, length: 0))
        rig.board.clearContents()
        rig.board.setString("[붙임]", forType: .string)
        rig.key("v", code: KeyCode.v, .command)
        #expect(rig.composer.string == "앞[붙임]뒤")
        #expect(rig.composer.selectedRange() == NSRange(location: 5, length: 0))
    }

    // ② ⌘A → 전체 선택, 이어 ⌘C → 시험용 클립보드에 그 글
    @Test func selectAllThenCopy() {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.focusComposer()
        rig.setComposerText("복사할 글")
        rig.composer.setSelectedRange(NSRange(location: 0, length: 0))
        rig.key("a", code: KeyCode.a, .command)
        #expect(rig.composer.selectedRange() == NSRange(location: 0, length: 5))
        rig.key("c", code: KeyCode.c, .command)
        #expect(rig.board.string(forType: .string) == "복사할 글")
        #expect(rig.composer.string == "복사할 글")
    }

    // ③ ⌘X → 글이 지워지고 시험용 클립보드에 들어감
    // ④ ⌘Z → 되돌아옴, ⇧⌘Z → 다시 실행됨
    @Test func cutThenUndoRedo() {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.focusComposer()
        rig.setComposerText("잘라낼 글")
        rig.key("a", code: KeyCode.a, .command)
        rig.key("x", code: KeyCode.x, .command)
        #expect(rig.composer.string == "")
        #expect(rig.board.string(forType: .string) == "잘라낼 글")
        rig.key("z", code: KeyCode.z, .command)
        #expect(rig.composer.string == "잘라낼 글")
        rig.key("z", code: KeyCode.z, [.command, .shift])
        #expect(rig.composer.string == "")
    }

    // ⑤ 시험용 클립보드에 파일이 있으면 ⌘V가 `attachURLs` 정확히 한 번(글은 안 들어감)
    @Test func pasteFileAttachesOnce() throws {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-edit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("메모.txt")
        try Data("내용".utf8).write(to: file)
        rig.focusComposer()
        rig.board.clearContents()
        rig.board.writeObjects([file as NSURL])
        rig.key("v", code: KeyCode.v, .command)
        #expect(rig.recorder.pastedURLs.count == 1)
        #expect(rig.recorder.pastedURLs.first?.map(\.lastPathComponent) == ["메모.txt"])
        #expect(rig.composer.string == "")
        #expect(rig.recorder.pastedImages.isEmpty)
    }

    // ⑥ 시험용 클립보드에 그림만 있으면 ⌘V가 그림 첨부 한 번
    @Test func pasteImageAttachesOnce() throws {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        rig.focusComposer()
        rig.board.clearContents()
        rig.board.setData(png, forType: .png)
        rig.key("v", code: KeyCode.v, .command)
        #expect(rig.recorder.pastedImages.count == 1)
        #expect(rig.recorder.pastedImages.first?.mime == "image/png")
        #expect(rig.recorder.pastedURLs.isEmpty)
        #expect(rig.composer.string == "")
    }

    // ⑦ ⌘↩·⌘/가 여전히 보내기·모델 순환으로 처리되고 글이 바뀌지 않음
    @Test func composerShortcutsStillWin() {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.focusComposer()
        rig.setComposerText("보낼 글")
        rig.key("\r", code: KeyCode.returnKey, .command)
        rig.key("/", code: KeyCode.slash, .command)
        #expect(rig.recorder.actions == [.send(.queue), .cycleModel])
        #expect(rig.composer.string == "보낼 글")
    }

    // ⑧ 오른쪽 클릭 메뉴에 잘라내기·복사·붙여넣기가 있고, 그 항목의 동작이 ①·②·③과 같은 결과
    @Test func contextMenuCutCopyPaste() throws {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.focusComposer()
        rig.setComposerText("메뉴 글")
        let composer = rig.composer
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: composer.convert(NSPoint(x: 10, y: 10), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(composer.menu(for: event))
        func item(_ action: Selector) -> NSMenuItem? { menu.items.first { $0.action == action } }
        let cut = try #require(item(#selector(NSText.cut(_:))))
        let copy = try #require(item(#selector(NSText.copy(_:))))
        let paste = try #require(item(#selector(NSText.paste(_:))))
        func run(_ menuItem: NSMenuItem) {
            guard rig.ensureKey() else { return }
            expectGeneralPasteboardUnchanged { _ = NSApp.sendAction(menuItem.action!, to: menuItem.target, from: menuItem) }
            rig.spin()
        }

        composer.setSelectedRange(NSRange(location: 0, length: 2))
        run(copy)
        #expect(rig.board.string(forType: .string) == "메뉴")
        #expect(composer.string == "메뉴 글")

        composer.setSelectedRange(NSRange(location: 2, length: 2))
        run(cut)
        #expect(composer.string == "메뉴")
        #expect(rig.board.string(forType: .string) == " 글")

        composer.setSelectedRange(NSRange(location: 0, length: 0))
        run(paste)
        #expect(composer.string == " 글메뉴")
    }

    // ⑨ 같은 창의 일반 글 입력 칸(`NSTextField`)도 ⌘A가 전체 선택, 글을 친 뒤 ⌘Z가 되돌림
    @Test func plainTextFieldGetsSelectAllAndUndo() throws {
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        rig.window.makeFirstResponder(rig.field)
        rig.spin()
        rig.key("a", code: KeyCode.a)
        rig.key("b", code: KeyCode.b)
        #expect(rig.field.stringValue == "ab")
        let editor = try #require(rig.field.currentEditor() as? NSTextView)
        rig.key("a", code: KeyCode.a, .command)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 2))
        rig.key("z", code: KeyCode.z, .command)
        #expect(editor.string == "")
    }

    // ⑩ 주 메뉴에 여섯 항목과 표준 동작(selector)
    @Test func mainMenuHasStandardEditItems() throws {
        let menu = MainMenu.make()
        let edit = try #require(menu.items.first { $0.submenu?.title == MainMenu.editTitle }?.submenu)
        let items = edit.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.action) == [
            Selector(("undo:")), Selector(("redo:")), #selector(NSText.cut(_:)), #selector(NSText.copy(_:)),
            #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)),
        ])
        #expect(items.map(\.title) == ["실행 취소", "다시 실행", "잘라내기", "복사", "붙여넣기", "모두 선택"])
        // ⇧⌘Z는 대문자 글자 "Z"(Shift를 뜻한다)와 ⌘로 적는다.
        #expect(items.map(\.keyEquivalent) == ["z", "Z", "x", "c", "v", "a"])
        #expect(items.allSatisfy { $0.keyEquivalentModifierMask == [.command] })
        #expect(items.allSatisfy { $0.target == nil })
        // 첫 항목은 앱 메뉴 자리다(주 메뉴의 첫 항목은 앱 메뉴로 쓰인다).
        #expect(menu.items.first?.submenu?.title == "HEJO")
    }
}

/// 글이 바뀌는 도중에 높이를 재는 상황. 실제로는 고른 자리를 옮기며 입력기가 바뀔 때 AppKit이 화면 갱신을 끼워 넣는다.
@MainActor
private final class MidEditTextView: NSTextView {
    var measure: (() -> Void)?
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        measure?()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }
}

@MainActor @Suite struct ComposerMeasureTests {
    // 전체 시험에서 두 번, 이 순간에 재다가 NSRangeException으로 프로세스가 죽었다. 여기서 충돌 자체는 재현되지 않아,
    // 바뀌는 중에는 재지 않는다는 것만 확인한다.
    @Test func measuringDuringAnEditKeepsTheLastHeight() throws {
        let composer = ComposerTextView(
            text: "", isEditable: true, keyContext: ComposerKeyContext(), caretRequest: CaretRequest(),
            onTextChange: { _, _ in }, onCaretChange: { _ in }, onKeyAction: { _ in })
        let view = MidEditTextView(usingTextLayoutManager: false)
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 80)
        view.string = String(repeating: "가나다라마 ", count: 30)
        let tall = try #require(composer.measuredHeight(of: view, width: 200))
        var during: [CGFloat?] = []
        view.measure = { during.append(composer.measuredHeight(of: view, width: 200)) }
        view.insertText("", replacementRange: NSRange(location: 0, length: (view.string as NSString).length))
        // 아직 배치하지 않은 글자를 지운다(충돌 기록과 같은 조건).
        view.textStorage?.setAttributedString(NSAttributedString(string: "12345", attributes: view.typingAttributes))
        view.insertText("", replacementRange: NSRange(location: 0, length: 5))
        view.insertText("안녕", replacementRange: NSRange(location: 0, length: 0))
        view.measure = nil
        #expect(during.contains { $0 == nil }, "바뀌는 도중에 재지 못했다: \(during)")
        let short = try #require(composer.measuredHeight(of: view, width: 200))
        #expect(view.string == "안녕" && short < tall)
    }
}

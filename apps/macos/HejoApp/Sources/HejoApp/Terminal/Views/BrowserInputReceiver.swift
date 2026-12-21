import AppKit
import HejoCore
import SwiftUI

/// 이미지와 같은 크기로 겹쳐 두고, 화면이 갱신될 때 입력 대상만 교체한다.
struct BrowserInputReceiver: NSViewRepresentable {
    let send: @MainActor (SecureInputCenter.ScreenInput) -> Bool
    let onBlur: @MainActor () -> Void

    func makeNSView(context: Context) -> BrowserInputEventView { BrowserInputEventView() }

    func updateNSView(_ view: BrowserInputEventView, context: Context) {
        view.send = send
        view.onBlur = onBlur
    }

    static func dismantleNSView(_ view: BrowserInputEventView, coordinator: ()) {
        view.resetInput()
        view.send = nil
        view.onBlur = nil
    }
}

/// 현재 화면을 클릭한 동안만 키보드를 받는다. 편집기나 실행 취소 기록 없이 조합 중인 글자만 둔다.
final class BrowserInputEventView: NSView, @MainActor NSTextInputClient {
    var send: (@MainActor (SecureInputCenter.ScreenInput) -> Bool)?
    var onBlur: (@MainActor () -> Void)?
    private var marked = ""
    private var selection = NSRange()
    private var anchor = CGPoint.zero
    private var keyboardActive = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            resetInput()
        }
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(windowLostFocus(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
        }
    }

    @objc private func windowLostFocus(_ notification: Notification) {
        resetInput()
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let point = SecureScreenLayout.normalized(local, in: bounds),
              window?.makeFirstResponder(self) == true else { return }
        keyboardActive = false
        anchor = local
        discardComposition()
        keyboardActive = send?(.click(point)) == true
    }

    override func scrollWheel(with event: NSEvent) {
        scroll(at: convert(event.locationInWindow, from: nil), deltaY: event.scrollingDeltaY,
               precise: event.hasPreciseScrollingDeltas)
    }

    func scroll(at local: CGPoint, deltaY: CGFloat, precise: Bool) {
        guard let point = SecureScreenLayout.normalized(local, in: bounds) else { return }
        let delta = Self.scrollPixels(deltaY, precise: precise)
        if delta != 0 { _ = send?(.wheel(delta, point)) }
    }

    static func scrollPixels(_ delta: CGFloat, precise: Bool) -> Int {
        guard delta.isFinite else { return 0 }
        let pixelsPerLine: CGFloat = 40
        return Int(min(800, max(-800, -delta * (precise ? 1 : pixelsPerLine))).rounded())
    }

    override func resignFirstResponder() -> Bool {
        resetInput()
        return super.resignFirstResponder()
    }

    func resetInput() {
        keyboardActive = false
        onBlur?()
        discardComposition()
    }

    private func discardComposition() {
        marked = ""
        selection = NSRange()
        inputContext?.discardMarkedText()
    }

    override func keyDown(with event: NSEvent) {
        guard keyboardActive, event.modifierFlags.intersection([.command, .control]).isEmpty else { return }
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        guard keyboardActive else { return }
        let key: String
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)): key = "Enter"
        case #selector(deleteBackward(_:)): key = "Backspace"
        case #selector(deleteForward(_:)): key = "Delete"
        case #selector(insertTab(_:)): key = "Tab"
        case #selector(cancelOperation(_:)): key = "Escape"
        case #selector(moveLeft(_:)): key = "ArrowLeft"
        case #selector(moveRight(_:)): key = "ArrowRight"
        case #selector(moveUp(_:)): key = "ArrowUp"
        case #selector(moveDown(_:)): key = "ArrowDown"
        default: return
        }
        _ = send?(.key(key))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard keyboardActive else { return }
        marked = ""
        selection = NSRange()
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if SecureInputRequest.isValidValue(text, mode: .text) { _ = send?(.text(text)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard keyboardActive else { return }
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        selection = selectedRange
    }

    func unmarkText() {
        if hasMarkedText() { insertText(marked, replacementRange: markedRange()) }
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { selection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let part = Range(range, in: marked) else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: String(marked[part]))
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = NSRect(origin: anchor, size: CGSize(width: 1, height: 16))
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
}

import AppKit
import HejoCore
import SwiftUI

/// 이미지와 같은 크기로 겹쳐 둔다. 그림이 바뀌어도 SwiftUI 갱신 없이 그대로 두고, 보낼 대상(식별자)은
/// `send`가 호출 시점에 모델에서 읽는다. 문서가 바뀌면 화면 쪽이 `.id(documentID)`로 이 뷰를 갈아 끼운다.
struct BrowserInputReceiver: NSViewRepresentable {
    let send: @MainActor (SecureInputCenter.ScreenInput) -> Bool
    let onBlur: @MainActor () -> Void

    func makeNSView(context: Context) -> BrowserInputEventView { BrowserInputEventView() }

    func updateNSView(_ view: BrowserInputEventView, context: Context) {
        view.bind(send)
        view.onBlur = onBlur
    }

    static func dismantleNSView(_ view: BrowserInputEventView, coordinator: ()) {
        view.resetInput()
        view.send = nil
        view.onBlur = nil
    }
}

/// 현재 화면을 클릭한 동안만 키보드를 받는다. 편집기나 실행 취소 기록 없이 조합 중인 글자만 둔다.
final class BrowserInputEventView: NSView, @MainActor NSTextInputClient, NSUserInterfaceValidations {
    // BrowserPreviewCanvas가 .id(documentID)로 문서마다 뷰를 분리한다.
    // 같은 문서에서는 전송 함수만 바꾸고 조합·스크롤 타이머는 유지한다. 보낼 곳이 없어지면(nil) 입력을 버린다.
    func bind(_ send: (@MainActor (SecureInputCenter.ScreenInput) -> Bool)?) {
        if send == nil && self.send != nil { resetInput() }
        self.send = send
    }
    var send: (@MainActor (SecureInputCenter.ScreenInput) -> Bool)?
    var onBlur: (@MainActor () -> Void)?
    /// 붙여넣을 클립보드(시험에서 바꾼다).
    var pasteboard: NSPasteboard = .general
    private var marked = ""
    /// 붙여넣기 앞에 확정해 보낸 조합. 입력기가 같은 글을 다시 확정해도 두 번 보내지 않는다. 다음 글쇠나 조합부터는 새 입력이다.
    private var committed: String?
    private var selection = NSRange()
    private var anchor = CGPoint.zero
    private var keyboardActive = false
    private var scrollPoint: CGPoint?
    private var scrollDirection: FloatingPointSign?
    private var pendingPixels: CGFloat = 0
    private var scrollTask: Task<Void, Never>?
    private static let scrollLimit: CGFloat = 800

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
        finishScroll()
        keyboardActive = false
        anchor = local
        discardComposition()
        keyboardActive = send?(.click(point)) == true
    }

    override func scrollWheel(with event: NSEvent) {
        scroll(at: convert(event.locationInWindow, from: nil), deltaY: event.scrollingDeltaY,
               precise: event.hasPreciseScrollingDeltas, phase: event.phase, momentum: event.momentumPhase)
    }

    func scroll(at local: CGPoint, deltaY: CGFloat, precise: Bool,
                phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) {
        if phase.contains(.cancelled) || momentum.contains(.cancelled) {
            discardScroll()
            return
        }
        if phase.contains(.began) { finishScroll() }
        // 클릭·키 입력이나 포커스 해제 뒤에 늦게 도착한 관성은 이어 받지 않는다.
        guard momentum.isEmpty || scrollPoint != nil else { return }
        defer {
            if momentum.contains(.ended) { finishScroll() }
            // 손을 뗄 때 정수 픽셀만 보내고 나머지는 이어지는 관성에 합친다.
            else if phase.contains(.ended) { flushScroll() }
        }
        guard send != nil, deltaY.isFinite, deltaY != 0,
              let point = SecureScreenLayout.normalized(local, in: bounds) else { return }
        // 반올림하고 남은 값의 부호는 실제 이동 방향과 다를 수 있다.
        if !precise || point != scrollPoint || deltaY.sign != scrollDirection { finishScroll() }
        guard precise else {
            let delta = Self.scrollPixels(deltaY, precise: false)
            if delta != 0 { _ = send?(.wheel(delta, point)) }
            return
        }
        let pixels = Self.clampedPixels(deltaY, precise: true)
        if abs(pendingPixels + pixels) > Self.scrollLimit { flushScroll() }
        scrollPoint = point
        scrollDirection = deltaY.sign
        pendingPixels += pixels
        guard scrollTask == nil else { return }
        // 첫 이벤트부터 한 프레임만 모아 연속 입력 중에도 주기적으로 보낸다.
        let deadline = ContinuousClock.now + .milliseconds(16)
        scrollTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.scrollTask = nil
            self?.flushScroll()
        }
    }

    private func flushScroll() {
        scrollTask?.cancel()
        scrollTask = nil
        let delta = Int(pendingPixels.rounded(.toNearestOrEven))
        guard delta != 0, let point = scrollPoint else { return }
        pendingPixels -= CGFloat(delta)
        if send?(.wheel(delta, point)) != true { discardScroll() }
    }

    private func finishScroll() {
        flushScroll()
        discardScroll()
    }

    private func discardScroll() {
        scrollTask?.cancel()
        scrollTask = nil
        scrollPoint = nil
        scrollDirection = nil
        pendingPixels = 0
    }

    static func scrollPixels(_ delta: CGFloat, precise: Bool) -> Int {
        Int(clampedPixels(delta, precise: precise).rounded())
    }

    private static func clampedPixels(_ delta: CGFloat, precise: Bool) -> CGFloat {
        guard delta.isFinite else { return 0 }
        let pixelsPerLine: CGFloat = 40
        return min(scrollLimit, max(-scrollLimit, -delta * (precise ? 1 : pixelsPerLine)))
    }

    override func resignFirstResponder() -> Bool {
        resetInput()
        return super.resignFirstResponder()
    }

    func resetInput() {
        discardScroll()
        keyboardActive = false
        onBlur?()
        discardComposition()
    }

    private func discardComposition() {
        marked = ""
        committed = nil
        selection = NSRange()
        inputContext?.discardMarkedText()
    }

    override func keyDown(with event: NSEvent) {
        guard keyboardActive, event.modifierFlags.intersection([.command, .control]).isEmpty else { return }
        committed = nil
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
        finishScroll()
        _ = send?(.key(key))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard keyboardActive else { return }
        marked = ""
        selection = NSRange()
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        let repeated = text == committed
        committed = nil
        if repeated { return }
        // 줄바꿈 글쇠는 doCommand가 Enter로 보낸다. 글로 온 줄바꿈 하나는 받지 않는다.
        if text != "\n", ScreenText.isValid(text) {
            finishScroll()
            _ = send?(.text(text))
        }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard item.action == #selector(paste(_:)) else { return true }
        return keyboardActive && pasteboard.availableType(from: [.string]) != nil
    }

    /// 편집 메뉴의 붙여넣기(⌘V). 정리한 글을 나누지 않고 한 번 넘긴다. 길이·문자 검사와 안내는 받는 쪽이 한다.
    @objc func paste(_ sender: Any?) {
        guard keyboardActive, let copied = pasteboard.string(forType: .string) else { return }
        let text = Self.pasteText(copied)
        guard !text.isEmpty else { return }
        if hasMarkedText() {
            let composed = marked
            unmarkText()
            committed = composed
            inputContext?.discardMarkedText()
        }
        finishScroll()
        _ = send?(.text(text))
    }

    /// 여러 줄바꿈 표기를 `\n`으로 맞추고 끝의 줄바꿈을 뗀다.
    static func pasteText(_ copied: String) -> String {
        var scalars = String.UnicodeScalarView()
        var afterReturn = false
        for scalar in copied.unicodeScalars {
            switch scalar {
            case "\r", "\u{2028}", "\u{2029}": scalars.append("\n")
            case "\n": if !afterReturn { scalars.append(scalar) }
            default: scalars.append(scalar)
            }
            afterReturn = scalar == "\r"
        }
        while scalars.last == "\n" { scalars.removeLast() }
        return String(scalars)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard keyboardActive else { return }
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        selection = selectedRange
        if hasMarkedText() { committed = nil }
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

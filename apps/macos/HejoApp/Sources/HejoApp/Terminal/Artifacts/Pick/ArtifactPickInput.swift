import AppKit
import SwiftUI

private struct ArtifactPickPasteboardKey: EnvironmentKey {
    static var defaultValue: NSPasteboard? { nil }
}

extension EnvironmentValues {
    /// 이 폴더의 입력칸이 쓰는 클립보드. `nil`이면 일반 클립보드(시험은 이름 있는 시험용을 넣는다).
    var artifactPickPasteboard: NSPasteboard? {
        get { self[ArtifactPickPasteboardKey.self] }
        set { self[ArtifactPickPasteboardKey.self] = newValue }
    }
}

/// 검색칸과 창들이 함께 쓰는 입력칸(한 줄·여러 줄). 테두리와 글자 수 안내는 부르는 쪽이 그린다.
/// SwiftUI `TextField`는 한글 조합 중인지 알 수 없고 자동 고침을 다 끌 수 없어 `NSTextView`를 감싼다.
struct ArtifactPickInput: View {
    @Environment(\.palette) private var palette
    let text: String
    let placeholder: String
    /// VoiceOver 이름.
    let label: String
    let identifier: String
    var multiline = false
    var fontSize: CGFloat = 13
    var isEditable = true
    var focusOnAppear = false
    /// 올리면 커서가 온다.
    var focusRequest = 0
    /// 창 안의 Tab 순서. 창이 아니면 `nil`.
    var order: Int?
    let onChange: (String) -> Void
    var onFocus: (Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    /// 창 밖의 Esc. 부른 뒤 커서를 놓는다(창의 Esc는 `ArtifactDialogBackdrop`이 받는다).
    var onCancel: () -> Void = {}

    static let lineHeight: CGFloat = 20

    var body: some View {
        ZStack(alignment: multiline ? .topLeading : .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: fontSize)).foregroundStyle(palette.dim)
                    .lineLimit(multiline ? 2 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            ArtifactPickTextArea(input: self)
        }
        .frame(height: multiline ? nil : Self.lineHeight)
    }
}

private struct ArtifactPickTextArea: NSViewRepresentable {
    let input: ArtifactPickInput
    @Environment(\.palette) private var palette
    @Environment(\.artifactPickPasteboard) private var pasteboard

    func makeCoordinator() -> Coordinator { Coordinator(input) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = ArtifactPickTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.onCompose = { [weak coordinator = context.coordinator, weak view] in
            if let view { coordinator?.read(view) }
        }
        view.multiline = input.multiline
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.inlinePredictionType = .no
        let font = NSFont.systemFont(ofSize: input.fontSize)
        view.font = font
        view.textContainer?.lineFragmentPadding = 0
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        if input.multiline {
            view.textContainerInset = .zero
            view.isVerticallyResizable = true
            view.isHorizontallyResizable = false
            view.autoresizingMask = [.width]
            view.textContainer?.widthTracksTextView = true
        } else {
            let line = view.layoutManager?.defaultLineHeight(for: font) ?? ArtifactPickInput.lineHeight
            view.textContainerInset = NSSize(width: 0, height: max(0, (ArtifactPickInput.lineHeight - line) / 2))
            view.isVerticallyResizable = false
            view.isHorizontallyResizable = true
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        }
        view.string = input.text
        view.setSelectedRange(NSRange(location: (input.text as NSString).length, length: 0))
        view.setAccessibilityLabel(input.label)
        view.setAccessibilityIdentifier(input.identifier)
        view.setAccessibilityPlaceholderValue(input.placeholder)
        view.focusOnWindowEntry = input.focusOnAppear

        let scroll = ArtifactPickScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = input.multiline
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        if !input.multiline {
            scroll.verticalScrollElasticity = .none
            scroll.horizontalScrollElasticity = .none
        }
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ArtifactPickTextView else { return }
        let coordinator = context.coordinator
        coordinator.input = input
        let ink = NSColor(palette.ink)
        // 조합 중에도 불리므로 달라진 것만 바꾼다.
        if view.textColor != ink {
            view.textColor = ink
            view.insertionPointColor = ink
        }
        if view.isEditable != input.isEditable { view.isEditable = input.isEditable }
        view.pasteboard = pasteboard ?? .general
        view.dialogOrder = input.order
        view.onSubmit = input.onSubmit
        view.onCancel = input.onCancel
        view.onFocus = input.onFocus
        // 마지막으로 주고받은 글과 다르면 바깥에서 바꾼 것이다(지우기, 시작하기 문구).
        if input.text != coordinator.text { coordinator.replace(view, with: input.text) }
        if coordinator.focusRequest != input.focusRequest {
            coordinator.focusRequest = input.focusRequest
            view.takeFocus()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var input: ArtifactPickInput
        var text: String
        var focusRequest: Int
        /// 칸마다 따로 둔다. 창의 것을 쓰면 닫힌 칸의 되돌리기가 남는다.
        private let undo = UndoManager()
        private var replacing = false

        init(_ input: ArtifactPickInput) {
            self.input = input
            text = input.text
            focusRequest = input.focusRequest
        }

        func replace(_ view: ArtifactPickTextView, with new: String) {
            replacing = true
            defer { replacing = false }
            if view.hasMarkedText() {
                view.inputContext?.discardMarkedText()
                view.unmarkText()
            }
            text = new
            view.string = new
            undo.removeAllActions()
            view.setSelectedRange(NSRange(location: (new as NSString).length, length: 0))
            view.scrollRangeToVisible(view.selectedRange())
        }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { read(view) }
        }

        func read(_ view: NSTextView) {
            guard !replacing, text != view.string else { return }
            text = view.string
            input.onChange(text)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }
    }
}

/// 글이 짧아도 칸 전체가 눌리도록 글 뷰를 칸 크기 아래로 줄이지 않는다.
private final class ArtifactPickScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let view = documentView as? ArtifactPickTextView, view.minSize != contentSize else { return }
        view.minSize = contentSize
        view.setFrameSize(NSSize(
            width: view.multiline ? contentSize.width : max(view.frame.width, contentSize.width),
            height: view.multiline ? max(view.frame.height, contentSize.height) : contentSize.height))
        view.sizeToFit()
    }
}

final class ArtifactPickTextView: NSTextView, ArtifactDialogStop {
    var multiline = false
    var pasteboard: NSPasteboard = .general
    var dialogOrder: Int?
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}
    var onFocus: (Bool) -> Void = { _ in }
    /// 조합 중인 글이 바뀌었다. `textDidChange`는 조합 중에 오지 않아 안내 글이 겹치고 검색이 늦는다.
    var onCompose: () -> Void = {}
    var focusOnWindowEntry = false
    /// 조합을 확정한 Enter와 누르고 있는 Enter는 제출이 아니다.
    private var holdsSubmit = false

    var isDialogStopEnabled: Bool { isEditable }

    // MARK: 커서

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusOnWindowEntry, window != nil else { return }
        focusOnWindowEntry = false
        takeFocus()
    }

    /// SwiftUI가 뷰를 다 올린 뒤에 커서를 넣는다.
    func takeFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { report(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { report(false) }
        return accepted
    }

    /// 뷰가 사라지는 도중에도 불리므로 화면 상태는 다음 차례에 바꾼다.
    private func report(_ focused: Bool) {
        DispatchQueue.main.async { [weak self] in self?.onFocus(focused) }
    }

    // MARK: 키

    override func keyDown(with event: NSEvent) {
        let composing = hasMarkedText()
        if event.keyCode == 53, !composing {
            onCancel()
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            return
        }
        holdsSubmit = composing || event.isARepeat
        super.keyDown(with: event)
        holdsSubmit = false
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)) where !multiline:
            if !holdsSubmit { onSubmit() }
        case #selector(NSResponder.insertLineBreak(_:)) where !multiline,
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) where !multiline:
            break
        case #selector(NSResponder.insertTab(_:)): window?.selectNextKeyView(self)
        case #selector(NSResponder.insertBacktab(_:)): window?.selectPreviousKeyView(self)
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)): break
        default: super.doCommand(by: selector)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onCompose()
    }

    // MARK: 글 넣기

    /// 한 줄 칸에 들어온 줄바꿈은 빈칸 하나로 바꾼다.
    static func oneLine(_ text: String) -> String {
        text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).joined(separator: " ")
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let raw = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        guard !multiline, raw.contains(where: \.isNewline) else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        super.insertText(Self.oneLine(raw), replacementRange: replacementRange)
    }

    /// 파일은 받지 않는다(경로가 글로 들어온다).
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard !multiline, let text = board.string(forType: .string), text.contains(where: \.isNewline) else {
            return super.readSelection(from: board, type: type)
        }
        guard isEditable else { return false }
        insertText(text, replacementRange: rangeForUserTextChange)
        return true
    }

    override func paste(_ sender: Any?) {
        guard isEditable, let text = pasteboard.string(forType: .string) else { return }
        breakUndoCoalescing()
        insertText(text, replacementRange: selectedRange())
        breakUndoCoalescing()
        scrollRangeToVisible(selectedRange())
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    override func copy(_ sender: Any?) {
        guard let text = selectedText else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, let text = selectedText else { return }
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: "") else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        replaceCharacters(in: range, with: "")
        didChangeText()
    }

    private var selectedText: String? {
        let range = selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (string as NSString).length else { return nil }
        return (string as NSString).substring(with: range)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)):
            return isEditable && pasteboard.types?.contains(.string) == true
        case #selector(copy(_:)): return selectedText != nil
        case #selector(cut(_:)): return isEditable && selectedText != nil
        default: return super.validateUserInterfaceItem(item)
        }
    }
}

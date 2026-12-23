import AppKit
import SwiftUI

/// 화면 배치가 끝난 바로 다음 차례에 한다. 배치는 실행 루프가 쉬기 직전에 끝나므로 루프를 깨워 다음 키보다 먼저 돌게 한다.
@MainActor
private func afterLayout(_ work: @escaping @MainActor () -> Void) {
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { work() } }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

// MARK: 보통 때의 문단

/// 서식을 입혀 그린 문단. 누르면 누른 글자 자리를 알린다.
struct ArtifactParagraphFace: NSViewRepresentable {
    let source: String
    let scale: CGFloat
    let onPress: (ArtifactCaret) -> Void

    func makeNSView(context: Context) -> ArtifactFaceView { ArtifactFaceView() }

    func updateNSView(_ view: ArtifactFaceView, context: Context) {
        view.onPress = onPress
        view.show(source, scale: scale)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ArtifactFaceView, context: Context) -> CGSize? {
        let width = max(proposal.width ?? ArtifactPaper.width, 40)
        return CGSize(width: width, height: nsView.height(width: width))
    }
}

final class ArtifactFaceView: NSView {
    private(set) var source: String?
    var onPress: ((ArtifactCaret) -> Void)?

    private var scale: CGFloat = 1
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        // 종이는 어두운 화면에서도 밝다.
        appearance = NSAppearance(named: .aqua)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("artifact.edit.block")
        setAccessibilityHelp("눌러서 이 문단 고치기")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:)는 쓰지 않는다") }

    override var isFlipped: Bool { true }

    func show(_ source: String, scale: CGFloat) {
        if self.source != source {
            self.source = source
            storage.setAttributedString(ArtifactRichText.make(source))
            setAccessibilityLabel("문단, " + storage.string)
            needsDisplay = true
        }
        if self.scale != scale {
            self.scale = scale
            needsDisplay = true
        }
    }

    func height(width: CGFloat) -> CGFloat {
        fit(width)
        return ceil(max(layout.usedRect(for: container).height, 12) * scale)
    }

    private func fit(_ width: CGFloat) {
        let size = NSSize(width: width / scale, height: .greatestFiniteMagnitude)
        if container.size != size { container.size = size }
        layout.ensureLayout(for: container)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        fit(bounds.width)
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        let visible = NSRect(x: 0, y: dirtyRect.minY / scale, width: bounds.width / scale, height: dirtyRect.height / scale)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        layout.drawBackground(forGlyphRange: glyphs, at: .zero)
        layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        fit(bounds.width)
        var fraction: CGFloat = 0
        var index = layout.characterIndex(
            for: NSPoint(x: point.x / scale, y: point.y / scale), in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        if fraction > 0.5 { index += 1 }
        let shown = ArtifactSegments.shown(source ?? "")
        onPress?(.offset(ArtifactSegments.caret(in: shown, rendered: storage.string, at: index)))
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?(.end)
        return true
    }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .iBeam) }
}

// MARK: 고치는 문단

/// 한 문단의 마크다운 원문을 고치는 여러 줄 입력칸. 높이는 글에 맞고 스크롤은 바깥 종이가 맡는다.
struct ArtifactParagraphEditor: NSViewRepresentable {
    let model: ArtifactEditorModel
    let scale: CGFloat
    let pasteboard: NSPasteboard
    /// 바뀌면 높이를 다시 잰다.
    let revision: Int
    /// 바뀌면 글과 커서를 모델의 것으로 바꾼다.
    let push: Int

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> ArtifactParagraphTextView {
        let view = ArtifactParagraphTextView(usingTextLayoutManager: false)
        view.model = model
        view.delegate = context.coordinator
        view.appearance = NSAppearance(named: .aqua)
        view.isRichText = false
        view.importsGraphics = false
        // 되돌리기는 문단이 아니라 문서 전체에 이어지므로 모델이 맡는다.
        view.allowsUndo = false
        view.drawsBackground = false
        view.usesFontPanel = false
        view.usesFindBar = false
        view.smartInsertDeleteEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.inlinePredictionType = .no
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.setAccessibilityLabel("문단 고치기")
        view.setAccessibilityIdentifier("artifact.edit.paragraph")
        return view
    }

    func updateNSView(_ view: ArtifactParagraphTextView, context: Context) {
        view.pasteboard = pasteboard
        let isNew = context.coordinator.push != push
        if isNew {
            context.coordinator.push = push
            view.string = model.draft
        }
        if isNew || context.coordinator.scale != scale {
            context.coordinator.scale = scale
            view.applyStyle(scale: scale)
        }
        if isNew { view.takeCaret() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ArtifactParagraphTextView, context: Context) -> CGSize? {
        let width = max(proposal.width ?? ArtifactPaper.width, 40)
        return CGSize(width: width, height: nsView.height(width: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: ArtifactEditorModel
        var push = -1
        var scale: CGFloat = 0

        init(model: ArtifactEditorModel) { self.model = model }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            if let replacementString {
                model.willEdit(range, replacement: replacementString, composing: textView.hasMarkedText())
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            (notification.object as? ArtifactParagraphTextView)?.report()
        }
    }
}

final class ArtifactParagraphTextView: NSTextView {
    weak var model: ArtifactEditorModel?
    /// 붙여넣기·복사·잘라내기가 쓰는 클립보드(시험은 이름 있는 것을 넣는다).
    var pasteboard: NSPasteboard = .general

    private var composing = false
    /// 글이 늘어 칸이 커진 뒤에 커서를 다시 보이게 한다.
    private var followsCaret = false

    // MARK: 모양

    func applyStyle(scale: CGFloat) {
        // 코드와 표는 줄이 맞아야 고치기 쉽다.
        let isCode = ["```", "~~~", "|"].contains { string.hasPrefix($0) }
        let font = isCode ? NSFont.monospacedSystemFont(ofSize: 13 * scale, weight: .regular) : NSFont.systemFont(ofSize: 15 * scale)
        let ink = NSColor(Color(hex: ArtifactPaper.ink))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5 * scale
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        defaultParagraphStyle = paragraph
        insertionPointColor = ink
        textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: (string as NSString).length))
        typingAttributes = attributes
    }

    func height(width: CGFloat) -> CGFloat {
        guard let container = textContainer else { return 0 }
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.size != size { container.size = size }
        return ceil(contentBottom)
    }

    private var contentBottom: CGFloat {
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        layout.ensureLayout(for: container)
        return max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard followsCaret else { return }
        followsCaret = false
        afterLayout { [weak self] in
            guard let self else { return }
            scrollRangeToVisible(selectedRange())
        }
    }

    // MARK: 커서

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        takeCaret()
    }

    /// 모델이 정한 자리에 커서를 넣는다. SwiftUI가 뷰를 다 올리고 크기를 정한 뒤에 한다.
    func takeCaret() {
        guard window != nil, model?.pendingCaret != nil else { return }
        afterLayout { [weak self] in
            guard let self, let window, let caret = model?.pendingCaret else { return }
            model?.pendingCaret = nil
            window.makeFirstResponder(self)
            let length = (string as NSString).length
            let location = switch caret {
            case .offset(let offset): min(offset, length)
            case .firstLine(let x): characterIndexForInsertion(at: NSPoint(x: x, y: 2))
            case .lastLine(let x): characterIndexForInsertion(at: NSPoint(x: x, y: contentBottom - 2))
            }
            setSelectedRange(NSRange(location: location, length: 0))
            scrollRangeToVisible(selectedRange())
        }
    }

    /// 커서가 있는 줄과 그 안의 가로 위치.
    private func caretLine() -> (rect: NSRect, x: CGFloat) {
        guard let layout = layoutManager, let container = textContainer else { return (.zero, 0) }
        layout.ensureLayout(for: container)
        let length = (string as NSString).length, caret = selectedRange().location
        if caret == length, layout.extraLineFragmentTextContainer != nil { return (layout.extraLineFragmentRect, 0) }
        guard length > 0 else { return (.zero, 0) }
        let glyph = layout.glyphIndexForCharacter(at: min(caret, length - 1))
        let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = caret < length
            ? layout.location(forGlyphAt: glyph).x
            : layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
        return (rect, x)
    }

    // MARK: 키

    override func keyDown(with event: NSEvent) {
        composing = hasMarkedText()
        super.keyDown(with: event)
        composing = false
    }

    /// 바깥의 '취소' 단추가 Esc를 먼저 가져가지 않게 여기서 받는다.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 53, window?.firstResponder === self {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(cancelOperation(_:)):
            // 조합 중의 Esc는 조합만 끝낸다.
            guard !composing else { return }
            model?.finish()
        case #selector(insertTab(_:)):
            settle()
            model?.move(1, caret: .end)
        case #selector(insertBacktab(_:)):
            settle()
            model?.move(-1, caret: .end)
        case #selector(insertNewline(_:)):
            // 새 줄이 조합 중인 글자를 덮어쓰지 않게 먼저 확정한다.
            settle()
            super.doCommand(by: selector)
        case #selector(insertLineBreak(_:)):
            settle()
            insertText("\n", replacementRange: selectedRange())
        case #selector(moveUp(_:)):
            if !leaves(by: -1) { super.doCommand(by: selector) }
        case #selector(moveDown(_:)):
            if !leaves(by: 1) { super.doCommand(by: selector) }
        default:
            super.doCommand(by: selector)
        }
    }

    /// 첫 줄에서 위로, 마지막 줄에서 아래로 가면 옆 문단으로 옮긴다.
    private func leaves(by offset: Int) -> Bool {
        guard selectedRange().length == 0 else { return false }
        let (line, x) = caretLine()
        if offset < 0 {
            return line.minY <= 1 && model?.move(-1, caret: .lastLine(x: x)) == true
        }
        return line.maxY >= contentBottom - 1 && model?.move(1, caret: .firstLine(x: x)) == true
    }

    /// 조합 중에는 `textDidChange`가 오지 않으므로 여기서 알린다. 조합이 끝나기 전에 저장해도 글자가 빠지지 않는다.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        report()
    }

    /// 조합 중인 글자를 확정한다.
    private func settle() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
        report()
    }

    /// 지금 글을 모델에 알린다.
    func report() {
        var text = string
        text.makeContiguousUTF8()
        followsCaret = true
        model?.edit(text)
    }

    // MARK: 되돌리기

    @objc func undo(_ sender: Any?) {
        settle()
        model?.undo()
    }

    @objc func redo(_ sender: Any?) {
        settle()
        model?.redo()
    }

    // MARK: 클립보드

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func paste(_ sender: Any?) {
        guard let text = pasteboard.string(forType: .string) else { return }
        settle()
        model?.closeGroup()
        insertText(ArtifactSegments.shown(text), replacementRange: selectedRange())
        model?.closeGroup()
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    override func copy(_ sender: Any?) {
        guard let text = selectedText else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard selectedText != nil else { return }
        copy(sender)
        model?.closeGroup()
        insertText("", replacementRange: selectedRange())
        model?.closeGroup()
    }

    private var selectedText: String? {
        let range = selectedRange()
        return range.length > 0 ? (string as NSString).substring(with: range) : nil
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): model?.canUndo == true
        case #selector(redo(_:)): model?.canRedo == true
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)): pasteboard.types?.contains(.string) == true
        case #selector(copy(_:)), #selector(cut(_:)): selectedText != nil
        default: super.validateUserInterfaceItem(item)
        }
    }
}

// MARK: 고치는 문단이 없을 때

/// 고치는 문단이 없을 때 키를 받는다(되돌리기, Tab·Enter로 들어가기). Esc는 바깥으로 넘어간다.
struct ArtifactEditorRest: NSViewRepresentable {
    let model: ArtifactEditorModel

    func makeNSView(context: Context) -> ArtifactRestView {
        let view = ArtifactRestView()
        view.model = model
        model.restingView = view
        return view
    }

    func updateNSView(_ view: ArtifactRestView, context: Context) {}
}

final class ArtifactRestView: NSView, NSUserInterfaceValidations {
    weak var model: ArtifactEditorModel?

    override var acceptsFirstResponder: Bool { true }

    /// 편집기가 열리면 바로 키보드로 쓸 수 있게 한다.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        afterLayout { [weak self] in
            guard let self, let window, !(window.firstResponder is ArtifactParagraphTextView) else { return }
            window.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48: model?.enter(fromEnd: event.modifierFlags.contains(.shift))
        case 36, 76: model?.enter()
        default: super.keyDown(with: event)
        }
    }

    @objc func undo(_ sender: Any?) { model?.undo() }
    @objc func redo(_ sender: Any?) { model?.redo() }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): model?.canUndo == true
        case #selector(redo(_:)): model?.canRedo == true
        default: true
        }
    }
}

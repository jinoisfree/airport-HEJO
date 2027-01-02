// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import HejoCore
import SwiftUI

/// 커서를 코드로 옮겨 달라는 요청(같은 위치 요청도 다시 적용되도록 번호를 붙인다).
struct CaretRequest: Equatable {
    var id = 0
    var location = 0
}

/// 입력창 글 입력칸. SwiftUI `TextField`로는 한글 입력기 조합 중인 글자(`hasMarkedText`)를 알 수 없어
/// `NSTextView`를 감싼다. 키 해석은 `ComposerKeyPolicy`(순수 함수)에 설정 창의 채팅 값(`ChatPreferences.resolve`: 보내기 키·기본 mode)을 입힌 것이 하고,
/// 이 뷰는 키를 그 규칙에 넘기기만 한다.
struct ComposerTextView: NSViewRepresentable {
    var text: String
    /// 글의 임자(주제). 한 칸이 여러 주제를 번갈아 보일 때 준다. 바뀌면 앞 주제의 되돌리기 기록을 비운다.
    var owner: String?
    var isEditable: Bool
    var keyContext: ComposerKeyContext
    /// nil이면 채팅 설정과 단축키 없이 기본 전송·줄바꿈·정지만 사용한다.
    var preferences: ChatPreferences? = ChatPreferences()
    var caretRequest: CaretRequest
    /// 값이 바뀌면 이 칸에 커서를 넣는다(브라우저 큰 화면에서 사진을 붙인 뒤).
    var focusRevision = 0
    var font: NSFont = .systemFont(ofSize: 14)
    var textColor: NSColor = .labelColor
    var caretColor: NSColor?
    var maxLines = 5
    var expandsFromSingleLine = false
    var onTextChange: (_ text: String, _ caret: Int) -> Void
    var onCaretChange: (_ caret: Int) -> Void
    var onKeyAction: (ComposerKeyAction) -> Void
    var onPasteImage: ((PendingFile) -> Void)?
    var onPasteURLs: (([URL]) -> Void)?
    /// 붙여넣기·복사·잘라내기가 쓰는 클립보드(시험은 이름 있는 시험용 클립보드를 넣는다).
    var pasteboard: NSPasteboard = .general
    /// 손쉬운 사용 이름·식별자(같은 부품을 쓰는 질문창은 자기 이름을 넣는다).
    var accessibilityLabel = "메시지 입력"
    var accessibilityIdentifier = "composer.input"
    /// 창에 올라가면 바로 입력칸에 커서를 넣는다(질문창).
    var focusOnAppear = false
    var reportsMarkedText = false
    var onCompositionChange: (@MainActor (UUID, Bool) -> Void)?
    var onEmptyTab: (() -> Void)?
    var onEditorReady: ((Coordinator) -> Void)?

    static let verticalInset: CGFloat = 4
    static let minimumHeight: CGFloat = 44

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerNSTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: Self.verticalInset)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.setAccessibilityIdentifier(accessibilityIdentifier)
        textView.focusOnWindowEntry = focusOnAppear

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.appliedFocusRevision = focusRevision
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        context.coordinator.parent = self
        onEditorReady?(context.coordinator)
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = caretColor ?? textColor
        textView.isEditable = isEditable
        textView.keyContext = keyContext
        textView.preferences = preferences
        textView.onEmptyTab = onEmptyTab
        textView.onKeyAction = onKeyAction
        textView.onPasteImage = onPasteImage
        textView.onPasteURLs = onPasteURLs
        textView.pasteboard = pasteboard
        if context.coordinator.owner != owner {
            // 다른 주제의 글이다. 조합하던 글자가 넘어가지 않게 끝내고 통째로 바꾼다. 두 주제의 글이 같아도 되돌리기 기록은 비운다.
            context.coordinator.owner = owner
            endComposing(textView, context.coordinator)
            replace(textView, with: text, context.coordinator)
            context.coordinator.reportComposition(false)
        } else if textView.hasMarkedText() {
            // 치던 한글을 확정해 새 글에 잇는다. 미루면 다음 글자가 옛 내용을 알려 되돌린 글을 덮어쓴다.
            if let merged = Self.keepingTyped(textView.string, reported: context.coordinator.reported, in: text) {
                endComposing(textView, context.coordinator)
                replace(textView, with: merged, context.coordinator)
                if merged != text { onTextChange(merged, textView.selectedRange().location) }
                context.coordinator.reportComposition(false)
            }
        } else if textView.string != text {
            replace(textView, with: text, context.coordinator)
        }
        if context.coordinator.appliedCaretID != caretRequest.id {
            context.coordinator.appliedCaretID = caretRequest.id
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: min(max(caretRequest.location, 0), length), length: 0))
        }
        if context.coordinator.appliedFocusRevision != focusRevision {
            context.coordinator.appliedFocusRevision = focusRevision
            // 다른 창이 앞에 있던 뒤라 창부터 앞으로 가져온다. 화면을 올리는 도중에는 포커스를 바꾸지 않는다.
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                // 터미널 창을 올리는 길은 컨트롤러 하나다. 그 사이 사용자가 닫은 창은 다시 열지 않는다.
                if let terminal = window.delegate as? TerminalWindowController {
                    guard terminal.isOpen else { return }
                    terminal.show(makeKey: true)
                }
                window.makeFirstResponder(textView)
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    private func endComposing(_ textView: NSTextView, _ coordinator: Coordinator) {
        guard textView.hasMarkedText() else { return }
        coordinator.isApplying = true
        textView.unmarkText()
        textView.inputContext?.discardMarkedText()
        coordinator.isApplying = false
    }

    private func replace(_ textView: NSTextView, with text: String, _ coordinator: Coordinator) {
        coordinator.reported = text
        // 되돌리기 기록은 옛 글의 자리를 가리킨다. 남기면 ⌘Z가 없는 자리를 바꾸려다 앱이 꺼진다.
        coordinator.undo.removeAllActions()
        let old = textView.string
        guard old != text else { return }
        // 앞줄만 바뀌었으면 치던 자리를 지킨다. 그 밖에는 맨 끝으로 간다.
        let isSameTail = text.hasSuffix("\n" + old) || old.hasSuffix("\n" + text)
        let tail = isSameTail ? (old as NSString).length - NSMaxRange(textView.selectedRange()) : 0
        textView.string = text
        textView.setSelectedRange(NSRange(location: max(0, (text as NSString).length - tail), length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// 한글을 조합하는 중에 앞부분만 바뀌었을 때(보내지 못한 글을 앞에 되돌리거나, 보낸 글을 뺄 때) 입력칸에 둘 글. 그 밖에는 `nil`.
    /// 조합 중인 글자는 아직 알리지 않은 것이라 `text`에 없을 수 있다. `shown`은 보이는 글, `reported`는 마지막으로 알린 글이다.
    static func keepingTyped(_ shown: String, reported: String, in text: String) -> String? {
        guard text != reported else { return nil }
        if text.isEmpty { return shown.dropping(reported) }
        if reported.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text + "\n" + shown }
        if text.hasSuffix("\n" + reported) {
            return String(String.UnicodeScalarView(text.unicodeScalars.dropLast(reported.unicodeScalars.count))) + shown
        }
        guard reported.hasSuffix("\n" + text) else { return nil }
        return shown.dropping(String(String.UnicodeScalarView(reported.unicodeScalars.dropLast(text.unicodeScalars.count))))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = context.coordinator.textView else { return nil }
        let width = max(proposal.width ?? 300, 60)
        // 글을 넣는 도중 입력기가 바뀌면 AppKit이 답을 기다리며 화면 갱신을 끼워 넣는다. 그때 재면 글과 배치가 어긋나 앱이 죽는다.
        // 다 바뀐 뒤 `textDidChange`가 다시 재게 하므로 그동안은 직전 높이를 쓴다.
        if let height = measuredHeight(of: textView, width: width) { context.coordinator.height = height }
        return CGSize(width: width, height: context.coordinator.height ?? Self.minimumHeight)
    }

    /// 폭 `width`에서의 입력칸 높이. 글이 바뀌는 중이면 `nil`.
    func measuredHeight(of textView: NSTextView, width: CGFloat) -> CGFloat? {
        guard textView.textStorage?.editedMask.isEmpty == true,
              let container = textView.textContainer, let layout = textView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        var used = layout.usedRect(for: container).height
        let line = layout.defaultLineHeight(for: font)
        if expandsFromSingleLine {
            // 한글 대체 글꼴과 실제 줄 간격 때문에 기본 글꼴의 줄 높이와 실측값이 다를 수 있다.
            // 마지막 개행 뒤의 빈 줄을 포함하되 여섯 번째 표시 줄 이후는 편집 영역에서 스크롤한다.
            used = max(used, layout.extraLineFragmentRect.maxY)
            var count = 0
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, _, stop in
                count += 1
                if count == maxLines {
                    used = min(used, rect.maxY)
                    stop.pointee = true
                }
            }
        }
        let minimum = expandsFromSingleLine ? line + Self.verticalInset * 2 : Self.minimumHeight
        let maxHeight = line * CGFloat(maxLines) + Self.verticalInset * 2
        return min(max(used + Self.verticalInset * 2, minimum), max(maxHeight, minimum))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView?
        weak var textView: ComposerNSTextView?
        var appliedCaretID = 0
        var appliedFocusRevision = 0
        var owner: String?
        /// 마지막으로 알렸거나 받아서 보인 글.
        var reported = ""
        /// 화면이 글을 바꾸는 중이다. 사용자가 고친 것으로 알리지 않는다.
        var isApplying = false
        /// 마지막으로 잰 높이.
        var height: CGFloat?
        /// 이 칸만의 되돌리기 기록(창의 것을 함께 쓰면 비울 때 다른 칸의 기록까지 지워진다).
        let undo = UndoManager()
        private let compositionID = UUID()
        /// 시작을 알린 대상에만 종료를 알린다(그 사이 다른 탭이나 창으로 바뀔 수 있다).
        private var compositionObserver: (@MainActor (UUID, Bool) -> Void)?
        private var dismantlingDuringEdit = false

        /// 창을 닫을 때 아직 textDidChange로 전달되지 않은 조합 문자열만 확정한다.
        func commitMarkedText(for id: String) -> String? {
            guard owner == id, let parent, let textView, textView.hasMarkedText() else { return nil }
            parent.endComposing(textView, self)
            return textView.string
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            if parent?.reportsMarkedText == true, textView?.editingInput == true { return }
            reportText()
        }

        func reportText() {
            guard let parent, let textView, !isApplying else { return }
            let text = textView.string
            if parent.reportsMarkedText, reported == text { return }
            reported = text
            parent.onTextChange(text, textView.selectedRange().location)
        }

        func reportComposition(_ active: Bool) {
            if active {
                guard compositionObserver == nil, let observer = parent?.onCompositionChange else { return }
                compositionObserver = observer
                observer(compositionID, true)
            } else if let observer = compositionObserver {
                compositionObserver = nil
                observer(compositionID, false)
            }
        }

        func inputEditFinished() {
            if let textView, !isApplying {
                if parent?.reportsMarkedText == true { reportText() }
                if !dismantlingDuringEdit { reportComposition(textView.hasMarkedText()) }
            }
            if dismantlingDuringEdit { dismantle() }
        }

        func dismantle() {
            if textView?.editingInput == true {
                dismantlingDuringEdit = true
                return
            }
            dismantlingDuringEdit = false
            parent = nil
            reportComposition(false)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            parent?.onCaretChange(textView.selectedRange().location)
        }
    }
}

private extension String {
    /// 앞의 `prefix`를 뺀 글. 그 글로 시작하지 않으면 `nil`.
    func dropping(_ prefix: String) -> String? {
        guard unicodeScalars.starts(with: prefix.unicodeScalars) else { return nil }
        return String(String.UnicodeScalarView(unicodeScalars.dropFirst(prefix.unicodeScalars.count)))
    }
}

/// 키를 `ChatPreferences.resolve`(안에서 `ComposerKeyPolicy`)에 넘기고, 붙여넣기로 들어오는 파일·그림을 첨부로 돌리는 텍스트 뷰.
/// ⌘C·⌘X·⌘V·⌘A·⌘Z·⇧⌘Z는 앱 주 메뉴(`MainMenu`)의 표준 동작으로 들어온다. 끌어다 놓기는 채팅 칸(`ChatDropZone`) 한 곳이 받는다.
final class ComposerNSTextView: NSTextView {
    var keyContext = ComposerKeyContext()
    /// 설정 창의 채팅 값(S13 보내기 키·S14 기본 mode). 키를 누를 때마다 읽는다.
    var preferences: ChatPreferences? = ChatPreferences()
    var onEmptyTab: (() -> Void)?
    var onKeyAction: ((ComposerKeyAction) -> Void)?
    var onPasteImage: ((PendingFile) -> Void)?
    var onPasteURLs: (([URL]) -> Void)?
    /// 붙여넣기·복사·잘라내기가 읽고 쓰는 클립보드(기본은 일반 클립보드).
    var pasteboard: NSPasteboard = .general
    /// 입력기 조합 중에 눌린 Enter가 조합을 확정한 뒤 줄바꿈으로 이어지지 않게 막는다.
    private var swallowNewline = false
    /// 창에 처음 올라갈 때 첫 응답자가 된다(질문창이 열리면 커서가 들어간다).
    var focusOnWindowEntry = false
    private var inputEditDepth = 0
    fileprivate var editingInput: Bool { inputEditDepth > 0 }

    // 입력기가 첫 자음을 놓을 때는 textDidChange가 오지 않을 수 있다.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        editInput(startingComposition: true) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        editInput { super.insertText(string, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        editInput { super.unmarkText() }
    }

    override func resignFirstResponder() -> Bool {
        finishMarkedTextForTransition()
        return super.resignFirstResponder()
    }

    /// 화면을 바꾸거나 가릴 때 현재 보이는 글을 초안에 확정한 뒤 조합 보호를 해제한다.
    func finishMarkedTextForTransition() {
        guard hasMarkedText(), (delegate as? ComposerTextView.Coordinator)?.parent?.onCompositionChange != nil else { return }
        editInput {
            super.unmarkText()
            inputContext?.discardMarkedText()
        }
    }

    /// AppKit은 글을 넣으면서 조합 해제와 텍스트 변경을 중첩 호출할 수 있다.
    private func editInput(startingComposition: Bool = false, _ edit: () -> Void) {
        let coordinator = delegate as? ComposerTextView.Coordinator
        inputEditDepth += 1
        if inputEditDepth == 1, startingComposition, coordinator?.isApplying == false { coordinator?.reportComposition(true) }
        edit()
        inputEditDepth -= 1
        if inputEditDepth == 0 { coordinator?.inputEditFinished() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusOnWindowEntry, let window else { return }
        focusOnWindowEntry = false
        // SwiftUI가 뷰를 다 올린 뒤에 커서를 넣는다(올리는 도중에 바꾸면 SwiftUI의 포커스 처리가 되돌릴 수 있다).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    private func keyEvent(for event: NSEvent) -> ComposerKeyEvent {
        let flags = event.modifierFlags
        return ComposerKeyEvent(
            key: ComposerKey(keyCode: event.keyCode), shift: flags.contains(.shift), option: flags.contains(.option),
            command: flags.contains(.command), control: flags.contains(.control), hasMarkedText: hasMarkedText())
    }

    func resolve(_ event: ComposerKeyEvent) -> ComposerKeyAction {
        if let preferences { return preferences.resolve(event, context: keyContext) }
        guard event.key == .returnKey || event.key == .escape else { return .passThrough }
        return ComposerKeyPolicy.decide(event, context: keyContext)
    }

    func handlePrefixTab(_ event: ComposerKeyEvent, repeatKey: Bool) -> Bool {
        guard let onEmptyTab, event.key == .tab, !event.shift, !event.command, !event.control, !event.option,
              !event.hasMarkedText, !keyContext.mentionOpen, string.isEmpty else { return false }
        if !repeatKey { onEmptyTab() }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let keyEvent = keyEvent(for: event)
        if handlePrefixTab(keyEvent, repeatKey: event.isARepeat) { return }
        let action = resolve(keyEvent)
        if action == .passThrough {
            swallowNewline = keyEvent.hasMarkedText && keyEvent.key == .returnKey
            super.keyDown(with: event)
            swallowNewline = false
            return
        }
        perform(action)
    }

    /// ⌘↩·⌘/·⌘⇧/는 단축키 경로로 들어온다. 나머지 ⌘ 조합은 주 메뉴로 넘긴다.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        let action = resolve(keyEvent(for: event))
        guard action != .passThrough else { return super.performKeyEquivalent(with: event) }
        perform(action)
        return true
    }

    private func perform(_ action: ComposerKeyAction) {
        if action == .insertNewline {
            insertText("\n", replacementRange: selectedRange())
        } else {
            onKeyAction?(action)
        }
    }

    override func doCommand(by selector: Selector) {
        if swallowNewline, selector == #selector(NSResponder.insertNewline(_:)) { return }
        super.doCommand(by: selector)
    }

    // MARK: 클립보드(붙여넣기·복사·잘라내기 모두 `pasteboard`)

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        let board = pasteboard
        if onPasteURLs == nil, board.types?.contains(.fileURL) == true { return }
        if let onPasteURLs, let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onPasteURLs(urls)
            return
        }
        guard let text = board.string(forType: .string) else {
            if let onPasteImage, let file = Self.imageFile(from: board) { onPasteImage(file) }
            return
        }
        insertText(text, replacementRange: selectedRange())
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
        undoManager?.setActionName("잘라내기")
    }

    /// 선택한 글(선택이 없으면 `nil`).
    private var selectedText: String? {
        let range = selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (string as NSString).length else { return nil }
        return (string as NSString).substring(with: range)
    }

    /// 붙여넣기·복사·잘라내기 메뉴 항목의 켜짐을 `pasteboard` 기준으로 정한다(일반 클립보드를 따로 들여다보지 않는다).
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)):
            let types = pasteboard.types ?? []
            guard isEditable else { return false }
            if types.contains(.fileURL) { return onPasteURLs != nil }
            return types.contains(.string) || (onPasteImage != nil && !Set(types).isDisjoint(with: [.png, .tiff]))
        case #selector(copy(_:)): return selectedText != nil
        case #selector(cut(_:)): return isEditable && selectedText != nil
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: 끌어다 놓은 글

    /// 채팅 칸에 놓은 글을 넣는다. 놓은 자리가 입력칸 위면 그 글자 자리에, 아니면 지금 커서 자리에 넣는다(실행 취소 가능).
    @discardableResult
    func insertDroppedText(_ text: String, windowPoint: NSPoint) -> Bool {
        guard isEditable, !text.isEmpty else { return false }
        window?.makeFirstResponder(self)
        let point = convert(windowPoint, from: nil)
        let length = (string as NSString).length
        let location = bounds.contains(point) ? min(characterIndexForInsertion(at: point), length) : selectedRange().location
        insertText(text, replacementRange: NSRange(location: min(location, length), length: 0))
        return true
    }

    /// 클립보드의 그림을 PNG로 만든다(스크린샷·복사한 그림).
    private static func imageFile(from board: NSPasteboard) -> PendingFile? {
        if let png = board.data(forType: .png) { return PendingFile(name: "붙여넣은 이미지.png", mime: "image/png", data: png) }
        guard let tiff = board.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return PendingFile(name: "붙여넣은 이미지.png", mime: "image/png", data: png)
    }
}

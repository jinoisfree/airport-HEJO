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
    var isEditable: Bool
    var keyContext: ComposerKeyContext
    var preferences = ChatPreferences()
    var caretRequest: CaretRequest
    var font: NSFont = .systemFont(ofSize: 14)
    var textColor: NSColor = .labelColor
    var maxLines = 5
    var onTextChange: (_ text: String, _ caret: Int) -> Void
    var onCaretChange: (_ caret: Int) -> Void
    var onKeyAction: (ComposerKeyAction) -> Void
    var onPasteImage: (PendingFile) -> Void
    var onPasteURLs: ([URL]) -> Void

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
        textView.setAccessibilityLabel("메시지 입력")
        textView.setAccessibilityIdentifier("composer.input")

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        context.coordinator.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        context.coordinator.parent = self
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.isEditable = isEditable
        textView.keyContext = keyContext
        textView.preferences = preferences
        textView.onKeyAction = onKeyAction
        textView.onPasteImage = onPasteImage
        textView.onPasteURLs = onPasteURLs
        if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        if context.coordinator.appliedCaretID != caretRequest.id {
            context.coordinator.appliedCaretID = caretRequest.id
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: min(max(caretRequest.location, 0), length), length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = context.coordinator.textView, let container = textView.textContainer,
              let layout = textView.layoutManager else { return nil }
        let width = max(proposal.width ?? 300, 60)
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        let line = layout.defaultLineHeight(for: font)
        let maxHeight = line * CGFloat(maxLines) + Self.verticalInset * 2
        let height = min(max(used + Self.verticalInset * 2, Self.minimumHeight), max(maxHeight, Self.minimumHeight))
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView?
        weak var textView: ComposerNSTextView?
        var appliedCaretID = 0

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent?.onTextChange(textView.string, textView.selectedRange().location)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            parent?.onCaretChange(textView.selectedRange().location)
        }
    }
}

/// 키를 `ChatPreferences.resolve`(안에서 `ComposerKeyPolicy`)에 넘기고, 붙여넣기·끌어 놓기로 들어오는 파일·그림을 첨부로 돌리는 텍스트 뷰.
final class ComposerNSTextView: NSTextView {
    var keyContext = ComposerKeyContext()
    /// 설정 창의 채팅 값(S13 보내기 키·S14 기본 mode). 키를 누를 때마다 읽는다.
    var preferences = ChatPreferences()
    var onKeyAction: ((ComposerKeyAction) -> Void)?
    var onPasteImage: ((PendingFile) -> Void)?
    var onPasteURLs: (([URL]) -> Void)?
    /// 입력기 조합 중에 눌린 Enter가 조합을 확정한 뒤 줄바꿈으로 이어지지 않게 막는다.
    private var swallowNewline = false

    private func keyEvent(for event: NSEvent) -> ComposerKeyEvent {
        let flags = event.modifierFlags
        return ComposerKeyEvent(
            key: ComposerKey(keyCode: event.keyCode), shift: flags.contains(.shift), option: flags.contains(.option),
            command: flags.contains(.command), control: flags.contains(.control), hasMarkedText: hasMarkedText())
    }

    override func keyDown(with event: NSEvent) {
        let keyEvent = keyEvent(for: event)
        let action = preferences.resolve(keyEvent, context: keyContext)
        if action == .passThrough {
            swallowNewline = keyEvent.hasMarkedText && keyEvent.key == .returnKey
            super.keyDown(with: event)
            swallowNewline = false
            return
        }
        perform(action)
    }

    /// ⌘↩·⌘/·⌘⇧/는 단축키 경로로 들어온다.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        let action = preferences.resolve(keyEvent(for: event), context: keyContext)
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

    // MARK: 붙여넣기·끌어 놓기

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onPasteURLs?(urls)
            return
        }
        if board.string(forType: .string) == nil, let file = Self.imageFile(from: board) {
            onPasteImage?(file)
            return
        }
        super.paste(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(from: sender.draggingPasteboard).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        onPasteURLs?(urls)
        return true
    }

    private static func fileURLs(from board: NSPasteboard) -> [URL] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// 클립보드의 그림을 PNG로 만든다(스크린샷·복사한 그림).
    private static func imageFile(from board: NSPasteboard) -> PendingFile? {
        if let png = board.data(forType: .png) { return PendingFile(name: "붙여넣은 이미지.png", mime: "image/png", data: png) }
        guard let tiff = board.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return PendingFile(name: "붙여넣은 이미지.png", mime: "image/png", data: png)
    }
}

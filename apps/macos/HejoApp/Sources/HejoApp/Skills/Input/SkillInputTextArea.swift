// 공용 입력칸의 AppKit 뷰(`SkillInputNSTextView`)를 SwiftUI에 올린다. 글의 원본은 바깥의 `text`이고, 이 뷰는 쓰는 중인 글·커서·되돌리기를 지킨다.
import AppKit
import SwiftUI

struct SkillInputTextArea: NSViewRepresentable {
    let kind: SkillInputField.Kind
    @Binding var text: String
    var isMasked = false
    var isEnabled = true
    var placeholder = ""
    var label = ""
    /// 도움말과 오류를 합친 VoiceOver 도움말.
    var accessibilityHelp = ""
    /// 새로 생기면 VoiceOver가 바로 읽어 줄 말(오류·알림).
    var announcement = ""
    var accessibilityID = ""
    var autofocus = false
    var acceptsFolder = false
    var pasteboard: NSPasteboard = .general
    var font: NSFont = .systemFont(ofSize: 13)
    var textColor: NSColor = .labelColor
    var placeholderColor: NSColor = .placeholderTextColor
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}
    var onNotice: (String?) -> Void = { _ in }
    var onMaskRequest: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }
    /// 조합 중인 글자까지 든 지금 글(`SkillInputField.onLiveText`).
    var onLiveText: ((String) -> Void)?

    static let verticalInset: CGFloat = 4

    private var isMultiLine: Bool { if case .multiLine = kind { true } else { false } }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SkillInputScrollView {
        let textView = SkillInputNSTextView(usingTextLayoutManager: false)
        textView.kind = kind
        if kind == .secret { textView.useSecretStorage() }
        textView.delegate = context.coordinator
        textView.layoutManager?.delegate = textView
        // 10만 자를 붙여도 보이는 곳만 먼저 배치한다.
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        // 자동 바꾸기는 모두 끈다(키·이름·본문이 조용히 달라지면 안 된다).
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .none }
        textView.textContainerInset = NSSize(width: 0, height: Self.verticalInset)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if isMultiLine {
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
        } else {
            // 한 줄·비밀 칸은 줄을 접지 않고 칸 안에서 옆으로 흐른다.
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        textView.focusOnWindowEntry = autofocus
        textView.string = text

        let scroll = SkillInputScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = isMultiLine
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.resetLiveText()
        return scroll
    }

    func updateNSView(_ scroll: SkillInputScrollView, context: Context) {
        let coordinator = context.coordinator
        guard let textView = coordinator.textView else { return }
        coordinator.parent = self
        if textView.baseFont != font {
            textView.baseFont = font
            textView.font = font
        }
        if textView.textColor != textColor {
            textView.textColor = textColor
            textView.insertionPointColor = textColor
        }
        if textView.placeholderColor != placeholderColor {
            textView.placeholderColor = placeholderColor
            textView.needsDisplay = true
        }
        textView.placeholder = placeholder
        if textView.isEditable != isEnabled {
            textView.isEditable = isEnabled
            textView.isSelectable = isEnabled
            if !isEnabled, textView.window?.firstResponder === textView { textView.window?.makeFirstResponder(nil) }
        }
        textView.kind = kind
        textView.isMasked = kind == .secret && isMasked
        textView.acceptsFolder = acceptsFolder
        textView.pasteboard = pasteboard
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onNotice = { [onNotice] in onNotice($0) }
        textView.onMaskRequest = onMaskRequest
        textView.onFocusChange = onFocusChange
        // 비밀 값은 `text` 말고 다른 길로 나가지 않는다.
        textView.onLiveChange = onLiveText == nil || kind == .secret ? nil : { [weak coordinator] in coordinator?.liveTextDidChange() }
        textView.setAccessibilityLabel(label)
        textView.setAccessibilityHelp(accessibilityHelp)
        textView.setAccessibilityPlaceholderValue(placeholder)
        textView.setAccessibilityIdentifier(accessibilityID)
        textView.setAccessibilityEnabled(isEnabled)
        coordinator.sync(text)
        coordinator.announce(announcement)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SkillInputScrollView, context: Context) -> CGSize? {
        let width = max(proposal.width ?? 240, 40)
        if case let .multiLine(minHeight) = kind { return CGSize(width: width, height: minHeight) }
        return CGSize(width: width, height: Self.singleLineHeight(font))
    }

    @MainActor static func singleLineHeight(_ font: NSFont) -> CGFloat {
        ceil(NSLayoutManager().defaultLineHeight(for: font)) + verticalInset * 2
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SkillInputTextArea
        weak var textView: SkillInputNSTextView?
        /// 바깥에 알렸지만 아직 되돌아오지 않은 글. 바깥 값이 한 박자 늦게 따라올 때 그 값으로 쓰던 글을 덮지 않으려고 둔다.
        private var reported: [String] = []
        private var lastAnnouncement = ""
        /// 바깥 값을 칸에 넣는 중인가. 이때 조합을 끝내며 나오는 옛 글을 바깥에 되알리면 비운 비밀 값이 되살아난다.
        private var syncing = false
        /// `onLiveText`로 마지막에 알렸거나 바깥이 칸에 넣은 글. 같은 글을 다시 알리지 않으려고 둔다.
        private var liveText = ""

        init(_ parent: SkillInputTextArea) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView, !syncing else { return }
            let value = textView.string
            parent.onNotice(nil)
            guard value != parent.text else { return }
            reported.append(value)
            if reported.count > 8 { reported.removeFirst(reported.count - 8) }
            parent.text = value
        }

        /// 조합 중인 글자까지 든 지금 글을 알린다. 편집 하나가 끝난 뒤 뷰가 부른다(화면을 갱신하는 도중이 아니다).
        func liveTextDidChange() {
            guard let textView, !syncing else { return }
            let value = textView.string
            // 조합이 `textDidChange` 없이 끝났으면(취소 등) `text`부터 맞춘다. 알림을 받은 화면이 다시 그려질 때 옛 `text`가 칸을 덮지 않게 한다.
            if !textView.hasMarkedText(), value != parent.text, value != reported.last {
                textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
            }
            guard value != liveText else { return }
            liveText = value
            parent.onLiveText?(value)
        }

        /// 바깥이 넣은 글은 쓰는 사람이 바꾼 것이 아니므로 알리지 않고 기준만 옮긴다.
        func resetLiveText() {
            liveText = parent.kind == .secret ? "" : textView?.string ?? ""
        }

        /// 바깥의 `text`를 칸에 맞춘다. 같으면 아무것도 건드리지 않는다(갱신에도 커서와 되돌리기가 남는다).
        func sync(_ text: String) {
            guard let textView else { return }
            if textView.string == text {
                reported.removeAll()
                return
            }
            if let index = reported.lastIndex(of: text) {
                // 이 칸이 먼저 알린 옛 값이 늦게 돌아온 것이다. 쓰던 글이 더 새것이다.
                reported.removeFirst(index + 1)
                return
            }
            syncing = true
            defer { syncing = false }
            // 조합 중에 바깥 값이 바뀌면 조합을 깨지 않는다(조합이 끝나면 쓰던 글이 바깥으로 나간다).
            // 비밀 칸만은 바깥 값이 이긴다: 저장·취소 뒤 비운 값이 조합 때문에 되살아나면 안 된다.
            if textView.hasMarkedText() {
                guard parent.kind == .secret else { return }
                textView.inputContext?.discardMarkedText()
                textView.unmarkText()
            }
            let old = textView.selectedRange()
            let wasAtEnd = old.location >= (textView.string as NSString).length
            textView.string = text
            resetLiveText()
            // 되돌리기 기록은 옛 글의 자리를 가리키므로 버린다(비밀 값도 여기 남지 않는다).
            textView.ownUndoManager.removeAllActions()
            reported.removeAll()
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: wasAtEnd ? length : min(old.location, length), length: 0))
        }

        func announce(_ message: String) {
            guard message != lastAnnouncement else { return }
            lastAnnouncement = message
            guard !message.isEmpty, let textView, let window = textView.window else { return }
            NSAccessibility.post(
                element: window, notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
}

/// 글 뷰가 언제나 칸 전체를 덮게 한다(빈 칸의 어디를 눌러도 커서가 들어간다).
final class SkillInputScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let textView = documentView as? NSTextView else { return }
        let size = contentSize
        if textView.minSize != size { textView.minSize = size }
        let frame = textView.frame.size
        if frame.width < size.width || frame.height < size.height {
            textView.setFrameSize(NSSize(width: max(frame.width, size.width), height: max(frame.height, size.height)))
        }
    }
}

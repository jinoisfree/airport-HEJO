// 스킬 장터 공용 입력칸의 AppKit 본체(핸드오프 5절).
// 한 줄·여러 줄·비밀을 `NSTextView` 하나로 만든다. 비밀 칸을 `NSSecureTextField`와 `NSTextField`로 바꿔 끼우면
// 보기·가리기 때 커서와 되돌리기가 사라지므로, 글은 그대로 두고 그릴 때만 글자를 점으로 바꾼다(`shouldGenerateGlyphs`).
import AppKit
import Carbon.HIToolbox

/// 입력칸이 글을 바꾸거나 받지 않았을 때 사용자에게 알리는 말. 조용히 바꾸지 않는다.
enum SkillInputNotice {
    static let newlinesReplaced = "한 줄 칸이라 줄바꿈을 띄어쓰기로 바꿨어요"
    static let secretTrimmed = "앞뒤 빈칸과 줄바꿈은 뺐어요"
    static let secretHasNewline = "키 가운데에 줄바꿈이 있어 저장할 수 없어요. 한 줄로 된 키를 다시 붙여 넣어 주세요"
    static let foldersOnly = "폴더만 놓을 수 있어요"
    static let filesNotAccepted = "이 칸에는 파일을 놓을 수 없어요"
}

/// 붙여넣기·끌어 놓기로 들어온 글을 칸 종류에 맞게 다듬는다(순수 함수).
enum SkillInputPaste {
    struct Cleaned: Equatable {
        var text: String
        var notice: String?
    }

    static let newlines = CharacterSet.newlines

    static func clean(_ raw: String, kind: SkillInputField.Kind) -> Cleaned {
        switch kind {
        case .multiLine:
            return Cleaned(text: raw, notice: nil)
        case .singleLine:
            guard raw.unicodeScalars.contains(where: newlines.contains) else { return Cleaned(text: raw, notice: nil) }
            // 앞뒤 줄바꿈은 떼고, 가운데 줄바꿈 묶음은 띄어쓰기 하나로 바꾼다.
            var scalars = String.UnicodeScalarView()
            var pendingBreak = false
            for scalar in raw.unicodeScalars {
                if newlines.contains(scalar) {
                    pendingBreak = !scalars.isEmpty
                } else {
                    if pendingBreak { scalars.append(" ") }
                    pendingBreak = false
                    scalars.append(scalar)
                }
            }
            return Cleaned(text: String(scalars), notice: SkillInputNotice.newlinesReplaced)
        case .secret:
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // 가운데 줄바꿈은 고치지 않고 그대로 둔다. 화면이 알리고 `SkillSecretText.normalized`가 저장을 막는다.
            if trimmed.unicodeScalars.contains(where: newlines.contains) {
                return Cleaned(text: trimmed, notice: SkillInputNotice.secretHasNewline)
            }
            return Cleaned(text: trimmed, notice: trimmed == raw ? nil : SkillInputNotice.secretTrimmed)
        }
    }
}

/// 보안 입력(다른 앱이 키 입력을 엿보지 못하게 하는 시스템 스위치). 켜고 끄는 짝이 어긋나면 다른 앱의 단축키·입력 도구가 멈추므로
/// 횟수를 세지 않고 "켜짐/꺼짐" 하나만 든다. 켠 칸이 포커스를 잃거나, 창이 키 창이 아니게 되거나, 화면에서 빠지거나, 앱이 뒤로 가거나 끝나면 끈다.
@MainActor
final class SkillSecureInput: NSObject {
    static let shared = SkillSecureInput()

    /// 시험은 실제 시스템 스위치 대신 세는 함수를 넣는다.
    var enable: () -> Void = { EnableSecureEventInput() }
    var disable: () -> Void = { DisableSecureEventInput() }
    private(set) var isOn = false
    private weak var owner: NSView?

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowLeft(_:)), name: NSWindow.didResignKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowLeft(_:)), name: NSWindow.willCloseNotification, object: nil)
        center.addObserver(self, selector: #selector(turnOff), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(turnOff), name: NSApplication.willTerminateNotification, object: nil)
    }

    func claim(_ view: NSView) {
        owner = view
        guard !isOn else { return }
        isOn = true
        enable()
    }

    func release(_ view: NSView) {
        guard owner === view || owner == nil else { return }
        turnOff()
    }

    @objc func turnOff() {
        owner = nil
        guard isOn else { return }
        isOn = false
        disable()
    }

    @objc private func windowLeft(_ note: Notification) {
        // 켠 칸이 사라졌거나, 그 칸의 창이 닫히거나 키 창이 아니게 되면 끈다. 관계없는 창의 일에는 그대로 둔다.
        guard isOn else { return }
        if let owner, let window = owner.window, window !== (note.object as AnyObject?), window.isKeyWindow { return }
        turnOff()
    }
}

/// 비밀 칸의 글 저장소. 시스템은 한글처럼 기본 글꼴에 없는 글자를 다른 글꼴로 바꾸는데, 그러면 점의 모양과 너비가 달라져
/// 가린 값 어디에 한글이 있는지 드러난다. 가리는 동안에는 모든 글자를 한 글꼴로 둔다.
final class SkillSecretTextStorage: NSTextStorage {
    private let backing = NSMutableAttributedString()
    var maskFont: NSFont? {
        didSet {
            guard oldValue != maskFont, length > 0 else { return }
            edited(.editedAttributes, range: NSRange(location: 0, length: length), changeInLength: 0)
        }
    }

    override var string: String { backing.string }
    override var fixesAttributesLazily: Bool { false }

    override func attributes(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        backing.attributes(at: location, effectiveRange: range)
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        backing.replaceCharacters(in: range, with: str)
        edited(.editedCharacters, range: range, changeInLength: (str as NSString).length - range.length)
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        backing.setAttributes(attrs, range: range)
        edited(.editedAttributes, range: range, changeInLength: 0)
    }

    override func fixAttributes(in range: NSRange) {
        guard let maskFont else { return super.fixAttributes(in: range) }
        backing.addAttribute(.font, value: maskFont, range: range)
    }
}

/// 공용 입력칸의 글 편집 뷰. ⌘C·⌘X·⌘V·⌘A·⌘Z·⇧⌘Z는 앱 주 메뉴(`MainMenu`)의 표준 동작으로 들어온다.
final class SkillInputNSTextView: NSTextView {
    var kind: SkillInputField.Kind = .singleLine { didSet { if oldValue != kind { refreshMask(); refreshSecureInput() } } }
    /// 붙여넣기·복사·잘라내기가 읽고 쓰는 클립보드(기본은 일반 클립보드).
    var pasteboard: NSPasteboard = .general
    var acceptsFolder = false { didSet { if oldValue != acceptsFolder { updateDragTypeRegistration() } } }
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}
    /// 글을 바꾸거나 받지 않았을 때의 알림(`SkillInputNotice`).
    var onNotice: (String) -> Void = { _ in }
    /// 화면에서 빠지거나 창이 숨으면 비밀 칸을 다시 가려 달라고 알린다.
    var onMaskRequest: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }
    /// 비밀 칸의 글자를 점으로 그린다. 글·커서·되돌리기는 건드리지 않는다.
    var isMasked = false { didSet { if oldValue != isMasked { refreshMask() } } }
    var placeholder = "" { didSet { if oldValue != placeholder { needsDisplay = true } } }
    var placeholderColor: NSColor = .placeholderTextColor
    var focusOnWindowEntry = false
    /// 칸의 기본 글꼴. `font`는 첫 글자의 대체 글꼴일 수 있다.
    var baseFont: NSFont? { didSet { if oldValue != baseFont { refreshMask() } } }
    /// 레이아웃 관리자는 저장소를 붙들지 않으므로 여기서 붙든다.
    private var secretStorage: SkillSecretTextStorage?

    func useSecretStorage() {
        let storage = SkillSecretTextStorage()
        secretStorage = storage
        layoutManager?.replaceTextStorage(storage)
    }

    /// 글이나 조합이 바뀐 편집 하나가 끝날 때마다 부른다. 시스템은 조합 중인 글자를 `textDidChange`로 알리지 않으므로 따로 둔다.
    var onLiveChange: (() -> Void)?
    private var liveEditDepth = 0

    /// 글 넣기는 안에서 조합 지우기·글 바꾸기를 차례로 부른다. 그 사이의 글은 알리지 않고 다 끝난 뒤 한 번만 알린다.
    private func liveEdit(_ edit: () -> Void) {
        liveEditDepth += 1
        edit()
        liveEditDepth -= 1
        if liveEditDepth == 0 { onLiveChange?() }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        liveEdit { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        liveEdit { super.unmarkText() }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        liveEdit { super.insertText(string, replacementRange: replacementRange) }
    }

    override func didChangeText() {
        liveEdit { changeText() }
    }

    private func changeText() {
        super.didChangeText()
        guard !isMultiLine, let layoutManager, let textContainer else { return }
        // 한 줄 칸은 글이 길어지면 칸 안에서 옆으로 흘러 커서가 늘 보이게 한다.
        layoutManager.ensureLayout(for: textContainer)
        sizeToFit()
        scrollRangeToVisible(selectedRange())
    }

    var isSecret: Bool { kind == .secret }
    var isMultiLine: Bool { if case .multiLine = kind { true } else { false } }

    /// 칸마다 따로 가진 되돌리기 기록(창의 것을 함께 쓰면 다른 칸의 글이 되돌려진다).
    let ownUndoManager = UndoManager()
    override var undoManager: UndoManager? { ownUndoManager }

    /// 입력기 조합 중에 눌린 키. 조합을 끝내는 데만 쓰이고 제출·취소로 이어지지 않는다.
    private var composingKey = false
    private weak var observedWindow: NSWindow?

    // MARK: 포커스

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        if let observedWindow {
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: observedWindow)
        }
        observedWindow = window
        guard let window else {
            SkillSecureInput.shared.release(self)
            if isSecret { onMaskRequest() }
            return
        }
        center.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: NSWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        guard focusOnWindowEntry else { return }
        focusOnWindowEntry = false
        // SwiftUI가 뷰를 다 올린 뒤에 커서를 넣는다(올리는 도중에 바꾸면 SwiftUI의 포커스 처리가 되돌릴 수 있다).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    @objc private func windowKeyChanged(_ note: Notification) {
        refreshSecureInput()
        // 창이 숨으면(패널 닫기) 화면을 떠난 것으로 보고 다시 가린다.
        if isSecret, let window, !window.isVisible { onMaskRequest() }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            refreshSecureInput(focused: true)
            onFocusChange(true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        // 조합 중이던 글자는 그대로 확정해 남긴다.
        commitMarkedText()
        let resigned = super.resignFirstResponder()
        if resigned {
            SkillSecureInput.shared.release(self)
            onFocusChange(false)
        }
        return resigned
    }

    private func refreshSecureInput(focused: Bool? = nil) {
        let isFocused = focused ?? (window?.firstResponder === self)
        if isSecret, isFocused, window?.isKeyWindow == true {
            SkillSecureInput.shared.claim(self)
        } else {
            SkillSecureInput.shared.release(self)
        }
    }

    // MARK: 키

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)
        // 누르고 있어 되풀이되는 Enter로 여러 번 제출하지 않는다.
        if isReturn, event.isARepeat, !isMultiLine { return }
        composingKey = hasMarkedText()
        super.keyDown(with: event)
        composingKey = false
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if isMultiLine {
                // 입력기가 확정하지 않은 조합 글자가 남아 있으면 먼저 확정해 줄바꿈이 그 글자를 덮지 않게 한다.
                commitMarkedText()
                super.doCommand(by: selector)
            } else if !composingKey {
                onSubmit()
            }
        case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            guard isMultiLine else { return }
            commitMarkedText()
            super.doCommand(by: selector)
        case #selector(NSResponder.insertTab(_:)):
            moveFocus(forward: true)
        case #selector(NSResponder.insertBacktab(_:)):
            moveFocus(forward: false)
        case #selector(NSResponder.insertTabIgnoringFieldEditor(_:)):
            // ⌥Tab: 여러 줄 칸에만 탭 글자를 넣는다.
            if isMultiLine { super.doCommand(by: selector) }
        case #selector(NSResponder.cancelOperation(_:)):
            if !composingKey { onCancel() }
        case #selector(NSResponder.complete(_:)):
            // 자동 완성 목록을 띄우지 않는다.
            return
        default:
            super.doCommand(by: selector)
        }
    }

    /// 조합 중인 글자를 그대로 확정한다(사라지거나 두 번 들어가지 않게).
    private func commitMarkedText() {
        guard hasMarkedText() else { return }
        liveEdit {
            inputContext?.discardMarkedText()
            unmarkText()
            delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
        }
    }

    private func moveFocus(forward: Bool) {
        commitMarkedText()
        guard let window else { return }
        // SwiftUI가 만든 키 보기 순서는 거꾸로 갈 때 어긋난다. 같은 화면의 공용 입력칸끼리는 보이는 차례로 옮긴다.
        // 키보드로 모든 버튼을 옮겨 다니는 설정이면 버튼을 건너뛰지 않게 시스템 순서를 쓴다.
        if !NSApp.isFullKeyboardAccessEnabled {
            let fields = skillFieldsInReadingOrder(window)
            let step = forward ? 1 : -1
            if let index = fields.firstIndex(where: { $0 === self }), fields.indices.contains(index + step) {
                window.makeFirstResponder(fields[index + step])
                return
            }
        }
        if forward { window.selectNextKeyView(self) } else { window.selectPreviousKeyView(self) }
        guard window.firstResponder === self else { return }
        // 키 보기 순서가 이어져 있지 않으면 창 안의 다음 입력칸을 직접 찾는다.
        let candidates = Self.focusables(in: window.contentView)
        guard let index = candidates.firstIndex(where: { $0 === self }), candidates.count > 1 else { return }
        let next = candidates[(index + (forward ? 1 : candidates.count - 1)) % candidates.count]
        window.makeFirstResponder(next)
    }

    /// 화면에 보이고 쓸 수 있는 공용 입력칸을 위에서 아래로, 같은 줄이면 왼쪽부터 늘어놓는다.
    private func skillFieldsInReadingOrder(_ window: NSWindow) -> [SkillInputNSTextView] {
        var found: [(view: SkillInputNSTextView, frame: NSRect)] = []
        for case let view as SkillInputNSTextView in Self.focusables(in: window.contentView) {
            guard view === self || (view.isEditable && !view.visibleRect.isEmpty) else { continue }
            let box: NSView = view.enclosingScrollView ?? view
            found.append((view, box.convert(box.bounds, to: nil)))
        }
        found.sort { left, right in
            if abs(left.frame.midY - right.frame.midY) > 4 { return left.frame.midY > right.frame.midY }
            return left.frame.minX < right.frame.minX
        }
        return found.map(\.view)
    }

    private static func focusables(in view: NSView?) -> [NSView] {
        guard let view, !view.isHidden else { return [] }
        if view is NSTextView || view is NSTextField { return view.acceptsFirstResponder ? [view] : [] }
        return view.subviews.flatMap { focusables(in: $0) }
    }

    // MARK: 편집 명령(모두 `pasteboard`만 쓴다)

    @objc func undo(_ sender: Any?) {
        guard isEditable, ownUndoManager.canUndo else { return }
        commitMarkedText()
        ownUndoManager.undo()
    }

    @objc func redo(_ sender: Any?) {
        guard isEditable, ownUndoManager.canRedo else { return }
        ownUndoManager.redo()
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        let board = pasteboard
        if let urls = Self.fileURLs(on: board) {
            guard acceptsFolder else {
                // 파일 이름이 글로 함께 실려 와도 넣지 않는다.
                onNotice(SkillInputNotice.filesNotAccepted)
                return
            }
            guard let folder = urls.first(where: Self.isFolder) else {
                onNotice(SkillInputNotice.foldersOnly)
                return
            }
            replaceAll(with: folder.path)
            return
        }
        guard let text = board.string(forType: .string) else { return }
        insertExternal(text, replacing: selectedRange())
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    override func copy(_ sender: Any?) {
        // 비밀 칸의 값은 보이는 중이어도 클립보드로 나가지 않는다.
        guard !isSecret, let text = selectedText else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard !isSecret, isEditable, let text = selectedText else { return }
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: "") else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        replaceCharacters(in: range, with: "")
        didChangeText()
        ownUndoManager.setActionName("잘라내기")
    }

    private var selectedText: String? {
        let range = selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (string as NSString).length else { return nil }
        return (string as NSString).substring(with: range)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:)):
            guard isEditable else { return false }
            let types = pasteboard.types ?? []
            if types.contains(.fileURL) { return acceptsFolder }
            return types.contains(.string)
        case #selector(copy(_:)): return !isSecret && selectedText != nil
        case #selector(cut(_:)): return !isSecret && isEditable && selectedText != nil
        case #selector(undo(_:)): return isEditable && ownUndoManager.canUndo
        case #selector(redo(_:)): return isEditable && ownUndoManager.canRedo
        case #selector(selectAll(_:)): return isSelectable && !string.isEmpty
        default: return super.validateUserInterfaceItem(item)
        }
    }

    /// 오른쪽 클릭 메뉴. 시스템 기본 메뉴(찾아보기·검색·공유·말하기·서비스)는 비밀 값을 밖으로 내보낼 수 있고 영어 항목이 섞이므로 직접 만든다.
    override func menu(for event: NSEvent) -> NSMenu? {
        if isSelectable, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        let menu = NSMenu()
        menu.allowsContextMenuPlugIns = false
        for item in MainMenu.editItems {
            guard let item else { menu.addItem(.separator()); continue }
            let menuItem = NSMenuItem(title: item.title, action: item.action, keyEquivalent: "")
            menuItem.target = self
            menu.addItem(menuItem)
        }
        return menu
    }

    // MARK: 바깥에서 들어온 글(붙여넣기·끌어 놓기)

    /// 칸 종류에 맞게 다듬어 넣고, 바꾼 것이 있으면 알린다(실행 취소 가능).
    func insertExternal(_ raw: String, replacing range: NSRange) {
        let cleaned = SkillInputPaste.clean(raw, kind: kind)
        commitMarkedText()
        let length = (string as NSString).length
        let safe = NSRange(location: min(range.location, length), length: min(range.length, length - min(range.location, length)))
        insertText(cleaned.text, replacementRange: safe)
        if let notice = cleaned.notice { onNotice(notice) }
    }

    private func replaceAll(with text: String) {
        insertExternal(text, replacing: NSRange(location: 0, length: (string as NSString).length))
    }

    private static func fileURLs(on board: NSPasteboard) -> [URL]? {
        guard board.types?.contains(.fileURL) == true else { return nil }
        return (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        guard isEditable else { return [] }
        return acceptsFolder ? [.fileURL, .string] : [.string]
    }

    /// 놓을 수 있는 것인지 커서로 먼저 알린다. 삽입 자리 표시는 기본 동작이 그리게 부르기만 한다.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropOperation(sender, system: super.draggingEntered(sender))
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropOperation(sender, system: super.draggingUpdated(sender))
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if (sender.draggingSource as AnyObject?) === self { return super.prepareForDragOperation(sender) }
        return dropOperation(sender, system: []) != []
    }

    private func dropOperation(_ sender: any NSDraggingInfo, system: NSDragOperation) -> NSDragOperation {
        if (sender.draggingSource as AnyObject?) === self { return system }
        let types = sender.draggingPasteboard.types ?? []
        guard sender.draggingSourceOperationMask.contains(.copy), acceptableDragTypes.contains(where: types.contains) else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // 칸 안에서 선택한 글을 옮기는 끌기는 기본 동작에 맡긴다.
        if (sender.draggingSource as AnyObject?) === self { return super.performDragOperation(sender) }
        return acceptDrop(from: sender.draggingPasteboard, windowPoint: sender.draggingLocation)
    }

    /// 끌어 놓은 글은 놓은 자리에, 폴더는 칸 전체를 그 경로로 바꿔 넣는다.
    @discardableResult
    func acceptDrop(from board: NSPasteboard, windowPoint: NSPoint) -> Bool {
        guard isEditable else { return false }
        if let urls = Self.fileURLs(on: board) {
            guard acceptsFolder else {
                onNotice(SkillInputNotice.filesNotAccepted)
                return false
            }
            guard let folder = urls.first(where: Self.isFolder) else {
                onNotice(SkillInputNotice.foldersOnly)
                return false
            }
            window?.makeFirstResponder(self)
            replaceAll(with: folder.path)
            return true
        }
        guard let text = board.string(forType: .string), !text.isEmpty else { return false }
        window?.makeFirstResponder(self)
        let location = min(characterIndexForInsertion(at: convert(windowPoint, from: nil)), (string as NSString).length)
        insertExternal(text, replacing: NSRange(location: location, length: 0))
        return true
    }

    // MARK: 비밀 값이 새는 길 막기

    private func refreshMask() {
        guard let layoutManager else { return }
        secretStorage?.maskFont = isMasked && isSecret ? bulletFont : nil
        let full = NSRange(location: 0, length: (string as NSString).length)
        layoutManager.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
        needsDisplay = true
    }

    private var bulletFont: NSFont { baseFont ?? font ?? .systemFont(ofSize: NSFont.systemFontSize) }

    private func bulletGlyph(in font: NSFont) -> CGGlyph {
        var character: [UniChar] = [0x2022]
        var glyph: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(font as CTFont, &character, &glyph, 1)
        return glyph[0]
    }

    // 끌어내기·서비스 메뉴·찾기·말하기·찾아보기·입력기의 글 조회로 값이 나가지 않게 한다.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { isSecret ? [] : super.writablePasteboardTypes }
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        isSecret ? false : super.writeSelection(to: pboard, type: type)
    }
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        isSecret ? false : super.writeSelection(to: pboard, types: types)
    }
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        isSecret ? false : super.dragSelection(with: event, offset: mouseOffset, slideBack: slideBack)
    }
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        // 서비스 메뉴는 일반 클립보드와 별개의 길로 글을 주고받으므로 모든 칸에서 쓰지 않는다(비밀 칸은 값이 새고, 다른 칸은 다듬기를 건너뛴다).
        nil
    }
    override func performFindPanelAction(_ sender: Any?) {
        if !isSecret { super.performFindPanelAction(sender) }
    }
    override func performTextFinderAction(_ sender: Any?) {
        if !isSecret { super.performTextFinderAction(sender) }
    }
    override func startSpeaking(_ sender: Any?) {
        if !isSecret { super.startSpeaking(sender) }
    }
    override func quickLook(with event: NSEvent) {
        if !isSecret { super.quickLook(with: event) }
    }
    override func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        isSecret ? nil : super.attributedSubstring(forProposedRange: range, actualRange: actualRange)
    }

    // 화면 낭독: 비밀 칸은 보이는 중이어도 값을 읽지 않고 글자 수만큼의 점만 알린다.
    private var maskedValue: String { String(repeating: "•", count: string.count) }
    override func isAccessibilityProtectedContent() -> Bool { isSecret }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { isSecret ? .secureTextField : super.accessibilitySubrole() }
    override func accessibilityValue() -> String? { isSecret ? maskedValue : super.accessibilityValue() }
    override func accessibilitySelectedText() -> String? {
        isSecret ? String(repeating: "•", count: selectedText?.count ?? 0) : super.accessibilitySelectedText()
    }
    override func accessibilityString(for range: NSRange) -> String? {
        isSecret ? String(repeating: "•", count: range.length) : super.accessibilityString(for: range)
    }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        isSecret ? NSAttributedString(string: String(repeating: "•", count: range.length)) : super.accessibilityAttributedString(for: range)
    }
    override func accessibilityRTF(for range: NSRange) -> Data? {
        isSecret ? nil : super.accessibilityRTF(for: range)
    }

    // MARK: 그리기

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        let attributes: [NSAttributedString.Key: Any] = [.font: bulletFont, .foregroundColor: placeholderColor]
        (placeholder as NSString).draw(at: NSPoint(x: origin.x + padding, y: origin.y), withAttributes: attributes)
    }
}

extension SkillInputNSTextView: @preconcurrency NSLayoutManagerDelegate {
    /// 가린 비밀 칸은 모든 글자를 같은 점으로 그린다(띄어쓰기도 점이라 글의 모양이 드러나지 않는다).
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard isMasked, isSecret, glyphRange.length > 0 else { return 0 }
        let bulletFont = bulletFont
        let bullet = bulletGlyph(in: bulletFont)
        var masked = [CGGlyph](repeating: bullet, count: glyphRange.length)
        // 기본 글꼴에 없는 글자는 시스템이 "그리지 않음"으로 표시하므로 그 표시를 따르지 않는다(점의 수가 줄면 값의 모양이 드러난다).
        // 줄바꿈과 글자 하나를 이루는 뒤쪽 조각만 그대로 둔다.
        var shown = [NSLayoutManager.GlyphProperty](repeating: [], count: glyphRange.length)
        let text = string as NSString
        for index in 0..<glyphRange.length where characterIndexes[index] < text.length {
            let unit = text.character(at: characterIndexes[index])
            let isNewline = UnicodeScalar(unit).map(CharacterSet.newlines.contains) ?? false
            guard isNewline || UTF16.isTrailSurrogate(unit) else { continue }
            masked[index] = glyphs[index]
            shown[index] = properties[index]
        }
        layoutManager.setGlyphs(masked, properties: shown, characterIndexes: characterIndexes, font: bulletFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }
}

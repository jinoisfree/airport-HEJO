import AppKit
import SwiftUI

/// 줄과 열 바꾸기.
enum ArtifactGridChange: Int, CaseIterable {
    case rowAbove, rowBelow, deleteRows, columnLeft, columnRight, deleteColumns

    var title: String {
        switch self {
        case .rowAbove: "위에 줄 추가"
        case .rowBelow: "아래에 줄 추가"
        case .deleteRows: "줄 지우기"
        case .columnLeft: "왼쪽에 열 추가"
        case .columnRight: "오른쪽에 열 추가"
        case .deleteColumns: "열 지우기"
        }
    }
}

/// 고치는 표. 칸을 누르면 그 자리에 입력칸이 열리고, 끌거나 ⇧로 누르면 여러 칸을 고른다.
/// 글은 치는 대로 바깥에 알린다(저장 단추를 눌렀을 때 쓰던 칸이 빠지지 않게).
@MainActor
final class ArtifactGridEditorView: ArtifactGridView {
    private struct Step {
        var text: String
        var selection: ArtifactCellRange?
    }

    let field = ArtifactCellTextView(usingTextLayoutManager: false)
    private(set) var openCell: ArtifactCell?
    private var source = ArtifactTableSource("")
    /// 연 칸의 글까지 넣은 원문. 고치지 않았으면 `nil`.
    private var pending: String?
    /// 마지막으로 주고받은 글.
    private var shared: String?
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []

    var onChange: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.grid = self
        field.delegate = field
        field.isHidden = true
        addSubview(field)
    }

    /// 바깥의 글을 읽는다. 스스로 알린 글이면 아무것도 하지 않는다.
    func load(_ text: String, style: ArtifactGridStyle) {
        if shared.map({ $0.utf8.elementsEqual(text.utf8) }) != true {
            if openCell != nil { hideField() }
            pending = nil
            shared = text
            undoSteps = []
            redoSteps = []
            selection = nil
            source = ArtifactTableSource(text)
        }
        // 확대하면 연 칸의 글자 크기도 달라지므로 쓰던 글을 넣고 닫는다.
        if style != self.style { close() }
        reload(style: style)
    }

    private func reload(style: ArtifactGridStyle? = nil) {
        // 빈 표에도 쓰기 시작할 칸 하나를 보인다.
        show(ArtifactTable(rows: source.rows.isEmpty ? [[""]] : source.values), style: style ?? self.style)
    }

    private func share(_ text: String) {
        guard shared.map({ $0.utf8.elementsEqual(text.utf8) }) != true else { return }
        shared = text
        onChange?(text)
    }

    /// 바꾼 표를 확정한다. 실행 취소 한 번이 이 바꿈 하나다.
    private func commit(_ text: String) {
        guard !text.utf8.elementsEqual(source.text.utf8) else { return }
        undoSteps.append(Step(text: source.text, selection: selection))
        if undoSteps.count > 200 { undoSteps.removeFirst() }
        redoSteps = []
        source = ArtifactTableSource(text)
        share(text)
        reload()
    }

    // MARK: 칸 열고 닫기

    /// `point`(이 뷰의 자리)가 있으면 그 글자에 커서를 두고, 없으면 글 전체를 고른다.
    func open(_ cell: ArtifactCell, at point: CGPoint? = nil) {
        close()
        let cell = clamped(cell)
        selection = ArtifactCellRange(cell)
        openCell = cell
        field.show(table[cell], style: style, font: style.font(row: cell.row), alignment: measure.numeric[cell.column] ? .right : .left)
        field.setAccessibilityLabel(table.name(of: cell, sheet: false))
        field.isHidden = false
        placeField()
        window?.makeFirstResponder(field)
        if let point {
            let index = field.characterIndexForInsertion(at: field.convert(point, from: self))
            field.setSelectedRange(NSRange(location: index, length: 0))
        } else {
            field.selectAll(nil)
            field.isFresh = true
        }
        reveal(field.frame)
    }

    /// 연 칸을 닫는다. `keeping`이 거짓이면 그 칸에서 고친 것만 버린다.
    func close(keeping: Bool = true) {
        guard openCell != nil else { return }
        if field.hasMarkedText() {
            field.inputContext?.discardMarkedText()
            field.unmarkText()
            typed()
        }
        let text = pending
        pending = nil
        hideField()
        if keeping, let text { commit(text) }
        share(source.text)
    }

    private func hideField() {
        openCell = nil
        if window?.firstResponder === field { window?.makeFirstResponder(self) }
        field.isHidden = true
        updateSize()
    }

    fileprivate func typed() {
        guard let openCell else { return }
        let text = source.setting([openCell: field.string])
        pending = text
        share(text)
        placeField()
    }

    /// 쓰는 글이 길어지면 입력칸이 아래 줄 위로 늘어난다.
    private func placeField() {
        guard let openCell else { return }
        let box = grid.rect(openCell)
        let width = max(box.width, 140 * style.scale)
        field.frame = CGRect(
            x: min(box.minX, grid.paper.maxX - width), y: box.minY, width: width, height: max(box.height, field.height(width: width)))
        updateSize()
    }

    override var extraBottom: CGFloat { openCell == nil ? 0 : field.frame.maxY + ArtifactGridLayout.margin }
    override func layoutChanged() { placeField() }

    /// Enter와 Tab: 저장하고 다음 칸을 연다. 끝이면 그 칸을 고른 채 멈춘다.
    fileprivate func advance(rows: Int, columns: Int) {
        guard let cell = openCell ?? selection?.focus else { return }
        var next = ArtifactCell(row: cell.row + rows, column: cell.column + columns)
        if columns != 0, next.column < 0 || next.column >= grid.columnCount {
            next = ArtifactCell(row: cell.row + columns, column: columns > 0 ? 0 : grid.columnCount - 1)
        }
        if next.row < 0 || next.row >= grid.rowCount { close() } else { open(next) }
    }

    // MARK: 누르기와 키

    override func mouseDown(with event: NSEvent) {
        close()
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = isDragging
        super.mouseUp(with: event)
        guard wasDragging, let selection, selection.isSingle, !event.modifierFlags.contains(.shift) else { return }
        open(selection.anchor, at: convert(event.locationInWindow, from: nil))
    }

    override func press(_ cell: ArtifactCell) { open(cell) }

    override func keyDown(with event: NSEvent) {
        guard let selection, event.modifierFlags.isDisjoint(with: [.command, .control]) else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76: open(selection.focus)
        case 48: advance(rows: 0, columns: event.modifierFlags.contains(.shift) ? -1 : 1)
        case 51, 117: clear()
        // 고치기를 끝내는 것은 바깥이 정한다.
        case 53: nextResponder?.keyDown(with: event)
        default:
            guard let first = event.characters?.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F,
                  !(0xF700...0xF8FF).contains(first.value) else { return super.keyDown(with: event) }
            // 치기 시작하면 그 칸을 열어 갈아 쓴다. 첫 글자부터 입력기를 거치게 이벤트를 그대로 넘긴다.
            open(selection.anchor)
            field.keyDown(with: event)
        }
    }

    // MARK: 실행 취소

    @objc func undo(_ sender: Any?) {
        close()
        guard let step = undoSteps.popLast() else { return }
        redoSteps.append(Step(text: source.text, selection: selection))
        restore(step)
    }

    @objc func redo(_ sender: Any?) {
        close()
        guard let step = redoSteps.popLast() else { return }
        undoSteps.append(Step(text: source.text, selection: selection))
        restore(step)
    }

    private func restore(_ step: Step) {
        source = ArtifactTableSource(step.text)
        share(step.text)
        reload()
        select(step.selection)
    }

    private func select(_ range: ArtifactCellRange?) {
        selection = range.map { ArtifactCellRange(clamped($0.anchor), clamped($0.focus)) }
        if let selection { reveal(grid.rect(selection.focus)) }
    }

    var canUndo: Bool { !undoSteps.isEmpty || pending != nil }
    var canRedo: Bool { !redoSteps.isEmpty }

    // MARK: 클립보드

    override func copy(_ sender: Any?) {
        guard let selection else { return }
        write(table.tabbed(selection))
    }

    @objc func cut(_ sender: Any?) {
        guard selection != nil else { return }
        copy(sender)
        clear()
    }

    @objc func paste(_ sender: Any?) {
        guard let selection, let text = pasteboard.string(forType: .string) else { return }
        fill(text, from: ArtifactCell(row: selection.rows.lowerBound, column: selection.columns.lowerBound))
    }

    /// 여러 칸을 채운다. 표보다 크면 줄과 열을 늘린다.
    func fill(_ text: String, from start: ArtifactCell) {
        close()
        var values: [ArtifactCell: String] = [:]
        var last = start
        for (row, cells) in ArtifactTableSource(text, separator: "\t").values.enumerated() {
            for (column, value) in cells.enumerated() {
                let cell = ArtifactCell(row: start.row + row, column: start.column + column)
                values[cell] = value
                last = ArtifactCell(row: max(last.row, cell.row), column: max(last.column, cell.column))
            }
        }
        guard !values.isEmpty else { return }
        commit(source.setting(values))
        select(ArtifactCellRange(start, last))
    }

    private func clear() {
        guard let selection else { return }
        var values: [ArtifactCell: String] = [:]
        for row in selection.rows { for column in selection.columns { values[ArtifactCell(row: row, column: column)] = "" } }
        commit(source.setting(values))
    }

    // MARK: 줄과 열

    func canPerform(_ change: ArtifactGridChange) -> Bool {
        switch change {
        // 머리 위에 빈 줄을 넣으면 그 줄이 머리가 된다.
        case .rowAbove: (selection?.rows.lowerBound ?? 0) > 0
        case .rowBelow, .columnRight: true
        case .columnLeft: selection != nil
        case .deleteRows: selection.map { $0.rows.count < grid.rowCount } ?? false
        case .deleteColumns: selection.map { $0.columns.count < grid.columnCount } ?? false
        }
    }

    /// 고른 칸을 기준으로 한다. 고른 칸이 없으면 끝에 더한다.
    func perform(_ change: ArtifactGridChange) {
        guard canPerform(change) else { return }
        close()
        let rows = selection?.rows, columns = selection?.columns
        var target = ArtifactCell(row: rows?.lowerBound ?? 0, column: columns?.lowerBound ?? 0)
        switch change {
        case .rowAbove: commit(source.insertingRow(at: target.row))
        case .rowBelow:
            target.row = (rows?.upperBound ?? grid.rowCount - 1) + 1
            commit(source.insertingRow(at: target.row))
        case .deleteRows: commit(source.deletingRows(target.row...(rows?.upperBound ?? target.row)))
        case .columnLeft: commit(source.insertingColumn(at: target.column))
        case .columnRight:
            target.column = (columns?.upperBound ?? grid.columnCount - 1) + 1
            commit(source.insertingColumn(at: target.column))
        case .deleteColumns: commit(source.deletingColumns(target.column...(columns?.upperBound ?? target.column)))
        }
        select(ArtifactCellRange(target))
        window?.makeFirstResponder(self)
    }

    // MARK: 오른쪽 클릭 메뉴

    override func menu(for event: NSEvent) -> NSMenu? {
        if openCell != nil { close() }
        pick(for: event)
        return editMenu(target: self)
    }

    /// 편집 항목은 `target`이, 줄·열 항목은 표가 맡는다.
    fileprivate func editMenu(target: NSResponder) -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [("잘라내기", #selector(cut(_:))), ("복사", #selector(copy(_:))), ("붙여넣기", #selector(paste(_:))), ("모두 선택", #selector(selectAll(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = target
        }
        for change in ArtifactGridChange.allCases {
            if change == .rowAbove || change == .columnLeft { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: change.title, action: #selector(performChange(_:)), keyEquivalent: "")
            item.target = self
            item.tag = change.rawValue
        }
        return menu
    }

    @objc private func performChange(_ item: NSMenuItem) {
        if let change = ArtifactGridChange(rawValue: item.tag) { perform(change) }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(performChange(_:)): ArtifactGridChange(rawValue: item.tag).map(canPerform) ?? false
        case #selector(cut(_:)): selection != nil
        case #selector(paste(_:)): selection != nil && pasteboard.types?.contains(.string) == true
        case #selector(undo(_:)): canUndo
        case #selector(redo(_:)): canRedo
        default: super.validateMenuItem(item)
        }
    }
}

/// 연 칸의 입력칸. Enter·Tab·Esc·방향키를 표에 넘기고, 입력기 조합 중인 키는 조합에만 쓴다.
@MainActor
final class ArtifactCellTextView: NSTextView, NSTextViewDelegate {
    weak var grid: ArtifactGridEditorView?
    /// 키보드로 옮겨 와 아직 손대지 않았다. 이때는 방향키가 바로 옆 칸으로 간다.
    var isFresh = false
    private let undoer = UndoManager()
    /// 이 키를 누를 때 입력기가 조합 중이었다.
    private var wasComposing = false

    func show(_ text: String, style: ArtifactGridStyle, font: NSFont, alignment: NSTextAlignment) {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        inlinePredictionType = .no
        smartInsertDeleteEnabled = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        drawsBackground = true
        backgroundColor = .white
        textColor = ArtifactGridInk.ink
        insertionPointColor = ArtifactGridInk.ink
        wantsLayer = true
        layer?.borderColor = ArtifactGridInk.pickedLine.cgColor
        layer?.borderWidth = 2
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        let natural = layoutManager?.defaultLineHeight(for: font) ?? style.lineHeight
        textContainerInset = NSSize(width: style.horizontal, height: max(2, (style.vertical + (style.lineHeight - natural) / 2).rounded(.down)))
        setAccessibilityIdentifier("artifact.table.field")

        string = text
        self.font = font
        self.alignment = alignment
        undoer.removeAllActions()
        isFresh = false
    }

    func height(width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        textContainer.size = NSSize(width: width - textContainerInset.width * 2, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        return (layoutManager.usedRect(for: textContainer).height + textContainerInset.height * 2).rounded(.up)
    }

    // MARK: 글 바뀜과 실행 취소

    func undoManager(for view: NSTextView) -> UndoManager? { undoer }

    func textDidChange(_ notification: Notification) {
        isFresh = false
        grid?.typed()
    }

    /// 조합 중인 글자도 바로 알린다. 조합이 끝나기 전에 저장 단추를 눌러도 빠지지 않는다.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isFresh = false
        grid?.typed()
    }

    /// 칸 안의 글을 먼저 되돌리고, 더 없으면 표의 앞선 바꿈을 되돌린다.
    @objc func undo(_ sender: Any?) {
        breakUndoCoalescing()
        if undoer.canUndo { undoer.undo() } else { grid?.undo(sender) }
    }

    @objc func redo(_ sender: Any?) {
        if undoer.canRedo { undoer.redo() } else { grid?.redo(sender) }
    }

    // MARK: 키

    override func mouseDown(with event: NSEvent) {
        isFresh = false
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        wasComposing = hasMarkedText()
        super.keyDown(with: event)
        wasComposing = false
    }

    override func doCommand(by selector: Selector) {
        guard let grid else { return super.doCommand(by: selector) }
        switch selector {
        // 조합을 끝내는 Enter와 Esc는 저장도 취소도 아니다.
        case #selector(insertNewline(_:)): if !wasComposing { grid.advance(rows: 1, columns: 0) }
        case #selector(cancelOperation(_:)): if !wasComposing { grid.close(keeping: false) }
        case #selector(insertTab(_:)): grid.advance(rows: 0, columns: 1)
        case #selector(insertBacktab(_:)): grid.advance(rows: 0, columns: -1)
        case #selector(moveUp(_:)) where leaves(up: true): move(-1, 0)
        case #selector(moveDown(_:)) where leaves(up: false): move(1, 0)
        case #selector(moveLeft(_:)) where leaves(from: 0): move(0, -1)
        case #selector(moveRight(_:)) where leaves(from: (string as NSString).length): move(0, 1)
        default:
            // 통째로 고른 채 ⌥Enter를 누르면 글을 지우지 않고 뒤에 줄을 더한다.
            if isFresh, selector == #selector(insertNewlineIgnoringFieldEditor(_:)) {
                setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
            }
            isFresh = false
            super.doCommand(by: selector)
        }
    }

    /// 표의 끝이면 옮기지 않고, 다음 방향키부터 칸 안에서 움직인다.
    private func move(_ rows: Int, _ columns: Int) {
        guard let grid, let cell = grid.openCell else { return }
        let next = ArtifactCell(row: cell.row + rows, column: cell.column + columns)
        if grid.clamped(next) == next { grid.open(next) } else { isFresh = false }
    }

    private func leaves(from edge: Int) -> Bool {
        !wasComposing && (isFresh || selectedRange() == NSRange(location: edge, length: 0))
    }

    /// 커서가 첫 줄(마지막 줄)에 있는가.
    private func leaves(up: Bool) -> Bool {
        guard !wasComposing else { return false }
        let length = (string as NSString).length
        guard !isFresh, length > 0, let layoutManager, let textContainer else { return true }
        layoutManager.ensureLayout(for: textContainer)
        let caret = up ? selectedRange().location : NSMaxRange(selectedRange())
        let used = layoutManager.usedRect(for: textContainer)
        if caret == length, layoutManager.extraLineFragmentRect.height > 0 { return !up }
        let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(caret, length - 1)), effectiveRange: nil)
        return up ? line.minY < 1 : line.maxY > used.maxY - 1
    }

    // MARK: 클립보드(모두 표의 `pasteboard`)

    private var selectedText: String? {
        let range = selectedRange()
        return range.length > 0 ? (string as NSString).substring(with: range) : nil
    }

    override func copy(_ sender: Any?) {
        if let selectedText { grid?.write(selectedText) }
    }

    override func cut(_ sender: Any?) {
        guard let selectedText else { return }
        grid?.write(selectedText)
        insertText("", replacementRange: selectedRange())
    }

    override func paste(_ sender: Any?) {
        guard let grid, let cell = grid.openCell, let text = grid.pasteboard.string(forType: .string) else { return }
        let values = ArtifactTableSource(text, separator: "\t").values
        // 쓰던 글 사이에 줄이 여럿인 글(주소 따위)을 넣을 때는 아래 칸을 덮지 않고 이 칸에 넣는다.
        let isTyping = !isFresh && !string.isEmpty
        if values.contains(where: { $0.count > 1 }) || (values.count > 1 && !isTyping) { return grid.fill(text, from: cell) }
        var value = values.count > 1 ? text.replacingOccurrences(of: "\r\n", with: "\n") : values.first?.first ?? ""
        // 엑셀과 이 앱의 여러 줄 복사는 줄바꿈으로 끝맺는다. 칸 안에 빈 줄로 남기지 않는다.
        if values.count > 1, value.hasSuffix("\n") { value.removeLast() }
        insertText(value, replacementRange: selectedRange())
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): selectedText != nil
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)): grid?.pasteboard.types?.contains(.string) == true
        case #selector(undo(_:)): undoer.canUndo || grid?.canUndo == true
        case #selector(redo(_:)): undoer.canRedo || grid?.canRedo == true
        default: super.validateUserInterfaceItem(item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { grid?.editMenu(target: self) }
}

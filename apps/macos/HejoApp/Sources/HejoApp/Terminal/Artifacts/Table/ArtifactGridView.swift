import AppKit
import SwiftUI

/// 종이 위의 색(밝은 화면과 어두운 화면에서 같다).
@MainActor
enum ArtifactGridInk {
    static let paper = NSColor(Color(hex: ArtifactPaper.background))
    static let ink = NSColor(Color(hex: ArtifactPaper.ink))
    static let dim = NSColor(Color(hex: ArtifactPaper.dim))
    static let rule = NSColor(Color(hex: ArtifactPaper.rule))
    static let header = NSColor(Color(hex: ArtifactPaper.headerFill))
    static let picked = NSColor(Color(hex: 0xF2B01E, opacity: 0.2))
    static let pickedLine = NSColor(Color(hex: 0xC98A00))
}

/// 표 한 장. 보이는 줄만 그리고, 칸 고르기와 복사를 맡는다.
@MainActor
class ArtifactGridView: NSView, NSMenuItemValidation {
    private(set) var measure: ArtifactGridMeasure
    private(set) var grid: ArtifactGridLayout
    private let canvas = ArtifactGridCanvas()
    private var viewport = CGSize.zero
    private var spokenCells: [ArtifactCell: ArtifactSpokenCell] = [:]
    /// 끌어 고르는 중이다.
    private(set) var isDragging = false

    var pasteboard = NSPasteboard.general
    /// 고른 칸이나 끌기 상태가 바뀌었다.
    var onSelection: (() -> Void)?
    var onQuote: ((String) -> Void)?
    /// Tab을 눌렀다. 옮길 곳이 없으면 `false`.
    var focusBar: (() -> Bool)?

    var selection: ArtifactCellRange? {
        didSet {
            guard selection != oldValue else { return }
            canvas.needsDisplay = true
            onSelection?()
        }
    }

    var table: ArtifactTable { measure.table }
    var style: ArtifactGridStyle { measure.style }

    override init(frame: NSRect) {
        let empty = ArtifactGridMeasure(ArtifactTable(rows: []), style: ArtifactGridStyle(sheet: false, zoom: 100))
        measure = empty
        grid = empty.layout(width: 0)
        super.init(frame: frame)
        // 종이는 늘 밝으므로 고른 글과 커서의 색도 밝은 화면의 것을 쓴다.
        appearance = NSAppearance(named: .aqua)
        canvas.owner = self
        addSubview(canvas)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("artifact.table.grid")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: 내용과 크기

    func show(_ table: ArtifactTable, style: ArtifactGridStyle) {
        guard table != self.table || style != self.style else { return }
        measure = ArtifactGridMeasure(table, style: style)
        setAccessibilityLabel("표, \(table.rows.count)줄 \(table.columnCount)열")
        arrange()
    }

    func setViewport(_ size: CGSize) {
        guard size != viewport else { return }
        viewport = size
        arrange()
    }

    private func arrange() {
        grid = measure.layout(width: viewport.width)
        // 화면 낭독이 옛 자리를 가리키지 않게 다시 만든다.
        spokenCells = [:]
        updateSize()
        layoutChanged()
        placeCanvas(force: true)
        onSelection?()
    }

    /// 칸의 자리가 바뀐 뒤(하위 클래스가 연 칸을 옮긴다).
    func layoutChanged() {}

    /// 표 밖까지 필요한 높이(연 칸이 표보다 길 때).
    var extraBottom: CGFloat { 0 }

    func updateSize() {
        let size = CGSize(width: max(grid.size.width, viewport.width), height: max(grid.size.height, viewport.height, extraBottom))
        if frame.size != size { setFrameSize(size) }
    }

    /// 그리는 판은 화면의 두 배쯤만 만들고, 스크롤이 그 밖으로 나갈 때만 옮긴다.
    func placeCanvas(force: Bool = false) {
        let visible = CGRect(origin: enclosingScrollView?.contentView.bounds.origin ?? .zero, size: viewport).intersection(bounds)
        guard !visible.isEmpty, force || !canvas.frame.contains(visible) else { return }
        canvas.frame = visible.insetBy(dx: -visible.width / 4, dy: -visible.height / 2).intersection(bounds).integral
        canvas.needsDisplay = true
    }

    // MARK: 그리기

    fileprivate func drawGrid(_ rect: CGRect) {
        // 아주 긴 종이의 그림자를 통째로 만들지 않게 보이는 언저리만 칠한다.
        let paper = grid.paper.intersection(rect.insetBy(dx: -80, dy: -80))
        guard !paper.isEmpty else { return }
        let shape = NSBezierPath(roundedRect: paper, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 20
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.set()
        ArtifactGridInk.paper.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        shape.addClip()
        guard !grid.isEmpty else {
            draw("내용이 없어요", font: measure.body.font, color: ArtifactGridInk.dim,
                 in: CGRect(x: grid.origin.x, y: grid.origin.y, width: 300, height: style.lineHeight), align: .left)
            return
        }
        let rows = grid.visibleRows(rect), columns = grid.visibleColumns(rect)
        if style.sheet { drawSheetFrame(rows: rows, columns: columns) }
        if let selection, grid.rect(selection).intersects(rect) {
            ArtifactGridInk.picked.setFill()
            grid.rect(selection).intersection(rect).fill(using: .sourceOver)
        }
        for row in rows {
            let ruler = measure.ruler(row: row)
            let isHeader = row == 0 && !style.sheet
            for column in columns {
                let cell = ArtifactCell(row: row, column: column)
                let box = grid.rect(cell).insetBy(dx: style.horizontal, dy: style.vertical)
                for (index, line) in measure.lines(cell, columnWidth: box.width + style.horizontal * 2).enumerated() where !line.isEmpty {
                    draw(String(line), font: ruler.font, color: isHeader ? ArtifactGridInk.dim : ArtifactGridInk.ink,
                         in: CGRect(x: box.minX, y: box.minY + CGFloat(index) * style.lineHeight, width: box.width, height: style.lineHeight),
                         align: measure.numeric[column] ? .right : .left)
                }
            }
            let bottom = grid.origin.y + grid.rows[row + 1]
            let left = style.sheet ? grid.paper.minX : grid.origin.x
            let width = grid.origin.x + grid.columns[grid.columnCount] - left
            (isHeader ? ArtifactGridInk.ink : ArtifactGridInk.rule).setFill()
            CGRect(x: left, y: bottom - (isHeader ? 2 : 1), width: width, height: isHeader ? 2 : 1).fill()
        }
        if let selection {
            ArtifactGridInk.pickedLine.setStroke()
            let line = NSBezierPath(rect: grid.rect(selection).insetBy(dx: 1, dy: 1))
            line.lineWidth = 2
            line.stroke()
        }
    }

    /// 엑셀 모양의 열 글자, 줄 번호, 세로줄.
    private func drawSheetFrame(rows: Range<Int>, columns: Range<Int>) {
        let paper = grid.paper, origin = grid.origin
        ArtifactGridInk.header.setFill()
        CGRect(x: paper.minX, y: paper.minY, width: paper.width, height: grid.letters).fill()
        CGRect(x: paper.minX, y: paper.minY, width: grid.gutter, height: paper.height).fill()
        for column in columns {
            draw(ArtifactTable.letters(column), font: measure.body.font, color: ArtifactGridInk.dim,
                 in: CGRect(x: origin.x + grid.columns[column], y: paper.minY + (grid.letters - style.lineHeight) / 2,
                            width: grid.columns[column + 1] - grid.columns[column], height: style.lineHeight), align: .center)
        }
        for row in rows {
            draw("\(row + 1)", font: measure.body.font, color: ArtifactGridInk.dim,
                 in: CGRect(x: paper.minX, y: origin.y + grid.rows[row] + style.vertical, width: grid.gutter, height: style.lineHeight), align: .center)
        }
        ArtifactGridInk.rule.setFill()
        CGRect(x: paper.minX, y: origin.y - 1, width: paper.width, height: 1).fill()
        let bottom = origin.y + grid.rows[grid.rowCount]
        CGRect(x: origin.x - 1, y: paper.minY, width: 1, height: bottom - paper.minY).fill()
        for column in columns {
            CGRect(x: origin.x + grid.columns[column + 1] - 1, y: paper.minY, width: 1, height: bottom - paper.minY).fill()
        }
    }

    private enum Align { case left, center, right }

    /// 한 줄을 글자 밑줄에 맞춰 그린다(한글이 섞여도 높이가 흔들리지 않는다).
    private func draw(_ text: String, font: NSFont, color: NSColor, in box: CGRect, align: Align) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        var x = box.minX
        if align != .left {
            let room = box.width - string.size().width
            x += align == .right ? room : room / 2
        }
        let baseline = box.minY + (box.height + font.ascender + font.descender) / 2
        string.draw(with: CGRect(x: x, y: baseline, width: 0, height: 0), options: [])
    }

    // MARK: 고르기

    func clamped(_ cell: ArtifactCell) -> ArtifactCell {
        ArtifactCell(row: min(max(cell.row, 0), max(grid.rowCount - 1, 0)), column: min(max(cell.column, 0), max(grid.columnCount - 1, 0)))
    }

    func reveal(_ rect: CGRect) { scrollToVisible(rect.insetBy(dx: -12, dy: -12)) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let cell = grid.cell(at: convert(event.locationInWindow, from: nil)) else {
            selection = nil
            return
        }
        isDragging = true
        if event.modifierFlags.contains(.shift), let anchor = selection?.anchor {
            selection = ArtifactCellRange(anchor, cell)
        } else {
            selection = ArtifactCellRange(cell)
        }
        onSelection?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let anchor = selection?.anchor else { return }
        autoscroll(with: event)
        selection = ArtifactCellRange(anchor, grid.nearest(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        onSelection?()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        let isShifted = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 123 where flags.isEmpty: step(0, -1, extending: isShifted)
        case 124 where flags.isEmpty: step(0, 1, extending: isShifted)
        case 125 where flags.isEmpty: step(1, 0, extending: isShifted)
        case 126 where flags.isEmpty: step(-1, 0, extending: isShifted)
        case 53 where selection != nil: selection = nil
        case 48 where isShifted: window?.selectPreviousKeyView(nil)
        case 48: if focusBar?() != true { window?.selectNextKeyView(nil) }
        default: super.keyDown(with: event)
        }
    }

    private func step(_ rows: Int, _ columns: Int, extending: Bool) {
        guard !grid.isEmpty else { return }
        guard let selection else {
            self.selection = ArtifactCellRange(ArtifactCell(row: 0, column: 0))
            return
        }
        let next = clamped(ArtifactCell(row: selection.focus.row + rows, column: selection.focus.column + columns))
        self.selection = extending ? ArtifactCellRange(selection.anchor, next) : ArtifactCellRange(next)
        reveal(grid.rect(next))
    }

    override func selectAll(_ sender: Any?) {
        guard !grid.isEmpty else { return }
        selection = ArtifactCellRange(
            ArtifactCell(row: 0, column: 0), ArtifactCell(row: grid.rowCount - 1, column: grid.columnCount - 1))
    }

    // MARK: 복사와 고치기 부탁

    @objc func copy(_ sender: Any?) {
        guard let selection else { return }
        write(selection.isSingle ? table[selection.anchor] : table.tabbed(selection))
    }

    func write(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func quotePicked(_ sender: Any?) {
        guard let selection else { return }
        let text = table.quote(selection, sheet: style.sheet)
        self.selection = nil
        onQuote?(text)
    }

    /// 오른쪽 클릭한 칸이 고른 곳 밖이면 그 칸을 고른다.
    func pick(for event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let cell = grid.cell(at: convert(event.locationInWindow, from: nil)), selection?.contains(cell) != true else { return }
        selection = ArtifactCellRange(cell)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pick(for: event)
        guard selection != nil else { return nil }
        let menu = NSMenu()
        if onQuote != nil { menu.addItem(withTitle: "이 부분 고치기", action: #selector(quotePicked(_:)), keyEquivalent: "").target = self }
        menu.addItem(withTitle: "복사", action: #selector(copy(_:)), keyEquivalent: "").target = self
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(quotePicked(_:)): selection != nil
        case #selector(selectAll(_:)): !grid.isEmpty
        default: true
        }
    }

    // MARK: 화면 낭독

    /// 보이는 칸만 알린다.
    override func accessibilityChildren() -> [Any]? {
        let others = super.accessibilityChildren() ?? []
        guard !grid.isEmpty else { return others }
        let rows = grid.visibleRows(visibleRect), columns = grid.visibleColumns(visibleRect)
        let cells = rows.flatMap { row in columns.map { spoken(ArtifactCell(row: row, column: $0)) } }
        return cells + others
    }

    private func spoken(_ cell: ArtifactCell) -> ArtifactSpokenCell {
        if let element = spokenCells[cell] { return element }
        let element = ArtifactSpokenCell()
        element.onPress = { [weak self] in self?.press(cell) }
        element.setAccessibilityRole(.button)
        element.setAccessibilityParent(self)
        element.setAccessibilityLabel(table.name(of: cell, sheet: style.sheet))
        element.setAccessibilityValue(table[cell])
        element.setAccessibilityIdentifier("artifact.table.cell.\(cell.row).\(cell.column)")
        element.setAccessibilityFrameInParentSpace(grid.rect(cell))
        spokenCells[cell] = element
        return element
    }

    /// 화면 낭독으로 칸을 눌렀다.
    func press(_ cell: ArtifactCell) {
        window?.makeFirstResponder(self)
        selection = ArtifactCellRange(cell)
    }
}

/// 표를 그리는 판. 누르기는 아래 표가 받는다.
@MainActor
private final class ArtifactGridCanvas: NSView {
    weak var owner: ArtifactGridView?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner, let context = NSGraphicsContext.current?.cgContext else { return }
        context.translateBy(x: -frame.minX, y: -frame.minY)
        owner.drawGrid(dirtyRect.offsetBy(dx: frame.minX, dy: frame.minY))
    }
}

private final class ArtifactSpokenCell: NSAccessibilityElement {
    var onPress: (@MainActor () -> Void)?

    override func accessibilityPerformPress() -> Bool {
        let onPress = onPress
        MainActor.assumeIsolated { onPress?() }
        return true
    }
}

// MARK: 스크롤과 막대

/// 표와 스크롤, 고른 칸 위의 막대. 문서 보기처럼 스스로 스크롤하므로 주어진 자리를 채운다.
@MainActor
final class ArtifactGridPane: NSView {
    let grid: ArtifactGridView
    let scroll = NSScrollView()
    /// 고치는 화면에는 막대가 없다.
    let bar: ArtifactGridBar?

    init(grid: ArtifactGridView, bar: ArtifactGridBar? = nil) {
        self.grid = grid
        self.bar = bar
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)
        guard let bar else { return }
        bar.isHidden = true
        addSubview(bar)
        bar.quoteButton.onPress = { [weak self] in
            self?.focusGrid()
            self?.grid.quotePicked(nil)
        }
        bar.copyButton.onPress = { [weak self] in
            self?.grid.copy(nil)
            self?.closeBar()
        }
        bar.onEscape = { [weak self] in self?.closeBar() }
        bar.onLeave = { [weak self] in self?.focusGrid() }
        grid.focusBar = { [weak bar] in bar?.focusFirst() ?? false }
        grid.onSelection = { [weak self] in
            self?.barClosed = false
            self?.updateBar()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 복사했거나 Esc로 닫았다. 다시 고르면 풀린다.
    private var barClosed = false

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        grid.setViewport(scroll.contentView.bounds.size)
        updateBar()
    }

    /// 확대 비율이 바뀌어도 보던 줄이 그대로 보이게 한다.
    func show(_ table: ArtifactTable, style: ArtifactGridStyle) {
        let ratio = style.scale / grid.style.scale
        let origin = scroll.contentView.bounds.origin
        grid.show(table, style: style)
        guard ratio != 1 else { return }
        scroll.contentView.scroll(to: CGPoint(x: origin.x * ratio, y: origin.y * ratio))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @objc private func scrolled() {
        grid.placeCanvas()
        updateBar()
    }

    private func focusGrid() { window?.makeFirstResponder(grid) }

    private func closeBar() {
        focusGrid()
        barClosed = true
        updateBar()
    }

    /// 막대를 고른 칸 바로 위에 둔다. 고른 칸이 화면 밖이면 숨긴다.
    func updateBar() {
        guard let bar else { return }
        let area = grid.selection.map { convert(grid.grid.rect($0), from: grid) }
        guard let area, !barClosed, !grid.isDragging, area.intersects(bounds) else {
            if bar.hasFocus { focusGrid() }
            bar.isHidden = true
            return
        }
        bar.quoteButton.isHidden = grid.onQuote == nil
        let size = bar.fittingSize
        bar.frame = CGRect(
            x: min(max(8, area.midX - size.width / 2), max(8, bounds.width - size.width - 8)).rounded(),
            y: max(8, area.minY - 8 - size.height).rounded(), width: size.width, height: size.height)
        bar.isHidden = false
    }
}

/// '이 부분 고치기'와 '복사'(시안 `.ask`).
@MainActor
final class ArtifactGridBar: NSView {
    let quoteButton = ArtifactGridBarButton("이 부분 고치기", id: "artifact.table.quote", strong: true)
    let copyButton = ArtifactGridBarButton("복사", id: "artifact.table.copy", strong: false)
    var onEscape: (() -> Void)?
    var onLeave: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(Color(hex: 0x0C1522)).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(Color(hex: 0x3A4A63)).cgColor
        let row = NSStackView(views: [quoteButton, copyButton])
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        for button in [quoteButton, copyButton] {
            button.onKey = { [weak self, unowned button] in self?.key($0, on: button) ?? false }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 단추 사이를 눌러도 아래 표의 고르기가 풀리지 않게 한다.
    override func mouseDown(with event: NSEvent) {}

    private var usable: [ArtifactGridBarButton] { [quoteButton, copyButton].filter { !$0.isHidden } }
    var hasFocus: Bool { usable.contains { $0 === window?.firstResponder } }

    func focusFirst() -> Bool {
        guard !isHidden, let first = usable.first else { return false }
        return window?.makeFirstResponder(first) ?? false
    }

    private func key(_ event: NSEvent, on button: ArtifactGridBarButton) -> Bool {
        switch event.keyCode {
        case 53: onEscape?()
        case 36, 49, 76: button.performClick(nil)
        case 48:
            let next = (usable.firstIndex { $0 === button } ?? 0) + (event.modifierFlags.contains(.shift) ? -1 : 1)
            if usable.indices.contains(next) { window?.makeFirstResponder(usable[next]) } else { onLeave?() }
        default: return false
        }
        return true
    }
}

/// 막대의 단추. 시스템의 '키보드 탐색' 설정과 상관없이 Tab으로 닿는다.
@MainActor
final class ArtifactGridBarButton: NSButton {
    var onPress: (() -> Void)?
    /// 처리했으면 `true`.
    var onKey: ((NSEvent) -> Bool)?
    private var hovered = false { didSet { needsDisplay = true } }

    init(_ title: String, id: String, strong: Bool) {
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: strong ? .semibold : .regular),
            .foregroundColor: strong ? NSColor(Color(hex: 0xFFC53D)) : NSColor.white,
        ])
        target = self
        action = #selector(press)
        setAccessibilityLabel(title)
        setAccessibilityIdentifier(id)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: attributedTitle.size().width.rounded(.up) + 22, height: 30) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func press() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted || window?.firstResponder === self {
            NSColor(Color(hex: 0x2A3A52)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        let size = attributedTitle.size()
        attributedTitle.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
}

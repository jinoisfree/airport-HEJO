import AppKit
import SwiftUI

/// 종이 위의 문서. 끌어 고르면 '이 부분 고치기'와 '복사'가 뜬다. `onQuote`가 `nil`이면 '복사'만 뜬다.
struct ArtifactDocumentView: View {
    let markdown: String
    var zoom = 100
    var onQuote: ((String) -> Void)?
    var pasteboard = NSPasteboard.general

    var body: some View {
        ArtifactPaperView(content: .markdown(markdown), zoom: zoom, onQuote: onQuote, pasteboard: pasteboard)
    }
}

/// 이미 만들어진 서식 글을 같은 종이에 보인다(비교 화면).
struct ArtifactAttributedView: View {
    let text: NSAttributedString
    var zoom = 100
    var pasteboard = NSPasteboard.general

    var body: some View {
        ArtifactPaperView(content: .attributed(text), zoom: zoom, onQuote: nil, pasteboard: pasteboard)
    }
}

private struct ArtifactPaperView: NSViewRepresentable {
    enum Content: Equatable {
        case markdown(String)
        case attributed(NSAttributedString)
    }

    let content: Content
    let zoom: Int
    let onQuote: ((String) -> Void)?
    let pasteboard: NSPasteboard
    @Environment(\.openURL) private var openURL

    final class Coordinator { var content: Content? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ArtifactPaperScrollView { ArtifactPaperScrollView(frame: .zero) }

    func updateNSView(_ view: ArtifactPaperScrollView, context: Context) {
        view.onQuote = onQuote
        view.openLink = { openURL($0) }
        view.textView.pasteboard = pasteboard
        view.zoom = zoom
        if context.coordinator.content != content {
            context.coordinator.content = content
            switch content {
            case .markdown(let markdown): view.setText(ArtifactRichText.make(markdown))
            case .attributed(let text): view.setText(text)
            }
        }
    }
}

// MARK: 종이와 스크롤

/// 종이 한 장을 가운데에 두고 스스로 스크롤한다. 확대는 스크롤 보기의 배율로 하므로 줄바꿈이 그대로이고 글자는 새 배율로 다시 그려진다.
@MainActor
final class ArtifactPaperScrollView: NSView, NSTextViewDelegate {
    private static let margin: CGFloat = 24

    let textView: ArtifactPaperTextView
    let bar = ArtifactQuoteBar(frame: .zero)
    private let scroll = NSScrollView()
    private let canvas = ArtifactPaperCanvas()
    private let paper = NSView()
    /// 마지막으로 줄을 나눈 종이 폭. 글이 바뀌면 0.
    private var laidWidth: CGFloat = 0
    private var textHeight: CGFloat = 0
    /// 보고 있는 자리가 종이 가운데에서 옆으로 떨어진 거리.
    private var centerOffset: CGFloat = 0
    private var isArranging = false
    /// Esc나 단추로 막대를 닫았다. 다시 고르면 풀린다.
    private var barDismissed = false

    var openLink: ((URL) -> Void)?
    var onQuote: ((String) -> Void)? {
        didSet { if (onQuote == nil) != (oldValue == nil) { updateBar() } }
    }
    var zoom = 100 {
        didSet { if zoom != oldValue { needsLayout = true } }
    }

    override init(frame: NSRect) {
        // 표(NSTextTable)를 그리려면 TextKit 1이어야 한다.
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: ArtifactPaper.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        textView = ArtifactPaperTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.drawsBackground = false
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        // 종이는 늘 밝으므로 고른 자리의 색도 밝은 화면의 것을 쓴다.
        textView.appearance = NSAppearance(named: .aqua)
        textView.delegate = self
        textView.setAccessibilityLabel("문서 내용")
        textView.setAccessibilityIdentifier("artifact.document.text")
        textView.onSelect = { [weak self] in
            self?.barDismissed = false
            self?.updateBar()
        }
        textView.focusBar = { [weak self] in self?.bar.focusFirst() ?? false }
        textView.closeBar = { [weak self] in self?.dismissBar() ?? false }

        paper.wantsLayer = true
        paper.layer?.backgroundColor = NSColor(paper: ArtifactPaper.background).cgColor
        paper.layer?.cornerRadius = 6
        paper.layer?.shadowOpacity = 0.28
        paper.layer?.shadowRadius = 12
        paper.layer?.shadowOffset = CGSize(width: 0, height: -6)
        canvas.addSubview(paper)
        canvas.addSubview(textView)
        canvas.onPress = { [weak self] in self?.textView.setSelectedRange(NSRange(location: 0, length: 0)) }

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.minMagnification = CGFloat(ArtifactPaper.zoomRange.lowerBound) / 100
        scroll.maxMagnification = CGFloat(ArtifactPaper.zoomRange.upperBound) / 100
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)

        bar.isHidden = true
        bar.quoteButton.onPress = { [weak self] in self?.quote() }
        bar.copyButton.onPress = { [weak self] in
            self?.textView.copy(nil)
            self?.closeBarAndFocusText()
        }
        bar.onEscape = { [weak self] in self?.closeBarAndFocusText() }
        bar.onLeave = { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(textView)
        }
        addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func setText(_ text: NSAttributedString) {
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.textStorage?.setAttributedString(text)
        laidWidth = 0
        arrange()
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func layout() {
        super.layout()
        // 크기만 바뀌는 동안의 자리 변화는 사용자가 옮긴 것이 아니다.
        isArranging = true
        scroll.frame = bounds
        isArranging = false
        arrange()
    }

    private func arrange() {
        let viewport = scroll.contentView.frame.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        let range = ArtifactPaper.zoomRange
        let scale = CGFloat(min(max(zoom, range.lowerBound), range.upperBound)) / 100
        // 종이 폭은 배율과 상관없이 정한다. 확대해도 줄이 같은 자리에서 바뀐다.
        let width = min(ArtifactPaper.width, max(240, viewport.width - Self.margin * 2)).rounded(.down)
        let inset = min(ArtifactPaper.padding, (width * 0.1).rounded())
        if width != laidWidth, let container = textView.textContainer, let manager = textView.layoutManager {
            laidWidth = width
            container.size = NSSize(width: width - inset * 2, height: .greatestFiniteMagnitude)
            textView.textContainerInset = NSSize(width: inset, height: inset)
            manager.ensureLayout(for: container)
            // 마지막 줄바꿈 뒤의 빈 줄은 높이에 넣지 않는다.
            textHeight = (manager.usedRect(for: container).height - manager.extraLineFragmentRect.height).rounded(.up) + inset * 2
        }

        // 보고 있던 자리(종이 가운데에서 떨어진 거리와 위쪽 끝)를 배율이 바뀌어도 지킨다.
        let clip = scroll.contentView
        let offset = centerOffset
        let top = clip.bounds.minY
        isArranging = true
        defer { isArranging = false }
        if abs(scroll.magnification - scale) > 0.001 { scroll.magnification = scale }
        let size = NSSize(width: max(width + Self.margin * 2, viewport.width / scale), height: max(textHeight + Self.margin * 2, viewport.height / scale))
        if canvas.frame.size != size { canvas.setFrameSize(size) }
        let frame = NSRect(x: ((size.width - width) / 2).rounded(), y: Self.margin, width: width, height: textHeight)
        paper.frame = frame
        paper.layer?.shadowPath = CGPath(roundedRect: paper.bounds, cornerWidth: 6, cornerHeight: 6, transform: nil)
        textView.frame = frame
        let target = NSRect(x: canvas.bounds.midX + offset - clip.bounds.width / 2, y: top, width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
        updateBar()
    }

    // MARK: 고른 글

    /// 고른 글(앞뒤 공백만 뗀다).
    private var selectedText: String {
        (textView.string as NSString).substring(with: textView.selectedRange()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func quote() {
        let text = selectedText
        guard !text.isEmpty, ArtifactLimits.count(text) <= ArtifactLimits.quote else { return }
        closeBarAndFocusText()
        onQuote?(text)
    }

    @objc private func scrolled() {
        guard !isArranging else { return }
        centerOffset = scroll.contentView.bounds.midX - canvas.bounds.midX
        updateBar()
    }

    /// 막대를 고른 곳 바로 위에 둔다. 고른 곳이 화면 밖으로 나가면 숨기고, 돌아오면 다시 보인다.
    private func updateBar() {
        guard !barDismissed, !textView.isSelecting, let area = selectionRect(), area.intersects(bounds) else {
            hideBar()
            return
        }
        let text = selectedText
        guard !text.isEmpty else {
            hideBar()
            return
        }
        bar.show(canQuote: onQuote != nil, tooLong: ArtifactLimits.count(text) > ArtifactLimits.quote)
        let size = bar.fittingSize
        bar.frame = NSRect(
            x: min(max(8, area.midX - size.width / 2), max(8, bounds.width - size.width - 8)).rounded(),
            y: max(8, area.minY - 8 - size.height).rounded(), width: size.width, height: size.height)
        if bar.isHidden {
            bar.isHidden = false
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
    }

    private func selectionRect() -> NSRect? {
        guard let manager = textView.layoutManager, let container = textView.textContainer, textView.selectedRange().length > 0 else { return nil }
        let glyphs = manager.glyphRange(forCharacterRange: textView.selectedRange(), actualCharacterRange: nil)
        let origin = textView.textContainerOrigin
        return convert(manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y), from: textView)
    }

    private func hideBar() {
        guard !bar.isHidden else { return }
        // 숨는 단추에 키보드 초점이 남지 않게 한다.
        if bar.hasFocus { window?.makeFirstResponder(textView) }
        bar.isHidden = true
    }

    @discardableResult
    private func dismissBar() -> Bool {
        guard !bar.isHidden else { return false }
        barDismissed = true
        hideBar()
        return true
    }

    private func closeBarAndFocusText() {
        dismissBar()
        window?.makeFirstResponder(textView)
    }

    // MARK: 링크

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let address = (link as? URL)?.absoluteString ?? link as? String ?? ""
        // http(s) 밖의 주소는 열지 않는다.
        if let url = MarkdownInlineParser.webURL(address) { openLink?(url) }
        return true
    }
}

/// 종이 둘레의 빈 곳. 누르면 고르기가 풀린다.
private final class ArtifactPaperCanvas: NSView {
    var onPress: (() -> Void)?
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
}

/// 종이의 글. 고를 수만 있다.
@MainActor
final class ArtifactPaperTextView: NSTextView {
    var pasteboard = NSPasteboard.general
    var onSelect: (() -> Void)?
    /// 막대로 초점을 옮긴다. 막대가 없으면 `false`.
    var focusBar: (() -> Bool)?
    var closeBar: (() -> Bool)?
    /// 아직 끌고 있다.
    private(set) var isSelecting = false

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        isSelecting = stillSelecting
        onSelect?()
    }

    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0, let textStorage else { return }
        pasteboard.clearContents()
        pasteboard.setString(ArtifactRichText.plainText(textStorage, in: selectedRange()), forType: .string)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) } else if focusBar?() != true { window?.selectNextKeyView(nil) }
        case 53 where closeBar?() == true: break
        default: super.keyDown(with: event)
        }
    }
}

// MARK: 고른 곳의 막대

/// '이 부분 고치기'와 '복사'(시안 `.ask`). 종이가 늘 밝아 막대는 두 테마에서 같은 어두운 색이다.
@MainActor
final class ArtifactQuoteBar: NSView {
    let quoteButton = ArtifactQuoteBarButton(id: "artifact.document.quote")
    let copyButton = ArtifactQuoteBarButton(id: "artifact.document.copy")
    var onEscape: (() -> Void)?
    /// Tab으로 막대를 벗어났다.
    var onLeave: (() -> Void)?
    private let row = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(paper: 0x0C1522).cgColor
        layer?.cornerRadius = 10
        // 어두운 화면에서 종이 밖에 걸쳐도 테두리가 보이게 한다.
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(paper: 0x3A4A63).cgColor
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        self.shadow = shadow

        copyButton.setTitle("복사", color: .white, weight: .regular)
        row.orientation = .horizontal
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(quoteButton)
        row.addArrangedSubview(copyButton)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        for button in [quoteButton, copyButton] { button.onKey = { [weak self, unowned button] in self?.key($0, on: button) ?? false } }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("고른 글")
        setAccessibilityIdentifier("artifact.document.bar")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 막대의 빈 곳을 눌러도 아래 글의 고르기가 풀리지 않게 한다.
    override func mouseDown(with event: NSEvent) {}

    func show(canQuote: Bool, tooLong: Bool) {
        quoteButton.isHidden = !canQuote
        quoteButton.isEnabled = !tooLong
        if tooLong {
            quoteButton.setTitle("고치기는 \(ArtifactLimits.quote.formatted())자까지", color: NSColor(paper: 0xAAB4C4), weight: .regular)
        } else {
            quoteButton.setTitle("이 부분 고치기", color: NSColor(paper: 0xFFC53D), weight: .semibold)
        }
    }

    private var usable: [ArtifactQuoteBarButton] { [quoteButton, copyButton].filter { !$0.isHidden && $0.isEnabled } }

    var hasFocus: Bool { usable.contains { $0 === window?.firstResponder } }

    func focusFirst() -> Bool {
        guard !isHidden, let first = usable.first else { return false }
        return window?.makeFirstResponder(first) ?? false
    }

    private func key(_ event: NSEvent, on button: ArtifactQuoteBarButton) -> Bool {
        guard let index = usable.firstIndex(where: { $0 === button }) else { return false }
        let next: Int
        switch event.keyCode {
        case 53:
            onEscape?()
            return true
        case 36, 76:
            button.performClick(nil)
            return true
        case 48: next = index + (event.modifierFlags.contains(.shift) ? -1 : 1)
        case 123: next = max(0, index - 1)
        case 124: next = min(usable.count - 1, index + 1)
        default: return false
        }
        if usable.indices.contains(next) { window?.makeFirstResponder(usable[next]) } else { onLeave?() }
        return true
    }
}

/// 막대의 단추. 시스템의 '키보드 탐색' 설정과 상관없이 Tab으로 닿는다.
@MainActor
final class ArtifactQuoteBarButton: NSButton {
    var onPress: (() -> Void)?
    /// 처리했으면 `true`.
    var onKey: ((NSEvent) -> Bool)?
    private var hovered = false { didSet { needsDisplay = true } }

    init(id: String) {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        target = self
        action = #selector(press)
        setAccessibilityIdentifier(id)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setTitle(_ title: String, color: NSColor, weight: NSFont.Weight) {
        guard self.title != title else { return }
        attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: weight), .foregroundColor: color])
        setAccessibilityLabel(title)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: attributedTitle.size().width.rounded(.up) + 22, height: 30) }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func press() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        let focused = window?.firstResponder === self
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        if isEnabled, hovered || focused || isHighlighted {
            NSColor(paper: 0x2A3A52).setFill()
            shape.fill()
        }
        if focused {
            NSColor(paper: 0xFFC53D).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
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

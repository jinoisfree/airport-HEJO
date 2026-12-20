import AppKit

/// 본문 배치와 휠 입력을 분리한다. 위치 복원이나 새 답변의 첫 배치는 읽기 신호를 내지 않는다.
final class PetReplyBody: NSScrollView {
    var onActivity: ((Bool) -> Void)?
    var onOpen: (() -> Void)?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> (() -> Void) = { delay, action in
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return { work.cancel() }
    }
    private static let quietInterval: TimeInterval = 0.2
    private var cancelRelease: (() -> Void)?
    private var generation = 0
    private var messageID: String?
    private var message: String?
    private var measured: ReplyText?
    private var startAtTop = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ text: String?, id: String?) -> Bool {
        guard messageID != id || message != text else { return false }
        let reset = messageID != id || text == nil
        messageID = id
        message = text
        measured = nil
        isHidden = text == nil
        if reset {
            startAtTop = true
            documentView = nil
            generation += 1
            endActivity()
        }
        return true
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard let message else { return 0 }
        let size = Self.contentSize(forFrameSize: CGSize(width: max(1, width), height: 1),
                                    horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
                                    borderType: .noBorder, controlSize: .regular, scrollerStyle: scrollerStyle)
        let textWidth = max(1, size.width)
        if let measured, measured.frame.width == textWidth { return measured.visibleHeight }
        if let current = documentView as? ReplyText, current.frame.width == textWidth, current.string == message {
            measured = current
        } else {
            measured = ReplyText(usingTextLayoutManager: false)
            measured?.configure(message, width: textWidth)
            measured?.onOpen = { [weak self] in self?.onOpen?() }
        }
        return measured?.visibleHeight ?? 0
    }

    func place(in rect: CGRect) {
        guard let measured, frame != rect || documentView !== measured else { return }
        let offset = startAtTop ? 0 : contentView.bounds.minY
        frame = rect
        if documentView !== measured { documentView = measured }
        startAtTop = false
        let limit = max(0, measured.frame.height - contentView.bounds.height)
        contentView.scroll(to: CGPoint(x: 0, y: min(limit, offset)))
        reflectScrolledClipView(contentView)
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isHidden, let documentView, documentView.frame.height > contentView.bounds.height else { return }
        // 일반 휠은 단계가 없고 관성 종료가 누락될 수도 있다. 실제 이동만 기한을 갱신한다.
        if event.scrollingDeltaY != 0 {
            let starting = cancelRelease == nil
            cancelRelease?()
            generation += 1
            armRelease(at: now() + Self.quietInterval, generation: generation)
            if starting { onActivity?(true) }
        }
        super.scrollWheel(with: event)
    }

    private func armRelease(at deadline: TimeInterval, generation: Int) {
        cancelRelease = schedule(max(0, deadline - now())) { [weak self] in
            guard let self, self.generation == generation else { return }
            if self.now() < deadline {
                self.armRelease(at: deadline, generation: generation)
            } else {
                self.endActivity()
            }
        }
    }

    private func endActivity() {
        guard let cancelRelease else { return }
        self.cancelRelease = nil
        cancelRelease()
        onActivity?(false)
    }
}

/// 그리는 뷰의 실제 줄 조각으로 다섯째 줄 아래 경계와 전체 문서 높이를 함께 잰다.
private final class ReplyText: NSTextView {
    var onOpen: (() -> Void)?
    private(set) var visibleHeight: CGFloat = 0

    func configure(_ text: String, width: CGFloat) {
        guard let manager = layoutManager, let container = textContainer else { return }
        drawsBackground = false
        isEditable = false
        isSelectable = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        frame.size = CGSize(width: width, height: 1)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        // 빈 줄과 한글 대체 글꼴의 행간이 달라도 같은 최소 높이를 확보한다.
        let font = NSFont.systemFont(ofSize: 13)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ceil(font.pointSize * 1.5)
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor
        ]))
        manager.ensureLayout(for: container)
        let fullHeight = ceil(max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY))
        visibleHeight = fullHeight
        var glyph = 0
        for index in 1...5 {
            guard glyph < manager.numberOfGlyphs else { break }
            var range = NSRange()
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            glyph = NSMaxRange(range)
            if index == 5 { visibleHeight = ceil(line.maxY) }
        }
        frame.size.height = fullHeight
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onOpen?() }
}

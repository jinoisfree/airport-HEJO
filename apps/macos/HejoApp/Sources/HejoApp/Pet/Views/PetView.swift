// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetView.swift).
// 변경: 대화창·웹 칸·크기 조절·너비 덮개·원본 대화 상태를 뺐다(터미널은 별도 창). 자세 결정은 `PetPoseEngine`으로 뽑았고,
// 새 답변은 PetNoticeEngine이 만료시킨다. 나머지 알림의 자동 표시와 호버는 뷰에서 처리한다.
import AppKit

final class PetPanel: NSPanel {
    var bubbleReplyPresented = false
    /// Esc: 입력줄이 열려 있으면 접는다.
    var onEscape: (() -> Bool)?
    /// 입력줄이 열려 있을 때만 키 창이 될 수 있다. 그 밖에는 포커스를 빼앗지 않는다.
    override var canBecomeKey: Bool { bubbleReplyPresented }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        (contentView as? PetView)?.updateFoldedBubble(); (contentView as? PetView)?.updateAnimationVisibility()
    }
    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        (contentView as? PetView)?.updateFoldedBubble(); (contentView as? PetView)?.updateAnimationVisibility()
    }
    override func cancelOperation(_ sender: Any?) {
        if let input = firstResponder as? NSTextInputClient, input.hasMarkedText() { return }
        _ = onEscape?()
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow, bubbleReplyPresented, let pet = contentView as? PetView,
           let hit = pet.hitTest(event.locationInWindow),
           (hit as? NSTextView)?.isEditable == true || (hit as? NSTextField)?.isEditable == true { makeKey() }
        if event.type == .keyDown, event.keyCode == 53 {
            if let input = firstResponder as? NSTextInputClient, input.hasMarkedText() { super.sendEvent(event); return }
            _ = onEscape?(); return
        }
        super.sendEvent(event)
    }
}

/// 펫과 접힌 말풍선을 한 면에 그린다.
final class PetView: NSView {
    let atlas: SpriteAtlas
    let foldedBubble = FoldedBubbleView(frame: .zero)
    let unreadBadge = PetBadgeView()
    let thoughtDots = (0..<3).map { _ in PetThoughtView() }
    private let sprite = PetSpriteView()

    // 설정·말풍선 상태
    var unreadCount = 0 { didSet { updateFoldedBubble() } }
    var bubbleNow: () -> TimeInterval = { Date().timeIntervalSince1970 }
    var bubbleAlwaysShown = false { didSet { updateFoldedBubble() } }
    var bubbleName = PetIdentity.defaultName { didSet { updateFoldedBubble() } }
    var bubbleNotice = PetNotice.idle {
        didSet {
            let bodyChanged = (bubbleNotice.replyBody != nil || oldValue.replyBody != nil)
                && (bubbleNotice.id != oldValue.id || bubbleNotice.replyBody != oldValue.replyBody)
            if bodyChanged { alertUntil = -.infinity }
            if bubbleNotice.replyBody == nil, bubbleNotice.id != oldValue.id,
               bubbleNotice.kind == .reply || bubbleNotice.workState == .waiting || bubbleNotice.workState == .failed,
               window?.isVisible == true { alertUntil = bubbleNow() + 3 }
            updateFoldedBubble()
            if bubbleNotice.actions.count != oldValue.actions.count || bodyChanged { onBubbleSize?() }
            updateReading()
        }
    }
    var bubbleReply: BubbleReplyCard?
    var bubbleReplyAllowed = true
    var bubbleReplyConnected = false
    /// 사용자가 창을 보고 있다(맨 앞이거나 열리는 중). 말풍선·졸기를 멈춘다. 가려졌거나 최소화된 창은 거짓이다.
    var terminalOpen = false { didSet { if terminalOpen != oldValue { updateFoldedBubble() } } }
    /// 매 컷 사용자가 창을 보고 있는지 묻는 곳(다른 경로로 닫히거나 가려져도 따라간다).
    var terminalOpenProvider: () -> Bool = { false }
    private var showsReplyBody: Bool { !previewing && bubbleNotice.replyBody != nil }
    private var inputHeight: CGFloat {
        guard let card = bubbleReply, card.visible else { return 0 }
        return card.height
    }
    func foldedSize(maxWidth: CGFloat) -> CGSize {
        var size = CGSize(width: PetLayout.bubbleSize.width, height: previewing || bubbleNotice.actions.isEmpty ? 56 : 90)
        if showsReplyBody {
            size = foldedBubble.preferredReplySize(forWidth: min(maxWidth, FoldedBubbleView.replyWidth))
        }
        size.height += inputHeight
        return size
    }
    private func layoutInput(_ card: BubbleReplyCard) {
        foldedBubble.replyInputHeight = inputHeight
        card.frame = CGRect(x: 0, y: max(0, foldedBubble.bounds.height - inputHeight),
                            width: foldedBubble.bounds.width, height: card.height)
    }

    var onReadingChange: (() -> Void)?
    private var scrolling = false
    private var overBubble = false
    private(set) var reading = false
    private func updateReading() {
        let active = showsReplyBody && !terminalOpen && !isPaused && window?.isVisible == true
            && (overBubble || scrolling || bubbleReply?.isInteracting == true)
        guard active != reading else { return }
        reading = active
        onReadingChange?()
    }
    func installBubbleReply(_ card: BubbleReplyCard) {
        bubbleReply = card; foldedBubble.addSubview(card)
        card.send.reduceMotion = { [weak self] in self?.reduceMotion() ?? true }
        card.onGeometry = { [weak self] in self?.onBubbleSize?(); self?.updateFoldedBubble(); self?.updateReading() }
    }
    func updateBubbleReply(pointerOver: Bool) {
        guard let card = bubbleReply else { return }
        overBubble = pointerOver
        card.update(.init(enabled: bubbleReplyAllowed, connected: bubbleReplyConnected, paused: isPaused, resting: activityPose == .doze,
                          terminalOpen: terminalOpen, bubbleShown: !foldedBubble.isHidden, hasTarget: card.target != nil),
                    pointerOver: pointerOver && (!scrolling || card.visible))
        updateReading()
        (window as? PetPanel)?.bubbleReplyPresented = card.visible
        let wasVisible = card.visible
        layoutInput(card)
        if wasVisible { card.layoutSubtreeIfNeeded() }
    }
    var onBubbleSize: (() -> Void)?
    private var bubbleHover = false
    private(set) var hoverArmed = true, bubbleShown = false
    private var alertUntil: TimeInterval = -.infinity
    func disarmBubbleHover() { hoverArmed = false; bubbleHover = false; alertUntil = -.infinity }
    private var firstHeadline = true
    var onBubbleOpen: (() -> Void)?
    var onBubbleAction: ((PetBubbleAction) -> Void)?

    // 자세
    var previewRow: Int? { didSet { engine.restartAnimation(now: activityNow()); updateFoldedBubble(); onBubbleSize?() } }
    var previewLook = false { didSet { updateFoldedBubble(); onBubbleSize?() } }
    var previewing: Bool { previewRow != nil || previewLook }
    var activityNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var engine = PetPoseEngine(now: ProcessInfo.processInfo.systemUptime)
    private var replyJump = false
    private(set) var jumpElapsed: TimeInterval?
    private var dragAnimation = PetAnimation.right, previousDragMouse: CGPoint?
    /// HejoCore 상태에서 온 신호.
    var signals = PetSignals()
    var isPaused = false
    var animationsAllowed = true { didSet { updateAnimationVisibility() } }
    private(set) var activityPose: PetActivity.Pose = .idle
    private(set) var pose = PetAnimationFrame(row: 0, column: 0)
    var displayedFrame: PetAnimationFrame { pose }
    func noteActivity() { engine.noteActivity(now: activityNow()) }
    func noteSend() { engine.noteSend(now: activityNow()) }
    func requestReplyJump() { replyJump = true; noteActivity() }

    // 배치·입력
    var placement: PetPlacement?
    var spriteRect: CGRect { placement?.spriteRect ?? .zero }
    var petScale: CGFloat = 1
    /// 바깥 펫이 숨는 중이거나 숨었다. 페이드 중에도 펫·말풍선 누름을 무시한다(불투명도 0이 되면 창 서버가 클릭을 통과시킨다).
    var concealed = false
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var onClick: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    var onDragMove: ((CGPoint) -> Void)?
    var onDragEnded: (() -> Void)?
    private var press: CGPoint?
    private var anchor = CGPoint.zero
    private(set) var didDrag = false
    private var timer: Timer?
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(atlas: SpriteAtlas) {
        self.atlas = atlas
        super.init(frame: .zero)
        wantsLayer = true
        thoughtDots.forEach { addSubview($0); $0.isHidden = true }
        addSubview(foldedBubble); addSubview(sprite); addSubview(unreadBadge)
        unreadBadge.isHidden = true; foldedBubble.isHidden = true
        foldedBubble.onHover = { [weak self] hovering in
            self?.overBubble = hovering
            self?.updateReading()
            if hovering { self?.bubbleHover = true }
            self?.updateFoldedBubble()
            if hovering { self?.noteActivity() }
        }
        foldedBubble.onScrollActivity = { [weak self] active in
            self?.scrolling = active
            self?.updateReading()
        }
        foldedBubble.reduceMotion = { [weak self] in self?.reduceMotion() ?? true }
        foldedBubble.onAction = { [weak self] in self?.onBubbleAction?($0) }
        foldedBubble.onOpen = { [weak self] in self?.noteActivity(); self?.onBubbleOpen?() }
        sprite.onDraw = { [weak self] cell in
            guard let self else { return }
            self.atlas.draw(row: self.pose.row, frame: self.pose.column, in: cell, view: self.sprite)
            if self.pose.row == PetAnimationTimeline.dozeRow { self.drawZs(PetAnimationTimeline.dozeZs(column: self.pose.column), in: cell) }
        }
        toolTip = "hejo · 클릭: 터미널 열기 · 끌기: 이동 · 오른쪽 클릭: 메뉴"
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel("hejo 펫 · 터미널 열기")
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { MainActor.assumeIsolated { timer?.invalidate() } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateAnimationVisibility() }

    func updateAnimationVisibility() {
        timer?.invalidate(); timer = nil
        guard window?.isVisible == true, animationsAllowed else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.animate() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    /// 한 컷 갱신(60Hz). 자세는 `PetPoseEngine`이 정하고 이 뷰는 입력을 모아 넘기고 그린다.
    func animate() {
        guard window?.isVisible == true, animationsAllowed, placement != nil else { updateAnimationVisibility(); return }
        let now = activityNow()
        terminalOpen = terminalOpenProvider()
        let pointer = pointerLocation(), origin = window!.convertPoint(toScreen: .zero)
        let global = PetLayout.visibleSprite(in: spriteRect).offsetBy(dx: origin.x, dy: origin.y)
        if isPaused {
            updateBubbleReply(pointerOver: false)
        } else {
            let bridge = global.union(placement!.bubbleRect.offsetBy(dx: origin.x, dy: origin.y))
            if !global.contains(pointer) { hoverArmed = true }
            bubbleHover = hoverArmed && (global.contains(pointer) || (bubbleHover && bubbleShown && bridge.contains(pointer)))
            updateFoldedBubble()
            updateBubbleReply(pointerOver: !foldedBubble.isHidden && placement!.bubbleRect.offsetBy(dx: origin.x, dy: origin.y).contains(pointer))
        }
        var input = PetPoseInput(now: now)
        input.asked = signals.asked; input.typing = signals.awaitingReply; input.failed = signals.failed
        input.paused = isPaused; input.taskState = signals.taskState
        input.pointer = pointer; input.sprite = global; input.display = window?.screen?.frame ?? global
        input.dragging = didDrag; input.dragAnimation = dragAnimation
        input.previewRow = previewRow; input.previewLook = previewLook
        input.reducedMotion = reduceMotion(); input.replyJump = replyJump; input.terminalOpen = terminalOpen
        let output = engine.update(input)
        pose = output.frame; activityPose = output.activityPose; jumpElapsed = output.jumpElapsed
        replyJump = false; firstHeadline = false
        if !isPaused { updateFoldedBubble() }
        sprite.needsDisplay = true
    }

    func updateFoldedBubble() {
        let notice = bubbleNotice
        let shown = window?.isVisible == true && !terminalOpen
            && (previewing || showsReplyBody || notice.held || bubbleNow() < alertUntil || bubbleHover || bubbleAlwaysShown || bubbleReply?.visible == true)
        if shown != bubbleShown {
            bubbleShown = shown
            if shown { foldedBubble.isHidden = false }
            let surfaces: [NSView] = [foldedBubble] + thoughtDots
            if reduceMotion() { surfaces.forEach { $0.alphaValue = shown ? 1 : 0 }; foldedBubble.isHidden = !shown }
            else {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.18; surfaces.forEach { $0.animator().alphaValue = shown ? 1 : 0 }
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated { if self?.bubbleShown == false { self?.foldedBubble.isHidden = true } }
                })
            }
        }
        if reduceMotion() { foldedBubble.alphaValue = shown ? 1 : 0; foldedBubble.isHidden = !shown }
        foldedBubble.headline = notice.headline.isEmpty
            ? (firstHeadline ? PetIdentity.greeting(bubbleName) : activityPose == .doze ? "나 자는거 아니다" : "헤헤헹")
            : isPaused ? PetIdentity.subject(bubbleName) + " 쉬고 있어요" : notice.headline
        foldedBubble.detail = notice.kind == .idle && notice.workState == nil && !isPaused ? "" : notice.detail
        if previewing {
            foldedBubble.headline = "미리보기 · " + (previewLook ? "마우스 바라보기" : PetPreview.names[previewRow!])
            foldedBubble.detail = previewLook ? "\(bubbleName) · 포인터를 움직여 보세요" : "\(bubbleName)의 동작 · 실제 작업과 별개"
        }
        foldedBubble.sender = notice.sender
        foldedBubble.kind = notice.kind; foldedBubble.unread = unreadCount; foldedBubble.actions = previewing ? [] : notice.actions
        foldedBubble.setReplyBody(showsReplyBody ? notice.replyBody : nil, id: showsReplyBody ? notice.id : nil)
        foldedBubble.actionsEnabled = notice.actionsEnabled
        foldedBubble.tick(paused: isPaused || !animationsAllowed)
        toolTip = "\(bubbleName) · 클릭: 터미널 열기 · 드래그: 이동 · 오른쪽 클릭: 메뉴"
        setAccessibilityLabel("hejo · \(bubbleName) · \(foldedBubble.headline) · 버튼: \(foldedBubble.actions.map(\.title).joined(separator: ", ")) · 내 답 필요 \(unreadCount)개")
        foldedBubble.setAccessibilityLabel(foldedBubble.headline + " · " + foldedBubble.detail + " · 터미널 열기")
        if let card = bubbleReply {
            card.isHidden = !card.visible || terminalOpen
            layoutInput(card)
            (window as? PetPanel)?.bubbleReplyPresented = card.visible && !terminalOpen
        }
        updateUnreadBadge(); layoutThoughtDots()
    }

    private func layoutThoughtDots() {
        guard let p = placement else { return }
        let head = atlas.interactionRect(in: spriteRect), bubble = p.bubbleRect
        let start = p.bubbleBelow ? head.minY : head.maxY, end = p.bubbleBelow ? bubble.maxY : bubble.minY
        let room = abs(end - start) >= 26 && !foldedBubble.isHidden
        let lean = max(-18, min(18, (bubble.midX - head.midX) * 0.25 + 12))
        for (i, dot) in thoughtDots.enumerated() {
            dot.isHidden = !room
            let along = [0.14, 0.44, 0.78][i], size: CGFloat = [7, 11, 16][i]
            dot.frame = CGRect(x: (head.midX + lean * along - size / 2).rounded(), y: (start + (end - start) * along - size / 2).rounded(), width: size, height: size)
        }
    }

    private func updateUnreadBadge() {
        let text = unreadCount > 9 ? "9+" : unreadCount > 0 ? String(unreadCount) : ""
        unreadBadge.text = text
        let head = atlas.interactionRect(in: spriteRect), size = PetBadgeView.size(text)
        unreadBadge.frame = CGRect(origin: CGPoint(x: floor(min(head.maxX - size.width / 2, spriteRect.maxX - size.width)),
                                                   y: floor(min(head.maxY - size.height / 2, spriteRect.maxY - size.height))), size: size)
        unreadBadge.isHidden = unreadCount <= 0 || !foldedBubble.isHidden || isPaused
        unreadBadge.setAccessibilityLabel("내 답 필요 \(unreadCount)개")
    }

    func arrange(_ p: PetPlacement) {
        placement = p; frame = CGRect(origin: .zero, size: p.windowFrame.size)
        sprite.frame = p.spriteRect; foldedBubble.frame = p.bubbleRect
        updateUnreadBadge(); updateFoldedBubble()
        sprite.needsDisplay = true
    }

    func spriteContains(_ point: CGPoint) -> Bool { atlas.opaque(at: point, in: spriteRect, row: pose.row, frame: pose.column) }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !concealed, let p = placement else { return nil }
        if spriteContains(point) { return self }
        if !foldedBubble.isHidden, p.bubbleRect.contains(point) { return foldedBubble.hitTest(point) }
        return nil
    }
    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard spriteContains(local), event.clickCount == 1 else { return }
        noteActivity()
        press = pointerLocation(); previousDragMouse = press; anchor = placement?.anchorOrigin ?? .zero; didDrag = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let p = pointerLocation(); let delta = CGPoint(x: p.x - press.x, y: p.y - press.y)
        guard didDrag || hypot(delta.x, delta.y) > 4 else { return }
        didDrag = true
        dragAnimation = PetAnimationTimeline.dragAnimation(horizontalDelta: p.x - (previousDragMouse?.x ?? press.x), previous: dragAnimation)
        previousDragMouse = p
        onDragMove?(CGPoint(x: anchor.x + delta.x, y: anchor.y + delta.y))
    }
    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if didDrag { onDragEnded?() } else { onClick?() }
        didDrag = false; previousDragMouse = nil
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    private func drawZs(_ squares: [CGRect], in cell: CGRect) {
        let unit = cell.width / 192
        for square in squares {
            let left = cell.minX + square.minX * unit, right = cell.minX + square.maxX * unit
            let top = cell.maxY - square.minY * unit, bottom = cell.maxY - square.maxY * unit
            let z = NSBezierPath()
            z.move(to: CGPoint(x: left, y: top)); z.line(to: CGPoint(x: right, y: top))
            z.line(to: CGPoint(x: left, y: bottom)); z.line(to: CGPoint(x: right, y: bottom))
            z.lineCapStyle = .round; z.lineJoinStyle = .round
            for (width, color) in [(4.0, NSColor(red: 16 / 255, green: 12 / 255, blue: 12 / 255, alpha: 1)), (1.9, NSColor.white)] {
                color.setStroke(); z.lineWidth = width * unit; z.stroke()
            }
        }
    }
}

// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: BubbleReveal.swift의 FoldedBubbleView·PetThoughtView·BubbleGlassSurface·BubbleActionButton,
// PetView.swift의 PetGlassView·PetVibrancyView·PetBadgeView).
// 변경: 프로필 그림·끼어들기 번쩍임(Shimmer)·원본 HejoButton 대신 알약 단추를 쓴다. 크기·글자·색·유리 처리는 원본과 같다.
// 알약 단추의 지나감 효과는 공용 버튼 반응(`HejoFeedbackButton`, `HejoButtonMetrics`)이다.
// 헤드 통화(음성대화 갈래 PET): 통화 말풍선(물결·상태·시간·자막·버튼)과, 다른 말풍선 아래에 붙는 통화 줄을 더했다. 통화가 없으면 그리지 않는다.
import AppKit

@available(macOS 26.0, *)
final class PetGlassView: NSGlassEffectView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
final class PetVibrancyView: NSVisualEffectView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }

/// 말풍선이 숨었을 때 머리 옆에 남는 숫자 배지('내 답 필요 N').
final class PetBadgeView: NSView {
    static let height: CGFloat = 13
    var text = "" { didSet { needsDisplay = true } }
    private static let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 8.5), .foregroundColor: NSColor.white]
    static func size(_ text: String) -> CGSize { CGSize(width: max(height, ceil((text as NSString).size(withAttributes: attributes).width) + 6), height: height) }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let edge = bounds.insetBy(dx: 0.5, dy: 0.5), path = NSBezierPath(roundedRect: edge, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.systemBlue.setFill(); path.fill(); NSColor.white.setStroke(); path.lineWidth = 1; path.stroke()
        let size = (text as NSString).size(withAttributes: Self.attributes)
        (text as NSString).draw(at: NSPoint(x: edge.midX - size.width / 2, y: edge.midY - size.height / 2), withAttributes: Self.attributes)
    }
}

/// 스프라이트를 그리는 뷰. 눌림은 PetView가 직접 판단한다.
final class PetSpriteView: NSView {
    var onDraw: ((CGRect) -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { onDraw?(bounds) }
}

/// 접힌 말풍선. 종류별 점 색, 제목·내용 줄, 버튼 줄.
final class FoldedBubbleView: NSView {
    var onOpen: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onAction: ((PetBubbleAction) -> Void)?
    var onScrollActivity: ((Bool) -> Void)?
    let replyBody = PetReplyBody(frame: .zero)
    var replyInputHeight: CGFloat = 0 { didSet { if oldValue != replyInputHeight { needsLayout = true } } }
    private static let bodyTop: CGFloat = 30
    private static let bodyInset: CGFloat = 16
    private static let bottomPadding: CGFloat = 10
    private static let actionRow: CGFloat = 34
    private var fixedHeight: CGFloat {
        Self.bodyTop + Self.bottomPadding + (actions.isEmpty ? 0 : Self.actionRow)
    }
    static let replyWidth: CGFloat = 400
    var replySize: CGSize { preferredReplySize(forWidth: Self.replyWidth) }
    func preferredReplySize(forWidth width: CGFloat) -> CGSize {
        let height = replyBody.preferredHeight(forWidth: width - 2 * Self.bodyInset)
        return CGSize(width: width, height: fixedHeight + height)
    }
    func setReplyBody(_ text: String?, id: String?) {
        if replyBody.update(text, id: id) {
            textSurface.needsDisplay = true
            needsLayout = true
        }
    }
    var headline = "" { didSet { needsDisplay = true; textSurface.needsDisplay = true } }
    var detail = "" { didSet { needsDisplay = true; textSurface.needsDisplay = true; needsLayout = true } }
    var sender = ""
    /// 왼쪽 파란 원에 쓰는 숫자('내 답 필요 N').
    var unread = 0 { didSet { needsDisplay = true; textSurface.needsDisplay = true } }
    var kind: PetBubbleKind = .idle { didSet { needsDisplay = true; textSurface.needsDisplay = true; if kind != oldValue { syncCall() } } }
    var actions: [PetBubbleAction] = [] { didSet { if actions != oldValue { showsCall ? syncCall() : installButtons() } } }
    /// 통화 중이면 그 표시. `kind`가 `.call`이면 말풍선 전체를, 다른 종류면 아래 통화 줄을 그린다.
    var call: PetCallLine? { didSet { if call != oldValue { needsDisplay = true; textSurface.needsDisplay = true; syncCall() } } }
    var onCallButton: ((PetCallButton) -> Void)?
    /// 통화 말풍선을 그린다. 미리보기는 버튼을 비우므로 그동안은 그리지 않는다.
    private var showsCall: Bool { kind == .call && call != nil && !actions.isEmpty }
    private static let callStrip: CGFloat = 34
    /// 통화 줄이 차지하는 높이(없으면 0). 펫 배치가 말풍선 높이에 더한다.
    var callStripHeight: CGFloat { call != nil && kind != .call ? Self.callStrip : 0 }
    /// 지금 버튼 줄에 놓인 통화 버튼(통화 말풍선이 아니면 비어 있다).
    private var callRow: [PetCallButton] = []
    private var stripRow: [PetCallButton] = []
    private(set) var stripButtons: [BubbleActionButton] = []
    private let wave = BubbleWaveView(frame: .zero)
    /// 버튼을 누를 수 있는지(인증 요청을 보내는 동안 끈다).
    var actionsEnabled = true { didSet { if actionsEnabled != oldValue { buttons.forEach { $0.isEnabled = actionsEnabled } } } }
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private let dot = CALayer()
    private let glass = BubbleGlassSurface(radius: 20)
    private let textSurface = FoldedTextSurface()
    private(set) var buttons: [BubbleActionButton] = []
    private var tracking: NSTrackingArea?
    var statusDotVisible: Bool { !dot.isHidden }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(glass)
        textSurface.wantsLayer = true
        textSurface.onDraw = { [weak self] in self?.drawText() }
        addSubview(textSurface)
        replyBody.onOpen = { [weak self] in self?.onOpen?() }
        replyBody.onActivity = { [weak self] in self?.onScrollActivity?($0) }
        addSubview(replyBody)
        dot.cornerRadius = 3
        textSurface.layer?.addSublayer(dot)
        wave.isHidden = true
        addSubview(wave)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// 통화 말풍선의 버튼과 통화 줄을 지금 상태에 맞춘다. 상태가 바뀌어도 남는 버튼은 그대로 두어 누르던 중에 끊기지 않게 한다.
    private func syncCall() {
        if showsCall, let call {
            if callRow != call.buttons {
                let kept = Dictionary(uniqueKeysWithValues: zip(callRow, buttons))
                if callRow.isEmpty { buttons.forEach { $0.removeFromSuperview() } }
                buttons = callButtons(call.buttons, reusing: kept, plain: false)
                callRow = call.buttons
            }
        } else if !callRow.isEmpty {
            callRow = []
            installButtons()
        }
        let strip = callStripHeight > 0 ? call?.stripButtons ?? [] : []
        if stripRow != strip {
            stripButtons = callButtons(strip, reusing: Dictionary(uniqueKeysWithValues: zip(stripRow, stripButtons)), plain: true)
            stripRow = strip
        }
    }
    private func callButtons(_ row: [PetCallButton], reusing kept: [PetCallButton: BubbleActionButton], plain: Bool) -> [BubbleActionButton] {
        for (kind, button) in kept where !row.contains(kind) { button.removeFromSuperview() }
        needsLayout = true
        return row.map { kind in
            if let button = kept[kind] { return button }
            let button = BubbleActionButton(title: kind.title, look: kind == .hangUp ? (plain ? .plainEnd : .end) : plain ? .plain : .pill)
            button.setAccessibilityLabel(kind.label); button.toolTip = kind.label
            button.reduceMotion = { [weak self] in self?.reduceMotion() ?? true }
            button.invoke = { [weak self] in self?.onCallButton?(kind) }
            addSubview(button)
            return button
        }
    }
    private func installButtons() {
        callRow = []
        buttons.forEach { $0.removeFromSuperview() }
        buttons = actions.map { action in
            let button = BubbleActionButton(title: action.title)
            button.reduceMotion = { [weak self] in self?.reduceMotion() ?? true }
            button.disabledAlpha = 0.45
            button.isEnabled = actionsEnabled
            button.invoke = { [weak self] in
                guard let self, self.actionsEnabled else { return }
                self.onAction?(action)
            }
            addSubview(button)
            return button
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        glass.frame = bounds; textSurface.frame = bounds; glass.updateTint()
        let width = (bounds.width - 24 - CGFloat(max(0, buttons.count - 1)) * 6) / CGFloat(max(1, buttons.count))
        var buttonTop: CGFloat = 57
        if !replyBody.isHidden {
            let available = max(0, bounds.height - replyInputHeight - fixedHeight - callStripHeight)
            let bodyWidth = max(0, bounds.width - 2 * Self.bodyInset)
            let height = min(available, replyBody.preferredHeight(forWidth: bodyWidth))
            replyBody.place(in: CGRect(x: Self.bodyInset, y: Self.bodyTop, width: bodyWidth, height: height))
            buttonTop = replyBody.frame.maxY + Self.bottomPadding
        }
        if callRow.isEmpty {
            for (i, button) in buttons.enumerated() { button.frame = CGRect(x: 12 + CGFloat(i) * (width + 6), y: buttonTop, width: width, height: 24) }
        } else {
            // 통화 버튼은 최대 넷이라 글자 폭만큼 나누고 남는 폭을 고르게 더한다('음소거 해제'가 잘리지 않게).
            let natural = buttons.map(\.naturalWidth)
            let spare = (bounds.width - 24 - CGFloat(buttons.count - 1) * 6 - natural.reduce(0, +)) / CGFloat(buttons.count)
            var x: CGFloat = 12
            for (button, own) in zip(buttons, natural) {
                button.frame = CGRect(x: x, y: buttonTop, width: max(0, own + spare), height: 24)
                x += own + spare + 6
            }
        }
        // 통화 줄: 오른쪽에서부터 끊기·음소거.
        var right = bounds.width - 8
        for button in stripButtons.reversed() {
            let own = button.naturalWidth
            button.frame = CGRect(x: right - own, y: stripTop + 5, width: own, height: 24)
            right -= own + 2
        }
        dot.frame = CGRect(x: 16, y: 16, width: 6, height: 6)
        wave.frame = CGRect(x: 16, y: 9, width: BubbleWaveView.size.width, height: BubbleWaveView.size.height)
    }
    private var stripTop: CGFloat { bounds.height - replyInputHeight - callStripHeight }
    /// 점 색과 '작성 중' 깜빡임을 갱신한다.
    func tick(paused: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.backgroundColor = (kind == .approval ? NSColor.systemOrange : kind == .failure ? .systemRed : kind == .writing ? .systemGreen : .systemTeal).cgColor
        dot.isHidden = unread > 0 || showsCall; dot.opacity = 1
        CATransaction.commit()
        wave.isHidden = unread > 0 || !showsCall
        if showsCall, let call { wave.show(call, moving: !reduceMotion() && !paused && !wave.isHidden) } else { wave.stop() }
        if kind == .writing && !reduceMotion() && !paused && !dot.isHidden {
            if dot.animation(forKey: "workingStatusPulse") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1; pulse.toValue = 0.35; pulse.duration = 0.8; pulse.autoreverses = true; pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                dot.add(pulse, forKey: "workingStatusPulse")
            }
        } else { dot.removeAnimation(forKey: "workingStatusPulse") }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func mouseDown(with event: NSEvent) { onOpen?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func drawText() {
        var x: CGFloat = 30
        if unread > 0 {
            let rect = CGRect(x: 16, y: 8, width: 22, height: 22)
            NSColor.systemBlue.setFill(); NSBezierPath(ovalIn: rect).fill()
            let text = (unread > 9 ? "9+" : String(unread)) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            x = 46
        }
        if callStripHeight > 0, let call { drawCallStrip(call) }
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        if showsCall, let call { return drawCall(call, x: unread > 0 ? x : 42) }
        (headline as NSString).draw(in: CGRect(x: x, y: 9, width: max(0, bounds.width - x - 16), height: 19),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        guard replyBody.isHidden else { return }
        (detail as NSString).draw(in: CGRect(x: 16, y: 30, width: max(0, bounds.width - 32), height: 16),
                                  withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph])
    }

    private static let clockAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]

    /// 통화 말풍선의 상태·시간 줄과 자막 줄.
    private func drawCall(_ call: PetCallLine, x: CGFloat) {
        var right = bounds.width - 16
        if let clock = call.clock as NSString? {
            let size = clock.size(withAttributes: Self.clockAttributes)
            clock.draw(at: CGPoint(x: right - size.width, y: 12), withAttributes: Self.clockAttributes)
            right -= size.width + 6
        }
        let room = max(0, right - x)
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        func attributes(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
            [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        }
        // 가장 긴 상태('고급 모델로 생각하는 중')와 한 시간 넘은 시간이 함께 와도 잘리지 않게 글자를 한 단계 줄인다.
        let fits = (headline as NSString).size(withAttributes: attributes(14)).width <= room
        (headline as NSString).draw(in: CGRect(x: x, y: fits ? 9 : 10, width: room, height: 19), withAttributes: attributes(fits ? 14 : 13))
        let line = NSMutableParagraphStyle(); line.lineBreakMode = call.live ? .byTruncatingHead : .byTruncatingTail
        (detail as NSString).draw(in: CGRect(x: 16, y: 30, width: max(0, bounds.width - 32), height: 16),
                                  withAttributes: [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: line,
                                                   .foregroundColor: call.live ? NSColor.labelColor : NSColor.secondaryLabelColor])
    }

    /// 다른 말풍선 아래의 통화 줄(가름선과 통화 시간). 버튼은 `stripButtons`다.
    private func drawCallStrip(_ call: PetCallLine) {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        CGRect(x: 12, y: stripTop, width: max(0, bounds.width - 24), height: 1).fill()
        let text = (["통화 중", call.clock].compactMap { $0 }.joined(separator: " ")) as NSString
        text.draw(at: CGPoint(x: 16, y: stripTop + 10), withAttributes: Self.clockAttributes)
    }
}

/// 통화 말풍선 왼쪽의 물결 다섯 줄. 듣거나 말하는 중에는 출렁이고, 기다리는 중에는 깜빡이며, '동작 줄이기'에서는 멈춰 있다.
final class BubbleWaveView: NSView {
    static let size = CGSize(width: 22, height: 20)
    private let bars = (0..<5).map { _ in CALayer() }
    private var shown: (tone: PetCallLine.Tone, motion: PetCallLine.Motion)?
    var moving: Bool { bars[0].animation(forKey: Self.key) != nil }
    private static let key = "callWave"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bars.forEach { $0.cornerRadius = 1.5; layer?.addSublayer($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); shown = nil }

    /// 매 컷 불려도 달라진 것이 없으면 아무 일도 하지 않는다.
    func show(_ call: PetCallLine, moving: Bool) {
        let motion = moving ? call.motion : .still
        if let shown, shown.tone == call.tone, shown.motion == motion, motion == .still || self.moving { return }
        shown = (call.tone, motion)
        var color = NSColor.systemGreen.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = Self.color(call.tone).cgColor }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let height: CGFloat = motion == .wave ? 5 : call.tone == .resting ? 5 : 11
            bar.backgroundColor = color
            bar.frame = CGRect(x: CGFloat(i) * 4.5, y: (Self.size.height - height) / 2, width: 3, height: height)
            bar.removeAnimation(forKey: Self.key)
            guard motion != .still else { continue }
            let animation = CABasicAnimation(keyPath: motion == .wave ? "transform.scale.y" : "opacity")
            animation.fromValue = 1; animation.toValue = motion == .wave ? 3.2 : 0.35
            animation.duration = motion == .wave ? 0.45 : 0.6
            animation.autoreverses = true; animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.timeOffset = motion == .wave ? [0, 0.5, 0.25, 0.7, 0.1][i] : 0
            bar.add(animation, forKey: Self.key)
        }
        CATransaction.commit()
    }

    func stop() {
        guard shown != nil else { return }
        shown = nil
        bars.forEach { $0.removeAnimation(forKey: Self.key) }
    }

    static func color(_ tone: PetCallLine.Tone) -> NSColor {
        switch tone {
        case .listening: return .systemGreen
        case .resting: return .secondaryLabelColor
        case .deep, .asking: return .systemOrange
        case .speaking: return .systemBlue
        }
    }
}

/// 말풍선이 보일 때 머리에서 말풍선으로 이어지는 생각 방울(누를 수 없다).
final class PetThoughtView: NSView {
    private let glass = BubbleGlassSurface(radius: 8, tint: 0.5)
    override init(frame: NSRect) { super.init(frame: frame); addSubview(glass) }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); glass.frame = bounds; glass.radius = bounds.width / 2; glass.updateTint() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 말풍선 바탕 유리. 접힌 말풍선은 원본의 0.35 스크림을 그대로 쓴다.
final class BubbleGlassSurface: NSView {
    private let surface: NSView
    private let scrim = NSView()
    var radius: CGFloat
    let tint: CGFloat
    init(radius: CGFloat, tint: CGFloat = 0.35) {
        self.radius = radius; self.tint = tint
        if #available(macOS 26.0, *) {
            let glass = PetGlassView(); glass.style = .clear; glass.cornerRadius = radius; glass.contentView = scrim; surface = glass
        } else {
            let glass = PetVibrancyView(); glass.material = .popover; glass.blendingMode = .behindWindow; glass.state = .active
            glass.wantsLayer = true; glass.layer?.masksToBounds = true; glass.addSubview(scrim); surface = glass
        }
        super.init(frame: .zero)
        scrim.wantsLayer = true
        addSubview(surface)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); surface.frame = bounds; scrim.frame = bounds; updateTint() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateTint() }
    func updateTint() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        scrim.layer?.backgroundColor = (dark ? NSColor.black : .white).withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : tint).cgColor
        scrim.layer?.cornerRadius = radius; scrim.layer?.masksToBounds = true
        scrim.layer?.borderWidth = tint > 0.35 ? 0.5 : 0
        scrim.layer?.borderColor = (dark ? NSColor.white : .black).withAlphaComponent(0.18).cgColor
        if #available(macOS 26.0, *), let glass = surface as? PetGlassView { glass.cornerRadius = radius }
        else { surface.layer?.cornerRadius = radius }
    }
}

private final class FoldedTextSurface: NSView {
    var onDraw: (() -> Void)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ rect: NSRect) { onDraw?() }
}

/// 말풍선 버튼(알약 모양). 말줄임·접근성 이름을 갖고, 공용 버튼 반응(올림·누름, `HejoFeedbackButton`)을 낸다.
final class BubbleActionButton: HejoFeedbackButton {
    /// 모양. 빨간 `end`·`plainEnd`는 통화 끊기, 바탕 없는 `plain`·`plainEnd`는 통화 줄에 쓴다.
    enum Look { case pill, end, plain, plainEnd }
    let look: Look
    var invoke: (() -> Void)?
    /// 글자가 잘리지 않는 폭.
    var naturalWidth: CGFloat { ceil((title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).width) + 16 }
    init(title: String, look: Look = .pill) {
        self.look = look
        super.init(frame: .zero)
        self.title = title
        isBordered = false; focusRingType = .exterior
        font = .systemFont(ofSize: 11, weight: look == .plainEnd ? .bold : .medium)
        setAccessibilityLabel(title); toolTip = title
        target = self; action = #selector(activate)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func activate() { invoke?() }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        var ink = NSColor.labelColor
        switch look {
        case .pill:
            NSColor.labelColor.withAlphaComponent(0.08).setFill(); path.fill()
            NSColor.labelColor.withAlphaComponent(0.18).setStroke(); path.lineWidth = 1; path.stroke()
        case .end: NSColor.systemRed.setFill(); path.fill(); ink = .white
        case .plain: ink = .secondaryLabelColor
        case .plainEnd: ink = .systemRed
        }
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 11), .foregroundColor: ink, .paragraphStyle: paragraph]
        let height = (title as NSString).size(withAttributes: attrs).height
        (title as NSString).draw(in: CGRect(x: 8, y: (bounds.height - height) / 2, width: max(0, bounds.width - 16), height: height), withAttributes: attrs)
    }
}

// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: BubbleReveal.swift의 FoldedBubbleView·PetThoughtView·BubbleGlassSurface·BubbleActionButton,
// PetView.swift의 PetGlassView·PetVibrancyView·PetBadgeView).
// 변경: 프로필 그림·끼어들기 번쩍임(Shimmer)·원본 HejoButton 대신 알약 단추를 쓴다. 크기·글자·색·유리 처리는 원본과 같다.
// 알약 단추의 지나감 효과는 공용 버튼 반응(`HejoFeedbackButton`, `HejoButtonMetrics`)이다.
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
    var kind: PetBubbleKind = .idle { didSet { needsDisplay = true; textSurface.needsDisplay = true } }
    var actions: [PetBubbleAction] = [] { didSet { if actions != oldValue { installButtons() } } }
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
    }
    required init?(coder: NSCoder) { fatalError() }
    private func installButtons() {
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
            let available = max(0, bounds.height - replyInputHeight - fixedHeight)
            let bodyWidth = max(0, bounds.width - 2 * Self.bodyInset)
            let height = min(available, replyBody.preferredHeight(forWidth: bodyWidth))
            replyBody.place(in: CGRect(x: Self.bodyInset, y: Self.bodyTop, width: bodyWidth, height: height))
            buttonTop = replyBody.frame.maxY + Self.bottomPadding
        }
        for (i, button) in buttons.enumerated() { button.frame = CGRect(x: 12 + CGFloat(i) * (width + 6), y: buttonTop, width: width, height: 24) }
        dot.frame = CGRect(x: 16, y: 16, width: 6, height: 6)
    }
    /// 점 색과 '작성 중' 깜빡임을 갱신한다.
    func tick(paused: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.backgroundColor = (kind == .approval ? NSColor.systemOrange : kind == .failure ? .systemRed : kind == .writing ? .systemGreen : .systemTeal).cgColor
        dot.isHidden = unread > 0; dot.opacity = 1
        CATransaction.commit()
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
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        (headline as NSString).draw(in: CGRect(x: x, y: 9, width: max(0, bounds.width - x - 16), height: 19),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        guard replyBody.isHidden else { return }
        (detail as NSString).draw(in: CGRect(x: 16, y: 30, width: max(0, bounds.width - 32), height: 16),
                                  withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph])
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
    var invoke: (() -> Void)?
    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false; focusRingType = .exterior
        font = .systemFont(ofSize: 11, weight: .medium)
        setAccessibilityLabel(title); toolTip = title
        target = self; action = #selector(activate)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func activate() { invoke?() }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.labelColor.withAlphaComponent(0.08).setFill(); path.fill()
        NSColor.labelColor.withAlphaComponent(0.18).setStroke(); path.lineWidth = 1; path.stroke()
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        let height = (title as NSString).size(withAttributes: attrs).height
        (title as NSString).draw(in: CGRect(x: 8, y: (bounds.height - height) / 2, width: max(0, bounds.width - 16), height: height), withAttributes: attrs)
    }
}

// hejo-v1-1 REQ-HV11-08 AC-02(갈래 PET): 펫 말풍선의 AppKit 버튼에 공용 버튼 반응(올림·누름)을 입힌다.
// 수치는 SwiftUI 스타일(`HejoButtonStyle`)과 같은 `HejoButtonMetrics`(기본 모양 `.standard`)만 쓴다:
// 올림 0.12초 밝아짐(불투명도 쉬는 값 → 1, 밝기 +), 누름 0.10초 0.97배로 줄며 어두워짐, 비활성은 반응 없음, '동작 줄이기'에서는 크기 변화 없이 밝기만.
// 밝기는 버튼 위에 얹은 흰색·검은색 덮개 층의 불투명도로 낸다(SwiftUI `.brightness`와 같은 방향·크기).
import AppKit
import QuartzCore

/// 올림·누름 반응을 갖는 AppKit 버튼. 말풍선 버튼(`BubbleActionButton`)과 답장 보내기 단추가 쓴다.
@MainActor
class HejoFeedbackButton: NSButton {
    /// '동작 줄이기'(켜져 있으면 크기를 바꾸지 않는다). 펫 뷰가 자기 설정 읽기로 바꿔 끼운다.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// 비활성일 때의 불투명도(반응은 없다).
    var disabledAlpha: CGFloat = 1 { didSet { applyFeedback(animated: false) } }
    /// 밝기 덮개의 모서리(없으면 높이의 절반, 알약 모양).
    var feedbackCornerRadius: CGFloat?
    private(set) var hovered = false
    private(set) var pressed = false
    private let shade = CALayer()
    private var area: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        shade.backgroundColor = NSColor.white.cgColor
        shade.opacity = 0
        layer?.addSublayer(shade)
        applyFeedback(animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovered = false; pressed = false }
            applyFeedback(animated: false)
        }
    }

    // MARK: 지금 입힌 값(시험용 읽기)

    /// 지금 상태의 크기 배율·밝기 변화·불투명도(`HejoButtonMetrics` 기본 모양).
    var feedbackScale: CGFloat {
        HejoButtonMetrics.scale(kind: .standard, pressed: pressed, enabled: isEnabled, reduceMotion: reduceMotion())
    }
    var feedbackBrightness: Double {
        HejoButtonMetrics.brightness(kind: .standard, hovered: hovered, pressed: pressed, enabled: isEnabled)
    }
    var feedbackOpacity: CGFloat {
        isEnabled ? CGFloat(HejoButtonMetrics.opacity(kind: .standard, hovered: hovered, pressed: pressed, enabled: true)) : disabledAlpha
    }
    /// 밝기 덮개 층(시험용 읽기).
    var shadeLayer: CALayer { shade }

    // MARK: 입력

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { super.mouseDown(with: event); return }
        setPressed(true)
        CATransaction.flush()               // 누르고 있는 동안(버튼 추적 고리) 눌린 모양이 보이게
        super.mouseDown(with: event)        // 손을 뗄 때까지 돌아오지 않는다
        setPressed(false)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setHovered(_ value: Bool) {
        let next = value && isEnabled
        guard next != hovered else { return }
        hovered = next
        applyFeedback(animated: true, duration: HejoButtonMetrics.hoverDuration)
    }

    func setPressed(_ value: Bool) {
        let next = value && isEnabled
        guard next != pressed else { return }
        pressed = next
        applyFeedback(animated: true, duration: HejoButtonMetrics.pressDuration)
    }

    override func layout() {
        super.layout()
        applyFeedback(animated: false)
    }

    // MARK: 그리기

    private func applyFeedback(animated: Bool, duration: Double = 0) {
        guard let layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shade.frame = bounds
        shade.cornerRadius = feedbackCornerRadius ?? bounds.height / 2
        let brightness = feedbackBrightness
        let shadeColor = (brightness < 0 ? NSColor.black : NSColor.white).cgColor
        let shadeOpacity = Float(abs(brightness))
        let scale = feedbackScale
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -center.x, -center.y, 0)
        let opacity = Float(feedbackOpacity)
        if animated, duration > 0 {
            animate(shade, "opacity", from: shade.presentation()?.opacity ?? shade.opacity, to: shadeOpacity, duration: duration)
            animate(shade, "backgroundColor", from: shade.presentation()?.backgroundColor ?? shade.backgroundColor, to: shadeColor, duration: duration)
            animate(layer, "transform", from: NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform),
                    to: NSValue(caTransform3D: transform), duration: duration)
            animate(layer, "opacity", from: layer.presentation()?.opacity ?? layer.opacity, to: opacity, duration: duration)
        }
        shade.opacity = shadeOpacity
        shade.backgroundColor = shadeColor
        layer.transform = transform
        alphaValue = feedbackOpacity
        CATransaction.commit()
    }

    private func animate(_ target: CALayer, _ key: String, from: Any?, to: Any?, duration: Double) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        target.add(animation, forKey: "hejo.feedback." + key)
    }
}

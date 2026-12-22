import AppKit
import QuartzCore
import SwiftUI

/// 원격 화면 그림을 SwiftUI 관측 밖의 레이어로 그린다(계획 5.6).
/// 프레임마다 SwiftUI body를 다시 평가하지 않고 레이어 내용만 바꾼다. 입력은 받지 않는다(위에 겹친 입력 뷰가 받는다).
/// 접근성 식별자는 호출자가 붙인다.
struct BrowserFrameLayerView: NSViewRepresentable {
    let pipeline: BrowserFramePipeline

    func makeNSView(context: Context) -> BrowserFrameNSView {
        let view = BrowserFrameNSView()
        view.attach(pipeline)
        return view
    }

    func updateNSView(_ view: BrowserFrameNSView, context: Context) {
        view.attach(pipeline)
    }

    static func dismantleNSView(_ view: BrowserFrameNSView, coordinator: ()) {
        view.attach(nil)
    }
}

/// 그림 레이어와 AI 포인터 오버레이를 가진 레이어 뷰. 좌상단 원점(isFlipped).
final class BrowserFrameNSView: NSView, BrowserFrameSink {
    /// 클릭 원이 커지며 사라지는 시간(초).
    static let clickDuration: CFTimeInterval = 0.3
    /// 시안 v23 호박색(강조)과 그 위 글자색.
    private static let cursorFill = CGColor(srgbRed: 0xF2 / 255, green: 0xA9 / 255, blue: 0x00 / 255, alpha: 1)
    private static let cursorStroke = CGColor(srgbRed: 0x1A / 255, green: 0x14 / 255, blue: 0x00 / 255, alpha: 0.85)

    private(set) weak var pipeline: BrowserFramePipeline?
    let imageLayer = CALayer()
    let overlayLayer = CALayer()
    private(set) var cursorLayer: CAShapeLayer?
    private(set) var clickLayers: [CAShapeLayer] = []
    private var imageSize: CGSize?
    private var mark: BrowserPointerMark?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = Self.noActions
        overlayLayer.actions = Self.noActions
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(overlayLayer)
        relayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    /// 이 뷰는 입력을 받지 않는다.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 같은 파이프라인이면 아무것도 하지 않는다. 다르면 이전 것에서 빠지고 새 것에 등록한다.
    func attach(_ next: BrowserFramePipeline?) {
        guard next !== pipeline else { return }
        pipeline?.removeSink(self)
        pipeline = next
        // 이전 파이프라인의 그림을 지우고 새 파이프라인의 현재 그림을 같은 갱신 안에서 바로 받는다.
        clear()
        next?.addSink(self)
    }

    override func layout() {
        super.layout()
        relayout()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    // MARK: BrowserFrameSink

    func present(_ image: CGImage) {
        let size = CGSize(width: image.width, height: image.height)
        withoutAnimation { imageLayer.contents = image }
        if size != imageSize {
            imageSize = size
            placePointer()
        }
    }

    func clear() {
        withoutAnimation { imageLayer.contents = nil }
        imageSize = nil
        setPointer(nil)
    }

    func setPointer(_ next: BrowserPointerMark?) {
        mark = next
        guard let next else {
            withoutAnimation {
                cursorLayer?.removeFromSuperlayer()
                clickLayers.forEach { $0.removeAllAnimations(); $0.removeFromSuperlayer() }
            }
            cursorLayer = nil
            clickLayers = []
            return
        }
        placePointer()
        if next.kind == .click, let point = pointPosition() { addClickRing(at: point) }
    }

    // MARK: 좌표

    /// 비율 좌표를 보이는 그림 사각형(`SecureScreenLayout.fitted`) 기준의 뷰 좌표(좌상단 원점)로 바꾼다.
    /// 그림 크기를 모르거나 영역이 비었거나 비율이 0 이상 1 미만이 아니면 nil.
    static func point(for mark: BrowserPointerMark, imageSize: CGSize?, in bounds: CGRect) -> CGPoint? {
        guard let imageSize, imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0,
              mark.x.isFinite, mark.y.isFinite,
              mark.x >= 0, mark.x < 1, mark.y >= 0, mark.y < 1 else { return nil }
        let rect = SecureScreenLayout.fitted(imageSize, in: bounds.size)
        return CGPoint(x: bounds.minX + rect.minX + rect.width * mark.x,
                       y: bounds.minY + rect.minY + rect.height * mark.y)
    }

    private func pointPosition() -> CGPoint? {
        mark.flatMap { Self.point(for: $0, imageSize: imageSize, in: bounds) }
    }

    private func relayout() {
        withoutAnimation {
            imageLayer.frame = bounds
            overlayLayer.frame = bounds
            // 오버레이 하위 레이어는 좌상단 원점으로 놓는다. AppKit이 뷰 레이어를 뒤집지 않았을 때만 직접 뒤집는다.
            overlayLayer.isGeometryFlipped = !(layer?.isGeometryFlipped ?? false)
        }
        placePointer()
    }

    /// 마지막 비율 좌표로 커서를 다시 놓는다. 경로 보간 없이 실제 좌표만 보인다.
    private func placePointer() {
        guard let point = pointPosition() else {
            withoutAnimation { cursorLayer?.isHidden = true }
            return
        }
        let cursor = cursorLayer ?? makeCursor()
        withoutAnimation {
            cursor.isHidden = false
            cursor.position = point
        }
    }

    private func makeCursor() -> CAShapeLayer {
        // 끝점이 (0,0)인 약 14pt 화살표. 좌상단 원점 기준으로 아래·오른쪽으로 뻗는다.
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: 13))
        path.addLine(to: CGPoint(x: 3.4, y: 10))
        path.addLine(to: CGPoint(x: 5.8, y: 14.6))
        path.addLine(to: CGPoint(x: 7.8, y: 13.6))
        path.addLine(to: CGPoint(x: 5.5, y: 9.1))
        path.addLine(to: CGPoint(x: 9.8, y: 9.1))
        path.closeSubpath()
        let cursor = CAShapeLayer()
        cursor.actions = Self.noActions
        cursor.path = path
        cursor.fillColor = Self.cursorFill
        cursor.strokeColor = Self.cursorStroke
        cursor.lineWidth = 1
        cursor.lineJoin = .round
        cursor.bounds = CGRect(x: 0, y: 0, width: 10, height: 15)
        cursor.anchorPoint = .zero
        withoutAnimation { overlayLayer.addSublayer(cursor) }
        cursorLayer = cursor
        return cursor
    }

    private func addClickRing(at point: CGPoint) {
        let radius: CGFloat = 11
        let ring = CAShapeLayer()
        ring.actions = Self.noActions
        ring.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        ring.position = point
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = Self.cursorFill
        ring.lineWidth = 2
        ring.opacity = 0
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.4
        scale.toValue = 1.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = Self.clickDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        withoutAnimation {
            overlayLayer.insertSublayer(ring, below: cursorLayer)
            ring.add(group, forKey: "click")
        }
        clickLayers.append(ring)
        Task { @MainActor [weak self, weak ring] in
            try? await Task.sleep(for: .milliseconds(Int(Self.clickDuration * 1000) + 20))
            guard let self, let ring else { return }
            ring.removeFromSuperlayer()
            self.clickLayers.removeAll { $0 === ring }
        }
    }

    private static let noActions: [String: any CAAction] = [
        "contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "frame": NSNull(),
        "hidden": NSNull(), "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()
    ]

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

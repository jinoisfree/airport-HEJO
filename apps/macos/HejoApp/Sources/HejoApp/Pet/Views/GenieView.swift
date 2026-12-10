// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: GenieView.swift, PetView.swift의 captureGenie 뒤 흐림 처리).
// 변경: ChatMorph를 GenieMotion으로 바꿨고, 대화창 대신 터미널 창 그림(`captureImage()`)을 받는다. 변형 계산은 그대로다.
import AppKit
import CoreImage

/// 줄무늬 조각으로 그려 AppKit 캡처에서도 같은 변형을 얻는다.
final class GenieView: NSView {
    var image: NSImage?
    var blurredImage: CGImage? { didSet {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let bitmap = blurredImage
        softStrips.forEach { $0.contents = bitmap }
        CATransaction.commit()
    } }
    var blurAmount: CGFloat { GenieMotion.genieBlur(progress) }
    var rect = CGRect.zero
    var target = CGPoint.zero
    var progress: CGFloat = 1
    var below = true
    private var strips: [CALayer] = []
    private var softStrips: [CALayer] = []

    func clearStrips() { strips.forEach { $0.removeFromSuperlayer() }; strips = []; softStrips = [] }

    func updateStrips() {
        guard let image else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if strips.count != stripCount {
            clearStrips()
            let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let softBitmap = blurredImage
            for index in 0..<stripCount {
                let strip = CALayer(); strip.contents = bitmap
                strip.contentsRect = CGRect(x: 0, y: CGFloat(index) / CGFloat(stripCount), width: 1, height: 1 / CGFloat(stripCount))
                strip.contentsGravity = .resize
                let soft = CALayer(); soft.contents = softBitmap
                soft.contentsRect = strip.contentsRect; soft.contentsGravity = .resize
                strip.addSublayer(soft); softStrips.append(soft)
                layer?.addSublayer(strip); strips.append(strip)
            }
        }
        for (index, strip) in strips.enumerated() {
            var frame = GenieMotion.genieStrip(rect, target: target, lower: CGFloat(index) / CGFloat(stripCount),
                                               upper: CGFloat(index + 1) / CGFloat(stripCount), progress: progress, below: below)
            // 조각 사이 소수 픽셀 틈을 덮되, 원래 프레임 안에 머문다.
            if frame.height > 0 { frame.size.height = min(rect.maxY - frame.minY, frame.height + 0.5) }
            strip.frame = frame
            softStrips[index].frame = strip.bounds; softStrips[index].opacity = Float(blurAmount)
        }
        CATransaction.commit()
    }
    var stripCount: Int { max(1, Int(ceil(rect.height / GenieMotion.genieStripHeight))) }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 닫는 쪽 그림을 부드럽게 흐린 사본(여닫는 동안 흐림 → 선명 또는 그 반대로 섞는다).
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])
    static func blurred(_ image: CGImage, width: CGFloat) -> CGImage? {
        let scale = min(1, max(1, width) * 0.5 / CGFloat(image.width))
        let input = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let radius = 12 * CGFloat(image.width) / max(1, width) * scale
        let soft = input.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: input.extent)
        return imageContext.createCGImage(soft, from: input.extent)
    }

    /// 그림을 받아 흐린 사본을 만든다. 그림이 없으면 아무것도 하지 않는다.
    func load(_ picture: NSImage) {
        image = picture
        var proposed = CGRect(origin: .zero, size: picture.size)
        if let cg = picture.cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
            blurredImage = Self.blurred(cg, width: picture.size.width)
        }
    }
    func unload() { clearStrips(); image = nil; blurredImage = nil }
}

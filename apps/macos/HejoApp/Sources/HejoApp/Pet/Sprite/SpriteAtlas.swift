// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: SpriteAtlas.swift).
// 변경: 그림을 앱 번들 대신 SwiftPM 리소스(`Bundle.module`의 Pet 폴더)에서 읽고, 시트는 변환 없이 webp 그대로 읽는다(ImageIO).
// 시험용 그림 폴더(`resourceDirectory`)를 줄 수 있다. 그림 칸 크기·자세별 보정은 원본과 같다.
import AppKit
import ImageIO

@MainActor
final class SpriteAtlas {
    /// 시트의 열한 행, 그다음 졸기 단계.
    let counts = [7, 8, 8, 4, 5, 8, 8, 6, 6, 8, 8, PetAnimationTimeline.dozeSteps.count]
    private let rasterizer = PetSpriteRasterizer()
    private var frames: [[NSImage]] = []
    private var presentations: [[PetSpritePresentation]] = []
    private var interactionBounds = CGRect.zero

    enum LoadError: Error, Equatable { case missingSheet(String), unreadableCell }

    /// 번들(또는 시험용 폴더)에서 그림 한 장을 읽고 크기를 확인한다.
    private static func sheet(_ name: String, ext: String, width: Int, height: Int, directory: URL?) -> CGImage? {
        let url = directory?.appendingPathComponent(name + "." + ext)
            ?? Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Pet")
        guard let url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == width, image.height == height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // 칸마다 잘라 쓰면 ImageIO가 칸마다 시트 전체를 다시 푼다(펫 생성 때 메인 스레드 약 2초). 한 번만 풀어 둔다.
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    init(resourceDirectory: URL? = nil) throws {
        guard let atlas = Self.sheet("spritesheet", ext: "webp", width: 1536, height: 2288, directory: resourceDirectory) else { throw LoadError.missingSheet("spritesheet") }
        guard let wave = Self.sheet("wave", ext: "png", width: 768, height: 208, directory: resourceDirectory) else { throw LoadError.missingSheet("wave") }
        guard let asleep = Self.sheet("doze", ext: "png", width: 768, height: 208, directory: resourceDirectory) else { throw LoadError.missingSheet("doze") }
        guard let approval = Self.sheet("approval-phone", ext: "png", width: 1536, height: 208, directory: resourceDirectory) else { throw LoadError.missingSheet("approval-phone") }
        var metrics: [[SpriteContentMetrics]] = []
        for (row, count) in counts.enumerated() where row < PetAnimationTimeline.dozeRow {
            var images: [NSImage] = [], content: [SpriteContentMetrics] = []
            for column in 0..<count {
                let separate = [PetAnimation.waving.rawValue: wave, PetAnimation.waiting.rawValue: approval][row]
                guard let cell = (separate ?? atlas).cropping(to: CGRect(x: column * 192, y: separate == nil ? row * 208 : 0, width: 192, height: 208)),
                      let measured = SpriteContentMetrics.measure(cell) else { throw LoadError.unreadableCell }
                images.append(NSImage(cgImage: cell, size: NSSize(width: 192, height: 208)))
                content.append(measured)
            }
            frames.append(images); metrics.append(content)
        }
        // 졸 때는 머리만 바뀐다: 쉬기 첫 그림, 한쪽 눈 감음, 둘 다 감고 고개 끄덕임.
        let drawings = [frames[0][0]] + (0..<4).compactMap { asleep.cropping(to: CGRect(x: $0 * 192, y: 0, width: 192, height: 208)) }
            .map { NSImage(cgImage: $0, size: NSSize(width: 192, height: 208)) }
        frames.append(PetAnimationTimeline.dozeSteps.map { drawings[$0.image] })
        metrics.append(Array(repeating: metrics[0][0], count: PetAnimationTimeline.dozeSteps.count))
        // 사용자가 고른 작고 정면을 보는 따라보기 자세를 기준으로 삼는다.
        let reference = metrics[10][7]
        interactionBounds = reference.bounds
        for (row, content) in metrics.enumerated() {
            if row == PetAnimation.waving.rawValue || row == PetAnimation.waiting.rawValue {
                // 손 흔들기와 폰 흔들기는 쉬기 자세의 칸 위에 그려, 쉬기 자세와 같은 자리·크기로 보인다.
                presentations.append(Array(repeating: presentations[0][0], count: content.count))
                continue
            }
            presentations.append(content.map { metric in
                PetSpritePresentation.matching((9...10).contains(row) ? metric : content[0], to: reference)
            })
        }
    }

    /// 뷰와 비교 도구가 모두 이 그리기 경로를 쓴다.
    func draw(row: Int, frame: Int, in cell: CGRect, view: NSView? = nil,
              backingScale: CGFloat = 1, mode: PetSpriteRenderMode = .selected) {
        let rect = drawingRect(row: row, frame: frame, in: cell)
        let original = image(row: row, frame: frame)
        if mode == .original {
            original.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }
        let pixels = view?.convertToBacking(rect) ?? rect.applying(CGAffineTransform(scaleX: backingScale, y: backingScale))
        let aligned = PetSpriteRasterizer.aligned(pixels)
        let destination = view?.convertFromBacking(aligned) ?? aligned.applying(CGAffineTransform(scaleX: 1 / backingScale, y: 1 / backingScale))
        guard let source = original.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let bitmap = rasterizer.image(source, row: row, frame: frame % counts[row],
                                            width: Int(aligned.width), height: Int(aligned.height), mode: mode) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: bitmap, size: destination.size).draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }
    func opaque(at point: CGPoint, in cell: CGRect, row: Int, frame: Int) -> Bool {
        let rect = drawingRect(row: row, frame: frame, in: cell)
        guard rect.contains(point), let cg = image(row: row, frame: frame).cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        let x = min(cg.width - 1, max(0, Int((point.x - rect.minX) / rect.width * CGFloat(cg.width))))
        let y = min(cg.height - 1, max(0, Int((rect.maxY - point.y) / rect.height * CGFloat(cg.height))))
        // 누를 때마다 시트를 다시 풀어 알파를 읽으면(`NSBitmapImageRep.colorAt`) 펫 누름이 수십 ms 걸렸다.
        // 칸마다 알파 한 장을 처음 한 번만 만들어 둔다. 판정 기준(알파 0.25 이상)은 같다.
        return alphaMask(row: row, frame: frame, image: cg).alpha(x: x, y: y) >= 64
    }

    private struct AlphaMask {
        let width: Int
        let bytes: [UInt8]
        func alpha(x: Int, y: Int) -> UInt8 { bytes[y * width + x] }
    }
    private var alphaMasks: [Int: AlphaMask] = [:]

    /// 위가 0행인 8비트 알파 한 장(그림 픽셀 크기).
    private func alphaMask(row: Int, frame: Int, image cg: CGImage) -> AlphaMask {
        let key = row * 1000 + frame % counts[row]
        if let mask = alphaMasks[key], mask.bytes.count == cg.width * cg.height { return mask }
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                          bytesPerRow: cg.width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        let mask = AlphaMask(width: cg.width, bytes: bytes)
        alphaMasks[key] = mask
        return mask
    }
    func image(row: Int, frame: Int) -> NSImage { frames[row][frame % counts[row]] }
    func drawingRect(row: Int, frame: Int, in cell: CGRect) -> CGRect {
        presentations[row][frame % counts[row]].drawingRect(in: cell)
    }
    func interactionRect(in cell: CGRect) -> CGRect {
        PetSpritePresentation.interactionRect(for: interactionBounds, in: cell)
    }
    /// 원본 시험이 확인하던 값: 잰 몸통 경계가 배치용 경계와 같다.
    var measuredBoundsMatchLayout: Bool { interactionBounds == PetLayout.visibleSpriteBounds }
}

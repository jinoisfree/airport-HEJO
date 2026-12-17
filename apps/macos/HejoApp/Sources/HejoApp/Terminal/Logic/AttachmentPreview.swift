import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum AttachmentPreview {
    private static let maxPixels = 160

    /// 비격리 async 함수에서 원본을 처리한다. 칩에는 축소한 PNG만 돌려준다.
    static func make(for file: PendingFile) async -> Data? {
        guard !Task.isCancelled, !file.data.isEmpty else { return nil }
        let image: CGImage?
        if AttachmentRules.kind(forMime: file.mime) == .image {
            image = photo(file.data)
        } else if file.mime.lowercased() == "application/pdf" || file.name.lowercased().hasSuffix(".pdf") {
            image = firstPage(file.data)
        } else {
            guard let url = file.sourceURL, url.isFileURL else { return nil }
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: maxPixels, height: maxPixels),
                scale: 1, representationTypes: .thumbnail)
            guard let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request),
                  result.type == .thumbnail else { return nil }
            image = result.cgImage
        }

        guard !Task.isCancelled, let image, max(image.width, image.height) <= maxPixels else { return nil }
        let png = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? png as Data : nil
    }

    private static func photo(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func firstPage(_ data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), !document.isEncrypted || document.isUnlocked,
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
        let rotated = page.rotationAngle % 180 != 0
        let longest = max(box.width, box.height)
        func pixels(_ length: CGFloat) -> Int {
            max(1, Int((length / longest * CGFloat(maxPixels)).rounded()))
        }
        let width = pixels(rotated ? box.height : box.width)
        let height = pixels(rotated ? box.width : box.height)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }
}

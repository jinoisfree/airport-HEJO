import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import HejoApp

struct AttachmentPreviewTests {
    private func decodedPNG(_ preview: Data?) throws -> CGImage {
        let data = try #require(preview)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    @Test func rotatedPhotoKeepsAspectRatio() async throws {
        let raw = AvatarSamplePNG.solid(640, 320, red: 1, green: 0, blue: 0)
        let image = try decodedPNG(raw)
        let jpeg = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(target))

        let file = PendingFile(name: "photo.jpg", mime: "image/jpeg", data: jpeg as Data)
        let preview = try decodedPNG(await AttachmentPreview.make(for: file))
        #expect(preview.width == 80)
        #expect(preview.height == 160)
    }

    @Test func pdfShowsFirstPage() async throws {
        let pdf = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdf))
        var box = CGRect(x: 0, y: 0, width: 300, height: 600)
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        let writer = try #require(context)
        for gray: CGFloat in [0, 1] {
            writer.beginPDFPage(nil)
            writer.setFillColor(CGColor(gray: gray, alpha: 1))
            writer.fill(box)
            writer.endPDFPage()
        }
        writer.closePDF()

        let file = PendingFile(name: "pages.pdf", mime: "application/pdf", data: pdf as Data)
        let preview = try decodedPNG(await AttachmentPreview.make(for: file))
        #expect(preview.width == 80)
        #expect(preview.height == 160)
        // 첫 쪽은 검정, 둘째 쪽은 흰색이다.
        let sample = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        sample.draw(preview, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(sample.data)
        #expect(pixel.load(as: UInt8.self) == 0)
    }

    @Test func corruptDataAndUnavailableDocumentsHaveNoPreview() async {
        let bad = Data([1, 2, 3])
        for file in [
            PendingFile(name: "bad.jpg", mime: "image/jpeg", data: bad),
            PendingFile(name: "bad.pdf", mime: "application/pdf", data: bad),
            PendingFile(name: "note.txt", mime: "text/plain", data: bad),
            PendingFile(name: "note.txt", mime: "text/plain", data: bad,
                        sourceURL: URL(string: "https://example.com/note.txt")),
        ] {
            let preview = await AttachmentPreview.make(for: file)
            #expect(preview == nil)
        }
    }
}

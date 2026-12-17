import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
struct AttachmentChipViewTests {
    private func render(_ chip: AttachmentChip) throws -> RunwayPixels {
        let renderer = ImageRenderer(content: AttachmentChipView(chip: chip) {})
        if chip.kind == .file { renderer.proposedSize = ProposedViewSize(width: 360, height: nil) }
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        return try #require(RunwayPixels(image))
    }

    @Test func landscapePhotoKeepsAspectRatio() throws {
        let photo = HejoCore.Attachment(id: "a", name: "사진.png", mime: "image/png", size: 512, kind: .image)
        let pixels = try render(AttachmentChip(
            id: photo.id, name: photo.name, mime: photo.mime, size: photo.size, kind: photo.kind,
            state: .uploaded(photo), previewPNG: AvatarSamplePNG.solid(120, 60, red: 1, green: 0, blue: 0)))
        func isRed(_ x: Int, _ y: Int) -> Bool {
            let (r, g, b, _) = pixels.rgba(x, y)
            return r > 220 && g < 35 && b < 35
        }
        let width = (0..<pixels.width).filter { isRed($0, pixels.height / 2) }.count
        let height = (0..<pixels.height).filter { isRed(34, $0) }.count
        #expect(width == 56)
        #expect(height == 28)
    }

    @Test func documentPreviewStaysLeftOfBoundedNameAndError() throws {
        let chip = AttachmentChip(
            id: "b", name: String(repeating: "문서", count: 80) + ".pdf", mime: "application/pdf",
            size: 512, kind: .file, state: .failed(String(repeating: "실패", count: 80)),
            previewPNG: AvatarSamplePNG.solid(80, 112, red: 0, green: 0, blue: 1))
        let pixels = try render(chip)
        #expect(pixels.height == 68)
        #expect(pixels.width == 360)
        let blue = (0..<pixels.width).filter { x in
            let (r, g, b, _) = pixels.rgba(x, pixels.height / 2)
            return r < 35 && g < 35 && b > 220
        }
        #expect(blue == Array(6..<46))
        #expect(pixels.paintedCount(in: CGRect(x: 240, y: 12, width: 70, height: 44), threshold: 190) > 30)
    }

    @Test func missingPreviewShowsFileIcon() throws {
        let chip = AttachmentChip(
            id: "c", name: "표.txt", mime: "text/plain", size: 512,
            kind: .file, state: .failed("올리기 실패"))
        let pixels = try render(chip)
        let icon = CGRect(x: 6, y: 14, width: 40, height: 40)
        #expect(pixels.paintedCount(in: icon, threshold: 190) > 100)
    }
}

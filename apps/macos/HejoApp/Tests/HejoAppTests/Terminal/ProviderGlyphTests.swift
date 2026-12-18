import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
struct ProviderGlyphTests {
    @Test func glyphsFitOffsetFrames() {
        for frame in [CGRect(x: 5, y: 7, width: 13, height: 13),
                      CGRect(x: -4, y: 2, width: 24, height: 16)] {
            for path in [ClaudeAsteriskShape().path(in: frame), CodexPromptShape().path(in: frame)] {
                let bounds = path.cgPath.boundingBoxOfPath
                #expect(frame.contains(bounds))
                #expect(bounds.width > frame.height * 0.85)
                #expect(bounds.height > frame.height * 0.85)
            }
        }
    }

    @Test func glyphsInheritForegroundAtChipSize() throws {
        for dark in [false, true] {
            for glyph in [ComposerGlyph.provider(.claude), .provider(.codex)] {
                let view = ComposerGlyphView(glyph: glyph)
                    .foregroundStyle(dark ? Color.white : Color.black)
                    .background(dark ? Color.black : Color.white)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                #expect(bitmap.pixelsWide == 26 && bitmap.pixelsHigh == 26)
                func isInk(_ x: Int, _ y: Int) throws -> Bool {
                    let color = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    return dark ? color.redComponent > 0.5 : color.redComponent < 0.5
                }
                let center = try isInk(13, 13)
                #expect(center == (glyph == .provider(.claude)))
                let corner = try isInk(0, 0)
                #expect(!corner)
                let row = try (0..<26).map { try isInk($0, 13) }
                #expect(row.prefix(13).contains(true) && row.suffix(13).contains(true))
            }
        }
    }
}

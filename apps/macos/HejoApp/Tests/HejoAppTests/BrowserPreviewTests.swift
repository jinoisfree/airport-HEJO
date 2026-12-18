import AppKit
import Testing
@testable import HejoApp

@MainActor
@Suite("헤드 브라우저 미리보기 표시")
struct BrowserPreviewTests {
    private func jpeg() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }

    @Test func missingInvalidOrFailedFrameClearsLastScreen() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        for replacement in [nil, Data([0xff, 0xd8, 0xff, 0xd9])] {
            await preview.refresh { image }
            #expect(preview.frame?.width == 4)
            await preview.refresh { replacement }
            #expect(preview.frame == nil)
        }
        await preview.refresh { image }
        await preview.refresh { throw URLError(.timedOut) }
        #expect(preview.frame == nil)
    }

    @Test func pauseFreezesDisplayUntilFrameIsUnavailable() async throws {
        let preview = BrowserPreview()
        await preview.refresh { try jpeg() }
        let first = try #require(preview.frame)
        preview.paused = true
        await preview.refresh { try jpeg() }
        #expect(preview.frame === first)
        await preview.refresh { nil }
        #expect(preview.frame == nil)
        #expect(!preview.paused)
    }

    @Test func lateResponseCannotRestoreScreenAfterDisappearance() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh { image }
        let request = Task {
            await preview.refresh {
                preview.clear()
                withUnsafeCurrentTask { $0?.cancel() }
                return image
            }
        }
        await request.value
        #expect(preview.frame == nil)
    }

    @Test func collapseDropsScreenAndStopsFetchingUntilReopened() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh { image }
        preview.paused = true
        preview.toggleCollapse()
        #expect(preview.frame == nil)
        await preview.refresh {
            Issue.record("접힌 동안 화면 요청이 발생함")
            return image
        }
        preview.toggleCollapse()
        await preview.refresh { image }
        #expect(preview.frame?.width == 4)
    }

    @Test func reopeningRejectsFrameRequestedBeforeCollapse() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh {
            preview.toggleCollapse()
            preview.toggleCollapse()
            return image
        }
        #expect(preview.frame == nil)
    }
}

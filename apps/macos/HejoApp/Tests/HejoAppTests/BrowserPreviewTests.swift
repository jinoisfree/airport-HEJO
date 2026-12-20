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

    // REQ-04.AC-01
    @Test func decodingRunsOffMainThreadAndFillsFrame() async throws {
        let (threads, report) = AsyncStream.makeStream(of: Bool.self)
        let preview = BrowserPreview { data in
            report.yield(Thread.isMainThread)
            return BrowserPreview.decodeThumbnail(data)
        }
        let image = try jpeg()
        await preview.refresh { image }
        report.finish()
        var recorded: [Bool] = []
        for await onMain in threads { recorded.append(onMain) }
        #expect(recorded == [false])
        #expect(preview.frame?.width == 4)
    }

    // REQ-04.AC-02
    @Test func clearDuringDecodingKeepsFrameEmpty() async throws {
        let (started, signalStart) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let preview = BrowserPreview { data in
            signalStart.yield()
            release.wait()
            return BrowserPreview.decodeThumbnail(data)
        }
        let image = try jpeg()
        let request = Task { await preview.refresh { image } }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        preview.clear()
        release.signal()
        await request.value
        #expect(preview.frame == nil)
        // 같은 풀기 함수로 다음 요청은 정상 표시돼, 비어 있는 이유가 풀기 실패가 아님을 확인한다.
        release.signal()
        await preview.refresh { image }
        #expect(preview.frame?.width == 4)
    }
}

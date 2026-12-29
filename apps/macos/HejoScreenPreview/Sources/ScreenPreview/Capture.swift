import Foundation
import ScreenCaptureKit

/// 요청 한 건에 주 화면 한 장만 읽는다. 허가 대화상자를 요청하지 않는다.
@MainActor
package func capturePreview(_ request: Data) async -> Data? {
    await preview(request: request, inspect: Protection.inspect, capture: photograph)
}

private func photograph(_ screen: Screen) async throws -> CGImage {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == screen.display }),
          display.frame == screen.frame else {
        throw CancellationError()
    }
    let configuration = SCStreamConfiguration()
    configuration.width = screen.pixels.width
    configuration.height = screen.pixels.height
    configuration.showsCursor = false
    configuration.capturesAudio = false
    let filter = SCContentFilter(display: display, excludingWindows: [])
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
}

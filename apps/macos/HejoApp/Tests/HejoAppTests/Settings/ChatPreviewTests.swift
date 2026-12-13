import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite struct ChatPreviewTests {
    @Test(arguments: [false, true])
    func previewResizesInPlaceAndRestoresDefault(isDark: Bool) {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        let host = NSHostingView(rootView: ChatPreviewView(store: store)
            .environment(\.palette, TerminalPalette.make(isDark: isDark))
            .fixedSize())
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let initial = host.fittingSize

        func measure(_ choice: BodyTextSize) -> CGSize {
            let before = host.fittingSize
            store.bodyTextSize = choice
            let deadline = Date().addingTimeInterval(1)
            repeat {
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
                if host.fittingSize != before { break }
                _ = RunLoop.main.run(mode: .default, before: Date())
            } while Date() < deadline
            return host.fittingSize
        }

        let small = measure(.small)
        #expect(small.width > 0 && small.width < initial.width)
        #expect(measure(.standard) == initial)
        let large = measure(.large)
        #expect(large.width > initial.width)
        #expect(measure(.extraLarge).width > large.width)
        #expect(measure(.standard) == initial)
    }
}

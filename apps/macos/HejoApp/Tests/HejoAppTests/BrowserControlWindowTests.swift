import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor
struct BrowserControlWindowTests {
    @Test func decodedPreviewRequiresTheAdvertisedPixelSize() throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="))
        let origin = "https://example.com"
        #expect(BrowserFrameImage.decode(png, origin: origin, width: 1, height: 1) != nil)
        #expect(BrowserFrameImage.decode(png, origin: origin, width: 2, height: 1) == nil)
        #expect(BrowserFrameImage.decode(Data(), origin: origin, width: 1, height: 1) == nil)
    }

    private struct Page: View {
        let number: Int
        var body: some View { Text(String(number)) }
    }

    // AC16: 메인 창이 보통 높이여도 물려받지 않고 떠 있는 높이로 열리고, 메인 창이 더 높으면(고정한 라이트) 그 뒤에 깔리지 않는다.
    @Test(arguments: [NSWindow.Level.normal.rawValue, PetWindowPolicy.aboveMenuBarLevel.rawValue])
    func opensFloatingAndNeverBelowItsParent(parentLevel: Int) async throws {
        _ = NSApplication.shared
        let title = "조작-" + UUID().uuidString
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Color.clear.browserControlWindow(isPresented: .constant(true), title: title) {
            Page(number: 1)
        })
        parent.contentView = host
        defer { parent.contentView = nil; parent.close() }
        parent.level = NSWindow.Level(rawValue: parentLevel)
        parent.orderFrontRegardless()
        func opened() -> NSWindow? { NSApp.windows.first { $0.title == title && $0.isVisible } }
        await settle({ host.layoutSubtreeIfNeeded(); return opened() != nil }, rounds: 1000)
        let window = try #require(opened())
        defer { window.close() }
        let expected = max(parentLevel, NSWindow.Level.floating.rawValue)
        await settle({ window.level.rawValue == expected }, rounds: 1000)
        #expect(window.level.rawValue == expected)
    }

    @Test func resizeAndRefreshKeepTheWindowAndEditingHost() throws {
        _ = NSApplication.shared
        let controller = BrowserControlWindow()
        defer { controller.dismiss() }
        controller.update(title: "조작", isPresented: .constant(true), content: Page(number: 1))
        let window = try #require(controller.window)
        let host = try #require(window.contentView as? NSHostingView<Page>)
        #expect(window.canBecomeKey)
        #expect(!window.ignoresMouseEvents)
        #expect(window.styleMask.contains([.resizable, .closable]))
        #expect(!window.isRestorable)
        #expect(window.contentRect(forFrameRect: window.frame).size == NSSize(width: 850, height: 590))

        for size in [NSSize(width: 730, height: 590), NSSize(width: 730, height: 510),
                     NSSize(width: 800, height: 550)] {
            window.setContentSize(size)
            controller.update(title: "갱신", isPresented: .constant(true), content: Page(number: 2))
            #expect(window.contentRect(forFrameRect: window.frame).size == size)
        }
        #expect(controller.window === window)
        #expect(window.contentView === host)
        #expect(window.title == "갱신")
        #expect(host.rootView.number == 2)
    }

    @Test func userCloseUpdatesTheCurrentBindingAndReleasesContent() throws {
        _ = NSApplication.shared
        var presented = true
        let binding = Binding(get: { presented }, set: { presented = $0 })
        let controller = BrowserControlWindow()
        controller.update(title: "조작", isPresented: .constant(true), content: Page(number: 1))
        controller.update(title: "조작", isPresented: binding, content: Page(number: 2))
        let window = try #require(controller.window)
        window.close()
        #expect(!presented)
        #expect(controller.window == nil)
        #expect(window.contentView == nil)
    }

    @Test func removingParentReleasesContentWithoutReopening() throws {
        _ = NSApplication.shared
        let controller = BrowserControlWindow()
        controller.update(title: "조작", isPresented: .constant(true), content: Page(number: 1))
        let window = try #require(controller.window)
        controller.dismiss()
        #expect(controller.window == nil)
        #expect(window.contentView == nil)
    }
}

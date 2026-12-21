import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct BrowserControlWindowTests {
    private struct Page: View {
        let number: Int
        var body: some View { Text(String(number)) }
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

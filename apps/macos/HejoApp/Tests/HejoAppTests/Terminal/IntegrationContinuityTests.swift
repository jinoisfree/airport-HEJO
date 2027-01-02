import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor struct IntegrationContinuityTests {
    @Test(arguments: [0, 1, 2])
    func switchingTabsRestoresTheReadingPosition(mode: Int) async throws {
        let paged = mode != 0
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let positions = StudioReadingPositions()
        let generation = UUID()
        let rows: [StudioChatRow] = (1...40).map { .lead(seq: $0, actor: "lead", text: "글 \($0)") }
        func tab(_ id: String) -> some View {
            StudioHistoryScroll(rows: rows, row: \.self, paged: paged, growth: "40",
                                position: positions.position(generation: generation, job: "job", tab: id)) { slice in
                ForEach(slice) { row in
                    Text("글 \(row.id)").frame(height: 64).background(StudioHistoryMarker(id: row.id))
                }
            }.id(id)
        }
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 500, height: 340),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: tab("A"))
        window.contentView = host
        window.orderBack(nil)
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for subview in view.subviews {
                if let scroll = find(subview) { return scroll }
            }
            return nil
        }
        func settle() async throws -> NSScrollView {
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
            return try #require(find(host))
        }
        let first = try await settle()
        let clip = first.contentView
        if mode == 2 {
            // 맨 위에 닿아 앞 묶음을 붙인 뒤 그 묶음 안에서 읽는다.
            let previous = try #require(first.documentView?.frame.height)
            clip.scroll(to: CGPoint(x: 0, y: 8))
            first.reflectScrolledClipView(clip)
            _ = try await settle()
            try #require((first.documentView?.frame.height ?? 0) > previous + 600)
        }
        let y = mode == 2 ? CGFloat(180) : clip.bounds.minY - 240
        try #require(y > 40)
        clip.scroll(to: CGPoint(x: 0, y: y))
        first.reflectScrolledClipView(clip)
        _ = try await settle()
        host.rootView = tab("B")
        let second = try await settle()
        if mode == 2 {
            let saved = try #require(positions.position(generation: generation, job: "job", tab: "A")?.row)
            #expect(saved.id < 25)
        }
        #expect(second.contentView.bounds.minY > y + 100)
        host.rootView = tab("A")
        let back = try await settle()
        #expect(abs(back.contentView.bounds.minY - y) <= 2)
    }

    @Test func positionsArePrivateToTheCurrentConnectionJobAndTab() throws {
        let positions = StudioReadingPositions()
        let scope = UUID()
        let main = try #require(positions.position(generation: scope, job: "one", tab: nil))
        main.row = (12, -13)
        let other = try #require(positions.position(generation: scope, job: "one", tab: "tab"))
        other.offset = 140
        #expect(other.row == nil)
        #expect(main.offset == nil)
        #expect(positions.position(generation: scope, job: "two", tab: "tab")?.offset == nil)
        #expect(positions.position(generation: scope, job: "one", tab: nil)?.row?.top == -13)
        #expect(positions.position(generation: scope, job: "one", tab: "tab")?.offset == 140)
        let next = UUID()
        #expect(positions.position(generation: next, job: nil, tab: nil) == nil)
        #expect(positions.position(generation: next, job: "one", tab: nil)?.row == nil)
        #expect(positions.position(generation: next, job: "one", tab: "tab")?.offset == nil)
    }
}

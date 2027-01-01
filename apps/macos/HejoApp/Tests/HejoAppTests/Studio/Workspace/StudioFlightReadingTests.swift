import AppKit
import SwiftUI
import HejoCore
import Testing
@testable import HejoApp

@Suite(.serialized, .oneWindow)
@MainActor struct StudioFlightReadingTests {
    @Test func revealEarlierRowThenReturnToLatest() async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let navigation = StudioHistoryNavigation()
        let rows: [StudioChatRow] = (1...80).map { .lead(seq: $0, actor: "lead", text: "글 \($0)") }
        let list = StudioHistoryScroll(rows: rows, row: \.self, paged: true, growth: "80",
                                       pageLimit: 60, spacing: 0, navigation: navigation) { slice in
            ForEach(slice) { row in
                Text("글 \(row.id)").frame(height: 60).background(StudioHistoryMarker(id: row.id))
            }
        }
        let host = NSHostingView(rootView: list)
        host.sizingOptions = []
        let rect = CGRect(x: -20000, y: -20000, width: 419, height: 420)
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(rect.origin)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func marker(_ view: NSView, id: Int) -> StudioHistoryMarker.Row? {
            if let row = view as? StudioHistoryMarker.Row, row.number == id { return row }
            for child in view.subviews {
                if let row = marker(child, id: id) { return row }
            }
            return nil
        }
        try await Task.sleep(for: .milliseconds(450))
        let scroll = try #require(marker(host, id: 80)?.enclosingScrollView)
        let clip = scroll.contentView
        #expect(marker(host, id: 3) == nil)
        navigation.target = .row(3)
        try await Task.sleep(for: .milliseconds(450))
        let row = try #require(marker(host, id: 3))
        #expect(abs(clip.convert(clip.bounds, to: nil).maxY - row.convert(row.bounds, to: nil).maxY) <= 2)
        #expect(navigation.away)
        navigation.target = .latest
        try await Task.sleep(for: .milliseconds(450))
        let doc = try #require(scroll.documentView)
        #expect(abs(doc.frame.height - clip.bounds.maxY) <= 2)
        #expect(!navigation.away)
    }

    @Test(arguments: [(419, false), (560, false), (703, false), (419, true)])
    func sameRowWhileReading(_ width: Int, _ folded: Bool) async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        typealias F = StudioFixture
        let job = F.leadJob("flight")
        let client = FakeStudioSessionClient()
        let w = StudioWorkspaceModel(client: client)
        await client.setJobs([job])
        let items: [StudioDevTimelineItem] = (1...501).map { id in
            let text = !folded && id.isMultiple(of: 2) ? "행번호-\(id)" :
                "검토 내용 \(id) " + String(repeating: "기록을 읽고 변경한 내용을 살펴봅니다. ", count: 12)
            return .init(seq: id, kind: "lead_message", actor: "lead", summary: "예시", text: text)
        }
        await client.scriptStatus("flight", .success(F.richStatus(job, Array(items.prefix(500)))))
        await client.scriptStatus("flight", .success(F.richStatus(job, items)))
        await w.configure(developer: "dev", server: "server-1")
        let settings = AgentSettingsModel(api: FakeSettingsAPI(), confirmation: MockConfirmation())
        let link = DevLink(jobID: "flight", topicID: "topic", flight: "HJ042", title: "개발", lead: "dev", stage: .build)
        let palette = TerminalPalette.make(isDark: true)
        let content = StudioWorkspaceChat(model: settings, workspace: w, push: FakePushReviewClient(), leadProfile: "dev", hosted: true, flightLink: link)
          .foregroundStyle(palette.cardInk).background(palette.cardBackground)
          .environment(\.palette, palette).environment(\.hejoReduceMotion, true)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        let rect = CGRect(x: -20000, y: -20000, width: CGFloat(width), height: 755)
        let win = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.title = UUID().uuidString
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.setFrameOrigin(rect.origin)
        win.makeKeyAndOrderFront(nil)
        defer { win.close() }
        func settle() async throws {
            for _ in 0..<18 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(25)) }
        }
        func find(_ v: NSView) -> NSScrollView? {
            if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > 3000 { return s }
            for child in v.subviews { if let s = find(child) { return s } }
            return nil
        }
        try await settle()
        let list = try #require(find(host))
        let clip = list.contentView
        let doc = try #require(list.documentView)
        func yPositions() -> [String: CGFloat] {
            var result = [String: CGFloat]()
            let origin = win.convertToScreen(clip.convert(clip.bounds, to: nil))
            let top = (NSScreen.screens.first?.frame.maxY ?? 0) - origin.maxY
            for n in StudioViewLabels.nodes(win) {
                let key = folded ? n.identifier : n.label
                guard folded ? key.hasPrefix("studio.flight.expand.") : key.contains("행번호-") else { continue }
                if let r = StudioViewLabels.frame(n.element) { result[key] = r.minY - top }
            }
            return result
        }
        clip.scroll(to: NSPoint(x: 0, y: doc.frame.height - clip.bounds.height - (folded ? 1500 : 2500)))
        list.reflectScrolledClipView(clip)
        try await settle()
        let positions = yPositions()
        let anchor = try #require(positions.filter { $0.value >= 0 && $0.value < clip.bounds.height }.min { $0.value < $1.value })
        await w.refreshStatus()
        try await settle()
        let after = try #require(yPositions()[anchor.key])
        print("SIXREAD append", anchor.key, anchor.value, after)
        #expect(abs(after - anchor.value) <= 2)
        win.setContentSize(CGSize(width: width == 703 ? 560 : 703, height: 755))
        try await settle()
        try await Task.sleep(for: .seconds(2))
        host.layoutSubtreeIfNeeded()
        print("SIXWIDTH", width, clip.bounds, doc.frame.height)
        let wide = try #require(yPositions()[anchor.key])
        print("SIXREAD resize", anchor.key, after, wide, clip.bounds.height)
        #expect(abs(wide - after) <= 2)
    }
}

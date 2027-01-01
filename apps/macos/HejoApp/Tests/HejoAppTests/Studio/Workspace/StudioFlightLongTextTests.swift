import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private struct FlightSeed: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
}

@MainActor private enum FlightText {
    static func body(_ tag: String, _ target: Int, _ r: inout FlightSeed) -> String {
        let line = "\(tag) 남긴 설명 문장입니다. 개발 상황과 다음 할 일을 조금 길게 적습니다. "
        var out = ""
        while out.count < target {
            switch Int.random(in: 0..<5, using: &r) {
            case 0: out += "## \(tag) 정리\n\n" + (1...Int.random(in: 3...15, using: &r)).map { "- **항목 \($0)** \(line)" }.joined(separator: "\n") + "\n\n"
            case 1: out += "| 이름 | 값 | 비고 |\n|---|---|---|\n" + (1...Int.random(in: 3...12, using: &r)).map { "| 항목 \($0) | \($0) | \(line) |" }.joined(separator: "\n") + "\n\n"
            case 2: out += "```\n" + (1...Int.random(in: 4...20, using: &r)).map { "let value\($0) = \($0)" }.joined(separator: "\n") + "\n```\n\n"
            default: out += String(repeating: line, count: Int.random(in: 2...8, using: &r)) + "\n\n"
            }
        }
        return String(out.prefix(target))
    }

    /// 헤드의 긴 지시, 팀장의 긴 답, 헤드의 새 지시.
    static func items(_ sizes: [Int], seed: UInt64) -> [StudioDevTimelineItem] {
        var r = FlightSeed(state: seed &* 977)
        return sizes.enumerated().map { i, n in
            StudioDevTimelineItem(seq: i + 1, kind: "lead_message", actor: i % 2 == 0 ? "user" : "lead", summary: "글\(i + 1)", text: body("글\(i + 1)", n, &r))
        }
    }
}

@MainActor @Suite(.serialized, .oneWindow)
struct StudioFlightLongTextTests {
    private func scroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.frame.height > 300 { return scroll }
        for subview in view.subviews {
            if let found = scroll(in: subview) { return found }
        }
        return nil
    }

    /// 개발 대화 그림 시험과 같은 방식으로 스크롤 막대를 뺀 영역의 빈 띠를 잰다.
    private func check(_ scroll: NSScrollView, name: String) throws {
        let image = try #require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        scroll.cacheDisplay(in: scroll.bounds, to: image)
        if let folder = ProcessInfo.processInfo.environment["HEJO_FLIGHT_SHOTS"] {
            let png = try #require(image.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        var longest = 0, run = 0
        for y in 0..<image.pixelsHigh {
            let line = stride(from: image.pixelsWide / 50, to: image.pixelsWide * 9 / 10, by: 3)
                .compactMap { image.colorAt(x: $0, y: y)?.brightnessComponent }
            run = (line.max() ?? 0) - (line.min() ?? 0) > 0.03 ? 0 : run + 1
            longest = max(longest, run)
        }
        let band = CGFloat(longest) * scroll.bounds.height / CGFloat(image.pixelsHigh)
        let result = "\(name) 빈 띠 \(Int(band))/\(Int(scroll.bounds.height))pt"
        print(result)
        #expect(band < 60, "\(result)")
    }

    @Test(arguments: [false, true], [UInt64(1), 2, 3])
    func foldedAndExpanded(late: Bool, seed: UInt64) async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let job = StudioFixture.leadJob("texts")
        let fake = FakeStudioSessionClient()
        let items = FlightText.items([8000, 12000, 6000], seed: seed)
        await fake.setJobs([job])
        await fake.scriptStatus(job.jobID, .success(StudioFixture.richStatus(job, items)))
        await fake.scriptStatus(job.jobID, .failure(HejoError.connectionFailed(.timeout)))
        let workspace = StudioWorkspaceModel(client: fake)
        if !late { await workspace.configure(developer: "dev", server: "server-1") }
        let palette = TerminalPalette.make(isDark: true)
        let settings = AgentSettingsModel(api: FakeSettingsAPI(), confirmation: MockConfirmation())
        let link = DevLink(jobID: job.jobID, topicID: "topic", flight: "HJ042", title: job.title,
                           lead: "dev", stage: .intake)
        let view = StudioWorkspaceChat(model: settings, workspace: workspace, push: FakePushReviewClient(),
                                       leadProfile: link.lead, hosted: true, flightLink: link)
            .foregroundStyle(palette.cardInk).background(palette.cardBackground)
            .environment(\.palette, palette).environment(\.hejoReduceMotion, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let rect = CGRect(x: -20000, y: -20000, width: 419, height: 755)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(rect.origin)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func settle() async throws {
            for _ in 0..<10 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await settle()
        if late {
            await workspace.configure(developer: "dev", server: "server-1")
            try await settle()
        }
        #expect(workspace.timeline.count == 3)
        func liveList() throws -> NSScrollView { try #require(scroll(in: host)) }
        func verify(_ name: String, immediate: Bool = false) async throws {
            if immediate { await Task.yield(); host.layoutSubtreeIfNeeded() }
            else { try await settle() }
            let frame = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: frame)
            let list = try liveList()
            let height = try #require(list.documentView?.frame.height)
            #expect(height > 0 && list.bounds.height <= host.bounds.height)
            if name.hasPrefix("open-") { #expect(height > 2000) }
            print("BAND late=\(late) seed=\(seed) \(name) height=\(Int(height)) width=\(Int(list.bounds.width))")
            try check(list, name: name)
        }
        try await verify("folded")
        window.setContentSize(CGSize(width: 703, height: 880))
        try await settle()
        for id in 1...3 {
            workspace.flightDisclosure.binding(id).wrappedValue = true
            try await verify("open-\(id)", immediate: true)
            try await settle()
            let list = try liveList()
            let clip = list.contentView
            let document = try #require(list.documentView)
            clip.scroll(to: NSPoint(x: 0, y: document.frame.height - clip.bounds.height))
            list.reflectScrolledClipView(clip)
            try await settle()
            #expect(document.frame.height > 2000)
            try await verify("expanded-\(id)")
        }
        await workspace.refreshStatus()
        #expect(workspace.timeline.count == 3)
        #expect(workspace.statusError != nil)
        try await verify("timeout")
        window.setContentSize(CGSize(width: 560, height: 700))
        try await verify("resized")
        for id in 1...3 { workspace.flightDisclosure.binding(id).wrappedValue = false }
        window.setContentSize(CGSize(width: 419, height: 755))
        try await verify("refolded")
    }
}

import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

@MainActor private enum IntakeMessages {
    static func body(_ tag: String, _ target: Int, _ r: inout Seeded) -> String {
        let line = "\(tag) 남긴 설명 문장입니다. 개발 상황과 다음 할 일을 조금 길게 적습니다. "
        var out = ""
        while out.count < target {
            switch Int.random(in: 0..<5, using: &r) {
            case 0:
                out += "## \(tag) 정리\n\n"
                out += (1...Int.random(in: 3...15, using: &r)).map { "- **항목 \($0)** \(line)" }.joined(separator: "\n") + "\n\n"
            case 1:
                out += "| 이름 | 값 | 비고 |\n|---|---|---|\n"
                out += (1...Int.random(in: 3...12, using: &r)).map { "| 항목 \($0) | \($0) | \(line) |" }.joined(separator: "\n") + "\n\n"
            case 2:
                out += "```\n"
                out += (1...Int.random(in: 4...20, using: &r)).map { "let value\($0) = \($0)" }.joined(separator: "\n") + "\n```\n\n"
            default: out += String(repeating: line, count: Int.random(in: 2...8, using: &r)) + "\n\n"
            }
        }
        return String(out.prefix(target))
    }

    /// 접수 중인 개발 작업에 들어온 글 세 개로 재현한다. 헤드의 긴 지시, 팀장의 긴 답, 헤드의 새 지시.
    static func items(_ sizes: [Int], seed: UInt64) -> [StudioDevTimelineItem] {
        var r = Seeded(state: seed &* 977)
        return sizes.enumerated().map { i, n in
            StudioDevTimelineItem(seq: i + 1, kind: "lead_message", actor: i % 2 == 0 ? "user" : "lead",
                                  summary: "글\(i + 1)", text: body("글\(i + 1)", n, &r))
        }
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct StudioTimelineDrawingTests {
    private func find(_ view: NSView) -> NSScrollView? {
        if let list = view as? NSScrollView, list.frame.height > 300 { return list }
        for child in view.subviews {
            if let list = find(child) { return list }
        }
        return nil
    }

    /// 접근성에 있는 글도 실제 창에서는 사라질 수 있다. 스크롤 바를 뺀 그림에서 밝기 차가 없는 연속 높이를 잰다.
    private func verify(_ host: NSView, stage: String, settle: Int = 45) async throws {
        for _ in 0..<settle {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let frame = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: frame)
        let list = try #require(find(host))
        let image = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
        list.cacheDisplay(in: list.bounds, to: image)
        var longest = 0, run = 0
        for y in 0..<image.pixelsHigh {
            let line = stride(from: image.pixelsWide / 50, to: image.pixelsWide * 9 / 10, by: 3)
                .compactMap { image.colorAt(x: $0, y: y)?.brightnessComponent }
            run = (line.max() ?? 0) - (line.min() ?? 0) > 0.03 ? 0 : run + 1
            longest = max(run, longest)
        }
        let band = CGFloat(longest) * list.bounds.height / CGFloat(image.pixelsHigh)
        let result = "\(stage) 빈 띠 \(Int(band))/\(Int(list.bounds.height))pt"
        print(result)
        #expect(band < 60, "\(result)")
    }

    private func conversation(_ sizes: [Int], late: Bool, seed: UInt64, append: Bool = false, switchJob: Bool = false,
                              check: (NSWindow, NSView, StudioWorkspaceModel, Double) async throws -> Void) async throws {
        typealias F = StudioFixture
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let api = FakeSettingsAPI(configs: ["dev": FakeSettingsAPI.sampleConfig(), "helper": FakeSettingsAPI.sampleConfig()])
        let settings = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await settings.loadAgents()
        let job = F.amend(F.leadJob("L", title: "릴리스 전 검토"), archived: false, tabs: [], busy: true)
        let fake = FakeStudioSessionClient()
        await fake.setJobs(switchJob ? [job, F.leadJob("M")] : [job])
        if switchJob { await fake.scriptStatus("M", .failure(F.lost)) }
        await fake.setLead(F.leadPerson)
        let lines = IntakeMessages.items(sizes, seed: seed)
        await fake.scriptStatus("L", .success(F.richStatus(job, lines)))
        if append {
            let next = IntakeMessages.items(sizes + [250], seed: seed)
            await fake.scriptStatus("L", .success(F.richStatus(job, next)))
            await fake.scriptStatus("L", .success(F.richStatus(job, IntakeMessages.items(sizes + [250, 250], seed: seed))))
        } else {
            await fake.scriptStatus("L", .failure(HejoError.connectionFailed(.timeout)))
        }
        let workspace = StudioWorkspaceModel(client: fake)
        if !late { await workspace.configure(developer: "dev", server: "server-1") }
        let view = StudioWorkspaceChat(model: settings, workspace: workspace, push: FakePushReviewClient(),
                                       leadProfile: "dev", hosted: true)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .environment(\.hejoReduceMotion, true)
            .background(Color.black)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 703, height: 880),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.title = UUID().uuidString
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<15 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        if late && !append {
            let gate = StudioGate()
            await fake.hold("status:L", gate)
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                await gate.open()
            }
        }
        let start = Date()
        if late {
            await workspace.configure(developer: "dev", server: "server-1")
        }
        if switchJob { await workspace.select("L") }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        try await check(window, host, workspace, Date().timeIntervalSince(start) * 1000)
    }

    @Test(arguments: [true, false], [UInt64(1), 2, 3])
    func longIntakeAndTimeout(late: Bool, seed: UInt64) async throws {
        try await checkLong([8000, 12000, 6000], late: late, seed: seed)
    }

    @Test(arguments: [[3000, 6000, 3000], [20000, 30000, 12000], [2000, 30000, 400],
                      [12000, 9000, 30000], [30000]], [true, false])
    func mixedLongMessages(sizes: [Int], late: Bool) async throws {
        for seed in UInt64(1)...3 {
            try await checkLong(sizes, late: late, seed: seed)
        }
    }

    @Test(arguments: [UInt64(1), 2, 3, 4])
    func mixedHistoryResize(seed: UInt64) async throws {
        var random = Seeded(state: seed)
        let sizes = (0..<30).map { _ in [200, 600, 3000, 9000].randomElement(using: &random)! }
        try await conversation(sizes, late: true, seed: seed) { window, host, _, _ in
            try await verify(host, stage: "혼합 대화")
            window.setContentSize(CGSize(width: 560, height: 700))
            try await verify(host, stage: "혼합 대화 창 축소")
        }
    }

    private func checkLong(_ sizes: [Int], late: Bool, seed: UInt64) async throws {
        try await conversation(sizes, late: late, seed: seed) { window, host, workspace, _ in
            #expect(workspace.timeline.count == sizes.count)
            try await verify(host, stage: "조회 성공")
            await workspace.refreshStatus()
            #expect(workspace.timeline.count == sizes.count && workspace.statusError != nil)
            try await verify(host, stage: "다음 조회 실패")
            window.setContentSize(CGSize(width: 560, height: 700))
            try await verify(host, stage: "창 축소")
        }
    }

    @Test func pageLimitsAndWholeOversizedMessages() {
        struct Entry { let row: StudioChatRow }
        let entries = ([30_000, 8_000, 12_000, 6_000] + Array(repeating: 1, count: 16)).enumerated().map {
            Entry(row: .lead(seq: $0.offset, actor: "lead", text: String(repeating: "글", count: $0.element)))
        }
        let first = StudioHistoryPage.start(in: entries, before: entries.count, row: \.row)
        #expect(first == 4)
        let second = StudioHistoryPage.start(in: entries, before: first, row: \.row)
        #expect(second == 1)
        #expect(StudioHistoryPage.start(in: entries, before: second, row: \.row) == 0)
    }

    @Test func switchFromLongThenFail() async throws {
        try await conversation([8000, 12000, 6000, 4000, 9000], late: true, seed: 2, switchJob: true) { _, host, workspace, _ in
            try await verify(host, stage: "주제 전환 전")
            await workspace.select("M")
            try await Task.sleep(for: .milliseconds(500))
            let scroll = try #require(find(host))
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let area = scroll.convert(scroll.bounds, to: host)
            let scale = CGFloat(image.pixelsWide) / host.bounds.width
            let mid = Int((host.isFlipped ? area.midY : host.bounds.height - area.midY) * scale)
            let columns = Int((area.midX - 160) * scale)...Int((area.midX + 160) * scale)
            var ink = 0
            for y in (mid - Int(65 * scale))...(mid + Int(65 * scale)) {
                let line = columns.compactMap { image.colorAt(x: $0, y: y)?.brightnessComponent }
                if (line.max() ?? 0) - (line.min() ?? 0) > 0.1 { ink += 1 }
            }
            #expect(ink > 5 && workspace.statusError != nil && workspace.timeline.isEmpty)
        }
    }

    private func screenRows(_ list: NSScrollView) -> [Int: CGRect] {
        var frames: [Int: CGRect] = [:]
        func visit(_ view: NSView) {
            if let marker = view as? StudioHistoryMarker.Row {
                frames[marker.number] = view.window?.convertToScreen(view.convert(view.bounds, to: nil))
            }
            for child in view.subviews { visit(child) }
        }
        visit(list)
        return frames
    }

    @Test(arguments: [100, 300])
    func recentHistory(count: Int) async throws {
        var opens: [Double] = [], additions: [Double] = []
        for run in 0..<3 {
            let sizes = (0..<count).map { [50, 200, 600][$0 % 3] }
            try await conversation(sizes, late: true, seed: 2, append: true) { _, host, workspace, elapsed in
                opens.append(elapsed)
                try await Task.sleep(for: .milliseconds(450))
                let list = try #require(find(host))
                let clip = list.contentView
                let doc = try #require(list.documentView)
                func move(_ y: CGFloat) {
                    clip.scroll(to: NSPoint(x: 0, y: y))
                    list.reflectScrolledClipView(clip)
                }
                let screen = try #require(clip.window?.convertToScreen(clip.convert(clip.bounds, to: nil)))
                let last = try #require(screenRows(list)[count])
                #expect(abs(last.minY - screen.minY) < 30)
                #expect(screenRows(list).count < count)
                move(900)
                try await Task.sleep(for: .milliseconds(300))
                let anchor = try #require(screenRows(list).filter { $0.value.intersects(screen) }.min { $0.key < $1.key })
                let start = Date()
                await workspace.refreshStatus()
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                additions.append(Date().timeIntervalSince(start) * 1000)
                try await Task.sleep(for: .milliseconds(400))
                let after = try #require(screenRows(list)[anchor.key])
                #expect(abs(after.maxY - anchor.value.maxY) <= 2)
                guard run == 0 else { return }
                for page in 1...2 {
                    move(0)
                    let old = try #require(screenRows(list).min { $0.key < $1.key })
                    for _ in 0..<50 where screenRows(list)[old.key - 1] == nil {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try await verify(host, stage: "이전 글 추가 직후 \(page)", settle: 0)
                    #expect(screenRows(list)[old.key - 1] != nil)
                    let preserved = try #require(screenRows(list)[old.key])
                    #expect(abs(preserved.maxY - old.value.maxY) <= 2)
                }
                move(doc.frame.height - clip.bounds.height)
                try await Task.sleep(for: .milliseconds(300))
                await workspace.refreshStatus()
                try await verify(host, stage: "맨 아래에서 새 글", settle: 20)
                let newest = try #require(screenRows(list)[count + 2])
                #expect(abs(newest.minY - screen.minY) < 30)
            }
        }
        if count == 300 {
            #expect(opens.sorted()[1] < 300)
            #expect(additions.sorted()[1] < 60)
        }
        print("TIMING", count, opens, additions, "median", opens.sorted()[1], additions.sorted()[1])
    }
}

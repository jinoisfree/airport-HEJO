import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor @Suite(.serialized, .oneWindow) struct HubLineVisibilityTests {
    private static func list(_ ids: [Int]) -> String {
        let rows = ids.map { id in
            #"{"server_id":"demo","agent_id":"m\#(id)","state":"running","name":"개발 \#(id)","permissions":0,"questions":0,"updated_at":"2026-12-30T11:30:00Z"}"#
        }
        return #"{"state":"connected","items":[\#(rows.joined(separator: ","))]}"#
    }

    private func open(height: Int) async throws -> (CoverableWindow, DevHub, () -> Void) {
        let rows = Self.list(Array(0..<24))
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("POST", "/studio/jobs") { request in
                request.json["command"] == .string("hub_list") ? .ok(rows) :
                    .ok(#"{"state":"connected","questions":[],"timeline":[]}"#)
            }
        }
        _ = await h.model.enterHead()
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        let view = DevHubView(model: h.model, client: client, close: {}, hub: hub)
            .background(Color(red: 0.04, green: 0.08, blue: 0.13))
            .environment(\.palette, TerminalPalette.make(isDark: true)).memoryPhotos()
        NSApplication.shared.finishLaunching()
        let frame = NSRect(x: 20, y: 40, width: 1280, height: CGFloat(height))
        let window = CoverableWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.isCovered = false
        try #require(await waitUntil(timeout: .seconds(15)) { hub.items.count == 24 })
        try await Task.sleep(for: .milliseconds(900))
        return (window, hub, { RowInteraction.close(window); h.cleanup() })
    }

    private func surfaces(_ window: NSWindow) -> [HubSurface] {
        var found: [HubSurface] = []
        func visit(_ view: NSView) {
            if let surface = view as? HubSurface, surface.enclosingScrollView != nil { found.append(surface) }
            view.subviews.forEach(visit)
        }
        if let root = window.contentView { visit(root) }
        return found
    }

    private func laps(_ surface: HubSurface) -> Int {
        (surface.layer?.sublayers ?? []).filter { $0.animation(forKey: "lap") != nil }.count
    }

    // 화면에서 실제로 드러난 자리와 선의 동작 여부를 서로 독립적으로 확인한다.
    private func check(_ window: NSWindow, _ stage: String) {
        var cells: [String: Int] = [:]
        for surface in surfaces(window) {
            guard let clip = surface.enclosingScrollView?.contentView, !surface.isHiddenOrHasHiddenAncestor else { continue }
            let frame = surface.convert(surface.bounds, to: clip)
            let visible = frame.intersection(clip.bounds)
            guard !visible.isNull, visible.width > 0, visible.height > 1.5 else { continue }
            var ancestor: NSView? = surface
            while let view = ancestor, view.alphaValue >= 0.05, (view.layer?.opacity ?? 1) >= 0.05 {
                ancestor = view.superview
            }
            guard ancestor == nil else { continue }
            let key = "\(Int(frame.minX)),\(Int(frame.minY))"
            cells[key] = max(cells[key] ?? 0, laps(surface))
        }
        let stopped = cells.filter { $0.value != 10 }
        print("HUB-LINE", stage, "visible", cells.count, "stopped", stopped.count)
        #expect(!cells.isEmpty)
        #expect(stopped.isEmpty, "\(stage) 멈춘 자리와 선 개수 \(stopped)")
    }

    @Test(arguments: [880, 560]) func jumpAndReorder(height: Int) async throws {
        let (window, hub, close) = try await open(height: height)
        defer { close() }
        check(window, "시작 \(height)")
        let scroll = try #require(surfaces(window).first?.enclosingScrollView)
        let clip = scroll.contentView
        for y in [700, 380, 0] {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: CGFloat(y)))
            scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(400))
            check(window, "이동 \(height) \(y)")
        }
        let all = Array(0..<24)
        for (stage, ids) in [("역순", Array(all.reversed())), ("원래 순서", all),
                             ("앞 여섯 뒤로", all.map { ($0 + 6) % 24 }), ("복귀", all), ("앞 여섯 삭제", Array(6..<24))] {
            hub.apply(try JSONDecoder().decode(HubList.self, from: Data(Self.list(ids).utf8)))
            try await Task.sleep(for: .milliseconds(700))
            check(window, "\(stage) \(height)")
        }
        window.isCovered = true
        try #require(await waitUntil { surfaces(window).allSatisfy { laps($0) == 0 } })
        window.isCovered = false
        try await Task.sleep(for: .milliseconds(500))
        check(window, "창 다시 보임 \(height)")
        let surface = try #require(surfaces(window).first { laps($0) == 10 })
        surface.isHidden = true
        #expect(laps(surface) == 0)
        surface.isHidden = false
        #expect(laps(surface) == 10)
    }

    @Test func fastWheel() async throws {
        let (window, _, close) = try await open(height: 880)
        defer { close() }
        let scroll = try #require(surfaces(window).first?.enclosingScrollView)
        for (step, count) in [(-35, 30), (35, 9), (35, 7), (35, 20), (-90, 8), (90, 4)] {
            for _ in 0..<count {
                let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                 wheel1: Int32(step), wheel2: 0, wheel3: 0))
                scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
                try await Task.sleep(for: .milliseconds(16))
            }
            try await Task.sleep(for: .milliseconds(500))
            check(window, "바퀴 \(step)x\(count) \(Int(scroll.contentView.bounds.minY))")
        }
    }

    @Test func idleCost() async throws {
        guard ProcessInfo.processInfo.environment["HEJO_LINE_CPU"] != nil else { return }
        let (window, _, close) = try await open(height: 880)
        defer { close() }
        try await Task.sleep(for: .seconds(2))
        check(window, "측정 시작")
        func windowServerTime() throws -> Double {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-axo", "cputime,comm"]
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let row = try #require(output.split(separator: "\n").first { $0.hasSuffix("/WindowServer") })
            let time = try #require(row.split(separator: " ").first)
            return time.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        }
        let ws = try windowServerTime()
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let start = Date()
        try await Task.sleep(for: .seconds(8))
        let elapsed = Date().timeIntervalSince(start)
        let used = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e9
        let server = try windowServerTime() - ws
        print("HUB-CPU", "WindowServer", server * 100 / elapsed, "app", used * 100 / elapsed)
    }
}

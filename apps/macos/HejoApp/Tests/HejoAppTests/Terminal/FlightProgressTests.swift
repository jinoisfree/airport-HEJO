import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct FlightProgressTests {
    private let origin = Date(timeIntervalSinceReferenceDate: 0)

    private func reply(_ state: MessageState, id: String = "reply") -> Message {
        let activity = Activity(
            id: "read", kind: .tool, name: "read_file", label: "read_file", context: "자료",
            state: state == .streaming ? .running : state == .completed ? .done : .failed,
            startedAt: "2026-01-01T00:00:00Z")
        return Message(
            id: id, topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas",
            text: "", state: state, createdAt: "2026-01-01T00:00:00Z", activities: [activity])
    }

    @Test func lastFlipPrecedesDeparture() {
        func phase(_ seconds: Double) -> FlightPhase {
            FlightPhase(now: origin.addingTimeInterval(seconds), finishedAt: origin)
        }
        #expect(phase(0).departure == nil)
        #expect(phase(0.639).departure == nil)
        #expect(phase(0.640).departure == 0)
        #expect(!phase(2.139).ended)
        #expect(phase(2.140).ended)
    }

    /// 보이지 않는 행은 쓰는 동안만 시계를 쉰다. 끝난 답은 보이지 않아도 출발을 마치고 접혀야 한다.
    @Test func hiddenRowRestsOnlyWhileWriting() {
        #expect(WorkLine.rests(isShown: false, finishedAt: nil))
        #expect(!WorkLine.rests(isShown: false, finishedAt: origin))
        #expect(!WorkLine.rests(isShown: true, finishedAt: nil))
        #expect(!WorkLine.rests(isShown: true, finishedAt: origin))
    }

    @Test func liveCompletionKeepsRowsThenCollapsesOnce() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        func frame(_ state: MessageState, _ seconds: Double, id: String = "reply", reduced: Bool = false) -> AnyView {
            AnyView(FlightProgressView(message: reply(state, id: id), name: "Atlas", model: h.model,
                                       clock: origin.addingTimeInterval(seconds))
                .id(id).frame(width: 360).environment(\.hejoReduceMotion, reduced))
        }
        let host = NSHostingView(rootView: frame(.streaming, -1))
        func height(_ view: AnyView) -> CGFloat {
            host.rootView = view
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let running = height(frame(.streaming, -1))
        #expect(running >= 51)
        for time in [0.0, 0.639, 0.64, 2.139] {
            #expect(height(frame(.completed, time)) == running)
        }
        let folded = height(frame(.completed, 2.14))
        #expect(folded > 0 && folded < running)
        #expect(height(frame(.completed, 3)) == folded)
        #expect(height(frame(.completed, 3, id: "history")) == folded)
        for end in [MessageState.failed, .cancelled] {
            #expect(height(frame(.streaming, 4)) == running)
            #expect(height(frame(end, 5)) == folded)
        }
        #expect(height(frame(.streaming, 6, reduced: true)) == running)
        #expect(height(frame(.completed, 7, reduced: true)) == folded)
    }

    @Test func compactAndRegularAppearance() throws {
        let (defaults, _, cleanup) = TestDefaults.make("flight-layout")
        defer { cleanup() }
        for dark in [true, false] {
            for width: CGFloat in [180, 360] {
                let view = WorkLine(message: reply(.streaming), name: "Atlas", stopRequested: false,
                                    preferences: ChatPreferences(defaults: defaults),
                                    clock: Date(timeIntervalSince1970: 1767225612))
                let host = ViewProbe.host(view, width: width, dark: dark)
                #expect(host.fittingSize.width == width)
                #expect(host.fittingSize.height == 56)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                #expect(bitmap.pixelsWide >= Int(width))
                // 번호판의 노란 면은 두 테마 모두 유지된다.
                let scale = bitmap.pixelsWide / Int(width)
                let face = try #require(bitmap.colorAt(x: 10 * scale, y: 6 * scale)?.usingColorSpace(.sRGB))
                #expect(face.redComponent > 0.9 && face.greenComponent > 0.6 && face.blueComponent < 0.45)
            }
        }
    }
}

/// 답을 기다리는 동안 작업 줄이 창을 몇 번 다시 배치하는지 센다. 걸린 시간은 재지 않는다.
@Suite(.serialized, .oneWindow) @MainActor struct WorkLineClockTests {
    private final class CountingHost: NSHostingView<AnyView> {
        private(set) var layouts = 0
        override func layout() {
            super.layout()
            layouts += 1
        }
    }

    @Test("창이 가려지면 작업 줄의 시계가 모두 쉬고, 다시 보이면 이어서 돈다")
    func coveredWindowStopsRedrawing() async throws {
        let (defaults, _, cleanup) = TestDefaults.make("workline-clock")
        defer { cleanup() }
        let activity = Activity(
            id: "run", kind: .tool, name: "web_search", label: "web_search", context: nil, state: .running, startedAt: "2026-01-01T00:00:00Z")
        let message = Message(
            id: "reply", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas", text: "", state: .streaming,
            createdAt: "2026-01-01T00:00:00Z", activities: [activity])
        var departures = 0
        func view(finishedAt: Date?) -> AnyView {
            AnyView(WorkLine(message: message, name: "Atlas", stopRequested: false, preferences: ChatPreferences(defaults: defaults),
                             finishedAt: finishedAt, onDepartureEnd: { departures += 1 })
                .environment(\.hejoReduceMotion, false))
        }
        NSApplication.shared.finishLaunching()
        let window = CoverableWindow(
            contentRect: NSRect(x: 80, y: 80, width: 360, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = CountingHost(rootView: view(finishedAt: nil))
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
        defer { RowInteraction.close(window) }
        func keepsMoving() async -> Bool {
            let start = host.layouts
            return await waitUntil { host.layouts > start + 20 }
        }

        #expect(await keepsMoving(), "보이는 동안에는 비행기가 움직인다")
        window.isCovered = true
        try await Task.sleep(for: .milliseconds(500))
        let covered = host.layouts
        try await Task.sleep(for: .seconds(2))
        // 초당 한 번짜리 시계도 돌지 않는다. 시계가 하나라도 남으면 2초에 수십 번을 넘긴다.
        #expect(host.layouts - covered <= 2, "가려진 2초 동안 \(host.layouts - covered)번 다시 배치했다")

        window.isCovered = false
        #expect(await keepsMoving(), "다시 보이면 이어서 움직인다")

        // 가려진 채 답이 끝나도 출발을 마쳐야 줄이 접힌다.
        window.isCovered = true
        try await Task.sleep(for: .milliseconds(500))
        host.rootView = view(finishedAt: .now)
        #expect(await waitUntil { departures > 0 })
    }
}

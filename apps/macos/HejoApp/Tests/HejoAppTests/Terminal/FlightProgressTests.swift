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
        #expect(WorkLine.rests(isRowVisible: false, finishedAt: nil))
        #expect(!WorkLine.rests(isRowVisible: false, finishedAt: origin))
        #expect(!WorkLine.rests(isRowVisible: true, finishedAt: nil))
        #expect(!WorkLine.rests(isRowVisible: true, finishedAt: origin))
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

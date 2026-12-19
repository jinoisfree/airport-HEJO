// 채팅 화면 레이아웃이 끝나는지(메인 스레드가 멈추지 않는지) 본다. 진행 중 답 + 허락 대기 카드가 있는 주제에서
// 한 번 멈춘 적이 있어, 시간 제한(감시 스레드)을 두고 실제 폭으로 레이아웃·실행 루프를 돌린다.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 메인 스레드가 `seconds` 안에 `finish()`를 부르지 않으면 시험 프로세스를 멈춘다(무한 레이아웃이면 시험이 끝나지 않으므로).
final class LayoutWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    init(seconds: Double, label: String) {
        Thread.detachNewThread { [self] in
            Thread.sleep(forTimeInterval: seconds)
            if !lock.withLock({ done }) { fatalError("레이아웃이 \(seconds)초 안에 끝나지 않음(메인 스레드 멈춤): \(label)") }
        }
    }

    func finish() { lock.withLock { done = true } }
}

@MainActor @Suite(.serialized) struct ChatLayoutHangTests {
    static func heldTopicHarness() async -> TerminalHarness {
        await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "시험용 요청입니다"),
                Fixture.message("msg_a1", seq: 2, text: "작업을 하는 중입니다", state: "streaming"),
            ])))
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("pend_1", topic: "topic_a")])))
        }
    }

    @Test(arguments: [true, false]) func heldTopicChatLaysOutInTime(reduceMotion: Bool) async {
        let h = await Self.heldTopicHarness()
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.messages.items.count == 2 && !m.pendingForSelectedTopic.isEmpty })
        let watchdog = LayoutWatchdog(seconds: 15, label: "ChatView reduceMotion=\(reduceMotion)")
        let root = AnyView(
            ChatView(model: m).frame(width: 520, height: 760)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, reduceMotion))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: root)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // 몇 프레임 실행 루프를 돌려 애니메이션·지연 갱신까지 거친다.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            hosting.layoutSubtreeIfNeeded()
        }
        watchdog.finish()
        window.close()
    }
}

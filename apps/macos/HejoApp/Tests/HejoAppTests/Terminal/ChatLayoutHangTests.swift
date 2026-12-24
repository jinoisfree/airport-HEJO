// 채팅 화면 레이아웃이 끝나는지(메인 스레드가 멈추지 않는지) 본다. 진행 중 답 + 허락 대기 카드가 있는 주제에서
// 한 번 멈춘 적이 있어, 시간 제한(감시 스레드)을 두고 실제 폭으로 레이아웃·실행 루프를 돌린다.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 무한 레이아웃으로 메인 액터가 멈춰도 별도 스레드가 자식 프로세스를 종료한다.
private final class LayoutWatchdog: @unchecked Sendable {
    enum Scope: Int32, Sendable {
        case layout = 124
        case child = 125
    }
    private let lock = NSLock()
    private var done = false

    init(_ scope: Scope, seconds: Double) {
        Thread.detachNewThread { [self] in
            Thread.sleep(forTimeInterval: seconds)
            if !lock.withLock({ done }) {
                // 진단 출력도 막힐 수 있으므로 종료 코드로 감시 범위를 구분한다.
                _exit(scope.rawValue)
            }
        }
    }

    func finish() { lock.withLock { done = true } }

    // 메인 액터 진입 전에 시작해 창 닫기와 대역 정리까지 감시한다.
    // 준비 대기 세 번(각 20초), 레이아웃 15초와 진입·정리 15초를 합친 상한이다.
    static func runChild(seconds: Double = 90, _ body: @MainActor @Sendable () async throws -> Void) async rethrows {
        let watchdog = LayoutWatchdog(.child, seconds: seconds)
        defer { watchdog.finish() }
        try await body()
    }
}

@Suite(.serialized) struct ChatLayoutHangTests {
    // 같은 프로세스의 다른 시험이 메인 액터를 점유하면 매 프레임 재개 대기가 누적된다.
    // 설정마다 전용 실행 루프에서 첫 배치와 20프레임 전체를 한 번의 15초 제한으로 검사한다.
    @Test func heldTopicChatWithReducedMotion() async {
        await #expect(processExitsWith: .success) {
            try await LayoutWatchdog.runChild {
                try await ChatLayoutHangTests.heldTopicChatLaysOutInTime(reduceMotion: true)
            }
        }
    }

    @Test func heldTopicChatWithMotion() async {
        await #expect(processExitsWith: .success) {
            try await LayoutWatchdog.runChild {
                try await ChatLayoutHangTests.heldTopicChatLaysOutInTime(reduceMotion: false)
            }
        }
    }

    @Test func watchdogStopsBlockedMainThread() async {
        await #expect(processExitsWith: .exitCode(LayoutWatchdog.Scope.layout.rawValue)) {
            await LayoutWatchdog.runChild {
                let watchdog = LayoutWatchdog(.layout, seconds: 0.1)
                // 감시가 고장 나면 정상 종료해 기대한 종료 코드와 달라진다.
                ChatLayoutHangTests.blockMainThread()
                watchdog.finish()
            }
        }
    }

    @Test func watchdogStopsBlockedChildOutsideLayout() async {
        await #expect(processExitsWith: .exitCode(LayoutWatchdog.Scope.child.rawValue)) {
            await LayoutWatchdog.runChild(seconds: 0.1) {
                // 레이아웃 감시가 없는 준비 단계의 교착을 재현한다.
                ChatLayoutHangTests.blockMainThread()
            }
        }
    }

    @MainActor private static func blockMainThread() {
        _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 3)
    }

    @MainActor static func heldTopicHarness() async -> TerminalHarness {
        await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "시험용 요청입니다"),
                Fixture.message("msg_a1", seq: 2, text: "작업을 하는 중입니다", state: "streaming"),
            ])))
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("pend_1", topic: "topic_a")])))
        }
    }

    @MainActor private static func heldTopicChatLaysOutInTime(reduceMotion: Bool) async throws {
        let h = await Self.heldTopicHarness()
        defer { h.cleanup() }
        let m = h.model
        try #require(await waitUntil { m.messages.items.count == 2 && !m.pendingForSelectedTopic.isEmpty })
        let watchdog = LayoutWatchdog(.layout, seconds: 15)
        let root = AnyView(
            ChatView(model: m).frame(width: 520, height: 760)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, reduceMotion).memoryPhotos())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: root)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // 몇 프레임 실행 루프를 돌려 애니메이션·지연 갱신까지 거친다.
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            hosting.layoutSubtreeIfNeeded()
        }
        watchdog.finish()
    }
}

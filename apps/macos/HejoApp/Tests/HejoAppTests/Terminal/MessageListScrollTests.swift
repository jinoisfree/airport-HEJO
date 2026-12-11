// HEJO v1 10단계 보완 2(갈래 D, S16). 실패한 직원 답 아래 '다시 시도'(H7, AX id `message.retry`)가 주제를 열자마자 보이는가.
// AX 스모크와 같은 모양(메시지 105개 = 두 페이지, 마지막 근처 seq 104 실패 답 + 실패한 전달)을 실제 창(NSWindow 1280×768)에 띄우고
// 이 프로세스의 AX 트리에서 `message.retry`를 센다. 원인은 목록이 맨 아래로 내려가지 않고 위쪽(과거) 페이지를 먼저 불러 위에 묶이던 것이다.
import AppKit
import ApplicationServices
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized) @MainActor struct MessageListScrollTests {
    static let failedSeq = 104

    /// 스모크 seed_copy 와 같은 모양: 첫 페이지(최신 100개, seq 6…105, 위로 더 있음) + 위쪽 페이지(seq 1…5).
    static func installCopyTopic(_ server: MockHejoServer) {
        func message(_ seq: Int) -> String {
            let user = seq % 2 == 1
            return Fixture.message(
                "m\(seq)", topic: "topic_b", seq: seq, user: user, text: "복사 시험 \(user ? "질문" : "답") \(seq)",
                state: seq == failedSeq ? "failed" : (seq == 12 ? "cancelled" : "completed"))
        }
        let older = Fixture.page((1...5).map(message))
        let latest = Fixture.page((6...105).map(message), before: "cur_old")
        server.plugin("GET", "/topics/topic_b/messages") { request in .ok(request.query["before"] == "cur_old" ? older : latest) }
    }

    private func show(_ model: TerminalModel) -> NSWindow {
        NSApplication.shared.finishLaunching()   // 앱 시작 전에는 이 프로세스의 AX 트리가 만들어지지 않는다
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalRootView(model: model))
        window.orderFront(nil)
        return window
    }

    /// 메시지 목록 스크롤 뷰(내용이 창보다 훨씬 긴 것).
    private static func messageScrollView(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 2000 { return scroll }
        for child in view.subviews { if let found = messageScrollView(child) { return found } }
        return nil
    }

    /// 스크롤 위치(0 = 맨 위, 1 = 맨 아래). 목록을 못 찾으면 nil.
    private static func scrollFraction(_ window: NSWindow) -> CGFloat? {
        guard let scroll = messageScrollView(window.contentView), let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        let room = document.frame.height - visible.height
        guard room > 0 else { return 1 }
        let top = document.isFlipped ? visible.minY : document.frame.height - visible.maxY
        return top / room
    }

    /// 이 프로세스 AX 트리에서 AXIdentifier 가 `id`인 요소 수. AX 를 쓸 수 없으면 nil.
    private static func axCount(_ id: String) -> Int? {
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        guard let windows = attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as String) as? [AXUIElement] else { return nil }
        var count = 0
        func walk(_ element: AXUIElement, _ depth: Int) {
            if attribute(element, kAXIdentifierAttribute as String) as? String == id { count += 1 }
            guard depth < 60 else { return }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        for window in windows { walk(window, 0) }
        return count
    }

    private func openCopyTopic(_ h: TerminalHarness, _ window: NSWindow) async {
        try? await Task.sleep(for: .milliseconds(300))
        await h.model.perform(.selectTopic("topic_b"))
        let m = h.model
        _ = await waitUntil { m.messages.hasLoadedInitialPage && m.messages.items.count >= 100 }
        // 맨 아래로 정착할 때까지(게으른 목록 높이 보정 포함).
        _ = await waitUntil(timeout: .seconds(5)) { (Self.scrollFraction(window) ?? 0) > 0.98 }
        try? await Task.sleep(for: .milliseconds(300))
    }

    // S16: 주제를 열면 맨 아래로 내려가고, 위쪽 페이지를 먼저 부르지 않으며, 실패 답 아래 '다시 시도'가 AX 에 하나 보인다(정상 답엔 없음).
    @Test func s16_openingTopicScrollsToBottomAndShowsRetryOnFailedReplyOnly() async throws {
        let h = await TerminalHarness.make { Self.installCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        await openCopyTopic(h, window)

        let fraction = try #require(Self.scrollFraction(window), "메시지 목록 스크롤 뷰를 찾지 못했다")
        #expect(fraction > 0.98, "주제를 열었을 때 스크롤 위치 \(fraction)(맨 아래 = 1)")
        // 정착 전 맨 위 행들이 과거 페이지를 부르지 않았다(맨 아래에 있으니 위쪽 페이지 요청 0).
        #expect(h.server.sent("GET", "/topics/topic_b/messages").filter { $0.query["before"] == "cur_old" }.isEmpty)
        #expect(h.model.messages.items.first?.seq == 6)
        if let retries = Self.axCount("message.retry") {
            // 화면에 보이는 정상 답(완료)들에는 버튼이 없고, 실패 답 하나에만 있다.
            #expect(retries == 1, "'다시 시도' 버튼 수 \(retries)")
        } else {
            // 손쉬운 사용 권한이 없는 실행 환경: 스크롤 위치만 확인한다(버튼 자체는 AX 스모크 S16 이 확인).
            print("MessageListScrollTests: AX 트리를 읽지 못해 스크롤 위치만 확인했다(AXIsProcessTrusted=\(AXIsProcessTrusted()))")
        }
    }

    // S16: 설정을 끄면 실패 답 아래 '다시 시도'가 사라지고, 다시 켜면 돌아온다.
    @Test func s16_turningSettingOffHidesRetry() async throws {
        let h = await TerminalHarness.make { Self.installCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        await openCopyTopic(h, window)
        guard Self.axCount("message.retry") != nil else { print("MessageListScrollTests: AX 트리를 읽지 못해 건너뜀"); return }
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry") == 1 })
        h.change(ChatPreferences.Keys.messageButtons, to: false)
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry") == 0 })
        h.change(ChatPreferences.Keys.messageButtons, to: true)
        #expect(await waitUntil(timeout: .seconds(5)) { Self.axCount("message.retry") == 1 })
    }

    // H3 유지: 정착 뒤 사용자가 맨 위로 올리면 위쪽(과거) 페이지를 그때 불러 앞에 붙인다.
    @Test func h3_scrollingToTopAfterSettlingStillLoadsOlderPage() async throws {
        let h = await TerminalHarness.make { Self.installCopyTopic($0) }
        defer { h.cleanup() }
        let window = show(h.model)
        defer { window.orderOut(nil); window.contentView = nil }
        await openCopyTopic(h, window)
        let scroll = try #require(Self.messageScrollView(window.contentView))
        let m = h.model
        for _ in 0..<20 where m.messages.items.first?.seq != 1 {
            let document = scroll.documentView!
            let top = document.isFlipped ? NSPoint.zero : NSPoint(x: 0, y: document.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: top)
            scroll.reflectScrolledClipView(scroll.contentView)
            try? await Task.sleep(for: .milliseconds(150))
        }
        #expect(await waitUntil(timeout: .seconds(5)) { m.messages.items.first?.seq == 1 })
        #expect(h.server.sent("GET", "/topics/topic_b/messages").filter { $0.query["before"] == "cur_old" }.count == 1)
    }

    // 정착 규칙(순수 함수).
    @Test func scrollPolicyWaitsForTheInitialPageThenSettles() {
        #expect(!MessageScrollPolicy.shouldSettle(topicID: "t1", settledTopicID: nil, hasLoadedInitialPage: false))
        #expect(MessageScrollPolicy.shouldSettle(topicID: "t1", settledTopicID: nil, hasLoadedInitialPage: true))
        #expect(MessageScrollPolicy.shouldSettle(topicID: "t2", settledTopicID: "t1", hasLoadedInitialPage: true))
        #expect(!MessageScrollPolicy.shouldSettle(topicID: "t1", settledTopicID: "t1", hasLoadedInitialPage: true))
        #expect(!MessageScrollPolicy.forwardsRowAppearance(topicID: "t2", settledTopicID: "t1"))
        #expect(MessageScrollPolicy.forwardsRowAppearance(topicID: "t1", settledTopicID: "t1"))
        #expect(!MessageScrollPolicy.keepsPositionOnPrepend(topicID: "t1", settledTopicID: nil, previousFirstID: "m6"))
        #expect(!MessageScrollPolicy.keepsPositionOnPrepend(topicID: "t1", settledTopicID: "t1", previousFirstID: nil))
        #expect(MessageScrollPolicy.keepsPositionOnPrepend(topicID: "t1", settledTopicID: "t1", previousFirstID: "m6"))
    }
}

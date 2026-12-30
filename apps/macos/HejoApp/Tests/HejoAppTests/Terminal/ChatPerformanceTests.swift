// 가짜 서버와 실제 창을 쓰는 수동 성능 측정. 다른 창 시험 없이 이 묶음만 단독 실행한다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct ChatPerformanceTests {
    private func memoryMiB() throws -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        try #require(result == KERN_SUCCESS)
        return Double(info.resident_size) / 1_048_576
    }

    // 같은 창의 연속 구간을 비교한다. 메인 스레드 CPU에는 시험 코드가, RSS에는 시험 프로세스 전체가 포함된다.
    private let probe = AnswerRevealProbe()
    private let counter = LayoutCounter()

    /// 창이 내용을 다시 배치한 횟수. 컴퓨터가 바빠도 CPU 시간보다 덜 흔들린다.
    private final class LayoutCounter { var count = 0 }

    private final class CountingHost: NSHostingView<AnyView> {
        var counter: LayoutCounter?
        override func layout() {
            super.layout()
            counter?.count += 1
        }
    }

    private func measure(_ label: String, _ run: () async throws -> Void) async throws {
        let before = try memoryMiB()
        let frames = probe.records.count, layouts = counter.count
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let wall = ContinuousClock.now
        try await run()
        try await Task.sleep(for: .milliseconds(500))
        let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
        let after = try memoryMiB()
        print("PERF \(label) main=\(Int(ms))ms layouts=\(counter.count - layouts) answer=\(probe.records.count - frames) rss=\(Int(before))->\(Int(after))MiB wall=\(ContinuousClock.now - wall)")
    }

    /// 실제 창(`TerminalWindowController`)처럼 내용이 창 크기를 정하지 않게 띄운다. 기본값이면 앱에 없는 창 크기 계산이 수치에 섞인다.
    private func put<V: View>(_ view: V, in window: NSWindow) {
        let hosting = CountingHost(rootView: AnyView(view))
        hosting.counter = counter
        hosting.sizingOptions = []
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
    }

    /// 실제 앱처럼 AppKit 이벤트 루프 안에서 잰다. 이 루프가 없으면 창이 가려진 것으로 보고되고, 움직이는 그림이 하나라도 있으면
    /// SwiftUI가 화면 주기를 기다리지 않고 쉼 없이 배치해 메인 스레드가 꽉 찬 것처럼 나온다.
    private func startAppLoop() async throws {
        NSApplication.shared.finishLaunching()
        NSApp.setActivationPolicy(.accessory)
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.run() } }
        try #require(await waitUntil { NSApp.isRunning })
    }

    private func stopAppLoop() {
        guard NSApp.isRunning else { return }
        NSApp.stop(nil)
        // 멈춤은 다음 이벤트를 처리한 뒤에야 듣는다.
        if let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: true)
        }
    }

    private func list(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1500 { return scroll }
        for child in view.subviews { if let found = list(child) { return found } }
        return nil
    }

    private func scroll(_ window: NSWindow, fromBottom: Bool) async throws {
        let scroll = try #require(list(window.contentView))
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        let start = clip.bounds.minY
        let direction: CGFloat = document.isFlipped == fromBottom ? -1 : 1
        for _ in 0..<60 {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + direction * 60))
            scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(16))
        }
        #expect(abs(clip.bounds.minY - start) > 1000)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_CHAT_PERF"] == "1"))
    func chatAndControlRoom() async throws {
        let count = 120
        let h = await TerminalHarness.make { server in
            let messages = (1...count).map { n in
                Fixture.message("m\(n)", seq: n, user: n % 2 == 1,
                    text: "진행 기록 \(n). **완료한 일**과 다음 순서를 자세하게 정리합니다. " + String(repeating: "대화 내용입니다. ", count: 12))
            }
            server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page(messages)))
            MessageFollowScrollTests.installRunningTopic(server, shortTail: true)
            ControlRoomScene.install(server)
            let topics = (1...count).map { n in
                Fixture.topic("t\(n)", project: ControlRoomScene.projectID, title: "업무 \(n) 진행 상황", no: n, recipient: "default")
            }
            server.plugin("GET", "/projects/\(ControlRoomScene.projectID)/topics", .ok(Fixture.page(topics, counts: #"{"all":120,"active":0,"done":120}"#)))
            server.plugin("GET", "/topics/t1/messages", .ok(Fixture.page([])))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        let palette = TerminalPalette.make(isDark: true)
        try await startAppLoop()
        defer { stopAppLoop() }
        let window = RowInteraction.show(Color.clear, size: CGSize(width: 520, height: 700))
        window.level = .floating
        window.orderFrontRegardless()
        put(ChatView(model: model).environment(\.palette, palette).environment(\.answerRevealProbe, probe).memoryPhotos(), in: window)
        defer { RowInteraction.close(window) }
        try await Task.sleep(for: .seconds(1))
        try #require(model.messages.items.count == count)
        try #require(await waitUntil { window.occlusionState.contains(.visible) }, "창이 화면에 보이지 않으면 실제 앱의 수치가 아니다")
        try await measure("scroll") { try await scroll(window, fromBottom: true) }
        try await measure("switch") {
            for id in ["topic_b", "topic_a", "topic_b"] {
                await model.perform(.selectTopic(id))
                try #require(await waitUntil { model.messages.items.last?.topicID == id })
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        func deltas(_ offset: Int) async throws {
            let before = try #require(model.messages.items.last?.text.count)
            for n in offset..<(offset + 30) {
                let data = #"{"topic_id":"topic_b","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(n),"text":"가"}"#
                h.server.emit("message.delta", id: "delta-\(n)", data: data)
                try #require(await waitUntil { model.messages.items.last?.text.count == before + n - offset + 1 })
                try await Task.sleep(for: .milliseconds(32))
            }
        }
        try await measure("wait") { try await Task.sleep(for: .seconds(3)) }
        try await measure("stream") { try await deltas(0) }
        try await measure("tools") {
            for n in 1...50 {
                let activity = Fixture.activity("act_\(n)", name: "web_search", context: "검색 \(n)")
                h.server.emit("message.activity", id: "act-\(n)", data: EventJSON.activity(topic: "topic_b", message: "msg_run", activity))
                try #require(await waitUntil { model.messages.items.last?.activities.count == n })
                try await Task.sleep(for: .milliseconds(32))
            }
        }
        try await measure("stream50") { try await deltas(30) }
        let running = Fixture.activity("act_run", name: "web_search", context: "검색", state: "running", ended: nil)
        h.server.emit("message.activity", id: "act-run", data: EventJSON.activity(topic: "topic_b", message: "msg_run", running))
        try #require(await waitUntil { model.messages.items.last?.activities.last?.state == .running })
        try await Task.sleep(for: .seconds(1))
        try await measure("wait-tool") { try await Task.sleep(for: .seconds(3)) }
        window.orderOut(nil)
        try #require(await waitUntil { !window.occlusionState.contains(.visible) })
        try await Task.sleep(for: .seconds(1))
        try await measure("wait-hidden") { try await Task.sleep(for: .seconds(3)) }
        window.orderFrontRegardless()
        try #require(await model.enterHead())
        try #require(await waitUntil { model.displayedTopics.count == count })
        put(CenterView(model: model).environment(\.palette, palette).memoryPhotos(), in: window)
        try await Task.sleep(for: .seconds(1))
        try await measure("board") { try await scroll(window, fromBottom: false) }
    }
}

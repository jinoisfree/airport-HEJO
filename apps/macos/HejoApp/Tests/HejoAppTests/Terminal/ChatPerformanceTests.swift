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

    /// heap은 이 시험 프로세스만 읽는다. 전체 클래스 목록은 저장하지 않는다.
    private func sources() throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
        process.arguments = ["-q", String(getpid())]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        let line = try #require(lines.first { $0.contains("dispatch_source_t") })
        return try #require(Int(line.split(separator: " ")[0]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_IDLE"] != nil))
    func idleWindow() async throws {
        let mode = ProcessInfo.processInfo.environment["HEJO_IDLE"]
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        try await startAppLoop()
        defer { stopAppLoop() }
        let window = RowInteraction.show(Color.clear, size: CGSize(width: 1280, height: 800))
        defer { RowInteraction.close(window) }
        window.level = .floating
        window.orderFrontRegardless()
        let office = OfficeRenderProbe()
        let belt = BeltRuntime()
        let palette = TerminalPalette.make(isDark: true)
        if mode == "probe" {
            for name in ["blank", "belt", "runway", "office", "periodic", "gate", "explicit", "sleep", "pet", "reconnect"] {
                switch name {
                case "belt": put(MovingBeltView(model: h.model, runtime: belt).frame(width: 28).environment(\.palette, palette), in: window)
                case "runway": put(RunwaySceneView(stage: h.model.runway).frame(height: 100), in: window)
                case "office": put(ControlRoomBox(model: h.model).frame(width: 216).environment(\.palette, palette), in: window)
                case "periodic": put(TimelineView(.periodic(from: .now, by: 1)) { Text($0.date.description) }, in: window)
                case "gate": put(TimelineView(GateClock.running) { Text($0.date.description) }, in: window)
                case "sleep": put(Color.clear.task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) } }, in: window)
                case "explicit":
                    let dates = (0...400).map { Date.now.addingTimeInterval(Double($0) / 20) }
                    put(TimelineView(.explicit(dates)) { Text($0.date.description) }, in: window)
                case "pet":
                    let pet = PetView(atlas: sharedPetAtlas)
                    pet.placement = PetPlacement(globalSprite: CGRect(x: 10, y: 20, width: 192, height: 208),
                                                 globalBubble: CGRect(x: 0, y: 240, width: 231, height: 56))
                    window.contentView = pet
                default: put(Color.clear, in: window)
                }
                try await Task.sleep(for: .seconds(2))
                let before = try sources()
                try await measure(name) {
                    for _ in 0..<10 {
                        if name == "reconnect", h.model.eventStream == .live { h.server.endEventStream() }
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                print("HEAP \(name) \(before) -> \(try sources())")
            }
            return
        }
        put(TerminalRootView(model: h.model).environment(\.officeRenderProbe, office), in: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(3))
        func beltRuntime(_ view: NSView?) -> BeltRuntime? {
            if let control = view as? BeltControlView { return control.runtime }
            for child in view?.subviews ?? [] {
                if let runtime = beltRuntime(child) { return runtime }
            }
            return nil
        }
        let runtime = try #require(beltRuntime(window.contentView))
        for scene in ["front", "inactive", "hidden"] {
            if scene == "inactive" { NSApp.deactivate() }
            if scene == "hidden" { window.orderOut(nil) }
            try await Task.sleep(for: .seconds(1))
            let ticks = office.count(.tick)
            let steps = h.model.runway.stepCount
            let people = runtime.steppedFrames
            let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            try await measure(scene) { try await Task.sleep(for: .seconds(5)) }
            let cpu = (clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1_000_000
            print("IDLE \(scene) cpuMS=\(cpu) active=\(NSApp.isActive) shown=\(window.occlusionState.contains(.visible)) ticks=\(office.count(.tick) - ticks)")
            print("MOTION \(scene) runway=\(h.model.runway.stepCount - steps) belt=\(runtime.steppedFrames - people)")
            if scene == "hidden" {
                #expect(office.count(.tick) == ticks)
                #expect(h.model.runway.stepCount == steps)
                #expect(runtime.steppedFrames == people)
            } else {
                #expect(window.occlusionState.contains(.visible))
                #expect(office.count(.tick) > ticks)
                #expect(h.model.runway.stepCount > steps)
                #expect(runtime.steppedFrames > people)
            }
        }
        let resumed = (office.count(.tick), h.model.runway.stepCount, runtime.steppedFrames)
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(3))
        #expect(office.count(.tick) > resumed.0)
        #expect(h.model.runway.stepCount > resumed.1)
        #expect(runtime.steppedFrames > resumed.2)
        let initial = try sources()
        print("HEAP initial \(initial)")
        for step in 1...(mode == "long" ? 6 : 1) {
            try await measure("soak") { try await Task.sleep(for: .seconds(mode == "long" ? 301 : 15)) }
            let current = try sources()
            print("HEAP \(step) \(current)")
            #expect(current <= initial + 8)
        }
    }
}

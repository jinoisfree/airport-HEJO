import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct SubtaskBoardTests {
    func tasks(_ states: [String]) throws -> TopicSubtasks {
        let names = ["화면 구성", "입력 검증", "목록에서 선택한 항목과 스크롤 위치를 유지하는지 확인", "접근성 점검", "배포 준비"]
        let items = states.enumerated().map { i, state in
            ["id": String(i), "title": names[i % names.count], "state": state, "phase": "reviewing",
             "model": "Opus 5.6", "reasoning": "medium"]
        }
        let data = try JSONSerialization.data(withJSONObject: ["revision": states.joined(), "items": items])
        return try JSONDecoder().decode(TopicSubtasks.self, from: data)
    }

    @Test func expansion() throws {
        let running = try tasks(["working","waiting"])
        let both = try tasks(["working","working"])
        let done = try tasks(["done","done"])
        var fold = SubtaskFold(running)
        #expect(fold.open)
        fold.toggle()
        fold.update(both)
        #expect(!fold.open)
        fold.update(done)
        fold.update(running)
        #expect(fold.open)
        fold.update(done)
        #expect(!fold.open)
        fold.toggle()
        fold.update(done)
        #expect(fold.open)
        #expect(running.items[0].detail == "검증 중")
        #expect(running.items[0].modelLabel(narrow: true) == "Opus 5.6 M")
    }

    @Test func pathAndPulse() {
        let cache = FlightPathCache()
        let long = cache.paths(width: 300, height: 370)
        #expect(long.outline.boundingRect.maxY == 368)
        #expect(abs(long.landing.at(long.landing.length).y - 366) < 0.01)
        #expect(cache.paths(width: 300).outline.boundingRect.maxY == 38)
        let hit = BranchPulse(seconds: 0.71, index: 1)
        #expect(hit.light == 1 && hit.intensity == 1)
        #expect(BranchPulse(seconds: 0.71 - 0.1, index: 1).light < 1)
        #expect(BranchPulse(seconds: 1.1, index: 1).intensity < 1)
    }
}

extension SubtaskBoardTests {
    private func sample(_ states: [String], pinned: Bool = false) throws -> DepartureRow {
        let done = states == Array(repeating: "done", count: states.count) && !states.isEmpty
        var topic = Topic(id: "t", projectID: "p", title: "출발 안내판 개선", flightNo: 98, flightCode: "HJ098",
                          status: done ? .departed : .boarding, createdAt: "", updatedAt: "")
        if pinned { topic.pinOrder = 1 }
        if !states.isEmpty { topic.subtasks = try tasks(states) }
        return DepartureRow(topic: topic, isSelected: true,
                            playing: done ? nil : .init(scene: .working, craft: .liner, startedAt: Date.timeIntervalSinceReferenceDate),
                            fold: topic.subtasks.map(SubtaskFold.init))
    }

    @Test func childClickKeepsConversationAndDisclosureIsSeparate() async throws {
        let data = try JSONEncoder().encode(tasks(["working"]))
        let row = String(Fixture.topic("topic_b", title: "작업", no: 2, status: "BOARDING").dropLast())
            + ",\"subtasks\":" + String(decoding: data, as: UTF8.self) + "}"
        let harness = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "대화", no: 1), row], counts: Fixture.counts)))
        }
        let model = harness.model
        defer { model.shutdown(); harness.cleanup() }
        try #require(model.selectedTopicID == "topic_a")
        let window = RowInteraction.show(DeparturesBoard(model: model).memoryPhotos(), size: CGSize(width: 460, height: 360))
        defer { RowInteraction.close(window) }
        func node(_ prefix: String) -> AXNode? {
            RowInteraction.nodes(window).first { ($0.label ?? $0.value ?? "").hasPrefix(prefix) }
        }
        try #require(await waitUntil { node("화면 구성, 검증 중, Opus 5.6 medium") != nil })
        await RowInteraction.click(window, try #require(node("화면 구성")))
        #expect(model.selectedTopicID == "topic_a")
        await RowInteraction.click(window, try #require(node("하위 작업 접기")))
        #expect(await waitUntil { node("하위 작업 펼치기") != nil && node("화면 구성") == nil })
        #expect(model.selectedTopicID == "topic_a")
        await RowInteraction.click(window, try #require(node("HJ002 작업")))
        #expect(await waitUntil { model.selectedTopicID == "topic_b" })
    }

    private func instructedRow(_ base: DepartureRow) -> DepartureRow {
        var row = base
        row.playing?.startedAt = 0
        row.instructions.unread["3"] = InstructionNotice(stamp: Date(), start: 0)
        return row
    }

    @Test func examples() throws {
        guard let path = ProcessInfo.processInfo.environment["HEJO_SHOTS"] else { return }
        func save(_ name: String, _ content: some View) throws {
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let pixels = try #require(RGBAImage(image))
            var placeholders = 0
            for y in stride(from: 0, to: pixels.height, by: 10) {
                for x in stride(from: 0, to: pixels.width, by: 10) {
                    if RGBAImage.close(pixels.rgb(x, y), 0xFFCC00, tolerance: 12) { placeholders += 1 }
                }
            }
            try #require(placeholders < pixels.width * pixels.height / 2000, "ImageRenderer 대체 그림: \(name)")
            if name == "blocked" {
                let red = (0..<pixels.height).contains { y in
                    (0..<pixels.width).contains { x in RGBAImage.close(pixels.rgb(x, y), 0xFF7B72, tolerance: 10) }
                }
                try #require(red, "막힌 작업의 빨간 표시")
            }
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        let working = ["done", "working", "working", "working", "waiting"]
        for (name, states, width) in [
            ("working", working, 419), ("blocked", ["done", "blocked", "working", "waiting", "waiting"], 419),
            ("done", Array(repeating: "done", count: 5), 419), ("eleven", Array(repeating: "working", count: 11), 419),
            ("narrow", working, 320), ("light", working, 419), ("one", ["working"], 320), ("large", working, 320)
        ] {
            let palette = TerminalPalette.make(isDark: name != "light")
            var row = try sample(states)
            row.playing?.startedAt = 0
            var neighbor = row.topic
            neighbor.subtasks = nil
            neighbor.flightNo = 86
            neighbor.flightCode = "HJ086"
            neighbor.title = "프로젝트 일정 확인"
            neighbor.status = .departed
            let view = VStack(spacing: 5) {
                row.environment(\.boardFrameTime, 0.71)
                DepartureRow(topic: neighbor, isSelected: false)
            }
            .frame(width: CGFloat(width)).padding(12)
            .background(TerminalPalette.boardBackground, in: RoundedRectangle(cornerRadius: 12))
            .padding(12).background(palette.background)
            .environment(\.palette, palette)
            .environment(\.colorScheme, name == "light" ? .light : .dark)
            .environment(\.dynamicTypeSize, name == "large" ? .accessibility2 : .large)
            .environment(\.hejoReduceMotion, false)
            try save(name, view)
        }
        let phases: [(String, Double)] = [("출발", 0.23), ("도착", 1.10), ("3초", 3.9), ("6초", 6.9), ("끝", 9.1)]
        for dark in [true, false] {
            let palette = TerminalPalette.make(isDark: dark)
            for width in [419, 320] {
                let base = try sample(["working", "working", "working", "working", "waiting"])
                let sequence = VStack(alignment: .leading, spacing: 12) {
                    ForEach(phases, id: \.0) { phase in
                        HStack {
                            Text(phase.0).font(.system(size: 12)).foregroundStyle(palette.ink).frame(width: 30)
                            instructedRow(base)
                                .environment(\.boardFrameTime, phase.1)
                                .frame(width: CGFloat(width)).padding(10)
                                .background(TerminalPalette.boardBackground, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding().background(palette.background).environment(\.palette, palette)
                .environment(\.colorScheme, dark ? .dark : .light).environment(\.hejoReduceMotion, false)
                try save("instruction-\(dark ? "dark" : "light")-\(width)", sequence)
            }
        }
        var landing = try sample(working, pinned: true)
        landing.playing = WaitingFlightPlaying(scene: .landing, craft: .liner, startedAt: 0)
        try save("landing-pinned", landing.frame(width: 419).padding(12)
            .background(TerminalPalette.boardBackground)
            .environment(\.boardFrameTime, 1.6).environment(\.hejoReduceMotion, false))
        try save("motion", HStack(spacing: 8) {
            ForEach(0..<9) { i in
                VStack {
                    SubtaskBoard.lights([0,1,2,3,4], line: 30, seconds: Double(i - 2) * 0.355)
                        .frame(width: 48, height: 150)
                        .background { SubtaskBoard.tracks(count: 5, line: 30) }
                    Text(String(format: "%.2f", Double(i) * 0.355)).font(.system(size: 10))
                }
            }
        }.padding().foregroundStyle(Color.white).background(TerminalPalette.boardBackground))
    }

    @Test func visibleCPU() async throws {
        guard ProcessInfo.processInfo.environment["HEJO_TASK_CPU"] == "1" else { return }
        NSApplication.shared.finishLaunching()
        let window = CoverableWindow(contentRect: NSRect(x: 12, y: 40, width: 443, height: 420),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for count in [0, 11, 11, 0] {
            let row = try sample(Array(repeating: "working", count: count))
            let host = NSHostingView(rootView: row.frame(width: 419).padding(12)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(TerminalPalette.boardBackground).environment(\.hejoReduceMotion, false))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .seconds(1))
            func surfaces(_ view: NSView) -> [SceneCanvas.Surface] {
                if let surface = view as? SceneCanvas.Surface { return [surface] }
                return view.subviews.flatMap { surfaces($0) }
            }
            let layers = surfaces(host)
            try #require(layers.count >= (count > 0 ? 2 : 1))
            func pictures() -> [AnyObject] {
                layers.compactMap { $0.layer?.contents as AnyObject? }
            }
            let before = pictures()
            let start = Date(), cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            try await Task.sleep(for: .seconds(6))
            let percent = 100 * Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e9 / Date().timeIntervalSince(start)
            let after = pictures()
            let updated = before.count == layers.count && after.count == layers.count &&
                zip(before, after).allSatisfy { $0 !== $1 }
            print("SUBTASK CPU", count, percent, "updated", updated, "layers", layers.count)
            // 화면이 잠겨 표시 시계가 오지 않아도 동일한 180프레임의 실제 그리기 비용을 비교한다.
            let begin = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            for _ in 0..<180 {
                autoreleasepool { layers.forEach { $0.updateLayer() } }
            }
            let milliseconds = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - begin) / 1e6
            print("SUBTASK DRAW MS", count, milliseconds)
            let drawn = pictures()
            #expect(drawn.count == layers.count)
            #expect(zip(after, drawn).allSatisfy { $0 !== $1 })
            window.isCovered = true
            layers.forEach { $0.updateLayer() }
            #expect(zip(drawn, pictures()).allSatisfy { $0 === $1 })
            window.isCovered = false
        }
    }
}

extension SubtaskBoardTests {
    func instructed(_ stamps: [String?], waiting: Bool = false, numbers: [String?] = []) throws -> TopicSubtasks {
        var items: [[String: String]] = []
        for (index, stamp) in stamps.enumerated() {
            var item = ["id": String(index), "title": ["파일 붙이기", "웹 입력창", "맥 입력창", "먼저 읽기", "일정 확인"][index],
                        "state": waiting ? "waiting" : "working", "model": "Opus 5.6", "reasoning": "medium"]
            item["instructed_at"] = stamp
            if numbers.indices.contains(index) { item["instruction_id"] = numbers[index] }
            items.append(item)
        }
        let data = try JSONSerialization.data(withJSONObject: ["revision": "v", "items": items])
        return try JSONDecoder().decode(TopicSubtasks.self, from: data)
    }

    @Test func instructionWatermark() throws {
        let old = "2026-12-31T02:01:00Z", fresh = "2026-12-31T02:01:01.350Z"
        var inbox = InstructionInbox()
        inbox.receive(try instructed([old, nil], waiting: true), animate: false, now: 1)
        #expect(inbox.unread.isEmpty)
        inbox.receive(try instructed([fresh, fresh, fresh]), animate: true, now: 2)
        #expect(inbox.unread.count == 3)
        #expect(inbox.unread["0"]?.start == 2)
        inbox.receive(try instructed([old, fresh, fresh]), animate: true, now: 3)
        #expect(inbox.unread["0"]?.start == 2)
        inbox.receive(try instructed([fresh, fresh, fresh]), animate: true, now: 4)
        #expect(inbox.unread["0"]?.start == 2)
        let previous = try #require(inbox.unread["0"])
        inbox.receive(try instructed(["2026-12-31T02:01:02Z", nil, nil]), animate: true, now: 5)
        inbox.read("0", notice: previous)
        #expect(inbox.unread["0"]?.start == 5)
        inbox.read("0", notice: try #require(inbox.unread["0"]))
        inbox.receive(try instructed(["2026-12-31T02:01:02Z", nil, nil]), animate: true, now: 6)
        #expect(inbox.unread["0"] == nil)
        #expect(InstructionLight.glow(after: 3) == 1)
        #expect(InstructionLight.glow(after: 6) < 1 && InstructionLight.glow(after: 6) > 0)
        #expect(InstructionLight.glow(after: 8) == 0)
    }

    @Test func sameTimeOnPreviouslyShownBranchesDoesNotCollapse() throws {
        let timestamp = "2026-12-31T02:01:00Z"
        var inbox = InstructionInbox()
        inbox.receive(try instructed([timestamp]), animate: false, now: 1)
        inbox.receive(try instructed([timestamp, nil]), animate: true, now: 2)
        let after = try instructed([timestamp, timestamp])
        inbox.receive(after, animate: true, now: 3)
        let notice = try #require(inbox.unread["1"])
        #expect(inbox.unread.keys.sorted() == ["1"])
        #expect(notice.start == 3)
        inbox.read("1", notice: notice)
        inbox.receive(after, animate: true, now: 4)
        #expect(inbox.unread.isEmpty)
    }

    @Test func sameTimeOnOneBranchUsesIdentityAcrossReconnectAndRead() throws {
        let timestamp = "2026-12-31T02:01:00Z"
        let memory = SubtaskBoardMemory()
        memory.attach(server: "same", user: "owner")
        var topic = Topic(id: "topic", projectID: "example", title: "갈래", flightNo: 1, flightCode: "HJ001",
                          status: .boarding, createdAt: timestamp, updatedAt: timestamp)
        func send(_ number: String, event: String) throws {
            topic.subtasks = try instructed([timestamp], numbers: [number])
            memory.accept(topic, eventID: event)
        }
        try send("ins_baseline", event: "event-1")
        try send("ins_first", event: "event-2")
        let previousReceipt = try #require(memory.inboxes["topic"]?.unread["0"])
        #expect(previousReceipt.instructionID == "ins_first")
        memory.pause()
        memory.attach(server: "same", user: "owner")
        try send("ins_second", event: "event-3")
        #expect(memory.inboxes["topic"]?.unreadCount == 2)
        #expect(memory.inboxes["topic"]?.unread["0"] == previousReceipt)
        memory.read(topic: "topic", item: "0", notice: previousReceipt)
        let secondReceipt = try #require(memory.inboxes["topic"]?.unread["0"])
        #expect(secondReceipt.instructionID == "ins_second")
        memory.read(topic: "topic", item: "0", notice: previousReceipt)
        #expect(memory.inboxes["topic"]?.unread["0"] == secondReceipt)
        memory.read(topic: "topic", item: "0", notice: secondReceipt)
        try send("ins_first", event: "event-4")
        try send("ins_second", event: "event-5")
        #expect(memory.inboxes["topic"]?.unread.isEmpty == true)
    }

    @Test func timestampOnlyFallbackDoesNotReplaceAnIdentifiedInstruction() throws {
        let timestamp = "2026-12-31T02:01:00Z", newer = "2026-12-31T02:01:01Z"
        var inbox = InstructionInbox()
        inbox.receive(try instructed([timestamp], numbers: ["ins_first"]), animate: false, now: 0)
        inbox.receive(try instructed([newer]), animate: true, now: 1)
        #expect(inbox.unread.isEmpty)
        inbox.receive(try instructed([timestamp], numbers: ["ins_second"]), animate: true, now: 2)
        #expect(inbox.unread["0"]?.instructionID == "ins_second")
    }

    @Test func numberedStreamKeepsEventOrderAcrossClockCorrection() throws {
        let early = "2026-12-31T02:01:00Z", late = "2026-12-31T02:01:01Z"
        var inbox = InstructionInbox()
        inbox.receive(try instructed([early], numbers: ["ins_base"]), animate: false, now: 0, ordered: true)
        inbox.receive(try instructed([late], numbers: ["ins_first"]), animate: false, now: 1, ordered: true)
        inbox.receive(try instructed([early], numbers: ["ins_second"]), animate: false, now: 2, ordered: true)
        #expect(inbox.unreadCount == 2)
        let first = try #require(inbox.unread["0"])
        #expect(first.instructionID == "ins_first")
        inbox.read("0", notice: first)
        #expect(inbox.unread["0"]?.instructionID == "ins_second")
    }

    @Test func newBranchWithSameTimestampUsesItsOwnIdentity() throws {
        let time = "2026-12-31T02:01:00Z"
        var inbox = InstructionInbox()
        inbox.receive(try instructed([time], numbers: ["ins_first"]), animate: false, now: 0, ordered: true)
        let next = try instructed([time, time], numbers: ["ins_first", "ins_second"])
        inbox.receive(next, animate: false, now: 1, ordered: true)
        #expect(inbox.unread.keys.sorted() == ["1"])
        let second = try #require(inbox.unread["1"])
        #expect(second.instructionID == "ins_second")
        inbox.read("1", notice: second)
        inbox.receive(next, animate: false, now: 2, ordered: true)
        #expect(inbox.unread.isEmpty)
    }

    @Test func pauseDoesNotRestartTheFirstLightOrSkipQueuedInstruction() throws {
        let time = "2026-12-31T02:01:00Z"
        var inbox = InstructionInbox()
        inbox.receive(try instructed([time], numbers: ["ins_base"]), animate: false, now: 0, ordered: true)
        inbox.receive(try instructed([time], numbers: ["ins_a"]), animate: false, now: 1, ordered: true)
        inbox.present(["0"], now: 10)
        #expect(inbox.unread["0"]?.start == 10)
        inbox.stop(now: 12)
        inbox.receive(try instructed([time], numbers: ["ins_b"]), animate: false, now: 14, ordered: true)
        inbox.present(["0"], now: 20)
        #expect(inbox.unreadCount == 2)
        let first = try #require(inbox.unread["0"])
        #expect(first.instructionID == "ins_a" && first.start == nil)
        inbox.read("0", notice: first, nextStart: 21)
        #expect(inbox.unread["0"]?.instructionID == "ins_b")
        #expect(inbox.unread["0"]?.start == 21)
    }

    @Test func laterLiveProofMovesOnlyTheUnshownRecoveredNumber() throws {
        let time = "2026-12-31T02:01:00Z", token = UUID()
        var inbox = InstructionInbox()
        inbox.receive(try instructed([time], numbers: ["ins_base"]), animate: false, now: 0, ordered: true)
        inbox.beginRecovery(token)
        inbox.receive(try instructed([time], numbers: ["ins_c"]), animate: false, now: 1,
                      ordered: true, recoveryInput: .live(token))
        let d = try instructed([time], numbers: ["ins_d"])
        inbox.receive(d, animate: false, now: 2, recoveryInput: .page(token))
        inbox.endRecovery(token)
        #expect(inbox.unread["0"]?.instructionID == "ins_d")
        inbox.receive(d, animate: false, now: 3, ordered: true)
        #expect(inbox.unreadCount == 2)
        let first = try #require(inbox.unread["0"])
        #expect(first.instructionID == "ins_c")
        inbox.read("0", notice: first)
        let second = try #require(inbox.unread["0"])
        #expect(second.instructionID == "ins_d")
        inbox.read("0", notice: second)
        inbox.receive(d, animate: false, now: 4, ordered: true)
        #expect(inbox.unreadCount == 0)
    }

    @Test func summaryCountsOnlyDisplayedWorkStates() throws {
        let items = ["working", "waiting", "blocked", "done", "future"].enumerated().map { index, state in
            ["id": String(index), "title": "갈래", "state": state]
        }
        let data = try JSONSerialization.data(withJSONObject: ["revision": "summary", "items": items])
        let tasks = try JSONDecoder().decode(TopicSubtasks.self, from: data)
        #expect(SubtaskFold(tasks).summary == "작업 5 · 진행 1 · 대기 1 · 막힘 1 · 끝남 1 · 상태 미확인 1")
    }
}

extension SubtaskBoardTests {
    @Test func foldedInstructionsAndRestart() throws {
        let initial = try instructed([nil], waiting: true)
        let resumed = try instructed(["2026-12-31T01:00:00Z", "2026-12-31T01:00:00Z"])
        var fold = SubtaskFold(initial)
        fold.update(resumed)
        #expect(fold.open)
        fold.toggle()
        var inbox = InstructionInbox()
        inbox.receive(initial, animate: false, now: 0)
        inbox.receive(resumed, animate: fold.open, now: 1)
        #expect(inbox.unread.count == 2)
        #expect(inbox.unread.values.allSatisfy { $0.start == nil })
        inbox.receive(try instructed(["invalid", nil]), animate: true, now: 2)
        inbox.receive(resumed, animate: true, now: 3)
        #expect(inbox.unread.values.allSatisfy { $0.start == nil })
        var reconnected = InstructionInbox()
        reconnected.receive(resumed, animate: false, now: 4)
        reconnected.receive(resumed, animate: true, now: 5)
        #expect(reconnected.unread.isEmpty)
    }

    @Test func receiptNeedsForegroundAndVisibleLine() async throws {
        let notice = InstructionNotice(stamp: Date(), start: nil)
        var seen: [String] = []
        func sampleRows(_ front: Bool) -> some View {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(["first", "second", "last"], id: \.self) { id in
                        Text(id).frame(height: 40)
                            .modifier(InstructionReceipt(notice: notice, enabled: front) { _ in seen.append(id) })
                    }
                }
            }.frame(width: 220, height: 55)
        }
        let window = RowInteraction.show(sampleRows(false), size: CGSize(width: 220, height: 55))
        defer { RowInteraction.close(window) }
        try await Task.sleep(for: .seconds(2.2))
        #expect(seen.isEmpty)
        window.contentView = NSHostingView(rootView: sampleRows(true))
        #expect(await waitUntil(timeout: .seconds(5)) { seen == ["first"] })
    }
}

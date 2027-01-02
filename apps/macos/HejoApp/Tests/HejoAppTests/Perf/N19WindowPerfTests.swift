// D225 N19: 격리한 시험 창의 구간 성능 측정과 전체 화면 왕복 확인. 같은 파일을 기준(-DN19_BASELINE)과 후보에서 컴파일한다.
// HEJO_PERF=1에서만 돈다. 실행은 scripts/perf/window-perf.sh(임시 HOME·통신과 키체인 차단)로 한다.
// 서버는 메모리 대역(MockHejoServer), 자격은 메모리 저장소, 사진 열쇠는 없는 저장소다. 앱 시작 경로(AppDelegate)는 부르지 않는다.
import AppKit
import CryptoKit
import HejoCore
import QuartzCore
import Testing

@testable import HejoApp

#if N19_BASELINE
private let buildLabel = "baseline"
#else
private let buildLabel = "candidate"
#endif

private let environment = ProcessInfo.processInfo.environment

@Suite(.serialized, .oneWindow, .enabled(if: environment["HEJO_PERF"] == "1")) @MainActor
struct N19WindowPerfTests {
    // 고정 입력: 긴 대화 스크롤, 한글 조합 입력, 답 조각 300개, 주제 전환.
    @Test func measure() async throws {
        let rig = try await PerfRig.open()
        defer { rig.close() }
        let model = rig.model
        try rig.printConditions()

        // 긴 대화 스크롤: 위로 150번, 아래로 150번(60pt씩, 16ms 간격).
        let scroll = try rig.messageScroll()
        let clip = scroll.contentView
        let document = try #require(scroll.documentView)
        let up: CGFloat = document.isFlipped ? -1 : 1
        let start = clip.bounds.minY
        var farthest: CGFloat = 0
        try await rig.segment("scroll", count: 300) { step in
            let direction = step < 150 ? up : -up
            let began = ContinuousClock.now
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + direction * 60))
            scroll.reflectScrolledClipView(clip)
            rig.flush()
            let latency = began.milliseconds
            farthest = max(farthest, abs(clip.bounds.minY - start))
            try await Task.sleep(for: .milliseconds(16))
            return latency
        }
        try #require(farthest > 1000, "목록이 움직이지 않았다")

        // 한글 조합: 음절마다 ㅎ → 하 → 한(조합) → 한(확정). 입력기 대신 NSTextInputClient 호출이다.
        model.setDraftText("")
        let editor = try rig.editor()
        try #require(rig.panel.makeFirstResponder(editor))
        try #require(await waitUntil { editor.string.isEmpty })
        let events = ["ㅎ", "하", "한", "한"]
        var committed = ""
        let none = NSRange(location: NSNotFound, length: 0)
        try await rig.segment("ime", count: 60 * events.count) { step in
            let index = step % events.count
            let text = events[index]
            let began = ContinuousClock.now
            if index == events.count - 1 {
                editor.insertText(text, replacementRange: none)
                committed += text
            } else {
                editor.setMarkedText(text, selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
            }
            rig.flush()
            let latency = began.milliseconds
            let expected = index == events.count - 1 ? committed : committed + text
            try #require(editor.string == expected, "입력칸 반영 실패: \(step)")
            if index == events.count - 1 { try #require(model.draft.text == committed, "초안 반영 실패: \(step)") }
            try await Task.sleep(for: .milliseconds(30))
            return latency
        }
        model.setDraftText("")
        rig.panel.makeFirstResponder(nil)
        // 답을 따라 그려야 CPU가 맞으므로 지금 문서의 맨 아래로 내린다. 게으른 목록이 높이를 다시 어림하므로 닿을 때까지 되풀이한다.
        try #require(model.messages.items.last?.id == "msg_run")
        let deltas = rig.input.stream
        try #require(deltas.count == 300)
        let tolerance = MessageScrollPolicy.bottomTolerance
        let chat = try rig.messageScroll()
        var before = CGFloat.infinity
        for _ in 0..<20 {
            // 한 번 위로 비킨 뒤 내려야 목록이 맨 아래로 돌아온 것을 알고 다시 따라간다.
            rig.scrollToBottom(chat, above: 200)
            try await Task.sleep(for: .milliseconds(50))
            rig.scrollToBottom(chat)
            try await Task.sleep(for: .milliseconds(500))
            rig.flush()
            before = rig.bottomDistance(chat)
            if before <= tolerance { break }
        }
        try #require(before <= tolerance, "조각 구간 전에 맨 아래가 아니다: \(before)")

        // 답 조각 300개, 100ms 간격(마지막 전송 29.9초). 지연은 전송 → 모델 반영 → 배치·그리기까지다.
        let streamStart = ContinuousClock.now
        try await rig.segment("stream", count: deltas.count) { n in
            let delay = streamStart + .milliseconds(100 * n) - ContinuousClock.now
            if delay > .zero { try await Task.sleep(for: delay) }
            let delta = deltas[n].delta
            let data = #"{"topic_id":"T000","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(n),"text":\#(PerfRig.json(delta))}"#
            let began = ContinuousClock.now
            rig.server.emit("message.delta", id: "delta-\(n)", data: data)
            try await rig.poll { model.messages.items.last?.text.hasSuffix(delta) == true }
            rig.flush()
            return began.milliseconds
        }
        // 여기서는 스크롤하지 않는다. 목록이 답을 따라온 결과만 본다.
        _ = await waitUntil(timeout: .seconds(2)) { rig.bottomDistance(chat) <= tolerance }
        let after = rig.bottomDistance(chat)
        try #require(after <= tolerance, "조각 구간 뒤에 맨 아래가 아니다: \(after)")
        print(String(format: #"N19BOTTOM {"build":"%@","segment":"stream","before_pt":%.1f,"after_pt":%.1f,"tolerance_pt":%.1f}"#,
                     buildLabel, Double(before), Double(after), Double(tolerance)))

        // 주제 전환: T001 ↔ T000(400개) 10회 왕복.
        try await rig.segment("switch", count: 20) { step in
            let id = step.isMultiple(of: 2) ? "T001" : "T000"
            let began = ContinuousClock.now
            await model.perform(.selectTopic(id))
            try await rig.poll { model.messages.items.last?.topicID == id }
            rig.flush()
            let latency = began.milliseconds
            try await Task.sleep(for: .milliseconds(200))
            return latency
        }
    }

    // 전체 화면 진입·복귀 뒤 창 자리, 첫 응답자, 작성 중 초안.
    @Test func fullScreen() async throws {
        let rig = try await PerfRig.open()
        defer { rig.close() }
        let model = rig.model, panel = rig.panel
        let draft = "전체 화면 전에 쓰던 초안 한글"
        model.setDraftText(draft)
        let editor = try rig.editor()
        try #require(await waitUntil { editor.string == draft })
        try #require(panel.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: (draft as NSString).length, length: 0))
        let before = panel.frame

        let seen = FullScreenNotices()
        let center = NotificationCenter.default
        let enter = center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: panel, queue: nil) { _ in
            MainActor.assumeIsolated { seen.entered += 1 }
        }
        let exit = center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: panel, queue: nil) { _ in
            MainActor.assumeIsolated { seen.exited += 1 }
        }
        defer { center.removeObserver(enter); center.removeObserver(exit) }

        // 초록 단추와 같은 길.
        let toggle = try #require(model.fullScreenHandler)
        toggle()
        guard await waitUntil(timeout: .seconds(8), { seen.entered == 1 }) else {
            Issue.record("N19FS 미확인: 시험 프로세스에서 전체 화면에 들어가지 못했다")
            return
        }
        try await Task.sleep(for: .milliseconds(500))
        let inside = panel.frame
        let insideDraft = editor.string
        toggle()
        guard await waitUntil(timeout: .seconds(8), { seen.exited == 1 }) else {
            Issue.record("N19FS 미확인: 전체 화면에서 돌아오지 못했다")
            return
        }
        try await Task.sleep(for: .seconds(1))
        let after = panel.frame
        let restored = try rig.editor()
        print("N19FS build=\(buildLabel) before=\(before) inside=\(inside) after=\(after) sameEditor=\(restored === editor) focused=\(panel.firstResponder === restored) draftKept=\(model.draft.text == draft && restored.string == draft)")
        #expect(inside.width > before.width || inside.height > before.height, "창이 커지지 않았다")
        #expect(insideDraft == draft)
        #expect(TerminalWindowSizing.matches(before, after, pixel: 1 / panel.backingScaleFactor), "창 자리·크기가 돌아오지 않았다")
        #expect(panel.firstResponder === restored, "첫 응답자가 입력칸이 아니다: \(String(describing: panel.firstResponder))")
        #expect(restored.string == draft)
        #expect(model.draft.text == draft)
    }
}

@MainActor private final class FullScreenNotices {
    var entered = 0
    var exited = 0
}

private extension ContinuousClock.Instant {
    var milliseconds: Double {
        let spent = (ContinuousClock.now - self).components
        return Double(spent.seconds) * 1000 + Double(spent.attoseconds) / 1e15
    }
}

private struct PerfInput: Decodable {
    struct Row: Decodable { let id, role, text, topic: String }
    struct Delta: Decodable { let delta: String }
    let seed: Int
    let messages: [Row]
    let topics: [String]
    let stream: [Delta]

    static func load() throws -> PerfInput {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "scripts/perf/fixture.json"))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "67db3a24b01ee84c6394b1d250e43feb7c77d77bf9b2f984157d22d2683f839a")
        let input = try JSONDecoder().decode(PerfInput.self, from: data)
        try #require(input.seed == 10819 && input.messages.count == 400 && input.topics.count == 120)
        return input
    }
}

/// 실행 중 20ms마다 읽은 이 시험 프로세스의 가장 큰 RSS.
private final class PeakMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = 0.0
    private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))

    init() {
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.resume()
    }

    deinit { timer.cancel() }

    private func sample() {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let mib = Double(info.resident_size) / 1_048_576
        lock.withLock { peak = max(peak, mib) }
    }

    func reset() {
        lock.withLock { peak = 0 }
        sample()
    }

    var value: Double {
        sample()
        return lock.withLock { peak }
    }
}

/// 제품의 터미널 창(`TerminalWindowController`)을 메모리 대역에 연결해 띄운다.
@MainActor
private final class PerfRig {
    let input: PerfInput
    let server: MockHejoServer
    let controller: TerminalWindowController
    private let suite: String
    private let memory = PeakMemory()

    var model: TerminalModel { controller.model }
    var panel: TerminalPanel { controller.panel }

    static func json(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    /// 실행 스크립트가 만든 임시 HOME이 아니면 창을 만들지 않는다. 제품 창의 모델은 `UserDefaults.standard`를 쓰기 때문이다.
    private static func requireIsolation() throws {
        let work = try #require(environment["HEJO_PERF_DIR"], "HEJO_PERF_DIR가 없다")
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let root = URL(fileURLWithPath: work).resolvingSymlinksInPath().path
        try #require(home.hasPrefix(root + "/"), "HOME이 전용 임시 폴더가 아니다")
        try #require(environment["CFFIXED_USER_HOME"] != nil, "CFFIXED_USER_HOME이 없다")
    }

    static func open() async throws -> PerfRig {
        try requireIsolation()
        let rig = try PerfRig()
        do {
            try await rig.show()
        } catch {
            rig.close()
            throw error
        }
        return rig
    }

    private init() throws {
        input = try PerfInput.load()
        let server = MockHejoServer()
        self.server = server
        Fixture.installStandard(server)
        let topics = input.topics.enumerated().map { n, id in
            Fixture.topic(id, title: "업무 \(n) 진행 상황", no: n + 1, status: n == 0 ? "BOARDING" : "DEPARTED")
        }
        server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(topics, counts: #"{"all":120,"active":1,"done":119}"#)))
        func row(_ item: PerfInput.Row, id: String, topic: String, seq: Int) -> String {
            let quoted = Self.json(item.text)
            return Fixture.message(id, topic: topic, seq: seq, user: item.role == "user", text: String(quoted.dropFirst().dropLast()))
        }
        var long = input.messages.enumerated().map { n, item in row(item, id: item.id, topic: "T000", seq: n + 1) }
        // 조각 번호 0은 본문의 첫머리다. 본문을 비워 두어야 조각이 순서대로 이어 붙는다.
        long.append(Fixture.message("msg_run", topic: "T000", seq: 401, text: "", state: "streaming", delivery: "dlv_run"))
        let short = input.messages.prefix(30).enumerated().map { n, item in row(item, id: "S\(n)", topic: "T001", seq: n + 1) }
        for (index, (id, items)) in [("T000", long), ("T001", short)].enumerated() {
            let all = Fixture.page(items), newest = Fixture.page(Array(items.suffix(1)))
            // 후보만 보내는 대기열 조회(`include_queue=1&limit=1`)에는 실제 서버처럼 한 건만 답한다.
            server.plugin("GET", "/topics/\(id)/messages") { request in
                .ok(request.query["include_queue"] == "1" && request.query["limit"] == "1" ? newest : all)
            }
            server.plugin("GET", "/topics/\(id)",.ok(Fixture.topic(id, title: "업무 \(index) 진행 상황", no: index + 1)))
            server.plugin("GET", "/topics/\(id)/agents/atlas/settings", .ok(Fixture.settings(topic: id)))
            server.plugin("GET", "/topics/\(id)/agents/atlas/context", .ok(Fixture.context(topic: id)))
        }

        NSApplication.shared.finishLaunching()
        NSApp.setActivationPolicy(.accessory)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let dependencies = TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: { "http://127.0.0.1:9119" }).memoryPhotos()
        suite = TestDefaults.name("n19-perf")
        let visible = try #require(NSScreen.main?.visibleFrame, "화면이 없다")
        let size = CGSize(width: min(1280, visible.width - 40), height: min(800, visible.height - 40))
        controller = TerminalWindowController(
            dependencies: dependencies,
            frame: CGRect(x: visible.minX + 20, y: visible.maxY - size.height - 20, width: size.width, height: size.height),
            sizeSettings: PetSettings(defaults: UserDefaults(suiteName: suite)!), startsModel: false)
        controller.coverage = { _ in false }
        model.clipboard = RecordingClipboard()
        model.fileRevealer = RecordingRevealer()
        model.readReporter.idle = { 0 }
    }

    private func show() async throws {
        // 실제 앱처럼 AppKit 이벤트 루프 안에서 잰다(ChatPerformanceTests와 같은 방식).
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.run() } }
        try #require(await waitUntil { NSApp.isRunning })
        model.start()
        let model = model
        try #require(await waitUntil {
            model.selectedTopicID == "T000" && model.messages.hasLoadedInitialPage && model.messages.items.count == 401
                && model.eventStream == .live
        }, "고정 입력을 읽지 못했다: \(model.selectedTopicID ?? "없음") \(model.messages.items.count)")
        controller.show(makeKey: true)
        panel.level = .floating
        panel.orderFrontRegardless()
        try #require(await waitUntil { self.panel.occlusionState.contains(.visible) }, "창이 화면에 보이지 않는다")
        try await Task.sleep(for: .seconds(2))
    }

    func close() {
        model.shutdown()
        panel.orderOut(nil)
        panel.close()
        TestDefaults.remove(suite)
        guard NSApp.isRunning else { return }
        NSApp.stop(nil)
        if let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: true)
        }
    }

    func flush() {
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    /// 1ms 간격으로 확인한다(지연의 해상도).
    func poll(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "5초 안에 반영되지 않았다")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// 채팅은 가장 오른쪽 칸이다. 왼쪽의 주제 목록(120개)도 길기 때문에 자리로 가른다.
    func messageScroll() throws -> NSScrollView {
        let tall = views(NSScrollView.self, in: panel.contentView).filter {
            guard let document = $0.documentView, !(document is NSTextView) else { return false }
            return document.frame.height > 1500
        }
        return try #require(tall.max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }, "대화 목록을 찾지 못했다")
    }

    /// 제품(`ListFollow`)과 같은 맨 아래: 아래 여백을 뺀 문서 끝까지 남은 거리.
    func bottomDistance(_ scroll: NSScrollView) -> CGFloat {
        guard let document = scroll.documentView else { return .infinity }
        let visible = scroll.documentVisibleRect
        let bottom = document.isFlipped ? visible.maxY : document.frame.height - visible.minY
        return document.frame.height - ListFollow.bottomPadding - bottom
    }

    /// 지금 문서의 맨 아래(`above`만큼 위)로 옮긴다.
    func scrollToBottom(_ scroll: NSScrollView, above: CGFloat = 0) {
        scroll.layoutSubtreeIfNeeded()
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let gap = ListFollow.bottomPadding + above
        let y = document.isFlipped ? document.frame.height - gap - clip.bounds.height : gap
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    func editor() throws -> ComposerNSTextView {
        try #require(views(ComposerNSTextView.self, in: panel.contentView).first, "입력칸을 찾지 못했다")
    }

    func printConditions() throws {
        let process = ProcessInfo.processInfo
        print("N19ENV build=\(buildLabel) os=\(process.operatingSystemVersionString) frame=\(panel.frame.size) scale=\(panel.backingScaleFactor) hz=\(panel.screen?.maximumFramesPerSecond ?? 0) lowPower=\(process.isLowPowerModeEnabled) thermal=\(process.thermalState.rawValue)")
    }

    /// 구간 하나. `step`은 한 표본의 지연(ms)을 돌려준다. CPU에는 시험 코드와 메모리 대역 서버도 들어간다.
    func segment(_ name: String, count: Int, _ step: (Int) async throws -> Double) async throws {
        var samples: [Double] = []
        memory.reset()
        let processStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let mainStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let wall = ContinuousClock.now
        for index in 0..<count { samples.append(try await step(index)) }
        let seconds = wall.milliseconds / 1000
        let processCPU = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - processStart) / 1e6
        let mainCPU = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - mainStart) / 1e6
        let sorted = samples.sorted()
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        let p95 = sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
        let visible = panel.occlusionState.contains(.visible)
        print(String(format: #"N19PERF {"build":"%@","segment":"%@","samples":%d,"expected":%d,"median_ms":%.3f,"p95_ms":%.3f,"max_ms":%.3f,"cpu_process_ms":%.1f,"cpu_main_ms":%.1f,"rss_max_mib":%.1f,"wall_s":%.2f,"visible":%@}"#,
                     buildLabel, name, samples.count, count, median, p95, sorted[sorted.count - 1], processCPU, mainCPU,
                     memory.value, seconds, visible ? "true" : "false"))
        try #require(visible, "재는 동안 창이 가려졌다")
    }
}

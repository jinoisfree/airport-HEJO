// 직원 답 글자를 흐르듯 나타내기(작업 smooth-answer-text, AC-04·05·07·08·09)를 실제 창과 모의 서버로 확인한다.
// 장면은 `AnswerRevealProbe`의 기록으로, 스크롤은 `NSScrollView` 좌표로, 밀어 올리기는 목록의 `ListPush` 값으로 본다(AX를 쓰지 않는다).
// 거리 = 문서 높이 − 12(목록 하단 여백) − 보이는 영역 아래 끝. 화면이 꺼져 있거나 기기의 '동작 줄이기'가 켜져 있으면 잴 수 없어 실패한다.
import AppKit
import HejoCore
import QuartzCore
import SwiftUI
import Testing

@testable import HejoApp

// MARK: 글

/// 줄바꿈과 서식 기호가 없는 `count`자. 보이는 글자 수가 글 길이와 같다.
private func plain(_ count: Int) -> String {
    let sentence = "받은 글이 뭉쳐서 와도 화면에서는 고르게 흘러야 한다는 것을 보는 시험용 문장입니다 "
    return String(String(repeating: sentence, count: count / sentence.count + 1).prefix(count - 1)) + "."
}

/// 제목·목록·표·코드가 섞인 긴 글(보이는 글자 5,000자 이상).
private func mixedMarkdown() -> String {
    (1...14).map { number in
        """
        ## \(number)번째 제목

        **굵은 글**과 `코드 조각`이 섞인 문단입니다. \(plain(170))

        - 첫째 항목 \(plain(40))
        - 둘째 항목 \(plain(40))

        | 이름 | 값 |
        | --- | --- |
        | 가나다 \(number) | 라마바사 |
        | 아자차 \(number) | 카타파하 |

        ```swift
        let value\(number) = compute(number: \(number), name: "example")
        print(value\(number))
        ```
        """
    }.joined(separator: "\n\n")
}

private func pieces(_ text: String, of size: Int) -> [String] {
    var rest = Substring(text)
    var result: [String] = []
    while !rest.isEmpty {
        result.append(String(rest.prefix(size)))
        rest = rest.dropFirst(size)
    }
    return result
}

private func jpeg() throws -> Data {
    let image = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(image.representation(using: .jpeg, properties: [:]))
}

/// 95백분위.
private func p95(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return .infinity }
    return values.sorted()[min(values.count - 1, Int((Double(values.count) * 0.95).rounded(.up)) - 1)]
}

// MARK: 기록

private typealias Record = AnswerRevealProbe.Record

private extension Array where Element == AnswerRevealProbe.Record {
    /// 아직 다 나타나지 않은 장면.
    var partial: [Element] { filter { $0.shown < $0.total } }
    /// 서로 다른 글자 수로 그린 장면 수. 받는 즉시 그리면 조각 수만큼뿐이다.
    var steps: Int { Set(map(\.shown)).count }

    /// 제때 그린 이웃 장면에서 한 번에 `limit`자 이상 뛴 곳. 앱이 멈췄던 장면(150ms 이상)은 속도대로 많이 늘 수 있어 뺀다.
    func jumps(of limit: Int) -> [String] {
        zip(self, dropFirst()).compactMap { old, new in
            guard new.shown - old.shown >= limit, new.time - old.time < .milliseconds(150) else { return nil }
            return "\(old.shown)→\(new.shown)"
        }
    }
}

/// 사진 요청이 온 시각. 모의 서버는 메인 스레드 밖에서 부른다.
private final class Arrivals: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [ContinuousClock.Instant] = []
    var first: ContinuousClock.Instant? { lock.withLock { times.first } }
    func note() { lock.withLock { times.append(.now) } }
}

/// 화면이 갱신될 때마다 시각을 남긴다.
@MainActor private final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private(set) var ticks: [CFTimeInterval] = []

    func start(on screen: NSScreen) {
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc nonisolated func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        MainActor.assumeIsolated { ticks.append(now) }
    }

    var intervals: [Double] { zip(ticks.dropFirst(), ticks).map { $0 - $1 } }
}

// MARK: 장면

/// 지난 대화 40개가 있는 주제 A를 실제 창에 띄운 터미널. 올려 읽기 시험(`ListFollowTests`)도 쓴다.
@MainActor final class RevealScene {
    nonisolated static let topic = "topic_a"
    static let tolerance: CGFloat = 8

    struct Metrics: CustomStringConvertible {
        var height: CGFloat
        var top: CGFloat
        var bottom: CGFloat
        var distance: CGFloat { height - 12 - bottom }
        var visible: CGFloat { bottom - top }
        /// 문서 끝에서 잰 자리. 위쪽 높이가 바뀌어도 보던 글이 그대로면 같다.
        var fromEnd: CGFloat { height - top }
        var description: String { "문서 높이 \(height), 보이는 영역 \(top)…\(bottom), 거리 \(distance)" }
    }

    @MainActor final class Engines { var made: [FakeVoiceEngine] = [] }

    let h: TerminalHarness
    let window: NSWindow
    let probe = AnswerRevealProbe()
    let entrance = BubbleEntranceProbe()
    private let engines: Engines
    private var events = 0
    /// 먼저 읽은 페이지에도 있고 뒤이어 구독으로도 도착하는 진행 중 답의 첫 조각.
    private let pagePrefixes: [String: String]
    private var deltaIndices: [String: Int] = [:]
    /// 새 글의 순번. 완료해도 처음 순번을 지킨다.
    private var seqs: [String: Int] = [:]

    var model: TerminalModel { h.model }

    private init(h: TerminalHarness, engines: Engines, pagePrefixes: [String: String], tower: Bool) {
        self.h = h
        self.engines = engines
        self.pagePrefixes = pagePrefixes
        NSApplication.shared.finishLaunching()
        let bounds = NSRect(x: 60, y: 60, width: 1280, height: 768)
        // 관제실의 짝 감시는 명시적으로 창이 보일 때 열린다.
        window = tower
            ? CoverableWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            : NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalRootView(model: h.model)
            .environment(\.answerRevealProbe, probe)
            .environment(\.bubbleEntranceProbe, entrance))
        window.orderFront(nil)
    }

    nonisolated static let history = (1...40).map {
        Fixture.message("m\($0)", seq: $0, user: $0 % 2 == 1, text: "지난 대화 \($0)입니다. 목록이 창보다 길어지게 한 줄을 조금 길게 씁니다.")
    }

    /// `last`는 지난 대화 끝에 이미 있는 글이다. 맨 아래에 정착한 뒤 `body`를 부른다.
    static func run(
        last: [String] = [], tower: Bool = false, install: (MockHejoServer) -> Void = { _ in },
        _ body: (RevealScene) async throws -> Void
    ) async throws {
        try #require(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "이 기기의 '동작 줄이기'가 켜져 있어 흐르는 글을 볼 수 없다")
        let engines = Engines()
        var pagePrefixes: [String: String] = [:]
        for json in last {
            let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
            if message.state == .streaming, !message.text.isEmpty { pagePrefixes[message.id] = message.text }
        }
        let h = await TerminalHarness.make { server in
            if tower {
                let project = ControlRoomScene.projectID
                let headTopic = Fixture.topic(topic, project: project, title: "헤드라인 후보", no: 1, status: "BOARDING", recipient: "default")
                ControlRoomScene.install(server)
                server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([headTopic])))
                server.plugin("GET", "/topics/\(topic)", .ok(headTopic))
            }
            server.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page(history + last)))
            install(server)
        } makeVoiceEngine: {
            let engine = FakeVoiceEngine()
            engines.made.append(engine)
            return engine
        }
        let settings = tower ? makeDefaults() : nil
        let context = settings.map { navigationFixture($0.0) }
        defer {
            h.model.shutdown()
            h.cleanup()
            withExtendedLifetime(context) {}
            settings?.1()
        }
        if let context {
            h.model.navigation.context = context
            try #require(await h.model.enterHead(topic: topic), "관제실의 지정 주제를 열지 못했다")
        }
        let scene = RevealScene(h: h, engines: engines, pagePrefixes: pagePrefixes, tower: tower)
        defer {
            scene.window.orderOut(nil)
            scene.window.contentView = nil
        }
        if tower {
            try #require(await waitUntil {
                h.model.isHeadSelected && h.model.selectedTopic?.id == topic && h.model.visibleTower != nil
            }, "관제실 앞면이 짝을 감시할 수 있는 상태가 아니다")
        }
        try #require(await waitUntil(timeout: .seconds(5)) { scene.isAtBottom }, "맨 아래에 정착하지 않았다: \(scene.state)")
        // 정착 보정(60ms × 최대 6회)이 끝나 정착으로 표시될 때까지.
        try await Task.sleep(for: .milliseconds(700))
        try #require(scene.isAtBottom, "정착 뒤 맨 아래가 아니다: \(scene.state)")
        try await body(scene)
    }

    // MARK: 이벤트

    static func message(
        _ id: String, seq: Int, text: String, state: String = "completed", imported: Bool = false, photo: String? = nil
    ) -> String {
        var json = Fixture.message(
            id, topic: topic, seq: seq, text: MessageFollowScrollTests.jsonEscaped(text), state: state, delivery: "dlv_\(id)")
        if imported { json = json.replacingOccurrences(of: "\"delivery_id\":\"dlv_\(id)\"", with: "\"delivery_id\":null") }
        if let photo {
            json = String(json.dropLast())
                + #","attachments":[{"id":"\#(photo)","name":"검색 결과.jpg","mime":"image/jpeg","size":10,"kind":"image"}]}"#
        }
        return json
    }

    private func seq(of id: String) -> Int {
        let seq = seqs[id] ?? 101 + seqs.count
        seqs[id] = seq
        return seq
    }

    func emit(_ name: String, _ data: String) {
        events += 1
        h.server.emit(name, id: "e-reveal-\(events)", data: data)
    }

    func create(_ id: String, text: String = "", state: String = "streaming", imported: Bool = false) async throws {
        let json = Self.message(id, seq: seq(of: id), text: text, state: state, imported: imported)
        emit("message.created", #"{"topic_id":"\#(Self.topic)","message":\#(json),"deliveries":[]}"#)
        let model = model
        try #require(await waitUntil { model.messages.items.last?.id == id }, "새 글이 모델에 반영되지 않았다")
    }

    func delta(_ id: String, _ text: String) {
        var index = deltaIndices[id, default: 0]
        if index == 0, let prefix = pagePrefixes[id] {
            emitDelta(id, prefix, index: index)
            index += 1
        }
        emitDelta(id, text, index: index)
        deltaIndices[id] = index + 1
    }

    private func emitDelta(_ id: String, _ text: String, index: Int) {
        let escaped = MessageFollowScrollTests.jsonEscaped(text)
        emit("message.delta", #"{"topic_id":"\#(Self.topic)","message_id":"\#(id)","delivery_id":"dlv_\#(id)","author_profile":"atlas","index":\#(index),"text":"\#(escaped)"}"#)
    }

    /// 조각을 `gap`마다 하나씩 보낸다.
    func stream(_ id: String, _ parts: [String], every gap: Duration) async throws {
        for part in parts {
            delta(id, part)
            try await Task.sleep(for: gap)
        }
    }

    func complete(_ id: String, text: String, state: String = "completed", photo: String? = nil) async throws {
        let json = Self.message(id, seq: seq(of: id), text: text, state: state, photo: photo)
        emit("message.completed", EventJSON.completed(
            topic: Self.topic, message: json,
            delivery: Fixture.delivery("dlv_\(id)", message: "m39", state: state == "completed" ? "done" : "failed", reply: id)))
        let model = model
        try #require(await waitUntil { model.messages.items.last.map { $0.id == id && $0.state != .streaming && $0.text == text } == true },
                     "완료가 모델에 반영되지 않았다")
    }

    func complete(new id: String, text: String) async throws {
        try await create(id)
        delta(id, text)
        try await complete(id, text: text)
    }

    /// 이미 끝난 답의 글만 바꿔 그 행을 다시 그리게 한다.
    func rewrite(_ id: String, seq known: Int? = nil, text: String) async throws {
        let json = Self.message(id, seq: known ?? seq(of: id), text: text)
        emit("message.completed", EventJSON.completed(
            topic: Self.topic, message: json, delivery: Fixture.delivery("dlv_\(id)", message: "m39", state: "done", reply: id)))
        let model = model
        try #require(await waitUntil { model.messages.items.contains { $0.id == id && $0.text == text } }, "바꾼 글이 모델에 반영되지 않았다")
    }

    /// 지난 대화에 `n0…`의 글을 더한 최신 페이지로 다시 받는다.
    func reload(adding texts: [String]) async {
        let new = texts.enumerated().map { Self.message("n\($0.offset)", seq: seq(of: "n\($0.offset)"), text: $0.element) }
        h.server.plugin("GET", "/topics/\(Self.topic)/messages", .ok(Fixture.page(Self.history + new)))
        await model.messagesLoader?.reload()
    }

    // MARK: 장면 기록

    fileprivate func records(_ id: String) -> [Record] { probe.records.filter { $0.id == id } }

    private func lastRecord(_ id: String) -> Record? { probe.records.last { $0.id == id } }

    /// `total`자가 모두 나타난 장면이 올 때까지.
    func revealed(_ id: String, _ total: Int) async -> Bool {
        await waitUntil(timeout: .seconds(12)) { self.lastRecord(id).map { $0.shown == total && $0.total == total } == true }
    }

    /// 0.5초 동안 새 장면이 없을 때까지. 시계가 멈추지 않으면 5초 뒤 거짓이다.
    func clockStops() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        var count = probe.records.count
        var since = ContinuousClock.now
        while .now - since < .milliseconds(500) {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
            if probe.records.count != count {
                count = probe.records.count
                since = .now
            }
        }
        return true
    }

    // MARK: 스크롤

    var scrollView: NSScrollView? {
        func search(_ view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView)
    }

    var metrics: Metrics? {
        guard let scroll = scrollView, let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        let height = document.frame.height
        if document.isFlipped { return Metrics(height: height, top: visible.minY, bottom: visible.maxY) }
        return Metrics(height: height, top: height - visible.maxY, bottom: height - visible.minY)
    }

    var state: String { metrics?.description ?? "목록 없음" }
    var isAtBottom: Bool { (metrics?.distance ?? .infinity) <= Self.tolerance }

    /// 사용자 스크롤처럼 클립 뷰를 직접 위로 옮기고, 옮긴 직후 위치를 돌려준다.
    func scrollUp(by amount: CGFloat) throws -> Metrics {
        let before = try #require(metrics)
        let scroll = try #require(scrollView)
        let document = try #require(scroll.documentView)
        let top = before.top - amount
        let y = document.isFlipped ? top : document.frame.height - scroll.contentView.bounds.height - top
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        let moved = try #require(metrics)
        try #require(abs(moved.top - top) <= 1 && moved.distance > Self.tolerance, "위로 \(amount)pt 옮기지 못했다: \(before) → \(moved)")
        return moved
    }

    /// 보이는 목록에서 아무것도 그려지지 않은 가장 긴 세로 구간(pt).
    func blankBand() throws -> CGFloat {
        let scroll = try #require(scrollView)
        let image = try #require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        scroll.cacheDisplay(in: scroll.bounds, to: image)
        var longest = 0, current = 0
        for y in 0..<image.pixelsHigh {
            let line = stride(from: image.pixelsWide / 50, to: image.pixelsWide * 9 / 10, by: 3).compactMap { image.colorAt(x: $0, y: y)?.brightnessComponent }
            let drawn = (line.max() ?? 0) - (line.min() ?? 0) > 0.03
            current = drawn ? 0 : current + 1
            longest = max(longest, current)
        }
        return CGFloat(longest) * scroll.bounds.height / CGFloat(max(1, image.pixelsHigh))
    }

    /// 사용자가 끝까지 내린 것처럼 클립 뷰를 옮긴다.
    func scrollToEnd() throws {
        let scroll = try #require(scrollView)
        let document = try #require(scroll.documentView)
        let y = document.isFlipped ? document.frame.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom : 0
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 맨 아래에 닿고 문서 높이가 멈춘 뒤의 위치. 닿지 못해도 여기서 실패시키지 않고 부른 쪽의 단언에 맡긴다.
    func settled() async throws -> Metrics {
        _ = await waitUntil(timeout: .seconds(3)) { self.isAtBottom }
        var previous: CGFloat?
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(60))
            let now = try #require(metrics)
            if previous == now.height { return now }
            previous = now.height
        }
        return try #require(metrics)
    }

    /// `done`이 참이 될 때까지 4ms마다 목록 위치를 본다.
    func watch(until done: () -> Bool, _ look: (Metrics) -> Void) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(12)
        while !done() {
            if ContinuousClock.now > deadline { return false }
            look(try #require(metrics))
            try await Task.sleep(for: .milliseconds(4))
        }
        look(try #require(metrics))
        return true
    }

    // MARK: 밀어 올리기

    /// 목록의 밀어 올리기 값. 목록의 `BubbleEntranceTracker`는 화면 안쪽 상태라 `BubbleEntranceProbe.push`(약한 참조)로만 보인다.
    func push() throws -> ListPush { try #require(entrance.push, "목록이 밀어 올리기 값을 알리지 않았다") }

    // MARK: 글 아래의 다른 줄

    enum Below: String, CaseIterable, Sendable { case pending, callEnded, devRoom }

    func place(_ below: Below) async throws {
        let before = try #require(metrics)
        let model = model
        switch below {
        case .pending:
            emit("approval.requested", #"{"pending":\#(Fixture.approval("pend_1", topic: Self.topic))}"#)
            try #require(await waitUntil { !model.pendingForSelectedTopic.isEmpty })
        case .callEnded:
            let call = model.voiceCall
            try #require(await waitUntil { model.head != nil })
            call.start()
            let engines = engines
            try #require(await waitUntil { engines.made.last?.ready == true }, "통화가 열리지 않았다: \(call.phase)")
            let engine = try #require(engines.made.last)
            await engine.post(.session(sdp: "v=0 offer", history: []))
            await engine.post(.phase(name: "listening", deep: false))
            try #require(call.phase == .listening)
            call.hangUp()
            try #require(call.lastEnded?.topicID == Self.topic && !call.phase.isInCall)
        case .devRoom:
            let client = FakeStudioSessionClient()
            await client.setJobs([StudioFixture.leadJob("L", topicID: "topic_dev")])
            let session = HeadDevSession(client: client, server: { "server-1" })
            let link = DevLink(jobID: "L", topicID: "topic_dev", flight: "HJ042", title: "답 복사 버튼 추가", lead: "dev", stage: .build)
            try #require(model.devRooms.session(topicID: Self.topic, link: link) { session } === session)
            let topic = String(Fixture.topic(Self.topic, project: ControlRoomScene.projectID, title: "헤드라인 후보",
                                             no: 1, status: "BOARDING", recipient: "default").dropLast())
                + #","dev_link":{"job_id":"L","topic_id":"topic_dev","flight":"HJ042","title":"답 복사 버튼 추가","lead":"dev","attention":null,"hold":null,"stage":"build","status":"boarding"}}"#
            emit("topic.updated", #"{"topic":\#(topic),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
            try #require(await waitUntil {
                model.selectedTopic?.devLink == link && session.workspace.visible &&
                    HubPairedMonitor.matchingJob(link: link, workspace: session.workspace)?.jobID == link.jobID
            }, "관제실의 짝 감시가 이 작업의 개발실을 열지 않았다")
            try #require(await waitUntil(timeout: .seconds(5)) {
                (self.metrics?.height ?? 0) - before.height >= DevRoomWindow.bodyHeight
            }, "개발실 창 본문이 대화 목록 아래에 놓이지 않았다: \(before) → \(state)")
            if !isAtBottom { try scrollToEnd() }
        }
        try #require(await waitUntil(timeout: .seconds(5)) { (self.metrics?.height ?? 0) - before.height >= 15 },
                     "\(below.rawValue) 줄이 목록에 생기지 않았다: \(before) → \(state)")
    }

    /// 주제 A로 통화를 열 수 있는 서버(`VoiceWiringTests`의 장면과 같고, 만든 음성 주제가 주제 A다).
    static func installCall(_ server: MockHejoServer) {
        ControlRoomScene.install(server)
        server.route("GET", "/api/status", .ok(#"{"version":"1.0.6","auth_required":true,"profiles":["default"]}"#))
        server.plugin("GET", "/head/voice", .ok(
            #"{"profile":"default","ready":true,"auth":"subscription","model":null,"voice":"","voices":[],"instructions":"","restorable":true}"#))
        server.route("GET", "/api/audio/voice-live/status", .ok(
            #"{"ok":true,"engines":{"gpt-live":{"available":true,"auth":"subscription"}}}"#))
        server.route("POST", "/api/audio/voice-live/session", .ok(
            #"{"ok":true,"session":{"id":"rtc_example_1"},"transport":{"type":"webrtc","sdp":"v=0 answer"},"protocol":"frameless_bidi"}"#))
        server.plugin("POST", "/projects/\(ControlRoomScene.projectID)/topics") { request in
            guard case .string(let title)? = request.json["title"] else { return .error(400, code: "bad_request") }
            return .created(Fixture.topic(topic, project: ControlRoomScene.projectID, title: title, no: 9, recipient: "default"))
        }
    }
}

// MARK: 시험

@Suite(.serialized, .oneWindow) @MainActor struct AnswerRevealWindowTests {
    // MARK: 흐름과 즉시 표시(AC-05)

    // 받는 즉시 그리기, 조각 단위로 튀기, 끝까지 가지 못하기, 끝난 뒤에도 도는 시계를 잡는다.
    @Test func bunchedPiecesFlowToTheEndAndTheClockStops() async throws {
        try await RevealScene.run { scene in
            let text = plain(320)
            try await scene.create("reply")
            try await scene.stream("reply", pieces(text, of: 40), every: .milliseconds(150))
            try await scene.complete("reply", text: text)
            #expect(await scene.revealed("reply", text.count), "끝까지 나타나지 않았다")
            let records = scene.records("reply")
            let first = try #require(records.first, "장면 기록이 없다")
            #expect(first.shown < 10, "첫 조각이 한꺼번에 나타났다: \(first.shown)자")
            #expect(records.jumps(of: 40).isEmpty, "조각 크기만큼 뛰었다: \(records.jumps(of: 40))")
            #expect(records.steps >= 32, "조각 8개를 \(records.steps)단계로만 그렸다")
            #expect(zip(records, records.dropFirst()).allSatisfy { $0.shown <= $1.shown }, "나타난 글자가 줄었다")
            #expect(await scene.clockStops(), "다 나타난 뒤에도 장면을 계속 그린다")
            #expect(scene.records("reply").last?.solid == text.count, "선명해지기 전에 시계가 멈췄다")
        }
    }

    // 통째로 온 완료 답을 옛 답으로 보거나, 가져온 고객 글까지 흐르게 하는 판정을 잡는다.
    @Test func wholeReplyFlowsButImportedCustomerMessageShowsAtOnce() async throws {
        try await RevealScene.run { scene in
            let text = plain(300)
            try await scene.complete("whole", text: text)
            #expect(await scene.revealed("whole", text.count), "끝까지 나타나지 않았다")
            let records = scene.records("whole")
            #expect((records.first?.shown ?? .max) < 30, "통째로 온 새 답이 0자에서 시작하지 않았다")
            #expect(records.steps >= 10, "\(records.steps)단계로만 그렸다")

            #expect(await scene.clockStops())
            let before = try await scene.settled()
            try await scene.create("customer", text: text, state: "completed", imported: true)
            let customer = try #require(scene.model.messages.items.last)
            try #require(customer.authorKind == .agent && customer.deliveryID == nil)
            #expect(await waitUntil(timeout: .seconds(5)) { (scene.metrics?.height ?? 0) - before.height >= 40 }, "고객 글이 보이지 않는다")
            try await Task.sleep(for: .milliseconds(300))
            #expect(scene.records("customer").isEmpty, "가져온 고객 글이 흘렀다")
        }
    }

    // 주제를 열 때 이미 받은 글을 0자부터 되풀이하기, 옛 답에 효과 걸기, 이어 온 조각을 바로 그리기를 잡는다.
    @Test func openingShowsReceivedTextAndOnlyLaterPiecesFlow() async throws {
        let opening = plain(240)
        try await RevealScene.run(last: [RevealScene.message("running", seq: 41, text: opening, state: "streaming")]) { scene in
            let atOpen = try #require(scene.records("running").first, "이어 받는 답의 기록이 없다")
            #expect(atOpen.shown == opening.count, "이미 받은 글이 바로 보이지 않았다: \(atOpen.shown)자")
            #expect(await scene.clockStops(), "글이 멈춘 동안에도 장면을 그린다")
            let known = scene.records("running").count
            let more = plain(160)
            scene.delta("running", more)
            try #require(await waitUntil { scene.model.messages.items.last?.text == opening + more },
                         "페이지의 첫 조각이 한 번만 남고 새 조각이 이어져야 한다")
            #expect(await scene.revealed("running", opening.count + more.count))
            let later = scene.records("running").dropFirst(known)
            #expect((later.first?.shown ?? .max) < opening.count + 40, "이어 온 조각이 한꺼번에 나타났다")
            #expect(Array(later).steps >= 10)
            #expect(scene.records("running").allSatisfy { $0.shown >= opening.count }, "이미 보이던 글이 사라졌다")
            #expect(Set(scene.probe.records.map(\.id)) == ["running"], "옛 완료 답이 흘렀다")
        }
    }

    // 실패·중단된 답을 완료처럼 0.6초 동안 마저 흘리는 구현을 잡는다.
    @Test(arguments: ["failed", "cancelled"]) func stoppedReplyShowsTheRestAtOnce(state: String) async throws {
        try await RevealScene.run { scene in
            let text = plain(700)
            try await scene.create("stopped")
            scene.delta("stopped", text)
            try #require(await waitUntil { (scene.records("stopped").last?.shown ?? 0) > 0 }, "흐르기 시작하지 않았다")
            try await scene.complete("stopped", text: text, state: state)
            #expect(await scene.revealed("stopped", text.count))
            // 바로 보이면 덜 나타난 마지막 장면에서 끝까지 한 번에 뛴다. 마저 흐르면 끝의 걸음은 60Hz에서 20자쯤이다.
            let before = try #require(scene.records("stopped").partial.last?.shown)
            #expect(text.count - before >= 200, "멈춘 뒤에도 흘렀다: 마지막 걸음 \(text.count - before)자")
            #expect(scene.records("stopped").last?.solid == text.count, "바로 선명해지지 않았다")
            #expect(await scene.clockStops())
        }
    }

    // 동작 줄이기를 무시하는 구현을 잡는다. 같은 창에서 켜기 전의 답은 흐르는지 먼저 본다.
    @Test func reduceMotionShowsTextAtOnce() async throws {
        try await RevealScene.run { scene in
            let text = plain(240)
            try await scene.complete("moving", text: text)
            #expect(await scene.revealed("moving", text.count))
            try #require(scene.records("moving").partial.count >= 10, "켜기 전의 답도 흐르지 않는다")
            #expect(await scene.clockStops())

            scene.h.change(SettingsKeys.reduceMotion, to: ReduceMotionSetting.alwaysOn.rawValue)
            let before = try await scene.settled()
            try await scene.create("calm")
            try await scene.stream("calm", pieces(text, of: 80), every: .milliseconds(100))
            try await scene.complete("calm", text: text)
            let after = try await scene.settled()
            #expect(after.height - before.height >= 40 && after.distance <= RevealScene.tolerance, "\(before) → \(after)")
            #expect(scene.records("calm").partial.isEmpty, "동작 줄이기인데 흘렀다")
        }
    }

    // '1초 넘게 못 그렸으면 바로 표시'가 다 나타난 뒤 쉬던 답에도 걸려 한꺼번에 튀는 결함과, 쉰 시간을 흐른 시간으로 세는 결함을 잡는다.
    @Test func textAfterARestFlowsAgain() async throws {
        try await RevealScene.run { scene in
            let opening = plain(80), more = plain(200)
            try await scene.create("rested")
            scene.delta("rested", opening)
            #expect(await scene.revealed("rested", opening.count))
            #expect(await scene.clockStops(), "글이 멈춘 동안에도 장면을 그린다")
            let last = try #require(scene.records("rested").last)
            try await Task.sleep(until: last.time + .milliseconds(1700), clock: .continuous)
            let known = scene.records("rested").count
            scene.delta("rested", more)
            #expect(await scene.revealed("rested", opening.count + more.count))
            let later = Array(scene.records("rested").dropFirst(known))
            #expect((later.first?.shown ?? .max) < opening.count + 30, "쉬었다 온 글이 한꺼번에 나타났다: \(later.first?.shown ?? -1)자")
            #expect(later.steps >= 10, "\(later.steps)단계로만 그렸다")
        }
    }

    // MARK: 스크롤(AC-04)

    // 화면에서 줄이 늘 때 따라가지 않기(끝나고서야 내려가기 포함)와, 밀어 올리기 없이 툭툭 옮기기를 잡는다.
    @Test func stayingAtBottomFollowsEveryLine() async throws {
        try await RevealScene.run { scene in
            let push = try scene.push()
            let start = try await scene.settled()
            let travelled = push.travelled, drawn = scene.entrance.shifts.all.count
            let text = plain(700)
            try await scene.create("long")
            var tops: Set<CGFloat> = []
            var followedMidway = false
            let feed = Task { try await scene.stream("long", pieces(text, of: 70), every: .milliseconds(120)) }
            defer { feed.cancel() }
            #expect(try await scene.watch(until: { scene.records("long").last?.shown == text.count }) { now in
                tops.insert(now.top)
                let shown = scene.records("long").last?.shown ?? 0
                if shown > 200, shown < 600, now.height - start.height >= 100, now.distance <= RevealScene.tolerance { followedMidway = true }
            })
            try await feed.value
            try await scene.complete("long", text: text)
            let after = try await scene.settled()
            #expect(after.height - start.height >= 150, "여러 줄이 늘지 않았다(장면 불성립): \(start) → \(after)")
            #expect(after.distance <= RevealScene.tolerance, "맨 아래를 따라가지 않았다: \(after)")
            #expect(followedMidway, "글이 흐르는 동안에는 맨 아래를 따라가지 않았다")
            #expect(tops.count >= 5, "줄마다 내려가지 않고 \(tops.count)번에 옮겼다")
            #expect(push.travelled - travelled >= 40, "줄이 늘 때 밀어 올리지 않았다: \(push.travelled - travelled)pt")
            let shifts = scene.entrance.shifts.all.dropFirst(drawn)
            #expect(Set(shifts.filter { $0 > 0.5 }.map { $0.rounded() }).count >= 5, "밀어 올리는 움직임을 그리지 않았다")
            // 스프링 꼬리가 잦아드는 동안은 기다린다.
            #expect(await waitUntil { (scene.entrance.shifts.all.last ?? .infinity) < 0.5 },
                    "제자리로 돌아오지 않았다: \(scene.entrance.shifts.all.last ?? -1)pt")
        }
    }

    // 줄마다 자라는 답 때문에 목록이 화면 밖 글의 높이를 부풀려 어림하는 결함(게으른 목록)을 잡는다(스크롤 막대가 흔들리고, 끝까지 내리면 빈 화면이 남는다).
    @Test func longReplyDoesNotInflateTheList() async throws {
        try await RevealScene.run { scene in
            let start = try await scene.settled()
            let text = plain(2400)
            try await scene.create("tall")
            var highest: CGFloat = 0
            let feed = Task { try await scene.stream("tall", pieces(text, of: 120), every: .milliseconds(80)) }
            defer { feed.cancel() }
            #expect(try await scene.watch(until: { scene.records("tall").last?.shown == text.count }) { highest = max(highest, $0.height) })
            try await feed.value
            try await scene.complete("tall", text: text)
            let after = try await scene.settled()
            #expect(after.height - start.height >= 700, "답이 창보다 길지 않다(장면 불성립): \(start) → \(after)")
            #expect(highest - after.height <= 100, "문서 높이가 실제보다 \(highest - after.height)pt 부풀었다")
            #expect(after.distance <= RevealScene.tolerance, "맨 아래를 따라가지 않았다: \(after)")
        }
    }

    // 연결이 끊겼다 이어지면 최신 글을 다시 받는다. 그때 끝쪽 행이 게으른 목록으로 옮겨져 읽던 자리가 밀리는 결함을 잡는다.
    @Test func reloadKeepsThePlaceBeingRead() async throws {
        try await RevealScene.run { scene in
            let texts = (1...6).map { plain(150 + $0 * 40) }
            for (index, text) in texts.enumerated() { try await scene.complete(new: "n\(index)", text: text) }
            #expect(await scene.clockStops())
            _ = try await scene.settled()
            let moved = try scene.scrollUp(by: 260)
            try await Task.sleep(for: .milliseconds(200))
            let bodies = texts.indices.map { scene.records("n\($0)").last?.body }
            let generation = scene.model.messages.generation
            await scene.reload(adding: texts)
            #expect(await waitUntil { scene.model.messages.generation > generation }, "다시 받지 않았다(장면 불성립)")
            #expect(scene.model.messages.items.count == 46)
            try await Task.sleep(for: .milliseconds(500))
            let after = try #require(scene.metrics)
            #expect(abs(after.top - moved.top) <= 1, "다시 받자 자리를 잃었다: \(moved) → \(after)")
            // 멀리 있는 답은 빈자리라 다시 만들어진다. 화면 가까이에 있는 답만 본다.
            for index in 3..<texts.count {
                let known = scene.records("n\(index)").count
                try await scene.rewrite("n\(index)", text: texts[index] + "!")
                #expect(await waitUntil { scene.records("n\(index)").count > known }, "글을 바꿔도 답이 기록되지 않는다")
                #expect(scene.records("n\(index)").last?.body == bodies[index], "다시 받자 행이 새로 만들어졌다")
            }
        }
    }

    // 화면 밖의 지난 글이 바뀔 때 게으른 목록이 높이를 새로 어림해, 그 아래의 보던 자리가 밀리는 결함을 잡는다.
    @Test(arguments: [0, 400], [true, false]) func olderRowChangeKeepsThePlace(up: Int, tall: Bool) async throws {
        let text = tall ? Self.tallOpening : plain(60)
        try await RevealScene.run(last: [RevealScene.message("tall", seq: 41, text: text, state: "streaming")]) { scene in
            let before = up > 0 ? try scene.scrollUp(by: CGFloat(up)) : try await scene.settled()
            try await Task.sleep(for: .milliseconds(200))
            // 처음부터 화면 밖에 있던 글. 새 글의 높이는 원래와 같다.
            for (id, seq) in [("m20", 20), ("m6", 6)] {
                var worst = before
                try await scene.rewrite(id, seq: seq, text: "바뀐 대화 \(seq)입니다. 목록이 창보다 길어지게 한 줄을 조금 길게 씁니다.")
                let end = ContinuousClock.now + .milliseconds(400)
                #expect(try await scene.watch(until: { ContinuousClock.now > end }) { now in
                    if abs(now.fromEnd - before.fromEnd) > abs(worst.fromEnd - before.fromEnd) { worst = now }
                })
                #expect(abs(worst.fromEnd - before.fromEnd) <= RevealScene.tolerance, "\(id)이 바뀌자 밀렸다: \(before) → \(worst)")
            }
        }
    }

    // 답이 쌓이면 멀리 있는 답은 빈자리로 바꿔 둔다. 그 높이가 틀려 맨 아래나 보던 자리를 잃거나, 돌아와도 글이 비어 있는 결함을 잡는다.
    // 창 폭을 바꾼 뒤에도 같아야 한다.
    @Test(arguments: [false, true]) func manyRepliesKeepThePlace(resized: Bool) async throws {
        try await RevealScene.run { scene in
            let start = try await scene.settled()
            for index in 0..<40 { try await scene.create("n\(index)", text: plain(60 + index * 5), state: "completed") }
            #expect(await scene.clockStops())
            if resized {
                try await Task.sleep(for: .seconds(4))
                scene.window.setContentSize(NSSize(width: 1000, height: 768))
            }
            // 바뀐 뒤 한동안 그대로여야 빈자리가 된다.
            try await Task.sleep(for: .seconds(4))
            let after = try await scene.settled()
            #expect(after.height - start.height >= 3 * after.visible, "멀리 있는 답이 없다(장면 불성립): \(after)")
            #expect(after.distance <= RevealScene.tolerance, "맨 아래를 잃었다: \(after)")

            // 빈자리였던 답까지 올라간다. 문서 높이가 그대로면 빈자리의 높이가 실제와 같다.
            var moved = after
            while moved.top > start.height {
                moved = try scene.scrollUp(by: 300)
                try await Task.sleep(for: .milliseconds(60))
                let now = try #require(scene.metrics)
                #expect(abs(now.fromEnd - moved.fromEnd) <= 1 && abs(now.height - after.height) <= 1, "보던 자리가 밀렸다: \(moved) → \(now)")
                #expect(try scene.blankBand() < 100, "돌아왔는데 글이 비어 있다: \(now)")
            }

            // 멀리 있는 답의 글이 길어지면 높이를 다시 잰다. 빈자리였다면 새로 만들어지므로 나타내기 기록은 남지 않는다.
            try scene.scrollToEnd()
            try await Task.sleep(for: .seconds(4))
            let known = scene.records("n0").count
            try await scene.rewrite("n0", text: plain(900))
            let taller = await waitUntil(timeout: .seconds(5)) { (scene.metrics?.height ?? 0) - after.height >= 60 }
            #expect(taller, "바뀐 글의 높이가 반영되지 않았다: \(scene.state)")
            #expect(scene.records("n0").count == known, "멀리 있는 답을 계속 그려 두었다")
        }
    }

    // 탑승권이 있는 답을 빈자리로 바꿔 두면 새 글 없이 접히고 나타날 때 높이가 옛값으로 남는다. 돌아가면 보던 글이 밀린다.
    @Test func farTicketKeepsItsRealHeight() async throws {
        try await RevealScene.run { scene in
            let server = scene.h.server, model = scene.model
            @MainActor func update(_ id: Int, _ entries: [TicketScene.Entry]) async -> Bool {
                server.emit(
                    "topic.updated", id: "e-ticket-\(id)",
                    data: #"{"topic":\#(TicketScene.topic(entries)),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
                return await waitUntil { model.ticketMessageIDs(model.messages.items) == (entries.isEmpty ? [] : ["msg_head"]) }
            }
            server.emit(
                "message.created", id: "e-ticket-0",
                data: #"{"topic_id":"\#(RevealScene.topic)","message":\#(TicketScene.answer(seq: 100)),"deliveries":[]}"#)
            try #require(await waitUntil { model.messages.items.last?.id == "msg_head" })
            try #require(await update(1, [TicketScene.Entry()]), "탑승권이 뜨지 않았다(장면 불성립)")
            for index in 0..<40 { try await scene.create("n\(index)", text: plain(60 + index * 5), state: "completed") }
            #expect(await scene.clockStops())
            // 바뀐 뒤 한동안 그대로여야 빈자리가 된다.
            try await Task.sleep(for: .seconds(4))
            let open = try await scene.settled()

            let folds = VoiceTicketCard.height - ClosedDelegationRow.height
            #expect(await update(2, []))
            #expect(await waitUntil { abs((scene.metrics?.height ?? 0) - (open.height - folds)) <= 1 }, "접힌 높이가 아니다: \(open) → \(scene.state)")
            #expect(try await scene.settled().distance <= RevealScene.tolerance, "맨 아래를 잃었다: \(scene.state)")

            // 접힌 답이 빈자리가 된 뒤 보고를 다시 시도하면 탑승권이 돌아온다.
            try await Task.sleep(for: .seconds(4))
            #expect(await update(3, [TicketScene.Entry()]))
            #expect(await waitUntil { abs((scene.metrics?.height ?? 0) - open.height) <= 1 }, "펼친 높이가 아니다: \(open) → \(scene.state)")
            #expect(try await scene.settled().distance <= RevealScene.tolerance, "맨 아래를 잃었다: \(scene.state)")
        }
    }

    // 답이 아직 나타나는 중에 새 글이 붙으면 그 답의 남은 줄을 따라가지 않아 새 글이 아래로 밀려나는 결함을 잡는다.
    @Test func rowAppendedDuringTheRevealStaysInView() async throws {
        try await RevealScene.run { scene in
            let text = plain(1500)
            try await scene.complete("whole", text: text)
            try #require(await waitUntil { (scene.records("whole").last?.shown ?? 0) > 0 }, "흐르기 시작하지 않았다")
            try await scene.create("next")
            try #require((scene.records("whole").last?.shown ?? .max) < text.count - 300, "새 글이 붙기 전에 다 나타났다(장면 불성립)")
            let appended = try #require(scene.metrics)
            #expect(await scene.revealed("whole", text.count))
            let after = try await scene.settled()
            #expect(after.height - appended.height >= 40, "새 글이 붙은 뒤 답이 늘지 않았다(장면 불성립): \(appended) → \(after)")
            #expect(after.distance <= RevealScene.tolerance, "새 글이 화면 아래로 밀려났다: \(after)")
        }
    }

    // 완료될 때 행을 새로 만들어, 나타내기와 밀어 올리기가 끊기는 결함을 잡는다.
    @Test func completingKeepsTheSameRow() async throws {
        try await RevealScene.run { scene in
            let text = plain(600)
            try await scene.create("reply")
            try await scene.stream("reply", pieces(text, of: 100), every: .milliseconds(80))
            try #require((scene.records("reply").last?.shown ?? .max) < text.count, "완료 전에 다 나타났다(장면 불성립)")
            let body = try #require(scene.records("reply").last?.body)
            try await scene.complete("reply", text: text)
            #expect(await scene.revealed("reply", text.count))
            #expect(scene.records("reply").allSatisfy { $0.body == body }, "완료될 때 말풍선이 새로 만들어졌다")
        }
    }

    /// 창보다 긴 진행 중 답. 위로 400pt 올려도 그 행이 보이는 영역에 걸쳐 있어 커진 높이가 바로 반영된다.
    private static let tallOpening = (1...7).map { "\($0)번째 문단 " + plain(280) }.joined(separator: "\n\n")
    private static let tallCount = tallOpening.filter { !$0.isNewline }.count

    // 올려 읽는 중에 화면의 줄이 늘면 끌어내리는 결함을 잡는다.
    @Test func readingAboveKeepsPositionWhileTextFlows() async throws {
        try await RevealScene.run(last: [RevealScene.message("tall", seq: 41, text: Self.tallOpening, state: "streaming")]) { scene in
            let moved = try scene.scrollUp(by: 400)
            let more = plain(500)
            try await scene.stream("tall", pieces(more, of: 125), every: .milliseconds(100))
            var worst = moved
            #expect(try await scene.watch(until: { scene.records("tall").last?.shown == Self.tallCount + more.count }) { now in
                if abs(now.top - moved.top) > abs(worst.top - moved.top) { worst = now }
            }, "끝까지 나타나지 않았다: \(scene.records("tall").last?.shown ?? -1)자")
            try await Task.sleep(for: .milliseconds(400))
            let after = try #require(scene.metrics)
            #expect(after.height - moved.height >= 40, "글이 늘지 않았다(장면 불성립): \(moved) → \(after)")
            #expect(scene.records("tall").partial.count >= 10, "흐르지 않았다(장면 불성립)")
            #expect(abs(worst.top - moved.top) <= 1 && abs(after.top - moved.top) <= 1, "보던 자리를 잃었다: \(moved) → \(worst), \(after)")
        }
    }

    // 따라가기 신호가 줄마다 다시 켜져, 올린 뒤에도 끌어내리는 결함을 잡는다.
    @Test func scrollingUpWhileFollowingStopsFollowing() async throws {
        try await RevealScene.run(last: [RevealScene.message("tall", seq: 41, text: Self.tallOpening, state: "streaming")]) { scene in
            let start = try #require(scene.metrics)
            let first = plain(900), more = plain(300)
            scene.delta("tall", first)
            try #require(await waitUntil { (scene.metrics?.top ?? 0) - start.top >= 40 }, "따라가기가 시작되지 않았다")
            let moved = try scene.scrollUp(by: 400)
            try #require((scene.records("tall").last?.shown ?? .max) < Self.tallCount + first.count, "올리기 전에 다 나타났다(장면 불성립)")
            scene.delta("tall", more)
            var worst = moved
            #expect(try await scene.watch(until: { scene.records("tall").last?.shown == Self.tallCount + first.count + more.count }) { now in
                if abs(now.top - moved.top) > abs(worst.top - moved.top) { worst = now }
            })
            try await Task.sleep(for: .milliseconds(400))
            let after = try #require(scene.metrics)
            #expect(after.height - moved.height >= 40, "올린 뒤 글이 늘지 않았다(장면 불성립): \(moved) → \(after)")
            #expect(abs(worst.top - moved.top) <= 1 && abs(after.top - moved.top) <= 1, "올린 자리를 빼앗겼다: \(moved) → \(worst), \(after)")
        }
    }

    // MARK: 밀지 않음(AC-08)

    /// 답 하나를 끝까지 흘리며 밀기 값이 바뀐 정도를 잰다.
    private func pushes(_ scene: RevealScene, _ id: String) async throws -> (count: Double, travelled: CGFloat, limit: CGFloat) {
        let push = try scene.push()
        let count = push.step.count, travelled = push.travelled
        var limit: CGFloat = 0
        let text = plain(320)
        try await scene.create(id)
        let feed = Task { try await scene.stream(id, pieces(text, of: 80), every: .milliseconds(100)) }
        defer { feed.cancel() }
        #expect(try await scene.watch(until: { scene.records(id).last?.shown == text.count }) { _ in limit = max(limit, push.remainingLimit) })
        try await feed.value
        try await scene.complete(id, text: text)
        try #require(scene.records(id).partial.count >= 10, "흐르지 않았다(장면 불성립)")
        #expect(await scene.clockStops())
        return (push.step.count - count, push.travelled - travelled, limit)
    }

    // 글 아래에 다른 줄이 있는데 글만 밀어 겹치는 결함과, 밀지 않느라 따라가기까지 놓치는 결함을 잡는다.
    // 같은 창에서 그 줄이 없을 때는 미는지 먼저 본다(밀기 값이 늘 0이어서 통과하는 일을 막는다).
    @Test(arguments: RevealScene.Below.allCases) fileprivate func rowsBelowTheReplyAreNotPushedOver(below: RevealScene.Below) async throws {
        try await RevealScene.run(tower: below == .devRoom, install: { if below == .callEnded { RevealScene.installCall($0) } }) { scene in
            let free = try await pushes(scene, "free")
            try #require(free.travelled > 0, "아래에 아무것도 없는데 밀지 않았다")
            try await scene.place(below)
            let push = try scene.push()
            #expect(await waitUntil(timeout: .seconds(5)) { push.remainingLimit == 0 }, "줄이 생겼는데 밀기가 남았다: \(push.remainingLimit)pt")
            let before = try await scene.settled()
            try #require(before.distance <= RevealScene.tolerance, "줄이 생긴 뒤 맨 아래가 아니다: \(before)")

            let covered = try await pushes(scene, "covered")
            #expect(covered == (0, 0, 0), "\(below.rawValue)이 아래에 있는데 밀었다: \(covered)")
            let after = try await scene.settled()
            #expect(after.height - before.height >= 40, "글이 늘지 않았다(장면 불성립): \(before) → \(after)")
            #expect(after.distance <= RevealScene.tolerance, "맨 아래에 닿지 않았다: \(after)")
        }
    }

    // 미는 중에 대기 카드가 생겨도 남은 밀기를 끝까지 하거나 그 뒤 줄에서 다시 미는 결함을 잡는다.
    @Test func cardArrivingMidPushEndsThePush() async throws {
        try await RevealScene.run { scene in
            let push = try scene.push()
            let travelled = push.travelled
            let text = plain(1200)
            let parts = pieces(text, of: 60)
            try await scene.create("reply")
            try await scene.stream("reply", Array(parts.prefix(8)), every: .milliseconds(100))
            try #require(push.travelled > travelled && push.remainingLimit > 0, "밀기가 시작되지 않았다")
            // 카드를 기다리는 동안에도 글이 계속 흐르게 한다.
            let feed = Task { try await scene.stream("reply", Array(parts.dropFirst(8)), every: .milliseconds(100)) }
            defer { feed.cancel() }
            try await scene.place(.pending)
            #expect(await waitUntil(timeout: .seconds(3)) { push.remainingLimit == 0 }, "카드가 생겼는데 밀기가 남았다")
            let stopped = push.travelled
            let shown = try #require(scene.records("reply").last?.shown)
            try #require(shown < text.count - 200, "카드가 생기기 전에 글이 끝났다(장면 불성립): \(shown)자")
            var limit: CGFloat = 0
            #expect(try await scene.watch(until: { scene.records("reply").last?.shown == text.count }) { _ in limit = max(limit, push.remainingLimit) })
            try await feed.value
            #expect(push.travelled == stopped && limit == 0, "카드가 있는데 다시 밀었다: \(push.travelled - stopped)pt")
            let after = try await scene.settled()
            #expect(after.distance <= RevealScene.tolerance, "맨 아래에 닿지 않았다: \(after)")
        }
    }

    // MARK: 비용(AC-07)

    // 장면마다 글자 수만큼 드는 계산, 긴 답에서 배치·그리기가 밀리는 것을 잡는다.
    // 부하는 값을 키우기만 하므로 세 번까지 재어 멈춘 창과 흐르는 답의 가장 좋은 값끼리 견준다. 기준(4ms, 8.3ms)은 그대로다.
    // 장면 간격은 다른 시험과 메인 스레드를 다투면 잴 수 없어 이 시험만 따로 돌릴 때 `HEJO_MEASURE_FRAMES=1`로 켠다. 계산 시간은 늘 본다.
    @Test func longReplyKeepsItsFramesCheap() async throws {
        let measuresIntervals = ProcessInfo.processInfo.environment["HEJO_MEASURE_FRAMES"] == "1"
        try await RevealScene.run { scene in
            let screen = try #require(scene.window.screen ?? NSScreen.main, "화면이 없어 장면 간격을 잴 수 없다")
            let text = mixedMarkdown()
            var bestCost = Double.infinity, bestStill = Double.infinity, bestMoving = Double.infinity
            for attempt in 1...3 {
                try #require(await scene.clockStops())
                let still = FrameMeter()
                still.start(on: screen)
                try await Task.sleep(for: .seconds(1))
                still.stop()
                try #require(!measuresIntervals || still.intervals.count >= 20, "화면 갱신이 오지 않는다(화면이 꺼졌거나 창이 가려졌다): \(still.intervals.count)번")

                let id = "long\(attempt)"
                try await scene.create(id)
                let meter = FrameMeter()
                meter.start(on: screen)
                try await scene.stream(id, pieces(text, of: 120), every: .milliseconds(80))
                try await scene.complete(id, text: text)
                let done = await waitUntil(timeout: .seconds(12)) { scene.records(id).last.map { $0.solid == $0.total } == true }
                meter.stop()

                let records = scene.records(id)
                try #require((records.last?.total ?? 0) >= 5000, "글이 5,000자보다 짧다: \(records.last?.total ?? 0)자")
                bestStill = min(bestStill, p95(still.intervals))
                guard done, records.steps >= 100 else { continue }   // 부하로 장면이 모자란 회차는 세지 않는다.
                // 같은 화면 갱신에서 두 번 계산한 장면은 하나로 세고, 그릴 것이 없어 시계가 쉰 사이는 간격에 넣지 않는다.
                var intervals: [Double] = []
                var previous = records[0]
                for record in records.dropFirst() {
                    let gap = Double((record.time - previous.time) / .milliseconds(1)) / 1000
                    if gap < 0.002 { continue }
                    if previous.solid < previous.total { intervals.append(gap) }
                    previous = record
                }
                let cost = p95(records.map(\.cost)), moving = p95(intervals)
                func ms(_ value: Double) -> String { String(format: "%.2fms", value * 1000) }
                print("[answer-reveal] 디버그 빌드 \(attempt)회: \(records.last?.total ?? 0)자, 장면 \(records.count)개, 계산 p95 \(ms(cost)), "
                    + "장면 간격 p95 \(ms(moving)), 멈춘 창의 갱신 간격 p95 \(ms(p95(still.intervals))), 차이 \(ms(moving - p95(still.intervals))), "
                    + "흐르는 동안 화면 갱신 간격 p95 \(ms(p95(meter.intervals)))")
                bestCost = min(bestCost, cost)
                bestMoving = min(bestMoving, moving)
                if bestCost <= 0.004, !measuresIntervals || bestMoving - bestStill <= 0.0083 { break }
            }
            #expect(bestCost <= 0.004, "장면 계산 95백분위가 4ms를 넘는다: \(bestCost * 1000)ms")
            #expect(!measuresIntervals || bestMoving - bestStill <= 0.0083, "장면 간격 95백분위가 멈춘 창보다 8.3ms 넘게 늘었다: \((bestMoving - bestStill) * 1000)ms")
        }
    }

    // 시계나 장면 상태를 목록에 두어 장면마다 다른 행까지 다시 그리는 결함을 잡는다.
    // 위로 조금 올려 따라가기(줄마다 목록을 다시 그린다)를 끄고, 함께 보이는 앞 답이 다시 그려진 횟수를 센다.
    @Test func flowingReplyDoesNotRedrawOtherRows() async throws {
        try await RevealScene.run { scene in
            let first = plain(60), opening = plain(240), more = plain(700)
            try await scene.complete("first", text: first)
            #expect(await scene.revealed("first", first.count))
            try await scene.create("second")
            scene.delta("second", opening)
            #expect(await scene.revealed("second", opening.count))
            #expect(await scene.clockStops())
            _ = try scene.scrollUp(by: 100)
            #expect(await scene.clockStops())
            // 앞 답이 다시 그려지면 기록이 실제로 느는지 먼저 본다(느는 일이 없으면 이 시험은 늘 통과한다).
            let still = scene.records("first").count
            try await scene.rewrite("first", text: first + "!")
            try #require(await waitUntil { scene.records("first").count > still }, "앞 답을 다시 그려도 기록되지 않는다")
            #expect(await scene.clockStops())
            let known = scene.records("first").count, drawn = scene.records("second").count
            scene.delta("second", more)
            #expect(await scene.revealed("second", opening.count + more.count))
            let frames = scene.records("second").count - drawn, others = scene.records("first").count - known
            try #require(frames >= 20, "흐르지 않았다(장면 불성립): \(frames)장면")
            #expect(others <= 5, "\(frames)장면 동안 앞 답을 \(others)번 다시 그렸다")
        }
    }

    // MARK: 검색 사진(AC-09)

    // 글보다 사진이 먼저 나오기, 끝내 나오지 않기, 옛 답의 사진까지 기다리게 하기를 잡는다. 사진은 화면에 처음 나올 때 한 번 읽는다.
    @Test func searchPhotoWaitsForTheTextButOldPhotoShowsAtOnce() async throws {
        let image = try jpeg()
        let old = Arrivals(), new = Arrivals()
        let last = RevealScene.message("answered", seq: 41, text: plain(60), photo: "att_old")
        try await RevealScene.run(last: [last], install: { server in
            for (id, arrivals) in [("att_old", old), ("att_new", new)] {
                server.plugin("GET", "/topics/\(RevealScene.topic)/attachments/\(id)") { _ in
                    arrivals.note()
                    return .ok(#"{"id":"\#(id)","name":"검색 결과.jpg","mime":"image/jpeg","size":\#(image.count),"data_base64":"\#(image.base64EncodedString())"}"#)
                }
            }
        }) { scene in
            let photos = scene.model.attachmentPhotos
            @MainActor func shown(_ id: String) -> Bool { photos.image(for: .init(topicID: RevealScene.topic, attachmentID: id)) != nil }
            #expect(await waitUntil(timeout: .seconds(5)) { shown("att_old") }, "옛 답의 사진이 바로 보이지 않는다")
            #expect(scene.records("answered").isEmpty, "옛 답이 흘렀다")

            let text = plain(400)
            try await scene.complete("found", text: text, photo: "att_new")
            #expect(await scene.revealed("found", text.count))
            #expect(await waitUntil(timeout: .seconds(5)) { shown("att_new") }, "글이 다 나타났는데 사진이 보이지 않는다")
            let records = scene.records("found")
            try #require(records.partial.count >= 10, "글이 흐르지 않았다(장면 불성립)")
            let whole = try #require(records.first { $0.shown == text.count }?.time)
            let asked = try #require(new.first)
            #expect(asked >= whole, "글이 다 나타나기 \(whole - asked) 전에 사진이 나왔다")
        }
    }
}

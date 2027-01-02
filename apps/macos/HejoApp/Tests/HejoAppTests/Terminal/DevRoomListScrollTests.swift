// 맨 아래로 내려간 대화에 지난 글이 하나도 안 보이는 버그(작업 a5bd90f3)의 창 회귀 시험.
// 지난 글은 게으른 목록에 있어 그리지 않은 글의 높이를 어림한다. 어림이 실제보다 길면 화면에 걸친 끝부분이 비는데,
// 고치기 전에는 맨 아래 표식만 보여도 글이 있다고 보아 되살리지 않았다.
// 고치기 전 실패하는 조건: 높이가 고르지 않은 글(아래 생성기의 씨앗)로 AC-1·2·4a·5a·5b·6의 장면을 열거나 크기를 바꿀 때.
// 균일한 글로는 나지 않는다. 씨앗·글 수·창 크기를 바꾸면 고치기 전에도 통과할 수 있으니 함께 다시 확인한다.
// 앱 안의 판정값은 쓰지 않는다. 목록 그림의 빈 띠와, 번호를 넣은 지난 글의 접근성 틀만 본다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

// MARK: 재현 글

/// 씨앗이 같으면 늘 같은 글이 나온다.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}

@MainActor private enum Story {
    /// 흐르는 답의 글에 넣는 표시. 지난 글로 세지 않는다.
    static let flowing = "흐르는답"

    static func tag(_ seq: Int) -> String { String(format: "글%03d", seq) }

    /// 긴 글은 일부만 보일 수 있어 문단·항목·칸·코드 줄마다 표시를 넣는다.
    static func text(_ tag: String, user: Bool, _ random: inout SeededRandom) -> String {
        let line = "\(tag) 남긴 설명 문장입니다. 개발 상황과 다음 할 일을 조금 길게 적습니다. "
        if user { return String(repeating: "\(tag) 왜 그래? 확인해 줘. ", count: Int.random(in: 1...4, using: &random)) }
        switch Int.random(in: 0..<6, using: &random) {
        case 0: return "네, \(tag) 알겠습니다."
        case 1: return String(repeating: line, count: Int.random(in: 2...12, using: &random))
        case 2:
            return "## \(tag) 정리\n\n" + (1...Int.random(in: 4...25, using: &random)).map { "- **항목 \($0)** \(line)" }.joined(separator: "\n")
        case 3:
            return "\(tag) 표입니다.\n\n| 이름 | 값 | 비고 |\n|---|---|---|\n"
                + (1...Int.random(in: 3...20, using: &random)).map { "| 항목 \($0) | \($0 * 3) | \(line) |" }.joined(separator: "\n")
        case 4:
            return "```swift\n" + (1...Int.random(in: 5...50, using: &random)).map { "let value\($0) = \($0) // \(tag)" }.joined(separator: "\n")
                + "\n```\n\n" + line
        default:
            return (1...Int.random(in: 3...10, using: &random)).map { _ in String(repeating: line, count: 4) }.joined(separator: "\n\n")
        }
    }

    /// 순번 홀수는 사용자, 짝수는 직원. `streaming`이면 마지막 답이 쓰는 중이다.
    static func page(seed: UInt64, count: Int, streaming: Bool) -> String {
        var random = SeededRandom(state: seed &* 977)
        return Fixture.page((1...count).map { seq in
            let user = seq % 2 == 1, flows = streaming && seq == count
            return Fixture.message(
                "m\(seq)", topic: "topic_a", seq: seq, user: user,
                text: MessageFollowScrollTests.jsonEscaped(text(flows ? flowing : tag(seq), user: user, &random)),
                state: flows ? "streaming" : "completed", delivery: flows ? "dlv_run" : nil)
        })
    }
}

// MARK: 장면

@MainActor private final class ListScene {
    struct Setup: Sendable, CustomTestStringConvertible {
        var seed: UInt64
        var height: CGFloat
        var count = 60
        var devRoom = true
        var streaming = false
        var fullStage = false
        var testDescription: String {
            "씨앗 \(seed), 높이 \(Int(height)), 글 \(count)개, 개발실 창 \(devRoom ? "있음" : "없음")\(streaming ? ", 답이 흐름" : "")"
        }
    }

    /// 목록 끝에 있어야 하는 줄.
    enum Tail: String { case devRoom = "개발실 창", pending = "대기 카드", callEnded = "통화 종료 줄", flowing = "흐르는 답" }

    /// 화면 밖에서 잰 한 장면.
    struct Look: CustomStringConvertible {
        /// 목록의 보이는 영역(화면 좌표, 위가 큰 값).
        var area: CGRect
        var distance: CGFloat
        var band: CGFloat
        /// 보이는 지난 글의 번호.
        var seen: [Int]
        /// 끝쪽 줄마다 화면 좌표의 틀.
        var tails: [Tail: CGRect]
        /// 입력칸까지 읽혔는가. 글이 안 보이는 것과 접근성을 못 읽은 것을 가른다.
        var readable: Bool
        /// 보이는 영역 위 끝에서 끝쪽 맨 위 줄까지, 곧 지난 글이 보일 공간. 화면 밖으로 밀려난 줄은 자리를 차지하지 않는다.
        var space: CGFloat { area.maxY - (tails.values.filter { $0.minY < area.maxY && $0.maxY > area.minY }.map(\.maxY).max() ?? area.minY) }
        var description: String {
            "빈 띠 \(Int(band))pt, 거리 \(Int(distance))pt, 보이는 지난 글 \(seen), 남은 공간 \(Int(space))pt, 목록 \(Int(area.width))×\(Int(area.height))"
        }
    }

    struct Place: Equatable { var top, height, visible, width: CGFloat }

    /// 이보다 긴 빈 띠는 빈 화면이다(정상 화면은 0~30pt, 빈 화면은 122pt부터였다).
    static let blankLimit: CGFloat = 60
    /// 끝쪽 줄 위에 이만큼은 있어야 지난 글이 보여야 한다고 말할 수 있다.
    static let neededSpace: CGFloat = 60

    let h: TerminalHarness
    let window: NSWindow
    let setup: Setup
    private let engines: Engines
    private var events = 0
    private var replyIndex = 0
    private(set) var expected: Set<Tail> = []

    @MainActor final class Engines { var made: [FakeVoiceEngine] = [] }

    private init(h: TerminalHarness, window: NSWindow, setup: Setup, engines: Engines) {
        self.h = h
        self.window = window
        self.setup = setup
        self.engines = engines
        if setup.devRoom { expected.insert(.devRoom) }
        if setup.streaming { expected.insert(.flowing) }
    }

    /// `signing`을 주면 앱이 앞에 있는 것으로 치고, 보인 글을 거기에 적는다.
    static func run(_ setup: Setup, calls: Bool = false, signing: ApprovalSigning? = nil, _ body: (ListScene) async throws -> Void) async throws {
        let engines = Engines()
        let project = setup.fullStage ? ControlRoomScene.projectID : "proj_a"
        let h = await TerminalHarness.make(pushSigning: signing) { server in
            if calls { installCall(server) }
            if setup.fullStage { ControlRoomScene.install(server) }
            let first = topic(devRoom: setup.devRoom, project: project)
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page(
                [first, Fixture.topic("topic_b", project: project, title: "견적 정리", no: 2)], counts: Fixture.counts)))
            server.plugin("GET", "/topics/topic_a", .ok(first))
            server.plugin("GET", "/topics/topic_a/messages", .ok(Story.page(seed: setup.seed, count: setup.count, streaming: setup.streaming)))
        } makeVoiceEngine: {
            let engine = FakeVoiceEngine()
            engines.made.append(engine)
            return engine
        }
        let (defaults, cleanup) = makeDefaults()
        let context = navigationFixture(defaults)
        h.model.navigation.context = context
        let client = FakeStudioSessionClient()
        await client.setJobs([StudioFixture.leadJob("L", topicID: "topic-L")])
        let session = HeadDevSession(client: client, server: { "server-1" }, interval: .milliseconds(50))
        let width: CGFloat = setup.fullStage ? 1360 : 520
        if setup.fullStage {
            _ = await h.model.enterHead(topic: "topic_a")
            try #require(await waitUntil { h.model.selectedTopic?.devLink != nil })
            let link = try #require(h.model.selectedTopic?.devLink)
            _ = h.model.devRooms.session(topicID: "topic_a", link: link) { session }
            h.model.resizeTerminal(contentWidth: width)
            h.model.setChatWidth(520)
        }
        let fixture = ListChatFixture(model: h.model, session: session, stageWidth: setup.fullStage ? width : nil)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .environment(\.hejoReduceMotion, !setup.fullStage)
            .transformEnvironment(\.appearsActive) { if signing != nil { $0 = true } }.memoryPhotos()
        let size = CGSize(width: width, height: setup.height)
        let window = setup.fullStage ? RowInteraction.showUncovered(fixture, size: size) : RowInteraction.show(fixture, size: size)
        defer {
            RowInteraction.close(window)
            h.model.shutdown()
            h.cleanup()
            cleanup()
            withExtendedLifetime(context) {}
        }
        if setup.fullStage {
            try #require(await waitUntil { session.workspace.visible && session.workspace.selectedID == "L" },
                         "장면 불성립: 보이는 작업 영역이 짝을 열지 않았다")
        }
        try await body(ListScene(h: h, window: window, setup: setup, engines: engines))
    }

    private static func topic(devRoom: Bool, project: String) -> String {
        let json = Fixture.topic("topic_a", project: project, title: "헤드라인 후보", no: 1, status: "BOARDING")
        guard devRoom else { return json }
        return String(json.dropLast())
            + #","dev_link":{"job_id":"L","topic_id":"topic-L","flight":"HJ042","title":"답 복사 버튼 추가","lead":"dev","attention":null,"hold":null,"stage":"build","status":"boarding"}}"#
    }

    // MARK: 재기

    /// 긴 대화의 목록. 다른 주제나 뒷면의 짧은 목록은 잡지 않는다.
    private var list: NSScrollView? {
        func search(_ view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView)
    }

    var place: Place? {
        guard let list, let document = list.documentView else { return nil }
        let visible = list.documentVisibleRect, height = document.frame.height
        return Place(top: document.isFlipped ? visible.minY : height - visible.maxY, height: height, visible: visible.height, width: visible.width)
    }

    func distance(_ place: Place) -> CGFloat {
        place.height - MessageFollowScrollTests.bottomPadding - place.top - place.visible
    }

    /// 그림과 거리를 먼저 잰다. 접근성을 처음 읽으면 목록이 다시 배치돼, 읽은 바로 뒤의 그림은 정상이어도 비고 비었던 화면은 되살아난다.
    /// 같은 까닭으로 접근성은 한 번 읽어 깨우고 목록이 멈춘 뒤의 값을 쓴다.
    func look() async -> Look? {
        guard let list, let place else { return nil }
        let shot = (distance: distance(place), band: band(list))
        _ = RowInteraction.nodes(window)
        await rest(.milliseconds(150))
        let area = window.convertToScreen(list.convert(list.bounds, to: nil))
        var seen: Set<Int> = [], tails: [Tail: CGRect] = [:]
        var readable = false
        func note(_ tail: Tail, _ frame: CGRect) { tails[tail] = tails[tail]?.union(frame) ?? frame }
        for node in RowInteraction.nodes(window) {
            if node.role == "AXTextArea" {
                readable = true
                continue
            }
            let id = node.identifier ?? ""
            if id.hasPrefix("chat.devRoomWindow") { note(.devRoom, node.frame) }
            if id == "voice.callAgain" { note(.callEnded, node.frame) }
            for text in [node.value, node.label, node.title].compactMap({ $0 }) {
                if text.contains(Story.flowing) { note(.flowing, node.frame) }
                // 카드의 첫 줄이라 카드 안쪽 여백(12)만큼 위가 카드의 끝이다.
                if text.contains("CLEARANCE REQUEST") { note(.pending, node.frame.insetBy(dx: 0, dy: -12)) }
                if let mark = text.range(of: #"글\d{3}"#, options: .regularExpression), let seq = Int(text[mark].dropFirst()) {
                    let shown = node.frame.intersection(area)
                    if !shown.isNull, shown.width > 1, shown.height > 1 { seen.insert(seq) }
                }
            }
        }
        // 정착한 뒤의 배치에서 내용이 늘어 맨 아래를 놓치는 일도 잡게 두 번 잰 거리 가운데 먼 쪽을 쓴다.
        return Look(area: area, distance: max(shot.distance, self.place.map(distance) ?? .infinity), band: shot.band, seen: seen.sorted(), tails: tails, readable: readable)
    }

    /// 보이는 목록에서 아무것도 그려지지 않은 가장 긴 세로 구간(`AnswerRevealWindowTests`의 `blankBand`와 같은 방법). 뜨지 못하면 무한대다.
    private func band(_ list: NSScrollView) -> CGFloat {
        guard let image = list.bitmapImageRepForCachingDisplay(in: list.bounds), image.pixelsHigh > 0 else { return .infinity }
        list.cacheDisplay(in: list.bounds, to: image)
        var longest = 0, current = 0
        for y in 0..<image.pixelsHigh {
            let line = stride(from: image.pixelsWide / 50, to: image.pixelsWide * 9 / 10, by: 3).compactMap { image.colorAt(x: $0, y: y)?.brightnessComponent }
            current = (line.max() ?? 0) - (line.min() ?? 0) > 0.03 ? 0 : current + 1
            longest = max(longest, current)
        }
        return CGFloat(longest) * list.bounds.height / CGFloat(image.pixelsHigh)
    }

    /// 목록의 자리와 크기가 `still` 동안 그대로일 때까지(길어도 5초).
    private func rest(_ still: Duration) async {
        let deadline = ContinuousClock.now + .seconds(5)
        var last = place, since = ContinuousClock.now
        while .now - since < still, .now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            let now = place
            if now == nil || now != last { (last, since) = (now, .now) }
        }
    }

    /// 같은 화면에서 안내 두 줄의 글자 틀이 모두 온전히 보이는가. 앱 안의 판정값은 쓰지 않는다.
    func showsNotice(_ lines: [String]) async throws -> Bool {
        await rest(.milliseconds(700))
        _ = RowInteraction.nodes(window)
        await rest(.milliseconds(150))
        let list = try #require(list, "장면 불성립: 목록이 없다"), area = window.convertToScreen(list.convert(list.bounds, to: nil))
        let nodes = RowInteraction.nodes(window)
        let frames = lines.compactMap { line in
            nodes.first { [$0.value, $0.label, $0.title].contains(line) }?.frame
        }
        guard frames.contains(where: { area.intersects($0) }) else { return false }
        try #require(frames.count == lines.count && frames.allSatisfy { !$0.isEmpty && area.contains($0) },
                     "장면 불성립: 안내가 일부만 보인다. 목록 \(area), 두 줄 \(frames)")
        return true
    }

    /// 목록이 멈춘 뒤 한 번만 잰다. 맞추기는 60ms마다 이어지므로 0.7초를 멈추면 끝난 것이다. 재는 일이 화면을 바꾸므로 다시 재지 않는다.
    func settledLook() async -> Look? {
        await rest(.milliseconds(700))
        return await look()
    }

    // MARK: 판정

    /// 접근성과 끝쪽 줄을 읽었는가. 읽지 못한 값으로는 빈 화면인지 말할 수 없다.
    private func isReadable(_ look: Look) -> Bool { look.readable && expected.isSubset(of: look.tails.keys) }

    /// 지난 글이 보일 공간이 있고, 그 자리에 지난 글이 보이고, 맨 아래에 있다.
    func expectOlderRows(_ step: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        guard let look = await settledLook() else {
            Issue.record("장면 불성립(\(step)): 긴 대화의 목록을 찾지 못했다", sourceLocation: sourceLocation)
            return
        }
        print("DevRoomListScroll | \(setup.testDescription) | \(step) | \(look)")
        guard isReadable(look) else {
            let missing = expected.subtracting(look.tails.keys).map(\.rawValue).sorted()
            Issue.record("장면 불성립(\(step)): 접근성으로 \(look.readable ? "\(missing)" : "입력칸")을 읽지 못했다. \(look)", sourceLocation: sourceLocation)
            return
        }
        guard look.space >= Self.neededSpace else {
            Issue.record("장면 불성립(\(step)): 지난 글이 보일 공간이 모자란다. 창 높이를 키운다. \(look)", sourceLocation: sourceLocation)
            return
        }
        #expect(look.band < Self.blankLimit, "빈 화면(\(step)): \(look)", sourceLocation: sourceLocation)
        #expect(!look.seen.isEmpty, "지난 글이 안 보인다(\(step)): \(look)", sourceLocation: sourceLocation)
        #expect(look.distance <= MessageFollowScrollTests.tolerance, "맨 아래가 아니다(\(step)): \(look)", sourceLocation: sourceLocation)
    }

    /// 흐르는 답이 보이는 영역의 위 끝까지 덮었고 빈 띠가 없다. 이때 지난 글은 없는 것이 정상이다.
    func expectFlowingFills(_ step: String) async {
        func fills(_ look: Look) -> Bool { look.tails[.flowing].map { $0.maxY >= look.area.maxY && $0.minY < look.area.maxY } == true }
        let found = await settledLook()
        guard let look = found, isReadable(look), fills(look) else {
            Issue.record("장면 불성립(\(step)): 흐르는 답이 화면을 채우지 않았다. \(found?.description ?? "목록 없음")")
            return
        }
        print("DevRoomListScroll | \(setup.testDescription) | \(step) | \(look)")
        #expect(look.band < Self.blankLimit, "빈 화면(\(step)): \(look)")
    }

    // MARK: 조작

    func resize(_ width: CGFloat, _ height: CGFloat) { window.setContentSize(CGSize(width: width, height: height)) }

    func leaveAndReturn() async throws {
        h.model.submit(.selectTopic("topic_b"))
        try #require(await waitUntil { self.list == nil }, "장면 불성립: 다른 주제로 넘어가지 않았다")
        h.model.submit(.selectTopic("topic_a"))
        try #require(await waitUntil { self.list != nil }, "장면 불성립: 주제로 돌아오지 않았다")
    }

    func flipAndReturn() async throws {
        try await pressFlip(from: .tower)
        try #require(await waitUntil { flipButton?.label == DevPassPresentation.flipLabel(.dev) }, "장면 불성립: 뒷면으로 넘어가지 않았다")
        try await pressFlip(from: .dev)
        try #require(await waitUntil { flipButton?.label == DevPassPresentation.flipLabel(.tower) && self.list != nil },
                     "장면 불성립: 앞면으로 돌아오지 않았다")
    }

    private var flipButton: StudioViewLabels.Node? {
        StudioViewLabels.nodes(window).first { $0.identifier == DevPassPresentation.flipIdentifier && $0.enabled }
    }

    private func pressFlip(from side: DevSide) async throws {
        try #require(await waitUntil { flipButton?.label == DevPassPresentation.flipLabel(side) },
                     "장면 불성립: 현재 면의 뒤집기 단추가 없다")
        await RowInteraction.click(window, AXNode(element: try #require(flipButton).element))
    }

    private func emit(_ name: String, _ data: String) {
        events += 1
        h.server.emit(name, id: "e-list-\(events)", data: data)
    }

    /// 흐르는 답에 긴 조각 넷을 잇는다.
    func growReply() async throws {
        let before = h.model.messages.items.last?.text.count ?? 0
        if replyIndex == 0 { emitDelta(try #require(h.model.messages.items.last?.text)) }
        var sent = 0
        for index in 1...4 {
            let part = MessageFollowScrollTests.longText("\(Story.flowing) 조각 \(index)")
            sent += part.count
            emitDelta(part)
            try await Task.sleep(for: .milliseconds(80))
        }
        let model = h.model, total = before + sent
        try #require(await waitUntil { (model.messages.items.last?.text.count ?? 0) >= total }, "장면 불성립: 조각이 모델에 반영되지 않았다")
    }

    private func emitDelta(_ text: String) {
        emit("message.delta", #"{"topic_id":"topic_a","message_id":"m\#(setup.count)","delivery_id":"dlv_run","author_profile":"atlas","index":\#(replyIndex),"text":"\#(MessageFollowScrollTests.jsonEscaped(text))"}"#)
        replyIndex += 1
    }
    /// 다 쓴 짧은 답이 새로 온다. `more`는 그 아래에 이어지는 줄이다.
    func addReply(_ turn: Int, more: String = "") async throws {
        let id = "n\(turn)", before = h.model.messages.items.count
        let message = Fixture.message(
            id, topic: "topic_a", seq: setup.count + turn, user: false,
            text: MessageFollowScrollTests.jsonEscaped("새로 온 짧은 답 \(turn)입니다." + more), state: "completed", delivery: nil)
        emit("message.created", #"{"topic_id":"topic_a","message":\#(message),"deliveries":[]}"#)
        let model = h.model
        try #require(await waitUntil { model.messages.items.count > before }, "장면 불성립: 새 답이 오지 않았다")
    }

    func addPendingCard() async throws {
        emit("approval.requested", #"{"pending":\#(Fixture.approval("pend_1", topic: "topic_a"))}"#)
        let model = h.model
        try #require(await waitUntil { !model.pendingForSelectedTopic.isEmpty }, "장면 불성립: 대기 카드가 오지 않았다")
        expected.insert(.pending)
    }

    /// 이 주제에서 통화를 열었다가 끊는다(`AnswerRevealWindowTests`의 장면과 같다).
    func addEndedCall() async throws {
        let model = h.model, call = h.model.voiceCall, engines = engines
        try #require(await waitUntil { model.head != nil }, "장면 불성립: 헤드가 없다")
        call.start()
        try #require(await waitUntil { engines.made.last?.ready == true }, "장면 불성립: 통화가 열리지 않았다: \(call.phase)")
        let engine = try #require(engines.made.last)
        await engine.post(.session(sdp: "v=0 offer", history: []))
        await engine.post(.phase(name: "listening", deep: false))
        try #require(call.phase == .listening)
        call.hangUp()
        try #require(call.lastEnded?.topicID == "topic_a" && !call.phase.isInCall, "장면 불성립: 끝난 통화가 이 주제에 없다")
        expected.insert(.callEnded)
    }

    private static func installCall(_ server: MockHejoServer) {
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
            return .created(Fixture.topic("topic_a", project: ControlRoomScene.projectID, title: title, no: 9, recipient: "default"))
        }
    }

    /// 사용자가 올린 것처럼 클립 뷰를 옮긴다.
    func scrollUp(by amount: CGFloat) throws {
        let list = try #require(list), document = try #require(list.documentView), place = try #require(place)
        let top = place.top - amount
        let y = document.isFlipped ? top : document.frame.height - list.contentView.bounds.height - top
        list.contentView.scroll(to: NSPoint(x: list.contentView.bounds.origin.x, y: y))
        list.reflectScrolledClipView(list.contentView)
    }

    /// 보정 중 프로그램 이동과 구별되도록 실제 스크롤 뷰에 한 번의 스크롤 제스처를 보낸다.
    func wheelUp(by amount: Int32) async throws -> Place {
        let scroll = try #require(list)
        let before = try #require(place)
        let area = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
        let location = CGPoint(x: area.midX, y: screenTop - area.midY)
        func wheel(_ phase: CGScrollPhase, expecting expected: NSEvent.Phase, points: Int32) throws -> NSEvent {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                             wheel1: points, wheel2: 0, wheel3: 0))
            event.location = location
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            let input = try #require(NSEvent(cgEvent: event))
            try #require(input.phase == expected && input.hasPreciseScrollingDeltas)
            if points > 0 { try #require(input.scrollingDeltaY > 0) }
            return input
        }

        // 시작부터 이동량을 실어 목록이 제스처를 잡게 하고, 이동을 읽은 뒤 손을 뗀다.
        let step: Int32 = 60
        let start = min(amount, step)
        scroll.scrollWheel(with: try wheel(.began, expecting: .began, points: start))
        defer {
            if let end = try? wheel(.ended, expecting: .ended, points: 0) { scroll.scrollWheel(with: end) }
        }
        var tops = [place?.top ?? -1]
        for sent in stride(from: start, to: amount, by: Int(step)) {
            scroll.scrollWheel(with: try wheel(.changed, expecting: .changed, points: min(amount - sent, step)))
            tops.append(place?.top ?? -1)
        }
        try #require(await waitUntil(timeout: .milliseconds(250)) {
            self.place.map { before.top - $0.top > CGFloat(amount) / 2 } == true
        }, "장면 불성립: 스크롤 제스처가 목록을 올리지 않았다. 위쪽 좌표 \(before.top) → \(tops) → \(self.place?.top ?? -1)")
        return try #require(place)
    }

    /// `duration` 동안 본 자리들. '그대로 있어야 한다'는 판정에만 쓴다.
    func watch(for duration: Duration) async -> [Place] {
        let end = ContinuousClock.now + duration
        var seen: [Place] = []
        while .now < end {
            if let place { seen.append(place) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return seen
    }
}

private struct ListChatFixture: View {
    let model: TerminalModel
    let session: HeadDevSession
    let stageWidth: CGFloat?

    var body: some View {
        if let stageWidth {
            ChatStage(model: model, windowWidth: stageWidth)
        } else {
            let room = model.selectedTopic?.devLink.map { DevRoomSlot(link: $0, session: session, open: {}) }
            ChatView(model: model, development: room, onDevelopment: room == nil ? nil : {})
        }
    }
}

extension RowInteraction {
    /// 화면이 없는 시험 환경에서도 창 가림을 실제 작업 영역의 입력으로 지정한다.
    static func showUncovered<V: View>(_ view: V, size: CGSize) -> NSWindow {
        NSApplication.shared.finishLaunching()
        let window = CoverableWindow(
            contentRect: NSRect(x: 80, y: 80, width: size.width, height: size.height), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }
}

// MARK: 시험

@Suite(.serialized, .oneWindow) @MainActor struct DevRoomListScrollTests {
    // AC-1. 고치기 전 실패.
    @Test(arguments: [ListScene.Setup(seed: 1, height: 560), .init(seed: 8, height: 700)])
    fileprivate func ac1OpeningShowsOlderRows(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { await $0.expectOlderRows("열기") }
    }

    // AC-2. 고치기 전 실패.
    @Test func ac2ReturningToTheTopicShowsOlderRows() async throws {
        try await ListScene.run(.init(seed: 1, height: 560)) { scene in
            for turn in 1...3 {
                try await scene.leaveAndReturn()
                await scene.expectOlderRows("돌아오기 \(turn)")
            }
        }
    }

    // AC-3.
    @Test func ac3FlippingBackShowsOlderRows() async throws {
        try await ListScene.run(.init(seed: 10, height: 700, fullStage: true)) { scene in
            for turn in 1...3 {
                try await scene.flipAndReturn()
                await scene.expectOlderRows("뒤집기 \(turn)")
            }
        }
    }

    // AC-4a. 흐르는 답만 보이면 실패다. 고치기 전 실패.
    @Test(arguments: [ListScene.Setup(seed: 1, height: 560, devRoom: false, streaming: true),
                      .init(seed: 49, height: 900, devRoom: false, streaming: true)])
    fileprivate func ac4aOlderRowsShowAboveTheFlowingReply(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { await $0.expectOlderRows("열기") }
    }

    // AC-4b.
    @Test func ac4bOlderRowsShowAboveTheFlowingReplyWithDevRoom() async throws {
        try await ListScene.run(.init(seed: 23, height: 900, count: 100, streaming: true)) { await $0.expectOlderRows("열기") }
    }

    // AC-4c. 답 하나가 화면을 채우면 지난 글이 없는 것이 정상이다.
    @Test(arguments: [ListScene.Setup(seed: 1, height: 560, devRoom: false, streaming: true),
                      .init(seed: 23, height: 900, count: 100, streaming: true)])
    fileprivate func ac4cLongFlowingReplyFillsTheList(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { scene in
            try await scene.growReply()
            await scene.expectFlowingFills("긴 조각 뒤")
        }
    }

    // AC-5a(개발실 창 있음)·AC-5b(없음). 고치기 전 실패.
    @Test(arguments: [ListScene.Setup(seed: 5, height: 700), .init(seed: 23, height: 700, count: 100, devRoom: false)])
    fileprivate func ac5ResizingKeepsOlderRows(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { scene in
            await scene.expectOlderRows("열기")
            for (width, height) in [(420, 700), (760, 700), (520, 580), (520, 700)] as [(CGFloat, CGFloat)] {
                scene.resize(width, height)
                await scene.expectOlderRows("\(Int(width))×\(Int(height))")
            }
        }
    }

    // AC-6. 개발실 창과 함께면 낮은 창에는 지난 글이 보일 공간이 없어 높이 900에서 본다.
    @Test(arguments: [ListScene.Setup(seed: 1, height: 560, devRoom: false), .init(seed: 1, height: 900)])
    fileprivate func ac6OlderRowsShowAboveThePendingCard(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { scene in
            await scene.expectOlderRows("열기")
            try await scene.addPendingCard()
            await scene.expectOlderRows("대기 카드")
            try await scene.leaveAndReturn()
            await scene.expectOlderRows("대기 카드로 돌아오기")
        }
    }

    @Test(arguments: [ListScene.Setup(seed: 1, height: 560, devRoom: false), .init(seed: 1, height: 900)])
    fileprivate func ac6OlderRowsShowAboveTheEndedCall(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup, calls: true) { scene in
            await scene.expectOlderRows("열기")
            try await scene.addEndedCall()
            await scene.expectOlderRows("통화 종료 줄")
            try await scene.leaveAndReturn()
            await scene.expectOlderRows("통화 종료 줄로 돌아오기")
        }
    }

    // AC-7. 개발실 창만으로 차는 낮은 창에서 필요 없는 되살리기를 되풀이하지 않는다.
    @Test func ac7LowWindowKeepsTheDevRoomStill() async throws {
        try await ListScene.run(.init(seed: 4, height: 420)) { scene in
            let first = try #require(await scene.settledLook(), "장면 불성립: 목록이 없다")
            try #require(first.tails[.devRoom] != nil && first.space < ListScene.neededSpace && first.distance <= MessageFollowScrollTests.tolerance,
                         "장면 불성립: 개발실 창이 낮은 창을 채우지 않는다. \(first)")
            let places = await scene.watch(for: .seconds(1))
            let tops = places.map(\.top)
            let moved = (tops.max() ?? .infinity) - (tops.min() ?? 0)
            #expect(moved <= 1, "가만히 둔 목록이 \(moved)pt 움직였다: \(first)")
            let last = try #require(await scene.look())
            print("DevRoomListScroll | \(scene.setup.testDescription) | 낮은 창 | \(last), 움직임 \(moved)pt")
            let top = try #require(last.tails[.devRoom], "개발실 창이 사라졌다: \(last)")
            #expect(top.intersection(last.area).height > last.area.height - ListScene.neededSpace
                        && last.distance <= MessageFollowScrollTests.tolerance, "개발실 창이 밀려났다: \(last)")
        }
    }

    // AC-8. 맨 아래 지키기는 맨 아래를 보던 때만 한다.
    // 폭이 바뀌면 목록이 높이를 다시 어림한다. 문서가 올린 만큼 줄어 끝에 걸리는 씨앗(2, 10)은 끌려간 것과 갈라지지 않아 쓰지 않는다.
    @Test(arguments: [ListScene.Setup(seed: 11, height: 700), .init(seed: 4, height: 700, count: 100, devRoom: false)])
    fileprivate func ac8ResizingWhileReadingAboveDoesNotPullDown(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { scene in
            try #require(await waitUntil(timeout: .seconds(5)) {
                scene.place.map { scene.distance($0) <= MessageFollowScrollTests.tolerance } == true
            }, "장면 불성립: 맨 아래에 닿지 않았다")
            try await Task.sleep(for: .milliseconds(700))
            try scene.scrollUp(by: 1500)
            for (width, height) in [(520, 700), (420, 700), (760, 700), (520, 580), (520, 700)] as [(CGFloat, CGFloat)] {
                scene.resize(width, height)
                let distances = await scene.watch(for: .milliseconds(700)).map(scene.distance)
                let nearest = try #require(distances.min(), "장면 불성립: 목록이 없다")
                print("DevRoomListScroll | \(setup.testDescription) | 읽는 중 \(Int(width))×\(Int(height)) | 가장 가까운 거리 \(Int(nearest))pt, 끝 거리 \(Int(distances.last ?? 0))pt")
                #expect(nearest > 100, "위로 올려 읽는데 맨 아래로 끌려갔다(\(Int(width))×\(Int(height))): 거리 \(distances.map { Int($0) })")
            }
        }
    }

    @Test(arguments: [false, true])
    func resizingReadingPoint(drag: Bool) async throws {
        try await ListScene.run(.init(seed: 4, height: 700, count: 100, devRoom: false, streaming: true)) { scene in
            @MainActor func change(_ from: Int, _ to: Int) async throws {
                let step = drag ? (to > from ? 20 : -20) : to - from
                for width in stride(from: from + step, through: to, by: step) {
                    scene.resize(CGFloat(width), 700)
                    if drag { try await Task.sleep(for: .milliseconds(16)) }
                }
            }
            @MainActor func checkBottom() async throws {
                let end = try #require(await scene.watch(for: .milliseconds(700)).last)
                #expect(scene.distance(end) <= MessageFollowScrollTests.tolerance)
            }
            scene.resize(420, 700)
            try #require(await waitUntil(timeout: .seconds(5)) {
                scene.place.map { scene.distance($0) <= MessageFollowScrollTests.tolerance } == true
            })
            try await checkBottom()
            try await change(420, 760)
            try await checkBottom()
            try await change(760, 420)
            try await checkBottom()
            try scene.scrollUp(by: 1500)
            try await Task.sleep(for: .milliseconds(300))
            let before = try #require(scene.h.model.readingPositions["topic_a"])
            for (from, to) in [(420, 760), (760, 420)] {
                try await change(from, to)
                if from == 420 { try await scene.growReply() }
                _ = await scene.watch(for: .milliseconds(700))
                let after = try #require(scene.h.model.readingPositions["topic_a"])
                #expect(after.id == before.id)
                #expect(abs(after.fraction - before.fraction) < 0.02)
            }
            scene.resize(440, 700)
            try await Task.sleep(for: .milliseconds(16))
            let moved = try await scene.wheelUp(by: 900)
            let end = try #require(await scene.watch(for: .milliseconds(700)).last)
            #expect(abs(end.top - moved.top) <= 2)
        }
    }

    // 말로 한 푸시(계약 6절): 빈 화면을 되살리는 동안 온 안내 글도 되살아난 화면에 실제로 보였을 때만 본 것이다.
    // 맨 아래를 보고 있었으면 되살아나며 보인다. 위로 올려 읽고 있었으면 내려가 보기 전까지 본 것이 아니다.
    @Test(arguments: [false, true]) func aNoticeArrivingWhileFillingTheBlankCountsOnlyWhenItIsOnScreen(readingAbove: Bool) async throws {
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: SoftwareConsentKeys(registered: true)))
        let response = try ConsentFixtures.text(ConsentFixtures.example("topics-get-push-offer").response)
        let offer = try #require(try JSONDecoder().decode(Topic.self, from: Data(response.utf8)).offers.first)
        // 입력창 전환 줄과 간격(38pt)을 더해 맨 아래 장면의 목록 높이 370pt를 유지한다.
        // 창 높이 560pt에서는 브랜치만 온전히 보이고 커밋 줄 위쪽 1pt가 잘린다.
        try await ListScene.run(.init(seed: readingAbove ? 11 : 1, height: readingAbove ? 700 : 598), signing: signing) { scene in
            @MainActor func signs() -> Bool { signing.wouldSign(offer, notice: "n1", server: scene.h.model.pluginClient) }
            if readingAbove {
                try #require(await waitUntil(timeout: .seconds(5)) {
                    scene.place.map { scene.distance($0) <= MessageFollowScrollTests.tolerance } == true
                }, "장면 불성립: 맨 아래에 닿지 않았다")
                try await Task.sleep(for: .milliseconds(700))
                try scene.scrollUp(by: 1500)
                try await Task.sleep(for: .milliseconds(300))
                scene.resize(420, 700)
            }
            let lines = ["커밋: \(offer.commit.prefix(7))", "대상 브랜치: \(offer.branch)"]
            try await scene.addReply(1, more: "\n- " + lines.joined(separator: "\n- ") + "\n푸시만 합니다.")
            let shown = try await scene.showsNotice(lines)
            try #require(shown == !readingAbove, "장면 불성립: 안내가 보이는 자리가 다르다")
            #expect(signs() == shown)
            guard readingAbove else { return }
            // 내려가는 동안 목록이 높이를 다시 어림하므로 닿을 때까지 되풀이한다.
            for _ in 0..<10 {
                let left = scene.distance(try #require(scene.place))
                guard left > MessageFollowScrollTests.tolerance else { break }
                try scene.scrollUp(by: -left)
                try await Task.sleep(for: .milliseconds(200))
            }
            try #require(try await scene.showsNotice(lines), "장면 불성립: 내려가도 안내 두 줄이 온전히 보이지 않는다")
            #expect(signs())
        }
    }

    // AC-9. 빈 화면을 채운 뒤에도 맨 아래에 머문다. 지난 글의 일부만 게으른 목록 밖으로 옮기면 배치할 때마다 높이를 다시 어림해,
    // 3초 뒤(끝쪽 글이 쉬기로 바뀌는 때)나 새 글이 온 때 수천 pt 밀렸다.
    @Test(arguments: [ListScene.Setup(seed: 1, height: 560), .init(seed: 3, height: 700)])
    fileprivate func ac9StaysAtTheBottomAfterFillingTheBlank(setup: ListScene.Setup) async throws {
        try await ListScene.run(setup) { scene in
            @MainActor func expectBottom(_ step: String) async throws {
                let last = try #require(await scene.watch(for: .milliseconds(3800)).last, "장면 불성립: 목록이 없다")
                let distance = scene.distance(last)
                print("DevRoomListScroll | \(setup.testDescription) | \(step) | 거리 \(Int(distance))pt")
                #expect(distance <= MessageFollowScrollTests.tolerance, "맨 아래에서 밀렸다(\(step)): 거리 \(distance)pt")
            }
            try await expectBottom("열고 가만히")
            try await scene.leaveAndReturn()
            try await expectBottom("돌아와 가만히")
            for turn in 1...2 {
                try await scene.addReply(turn)
                try await expectBottom("새 답 \(turn)")
            }
        }
    }
}

// 엔터 직후 표시와 스크롤(chat-order-instant 갈래 T, 실제 창). 기대값의 원본은 docs/changes/chat-order-instant/handoff.md 3절이다.
// 전체·라이트·금융이 함께 쓰는 채팅 칸을 `NSWindow`에 띄우고 모의 서버로 보낸다. 엔터는 입력칸(`ComposerNSTextView`)의 키 동작으로 친다.
// 스크롤은 `NSScrollView` 좌표로, 내 말풍선은 그려진 화면의 색으로 잰다(AX 권한이 필요 없다).
// 밝은 바탕에서 내 말풍선만 어둡고, 지난 대화는 직원 답뿐이라 어두운 띠는 모두 이 시험이 보낸 글이다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

enum SendScreen: String, CaseIterable, Sendable {
    case full, light, finance

    var topicID: String {
        switch self {
        case .full: "topic_a"
        case .light: ControlRoomScene.topicID
        case .finance: FinanceScene.topicID
        }
    }

    /// 그 화면의 주제에서 답하는 직원.
    var profile: String {
        switch self {
        case .full: "atlas"
        case .light: "default"
        case .finance: "nova"
        }
    }

    var size: CGSize {
        switch self {
        case .full: CGSize(width: 448, height: 700)
        case .light: CGSize(width: 376, height: 600)
        case .finance: CGSize(width: 500, height: 720)
        }
    }
}

/// 창에 띄운 채팅 칸 하나. 창보다 긴 지난 대화가 맨 아래에 정착한 상태로 시작한다.
@MainActor
private final class SendStage {
    typealias Metrics = MessageFollowScrollTests.Metrics
    static let tolerance: CGFloat = 8

    let screen: SendScreen
    let rig: SendRig
    private let probe = BubbleEntranceProbe()
    private let window: NSWindow
    private var desk: FinanceDesk?

    var model: TerminalModel { rig.model }

    /// 화면 하나를 띄워 `body`를 돌리고, 실패해도 창과 연결을 정리한다.
    static func run(_ screen: SendScreen, _ body: @MainActor (SendStage) async throws -> Void) async throws {
        let stage = await SendStage(screen)
        defer { stage.close() }
        try await stage.show()
        try await body(stage)
    }

    private init(_ screen: SendScreen) async {
        self.screen = screen
        let topic = screen.topicID
        let profile = screen.profile
        let talk = SendConversation(topicID: topic, profile: profile)
        for number in 1...24 { talk.addReply("지난 답 \(number)입니다. 스크롤을 만들려고 한 줄을 조금 길게 씁니다.", id: "agent_\(number)") }
        let h = await TerminalHarness.make { server in
            switch screen {
            case .full: break
            case .light: ControlRoomScene.install(server)
            case .finance: FinanceScene.install(server)
            }
            server.plugin("GET", "/topics/\(topic)/agents/\(profile)/settings", .ok(Fixture.settings(topic: topic, profile: profile)))
            server.plugin("GET", "/topics/\(topic)/agents/\(profile)/context", .ok(Fixture.context(topic: topic, profile: profile)))
            talk.install(server)
        }
        let ids = SendIDs()
        h.model.makeClientMessageID = { ids.next() }
        rig = SendRig(h: h, talk: talk)
        NSApplication.shared.finishLaunching()
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: screen.size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        desk?.close()
        rig.close()
    }

    private func show() async throws {
        let model = model
        switch screen {
        case .full: break
        case .light:
            try #require(await waitUntil { model.headProject != nil })
            model.presentation.onSwitch = { _ in true }
            try #require(model.switchTerminalMode())
            try #require(await waitUntil { model.lightReady })
        case .finance:
            // 금융 창이 열릴 때 하는 일(`FinancePanel`): 장부 읽기와 금융 공간 고르기.
            let client = try #require(model.pluginClient)
            let opened = FinanceDesk(ledger: FinanceModel(client: client, profiles: [screen.profile]), terminal: model)
            desk = opened
            await opened.ledger.run()
            await opened.open()
            try #require(opened.chatReady && opened.composerLock == nil)
        }
        let topic = screen.topicID
        try #require(await waitUntil {
            model.selectedTopicID == topic && model.messages.hasLoadedInitialPage && model.chatRows.count == 24
        }, "대화를 읽지 못했다: \(model.selectedTopicID ?? "없음") \(model.chatRows.count)")
        window.contentView = NSHostingView(rootView: content())
        window.orderFront(nil)
        try await settle()
    }

    private func content() -> AnyView {
        let chat = if let desk { AnyView(FinanceLeadChat(desk: desk, terminal: model, hire: nil)) } else { AnyView(ChatView(model: model)) }
        return AnyView(
            chat
                .frame(width: screen.size.width, height: screen.size.height)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .environment(\.palette, TerminalPalette.make(isDark: false))
                .environment(\.isLightTerminal, screen == .light)
                .environment(\.hejoReduceMotion, false)
                .environment(\.bubbleEntranceProbe, probe)
                .environment(\.agentAvatars, model.avatars)
                .memoryPhotos())
    }

    /// 목록은 맨 아래에 정착한 뒤에야 새 말풍선을 움직인다. 직원 글을 하나씩 붙여 실제로 움직인 것을 보고 정착을 확인한다
    /// (바쁜 컴퓨터에서 정해 둔 시간만 기다리면 정착 전에 시작할 수 있다).
    private func settle() async throws {
        try #require(await waitUntil { (metrics()?.distance ?? .infinity) <= Self.tolerance }, "맨 아래로 내려가지 않았다: \(place)")
        for number in 1...10 {
            let id = rig.talk.addReply("준비 \(number)", id: "agent_ready_\(number)")
            rig.talk.emit("message.created", rig.talk.createdEvent(id), to: rig.h.server)
            guard await waitUntil(timeout: .seconds(2), { probe.entered.contains(id) }) else { continue }
            _ = try await settledAtBottom("준비")
            try #require(ownBubbles()?.isEmpty == true, "보내기 전인데 어두운 띠가 있다: \(place)")
            return
        }
        Issue.record("목록이 정착하지 않았다: \(place)")
    }

    // MARK: 보내기

    var editor: ComposerNSTextView? {
        func find(_ view: NSView) -> ComposerNSTextView? {
            if let found = view as? ComposerNSTextView { return found }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        guard let root = window.contentView else { return nil }
        return find(root)
    }

    /// 입력칸에 글이 보이면 엔터를 친다.
    func press(_ text: String, _ mode: SendMode = .queue) async throws {
        let editor = try #require(editor, "입력칸을 찾지 못했다")
        let model = model
        model.setDraftText(text)
        try #require(await waitUntil { editor.string == text && model.canSendDraft }, "입력칸에 글이 들어가지 않았다")
        editor.onKeyAction?(.send(mode))
    }

    /// 직원이 답을 쓰기 시작한다. 그 답만큼 목록이 길어지고 맨 아래에 닿을 때까지 기다린다.
    func startReply(_ text: String) async throws -> Metrics {
        let before = try await settled()
        let id = rig.talk.addReply(text, id: "agent_run", state: "streaming")
        rig.talk.emit("message.created", rig.talk.createdEvent(id), to: rig.h.server)
        let model = model
        try #require(await waitUntil {
            model.isRunning && model.chatRows.last?.id == id && (metrics()?.documentHeight ?? 0) >= before.documentHeight + Self.replyHeight
        }, "쓰는 중인 답이 보이지 않는다: \(place)")
        return try await settledAtBottom("쓰는 중인 답")
    }

    /// 움직이며 나타난 내 말풍선들(직원 글은 `agent_`로 시작한다).
    var enteredOwn: [String] { probe.entered.filter { !$0.hasPrefix("agent_") } }

    // MARK: 재기

    /// 메시지 목록의 스크롤 뷰(내용이 창보다 긴 것). 입력칸의 스크롤 뷰는 뺀다.
    private func messageScroll() -> NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, let document = scroll.documentView, !(document is NSTextView), document.frame.height > 1000 {
                return scroll
            }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        guard let root = window.contentView else { return nil }
        return find(root)
    }

    func metrics() -> Metrics? {
        guard let scroll = messageScroll(), let document = scroll.documentView else { return nil }
        let visible = scroll.documentVisibleRect
        let height = document.frame.height
        if document.isFlipped { return Metrics(documentHeight: height, visibleTop: visible.minY, visibleBottom: visible.maxY) }
        return Metrics(documentHeight: height, visibleTop: height - visible.maxY, visibleBottom: height - visible.minY)
    }

    /// 실패 안내에 쓰는 지금 위치.
    var place: String { "\(metrics().map(String.init(describing:)) ?? "목록 없음"), 내 말풍선 \(ownBubbles() ?? [])" }

    /// 문서 높이와 보이는 영역이 연속 두 번 같을 때의 값(배치가 끝난 뒤).
    func settled() async throws -> Metrics {
        var previous: Metrics?
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(60))
            let now = try #require(metrics(), "메시지 목록을 찾지 못했다")
            if let previous, previous.documentHeight == now.documentHeight, previous.visibleTop == now.visibleTop,
               previous.visibleBottom == now.visibleBottom { return now }
            previous = now
        }
        return try #require(metrics())
    }

    /// 배치가 멈춘 자리가 맨 아래여야 한다. 바쁘면 따라가기가 늦게 이어지므로 멈춘 자리를 한도까지 다시 잰다.
    @discardableResult
    func settledAtBottom(_ label: String) async throws -> Metrics {
        let deadline = ContinuousClock.now + .seconds(10)
        var now = try await settled()
        while now.distance > Self.tolerance, ContinuousClock.now < deadline { now = try await settled() }
        try #require(now.distance <= Self.tolerance, "\(label): 맨 아래가 아니다 \(now)")
        return now
    }

    /// 사용자 스크롤처럼 위로 `amount`만큼 올리고, 배치가 끝난 자리를 돌려준다.
    func scrollUp(by amount: CGFloat) async throws -> Metrics {
        let scroll = try #require(messageScroll())
        let document = try #require(scroll.documentView)
        let top = try #require(metrics()).visibleTop - amount
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: document.isFlipped ? top : document.frame.height - clip.bounds.height - top))
        scroll.reflectScrolledClipView(clip)
        let now = try await settled()
        try #require(now.distance > amount / 2, "위로 올린 자리를 지키지 못했다: \(now)")
        return now
    }

    /// `duration` 동안 보이는 영역의 위쪽이 `base`에서 가장 멀어진 거리.
    func worstShift(from base: Metrics, for duration: Duration = .milliseconds(500)) async throws -> CGFloat {
        var worst: CGFloat = 0
        let end = ContinuousClock.now + duration
        repeat {
            let now = try #require(metrics(), "메시지 목록을 찾지 못했다")
            worst = max(worst, abs(now.visibleTop - base.visibleTop))
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < end
        return worst
    }

    /// 화면에 그려진 내 말풍선들의 위·아래 끝(보이는 영역 위쪽에서 잰 pt). 가려진 부분은 들어가지 않는다.
    /// 말풍선은 오른쪽 끝에 붙으므로 글자가 없는 안쪽 여백(끝에서 6pt)의 세로줄 하나만 읽는다.
    func ownBubbles() -> [ClosedRange<CGFloat>]? {
        guard let root = window.contentView, root.bounds.width > 0, let clip = messageScroll()?.contentView,
              let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        root.cacheDisplay(in: root.bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / root.bounds.width
        let visible = clip.convert(clip.bounds, to: root)
        let top = root.isFlipped ? visible.minY : root.bounds.height - visible.maxY
        let x = Int((visible.maxX - BubbleMetrics.listHorizontalPadding - 6) * scale)
        let firstRow = max(0, Int((top * scale).rounded(.up)))
        let endRow = min(image.pixelsHigh, Int((top + visible.height) * scale))
        guard firstRow < endRow, (0..<image.pixelsWide).contains(x) else { return nil }
        func isDark(_ y: Int) -> Bool {
            guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { return false }
            return max(color.redComponent, color.greenComponent, color.blueComponent) < 0.3
        }
        var bubbles: [ClosedRange<CGFloat>] = []
        var start: Int?
        for y in firstRow...endRow {
            if y < endRow, isDark(y) {
                if start == nil { start = y }
            } else if let first = start {
                start = nil
                let span = (CGFloat(first) / scale - top)...(CGFloat(y) / scale - top)
                if span.upperBound - span.lowerBound >= 4 { bubbles.append(span) }
            }
        }
        return bubbles
    }

    /// 내 말풍선 하나가 잘리지 않고 보이면 그 자리.
    var wholeBubble: ClosedRange<CGFloat>? {
        guard let bubbles = ownBubbles(), bubbles.count == 1, let bubble = bubbles.first,
              bubble.upperBound - bubble.lowerBound >= Self.bubbleHeight else { return nil }
        return bubble
    }

    /// 한 줄짜리 말풍선의 높이보다 조금 낮은 값(위아래 여백 16 + 글 한 줄).
    private static let bubbleHeight: CGFloat = 28
    /// 답 행(이름 줄과 말풍선)의 높이보다 조금 낮은 값.
    private static let replyHeight: CGFloat = 40
    /// 내 말풍선을 화면 위쪽에 맞췄다고 보는 범위(보이는 영역 위쪽에서 잰 pt).
    private static let topBand: ClosedRange<CGFloat> = 0...40

    var visibleHeight: CGFloat { metrics()?.visibleHeight ?? 0 }

    /// 내 말풍선이 화면 위쪽에 온전히 보인다.
    var isNearTop: Bool { wholeBubble.map { Self.topBand.contains($0.lowerBound) } ?? false }

    /// 서버가 순번을 옮기기 전에는 이미 보인 답 다음에 내 글이 보인다.
    var isBelowReply: Bool {
        guard let bubble = wholeBubble, let now = metrics() else { return false }
        return now.distance <= Self.tolerance && now.visibleHeight - bubble.upperBound < Self.replyHeight
    }

    /// 맨 아래를 보고 있고, 내 말풍선 아래에 답 행이 들어갈 자리가 있다.
    var isAboveReply: Bool {
        guard let bubble = wholeBubble, let now = metrics() else { return false }
        return now.distance <= Self.tolerance && now.visibleHeight - bubble.upperBound >= Self.replyHeight
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct InstantSendWindowTests {
    @Test func recoveryKeepsHistoryPosition() async throws {
        try await SendStage.run(.full) { stage in
            let rig = stage.rig, model = stage.model
            let loader = try #require(model.messagesLoader)
            let path = rig.talk.route
            @Sendable func page(_ start: Int, _ tail: String) -> MockReply {
                let rows = (start..<(start + 20)).map { i in
                    Fixture.message("row_\(i)", seq: i, text: i == 60 ? tail : "읽던 글 \(i)",
                                    state: i == 60 ? "streaming" : "completed", delivery: "dlv_\(i)")
                }
                return .ok(Fixture.page(rows, before: start == 1 ? nil : "\(start - 20)"))
            }
            func serve(_ tail: String) {
                rig.h.server.plugin("GET", path) { request in
                    page(Int(request.query["before"] ?? "") ?? 41, tail)
                }
            }
            serve("가")
            await loader.reload()
            await loader.loadAbove()
            await loader.loadAbove()
            try #require(await waitUntil { model.messages.items.count == 60 })
            let gate = rig.holdPosts()
            defer { gate.open() }
            try await stage.press("보내는 글")
            try #require(await waitUntil { !rig.posts.isEmpty })
            model.setDraftText("아직 쓰는 글")
            let bottom = try await stage.settledAtBottom("과거 두 쪽을 읽은 뒤")
            let base = try await stage.scrollUp(by: bottom.distance + bottom.visibleTop * 0.7)
            serve("가나다")
            let before = rig.h.server.sent("GET", path).count
            for (index, part) in [(1, "나"), (2, "다")] {
                rig.talk.emit("message.delta", #"{"topic_id":"topic_a","message_id":"row_60","delivery_id":"dlv_60","author_profile":"atlas","index":\#(index),"text":"\#(part)"}"#, to: rig.h.server)
            }
            let shift = try await stage.worstShift(from: base, for: .seconds(2))
            print("history visibleTop", base.visibleTop, "max shift (pt)", shift, "rows", model.messages.items.count)
            #expect(model.messages.items.first?.id == "row_1")
            #expect(model.messages.items.last?.text == "가나다")
            #expect(rig.h.server.sent("GET", path).count == before + 1)
            #expect(model.draft.text == "아직 쓰는 글")
            #expect(model.isSending && rig.rows(of: "보내는 글").count == 1)
            #expect(shift <= SendStage.tolerance)
        }
    }

    @Test func partFirstKeepsOneBubbleAndHistoryPosition() async throws {
        try await SendStage.run(.full) { stage in
            let rig = stage.rig, model = stage.model
            let loader = try #require(model.messagesLoader)
            rig.h.server.plugin("GET", rig.talk.route) { request in
                let start = Int(request.query["before"] ?? "") ?? 41
                let rows = (start..<(start + 20)).map { i in
                    Fixture.message("row_\(i)", seq: i, text: i == 60 ? "앞 답" : "읽던 글 \(i)",
                                    state: i == 60 ? "streaming" : "completed", delivery: "dlv_\(i)")
                }
                return .ok(Fixture.page(rows, before: start == 1 ? nil : "\(start - 20)"))
            }
            await loader.reload()
            await loader.loadAbove()
            await loader.loadAbove()
            try #require(await waitUntil { model.messages.items.count == 60 })
            let bottom = try await stage.settledAtBottom("분할 전")
            let base = try await stage.scrollUp(by: bottom.distance + bottom.visibleTop * 0.7)
            let part = Fixture.message("part", seq: 60, text: "앞 답", delivery: "dlv_60")
                .replacingOccurrences(of: #""id":"part""#, with: #""id":"part","reply_part":true"#)
            let created = #"{"topic_id":"topic_a","message":\#(part),"deliveries":[]}"#
            let reads = rig.h.server.sent("GET", rig.talk.route).count
            rig.talk.emit("message.created", created, to: rig.h.server)
            try #require(await waitUntil { model.messages.items.contains { $0.id == "part" } })
            rig.talk.emit("message.created", created, to: rig.h.server)
            var shift: CGFloat = 0
            for _ in 0..<6 {
                #expect(model.messages.items.filter { $0.text == "앞 답" }.count == 1)
                let now = try #require(stage.metrics())
                shift = max(shift, abs(now.visibleTop - base.visibleTop))
                try await Task.sleep(for: .milliseconds(10))
            }
            let fresh = Fixture.message("row_60", seq: 62, text: "", state: "streaming", delivery: "dlv_60")
            let delivery = Fixture.delivery("dlv_60", message: "a", state: "running", reply: "row_60")
            rig.talk.emit("message.completed", #"{"topic_id":"topic_a","message":\#(fresh),"delivery":\#(delivery)}"#, to: rig.h.server)
            rig.talk.emit("message.delta", #"{"topic_id":"topic_a","message_id":"row_60","delivery_id":"dlv_60","author_profile":"atlas","index":0,"text":"새 답"}"#, to: rig.h.server)
            try #require(await waitUntil { model.messages.items.last?.text == "새 답" })
            shift = max(shift, try await stage.worstShift(from: base))
            print("part-first max shift (pt)", shift, "extra reads", rig.h.server.sent("GET", rig.talk.route).count - reads)
            #expect(shift <= SendStage.tolerance)
            #expect(rig.h.server.sent("GET", rig.talk.route).count == reads)
            #expect(model.messages.items.suffix(2).map(\.text) == ["앞 답", "새 답"])
        }
    }

    // MARK: AC-03

    // 응답을 막아 둔 채 엔터를 두 번 치면 말풍선 둘이 맨 아래에 보이고 입력칸이 비어 있다.
    @Test(arguments: SendScreen.allCases) func ac03_bubblesShowWhileTheRequestIsHeld(screen: SendScreen) async throws {
        try await SendStage.run(screen) { stage in
            let gate = stage.rig.holdPosts()
            for (index, text) in ["첫째 글", "둘째 글"].enumerated() {
                try await stage.press(text)
                try #require(await waitUntil { stage.ownBubbles()?.count == index + 1 && stage.editor?.string.isEmpty == true },
                             "\(text): \(stage.place), 입력칸 \(stage.editor?.string ?? "없음")")
            }
            try await stage.settledAtBottom("보낸 직후")
            #expect(stage.ownBubbles()?.count == 2)
            try #require(await waitUntil { !stage.rig.posts.isEmpty })
            #expect(stage.rig.posts.count == 1 && stage.model.isSending, "응답이 오기 전이어야 한다")

            gate.open()
            let model = stage.model
            try #require(await waitUntil { stage.rig.isConfirmed("첫째 글") && stage.rig.isConfirmed("둘째 글") && !model.isSending })
            try await stage.settledAtBottom("응답 뒤")
            #expect(stage.ownBubbles()?.count == 2)
        }
    }

    // MARK: AC-04

    // 응답과 이벤트가 어느 순서로 와도 말풍선은 하나이고 등장 움직임도 한 번이다.
    @Test(arguments: [
        (screen: SendScreen.full, eventFirst: false), (screen: SendScreen.full, eventFirst: true),
        (screen: SendScreen.light, eventFirst: true), (screen: SendScreen.finance, eventFirst: false),
    ])
    func ac04_bubbleEntersOnce(screen: SendScreen, eventFirst: Bool) async throws {
        try await SendStage.run(screen) { stage in
            let rig = stage.rig
            let gate = rig.holdPosts()
            try await stage.press("한 번만 움직일 글")
            try #require(await waitUntil { stage.enteredOwn == ["cmid_1"] && stage.wholeBubble != nil }, "\(stage.enteredOwn) \(stage.place)")
            try #require(await waitUntil { rig.posts.count == 1 })
            let stored = rig.talk.commit(rig.posts[0])
            if eventFirst { rig.emitCreated(stored) } else { gate.open() }
            try #require(await waitUntil { rig.isConfirmed("한 번만 움직일 글") })
            if eventFirst { gate.open() } else { rig.emitCreated(stored) }
            try await rig.fence()
            let model = stage.model
            try #require(await waitUntil { !model.isSending })
            // 다시 그려졌다면 이때 한 번 더 움직인다.
            try await stage.settledAtBottom("응답과 이벤트 뒤")
            #expect(stage.enteredOwn == ["cmid_1"])
            #expect(stage.wholeBubble != nil, "\(stage.place)")
        }
    }

    // MARK: AC-05

    // 쓰는 중인 답이 화면보다 길면 내 말풍선을 화면 위쪽에 맞추고, 응답·이벤트·이어지는 답이 와도 그 자리에 둔다.
    @Test(arguments: SendScreen.allCases) func ac05_steeringALongReplyShowsMyBubbleNearTheTop(screen: SendScreen) async throws {
        try await SendStage.run(screen) { stage in
            let before = try await stage.settled()
            let long = "긴 답입니다." + MessageFollowScrollTests.longText("앞부분") + MessageFollowScrollTests.longText("뒷부분")
            let writing = try await stage.startReply(long)
            try #require(writing.documentHeight - before.documentHeight > writing.visibleHeight, "답이 화면보다 길지 않다(장면 불성립): \(writing)")

            let gate = stage.rig.holdPosts()
            try await stage.press("긴 답에 끼어든 글", .steer)
            try #require(await waitUntil { stage.isBelowReply }, "보낸 직후: \(stage.place)")
            gate.open()
            try #require(await waitUntil { stage.rig.isConfirmed("긴 답에 끼어든 글") })
            stage.rig.emitCreated(stage.rig.talk.commit(stage.rig.posts[0]))
            try await stage.rig.fence()
            try #require(await waitUntil { stage.isNearTop }, "응답과 이벤트 뒤: \(stage.place)")
            let placed = try await stage.settled()
            let shift = try await stage.worstShift(from: placed)
            #expect(shift <= 1, "맞춘 자리에서 \(shift)pt 움직였다")
            #expect(stage.isNearTop, "\(stage.place)")
        }
    }

    // 답이 짧으면 맨 아래를 따라가고, 내 말풍선은 그 답 위에 온전히 보인다.
    @Test(arguments: SendScreen.allCases) func ac05_steeringAShortReplyStaysAtTheBottom(screen: SendScreen) async throws {
        try await SendStage.run(screen) { stage in
            _ = try await stage.startReply("짧은 답")
            let gate = stage.rig.holdPosts()
            try await stage.press("짧은 답에 끼어든 글", .steer)
            try #require(await waitUntil { stage.isBelowReply }, "보낸 직후: \(stage.place)")
            gate.open()
            try #require(await waitUntil { stage.rig.isConfirmed("짧은 답에 끼어든 글") })
            stage.rig.emitCreated(stage.rig.talk.commit(stage.rig.posts[0]))
            try await stage.rig.fence()
            try await stage.settledAtBottom("응답과 이벤트 뒤")
            #expect(stage.isAboveReply, "응답과 이벤트 뒤: \(stage.place)")
        }
    }

    // 답이 한 글자씩 계속 이어지는 중에 끼어들어도(이 기기든 다른 기기든) 내 글을 보여 주고, 그 뒤 이동도 멈추지 않는다.
    @Test(arguments: [false, true]) func ac05_steeringWhileTheReplyKeepsGrowing(fromOtherDevice: Bool) async throws {
        try await SendStage.run(.full) { stage in
            let rig = stage.rig
            let long = "긴 답입니다." + MessageFollowScrollTests.longText("앞부분") + MessageFollowScrollTests.longText("뒷부분")
            _ = try await stage.startReply(long)
            let writing = Task { @MainActor in
                while !Task.isCancelled {
                    rig.talk.emit("message.delta", rig.talk.extend("agent_run").event, to: rig.h.server)
                    try? await Task.sleep(for: .milliseconds(15))
                }
            }
            defer { writing.cancel() }
            try await Task.sleep(for: .milliseconds(200))
            // 응답이 오면 글의 id가 바뀌어 맞추기가 새로 시작된다. 그 도움 없이도 끝나야 하므로 응답을 붙잡아 둔다.
            let gate = rig.holdPosts()
            defer { gate.open() }
            if fromOtherDevice {
                rig.emitCreated(rig.talk.store(text: "이어지는 답에 끼어든 글", clientMessageID: "other", mode: "steer"))
            } else {
                try await stage.press("이어지는 답에 끼어든 글", .steer)
            }
            try #require(await waitUntil { fromOtherDevice ? stage.isNearTop : stage.isBelowReply }, "끼어든 직후: \(stage.place)")
            // 맞추기가 끝난 뒤에도 답은 이어지고, 맞춘 자리는 그대로다.
            try await Task.sleep(for: .milliseconds(500))
            #expect(fromOtherDevice ? stage.isNearTop : stage.isBelowReply, "답이 이어지는 동안: \(stage.place)")
            // 다음에 보낸 글은 맨 아래에 보인다. 앞의 맞추기가 남아 있으면 이 이동이 일어나지 않는다.
            try await stage.press("맨 아래로 갈 글")
            try #require(await waitUntil { (stage.metrics()?.distance ?? .infinity) <= SendStage.tolerance }, "다음 글: \(stage.place)")
        }
    }

    // 다음 글의 한글을 치는 중에 앞 글이 실패해도 되돌린 글이 입력칸에 보이고, 치던 자리에서 이어 쳐도 남는다.
    @Test(arguments: [(written: "", tail: 0, merged: "가", typed: "가나"), (written: "오늘 회의", tail: 2, merged: "오늘 가회의", typed: "오늘 가나회의")])
    func ac07_failedTextComesBackWhileComposingKorean(written: String, tail: Int, merged: String, typed: String) async throws {
        try await SendStage.run(.full) { stage in
            let model = stage.model
            stage.rig.talk.script(.error(500, code: "internal_error"))
            let gate = stage.rig.holdPosts()
            try await stage.press("실패할 글")
            let editor = try #require(stage.editor)
            try #require(await waitUntil { editor.string.isEmpty && model.draft.text.isEmpty })
            model.setDraftText(written)
            try #require(await waitUntil { editor.string == written })
            editor.setSelectedRange(NSRange(location: (written as NSString).length - tail, length: 0))
            Self.compose("가", in: editor)
            try #require(editor.hasMarkedText() && editor.string == merged, "\(editor.string) / \(model.draft.text)")
            gate.open()
            try #require(await waitUntil { editor.string == "실패할 글\n" + merged }, "입력칸: \(editor.string)")
            #expect(!editor.hasMarkedText() && model.draft.text == editor.string, "\(model.draft.text)")
            editor.insertText("나", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(editor.string == "실패할 글\n" + typed && model.draft.text == editor.string, "\(editor.string)")
        }
    }

    // 한글을 치는 중에 다른 주제로 옮겨 가도 그 글자가 다른 주제의 초안에 섞이지 않는다.
    @Test func composingKoreanDoesNotLeakIntoAnotherTopic() async throws {
        try await SendStage.run(.full) { stage in
            let model = stage.model
            @MainActor func open(_ topic: String) async throws {
                model.submit(.selectTopic(topic))
                try #require(await waitUntil { model.selectedTopicID == topic && model.messages.hasLoadedInitialPage })
            }
            try await open("topic_b")
            model.setDraftText("다른 주제 초안")
            try await open("topic_a")
            let editor = try #require(stage.editor)
            try #require(await waitUntil { editor.string.isEmpty })
            Self.compose("가", in: editor)
            try #require(editor.hasMarkedText())
            try await open("topic_b")
            try #require(await waitUntil { editor.string == "다른 주제 초안" }, "입력칸: \(editor.string)")
            try await Task.sleep(for: .milliseconds(200))
            #expect(!editor.hasMarkedText() && editor.string == "다른 주제 초안" && model.draft.text == "다른 주제 초안")
        }
    }

    /// 입력기가 하듯 조합 중인 글자를 놓는다.
    private static func compose(_ text: String, in editor: NSTextView) {
        editor.setMarkedText(
            text, selectedRange: NSRange(location: (text as NSString).length, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // MARK: AC-10

    private static let tallDraft = (1...5).map { "여러 줄 초안 \($0)" }.joined(separator: "\n")

    // 맨 아래에서 입력칸이 높아지고 낮아지고, 보낸 뒤 전달 줄이 생겨도 맨 아래를 지킨다.
    @Test(arguments: SendScreen.allCases) func ac10_bottomIsKeptWhenTheVisibleHeightChanges(screen: SendScreen) async throws {
        try await SendStage.run(screen) { stage in
            let model = stage.model
            let start = try await stage.settled()

            model.setDraftText(Self.tallDraft)
            try #require(await waitUntil { stage.visibleHeight <= start.visibleHeight - 20 }, "입력칸이 높아지지 않았다: \(stage.place)")
            try await stage.settledAtBottom("입력칸이 높아진 뒤")

            model.setDraftText("")
            try #require(await waitUntil { abs(stage.visibleHeight - start.visibleHeight) <= 1 }, "입력칸이 돌아오지 않았다: \(stage.place)")
            try await stage.settledAtBottom("입력칸이 낮아진 뒤")

            try await stage.press("전달 줄을 만들 글")
            try #require(await waitUntil { !model.draft.deliveries.isEmpty && stage.visibleHeight <= start.visibleHeight - 8 },
                         "전달 줄이 보이지 않는다: \(stage.place)")
            try await stage.settledAtBottom("전달 줄이 생긴 뒤")
            // 말풍선이 올라오는 움직임(0.3초)이 끝나야 통째로 잡힌다. 응답이 빠르면 전달 줄이 그보다 먼저 자리 잡는다.
            #expect(await waitUntil(timeout: .seconds(2)) { stage.wholeBubble != nil }, "\(stage.place)")
        }
    }

    // 위로 올려 읽는 중이면 전달 줄이 생기거나 입력칸이 높아져도 보던 자리를 지킨다.
    @Test(arguments: SendScreen.allCases) func ac10_readingPositionIsKeptWhenTheVisibleHeightChanges(screen: SendScreen) async throws {
        try await SendStage.run(screen) { stage in
            let model = stage.model
            let gate = stage.rig.holdPosts()
            try await stage.press("보내고 위로 올릴 글")
            try #require(await waitUntil { stage.wholeBubble != nil }, "\(stage.place)")
            try await stage.settledAtBottom("보낸 직후")
            let reading = try await stage.scrollUp(by: 400)

            gate.open()
            try #require(await waitUntil { !model.draft.deliveries.isEmpty && stage.visibleHeight <= reading.visibleHeight - 8 },
                         "전달 줄이 보이지 않는다: \(stage.place)")
            let afterLine = try await stage.worstShift(from: reading)
            #expect(afterLine <= 1, "전달 줄이 생기자 \(afterLine)pt 움직였다")

            let shorter = stage.visibleHeight
            model.setDraftText(Self.tallDraft)
            try #require(await waitUntil { stage.visibleHeight <= shorter - 20 }, "입력칸이 높아지지 않았다: \(stage.place)")
            let afterDraft = try await stage.worstShift(from: reading)
            #expect(afterDraft <= 1, "입력칸이 높아지자 \(afterDraft)pt 움직였다")
        }
    }
}

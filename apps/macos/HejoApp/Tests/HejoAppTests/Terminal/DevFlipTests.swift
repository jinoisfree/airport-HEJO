// 헤드 채팅에서 개발하기: 채팅 카드 뒤집기와 `ChatView` 통합(AC-11·13·19·22·23).
// 상태 기계는 순수 값으로, 카드의 회전·초점은 실제 창으로, 자리와 조건은 소스로 단정한다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private func sampleLink(
    _ status: DevStatus = .boarding, stage: DevStage = .build, attention: DevAttention? = nil, hold: String? = nil
) -> DevLink {
    DevLink(jobID: "job_1", topicID: "topic_dev", flight: "HJ042", title: "답 복사 버튼 추가", lead: "atlas",
            attention: attention, hold: hold, stage: stage, status: status)
}

// MARK: 상태 기계

@Suite struct DevFlipStateTests {
    private func paired() -> DevFlipState {
        var state = DevFlipState()
        state.sync(topicID: "topic_a", paired: true)
        return state
    }

    private func onDevSide() -> DevFlipState {
        var state = paired()
        state.flip(reduceMotion: true)
        return state
    }

    @Test func startsOnTowerAndNeverFlipsByItself() {
        var state = DevFlipState()
        #expect(state.side == .tower && state.phase == .resting && !state.blocksInput && !state.canFlip)
        state.sync(topicID: "topic_a", paired: true)
        state.sync(topicID: "topic_a", paired: true)
        #expect(state.side == .tower && state.phase == .resting && state.canFlip)
    }

    @Test func fullTurnSwapsAtHalfAndBlocksInputUntilTheEnd() {
        var state = paired()
        for (from, to) in [(DevSide.tower, DevSide.dev), (.dev, .tower)] {
            let started = state.flip(reduceMotion: false)
            #expect(started && state.phase == .firstHalf && state.side == from && state.blocksInput)
            let swapped = state.reachHalf(turn: state.turn)
            #expect(swapped && state.phase == .secondHalf && state.side == to && state.blocksInput)
            let ended = state.finish(turn: state.turn)
            #expect(ended && state.phase == .resting && state.side == to && !state.blocksInput)
        }
    }

    @Test func requestsDuringTheTurnAreIgnored() {
        var first = paired()
        first.flip(reduceMotion: false)
        var second = first
        second.reachHalf(turn: second.turn)
        for before in [first, second] {
            for reduceMotion in [false, true] {
                var state = before
                let accepted = state.flip(reduceMotion: reduceMotion)
                #expect(!accepted && state == before)
            }
        }
    }

    @Test func stepsOutOfOrderAreIgnored() {
        var resting = paired()
        let halfAtRest = resting.reachHalf(turn: resting.turn)
        let endAtRest = resting.finish(turn: resting.turn)
        #expect(!halfAtRest && !endAtRest && resting == paired())

        var state = paired()
        state.flip(reduceMotion: false)
        let endInFirstHalf = state.finish(turn: state.turn)
        #expect(!endInFirstHalf && state.phase == .firstHalf)
        state.reachHalf(turn: state.turn)
        let halfAgain = state.reachHalf(turn: state.turn)
        #expect(!halfAgain && state.side == .dev)
    }

    @Test func reduceMotionSwapsAtOnce() {
        var state = paired()
        for side in [DevSide.dev, .tower] {
            let accepted = state.flip(reduceMotion: true)
            #expect(accepted && state.side == side && state.phase == .resting && !state.blocksInput)
        }
    }

    @Test func withoutAPairNothingStarts() {
        var state = DevFlipState()
        state.sync(topicID: "topic_a", paired: false)
        for reduceMotion in [false, true] {
            let accepted = state.flip(reduceMotion: reduceMotion)
            #expect(!accepted && state.side == .tower && state.phase == .resting)
        }
    }

    // AC-19: 뒷면을 보는 중 짝이 사라지면 움직임 없이 앞면이다. 짝이 다시 생겨도 저절로 뒷면이 되지 않는다.
    @Test func losingThePairReturnsToTowerAtOnce() {
        var state = onDevSide()
        #expect(state.mounted(topicID: "topic_a", paired: true) == .dev)
        #expect(state.mounted(topicID: "topic_a", paired: false) == .tower)
        state.sync(topicID: "topic_a", paired: false)
        #expect(state.side == .tower && state.phase == .resting && !state.canFlip)
        state.sync(topicID: "topic_a", paired: true)
        #expect(state.side == .tower && state.canFlip)
    }

    @Test func everyTopicStartsOnTower() {
        var state = onDevSide()
        #expect(state.mounted(topicID: "topic_b", paired: true) == .tower)
        state.sync(topicID: "topic_b", paired: true)
        #expect(state.side == .tower && state.phase == .resting)
        state.sync(topicID: "topic_a", paired: true)
        #expect(state.side == .tower)
    }

    @Test func aStoppedTurnCannotDriveTheNextOne() {
        var state = paired()
        state.flip(reduceMotion: false)
        let old = state.turn
        state.sync(topicID: "topic_b", paired: true)
        #expect(state.phase == .resting && !state.blocksInput)
        let lateHalf = state.reachHalf(turn: old)
        #expect(!lateHalf && state.side == .tower)
        state.flip(reduceMotion: false)
        let staleHalf = state.reachHalf(turn: old)
        #expect(!staleHalf && state.side == .tower && state.phase == .firstHalf)
        state.reachHalf(turn: state.turn)
        let staleEnd = state.finish(turn: old)
        #expect(!staleEnd && state.phase == .secondHalf)
    }
}

// MARK: 카드

private struct FlipHost: View {
    let flip: DevFlipModel

    var body: some View {
        DevFlipCard(flip: flip, active: true) {
            if flip.state.side == .tower { field("tower") } else { field("dev") }
        }
        .frame(width: 400, height: 300)
    }

    private func field(_ id: String) -> some View {
        ComposerTextView(
            text: "", isEditable: true, keyContext: ComposerKeyContext(), caretRequest: CaretRequest(),
            onTextChange: { _, _ in }, onCaretChange: { _ in }, onKeyAction: { _ in }, accessibilityIdentifier: id)
    }
}

@Suite(.serialized) @MainActor struct DevFlipCardTests {
    private func show(_ flip: DevFlipModel) -> NSWindow {
        NSApplication.shared.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FlipHost(flip: flip))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func composers(_ view: NSView?) -> [ComposerNSTextView] {
        guard let view else { return [] }
        if let text = view as? ComposerNSTextView { return [text] }
        return view.subviews.flatMap { composers($0) }
    }

    private func focusedID(_ window: NSWindow) -> String? {
        (window.firstResponder as? ComposerNSTextView)?.accessibilityIdentifier()
    }

    // AC-13: 뒤집기가 끝나면 보이는 쪽 입력창에 초점이 가고, 도는 내내 입력창은 하나뿐이다.
    @Test(arguments: [false, true]) func focusFollowsTheVisibleSide(reduceMotion: Bool) async throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        let window = show(flip)
        defer { window.orderOut(nil); window.contentView = nil }
        for id in ["dev", "tower"] {
            var cleared = 0
            flip.flip(reduceMotion: reduceMotion) { cleared += 1 }
            #expect(cleared == 1 && flip.state.blocksInput == !reduceMotion)
            var most = 0
            let settled = await waitUntil {
                most = max(most, composers(window.contentView).count)
                return !flip.state.blocksInput && focusedID(window) == id
            }
            #expect(settled, "\(id) 쪽 입력창에 초점이 없다: \(focusedID(window) ?? "없음")")
            #expect(most == 1, "입력창이 함께 \(most)개 올라갔다")
        }
    }

    // 회전은 정한 시간만큼 돌고, 도는 내내 올라가 있는 면은 하나다(내용에 `.transaction` 수식을 걸지 않아도 겹치지 않는다).
    @Test func turnTakesItsTimeAndSwapsAtTheHalf() async throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        let window = show(flip)
        defer { window.orderOut(nil); window.contentView = nil }
        let clock = ContinuousClock()
        let start = clock.now
        flip.flip(reduceMotion: false) {}
        var half: Duration?
        var most = 0
        let done = await waitUntil {
            most = max(most, composers(window.contentView).count)
            if half == nil, flip.state.phase != .firstHalf { half = clock.now - start }
            return !flip.state.blocksInput
        }
        let total = clock.now - start
        #expect(done && flip.state.side == .dev && most == 1)
        // 완료 알림은 정한 시간보다 이르게 오지 않는다. 움직임이 꺼졌다면 둘 다 곧바로 끝난다.
        #expect(try #require(half) >= .milliseconds(180), "앞 절반이 \(String(describing: half))만에 끝났다")
        #expect(total >= .milliseconds(400), "회전이 \(total)만에 끝났다")
    }

    // 받아들이지 않은 요청(짝 없음, 도는 중)은 초점도 건드리지 않는다.
    @Test func refusedRequestsLeaveFocusAlone() {
        let flip = DevFlipModel()
        var cleared = 0
        flip.flip(reduceMotion: true) { cleared += 1 }
        #expect(cleared == 0 && flip.state.side == .tower)
        flip.sync(topicID: "topic_a", paired: true)
        flip.flip(reduceMotion: false) { cleared += 1 }
        flip.flip(reduceMotion: false) { cleared += 1 }
        #expect(cleared == 1 && flip.focusRequest == 0 && flip.state.phase == .firstHalf)
        let swapped = flip.reachHalf(turn: flip.state.turn)
        flip.finish(turn: flip.state.turn)
        #expect(swapped && flip.focusRequest == 1 && flip.state.side == .dev)
    }
}

// MARK: 채팅 통합

@Suite(.serialized) @MainActor struct DevChatIntegrationTests {
    private func pass(_ h: TerminalHarness, _ link: DevLink?, side: DevSide = .tower, archived: Bool = false) throws -> ChatBoardingPass {
        var topic = try #require(h.model.selectedTopic)
        topic.devLink = link
        topic.archived = archived
        return ChatBoardingPass(topic: topic, project: h.model.selectedProject, model: h.model, side: side)
    }

    // AC-11·23: 반영된 짝(`departed`)을 포함한 모든 상태와 두 면에서 머리 높이가 기본 탑승권과 같다.
    @Test func headerKeepsItsHeightInEveryState() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let links = [
            sampleLink(.boarding), sampleLink(.paging, stage: .push, attention: .push), sampleLink(.departed, stage: .landed),
            sampleLink(.delayed, stage: .intake, hold: "base_dirty"),
        ]
        for link in links {
            for side in [DevSide.tower, .dev] {
                let view = try pass(h, link, side: side)
                let height = ViewProbe.fittingHeight(of: view, width: ChatHeaderTests.chatWidth)
                #expect(height == BoardingPassMetrics.headerHeight, "\(link.status) \(side): \(height)")
            }
        }
    }

    // AC-11: 라이트 화면의 머리는 짝이 있어도 지금과 같다.
    @Test func lightHeaderIgnoresThePair() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let heights = try [sampleLink(.paging, attention: .start), nil].map { link in
            let view = try pass(h, link).environment(\.isLightTerminal, true)
            return ViewProbe.fittingHeight(of: view, width: ChatHeaderTests.chatWidth)
        }
        #expect(heights[0] == heights[1] && heights[0] < BoardingPassMetrics.headerHeight)
    }

    // DEV PASS에서도 우클릭 메뉴가 기본 탑승권과 같은 명령을 내고, 버튼이 없는 '대화 복사'가 더 있다.
    @Test func devPassMenuSendsTheSameCommands() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let clipboard = RecordingClipboard()
        m.clipboard = clipboard
        h.server.plugin("POST", "/topics/topic_a/archive", .ok(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, archived: true)))
        let archived = try pass(h, sampleLink(), archived: true)
        #expect(archived.devMenuItems.map(\.enabled) == [false, false, true])   // 보관된 주제는 제목 바꾸기·보관만 막힌다

        let items = try pass(h, sampleLink(), side: .dev).devMenuItems
        #expect(items.map(\.title) == [BoardingPassMenu.renameTitle, BoardingPassMenu.archiveTitle, BoardingPassHeader.copyTitle])
        #expect(items.allSatisfy { $0.enabled })
        try #require(items.count == 3)
        items[2].action()
        #expect(await waitUntil { clipboard.copied.count == 1 })
        items[0].action()
        #expect(await waitUntil { m.overlay == .renameTopic("topic_a") })
        m.overlay = nil
        items[1].action()
        #expect(await waitUntil { h.server.sent("POST", "/topics/topic_a/archive").count == 1 })
    }

    private func slice(_ text: String, from start: String, to end: String) throws -> String {
        let lower = try #require(text.range(of: start)).lowerBound
        let upper = try #require(text.range(of: end, range: lower..<text.endIndex)).lowerBound
        return String(text[lower..<upper])
    }

    private func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

    // AC-22: 개발실 창은 목록 맨 끝(대기 카드 뒤, 하단 표식 앞)에 하나이고, 읽던 위치 후보가 아니며, 따라가기 신호에 든다.
    @Test func windowSitsOnceAtTheEndOfTheList() throws {
        let chat = try SourceFiles.terminalView("ChatView.swift")
        #expect(count("DevRoomWindowView(", in: chat) == 1 && count("DevRoomRow(slot:", in: chat) == 1)
        let end = try slice(chat, from: "ForEach(pending) { item in", to: ".id(\"bottom\")")
        #expect(end.contains("if let devRoom { DevRoomRow(slot: devRoom, model: model) }\n                    Color.clear.frame(height: 1)"))
        #expect(chat.contains("+ (devRoom?.growthMark ?? \"\")"))
    }

    @Test func growthMarkFollowsTheStripOnly() {
        let flip = DevFlipModel()
        let session = HeadDevSession(client: FakeStudioSessionClient(), server: { "server-1" })
        func slot(_ link: DevLink) -> DevRoomSlot { DevRoomSlot(link: link, session: session, flip: flip) }
        let quiet = slot(sampleLink(stage: .plan)).growthMark
        #expect(!quiet.isEmpty)
        #expect(slot(sampleLink(stage: .build)).growthMark == quiet)
        #expect(slot(sampleLink(.paging, attention: .push)).growthMark != quiet)
        // 같은 값이면 목록을 다시 그리지 않는다.
        #expect(slot(sampleLink()) == slot(sampleLink()))
        #expect(slot(sampleLink()) != slot(sampleLink(.departed)))
    }

    // AC-11·22·23: 개발 모양의 조건은 짝의 유무와 라이트 화면뿐이고(상태를 보지 않아 `departed`에서도 남는다), 한 번에 한 면만 올린다.
    @Test func onlyThePairAndTheLightScreenDecide() throws {
        let chat = try SourceFiles.terminalView("ChatView.swift")
        #expect(chat.contains("private var devLink: DevLink? { light ? nil : model.selectedTopic?.devLink }"))
        #expect(count(".devLink", in: chat) == 2, "짝을 읽는 곳은 `ChatView.devLink`와 `ChatBoardingPass` 둘뿐이다")
        for condition in ["link.status", "link.stage", ".departed"] { #expect(!chat.contains(condition), "\(condition)") }
        let pass = try slice(chat, from: "struct ChatBoardingPass", to: "// MARK: 메시지 목록")
        let light = try #require(pass.range(of: "if light {")).lowerBound
        let dev = try #require(pass.range(of: "} else if let link = topic.devLink {")).lowerBound
        #expect(light < dev && count("DevPassHeader(", in: pass) == 1)
        let card = try slice(chat, from: "struct ChatView", to: "// MARK: 짝인 개발실")
        let back = try slice(card, from: "if side == .dev, let session, let link = devLink {", to: "towerSide(topic, session: session)")
        #expect(back.contains("DevRoomBackView(session: session, link: link, model: model)") && back.contains("} else {"))
        #expect(count("DevRoomBackView(", in: chat) == 1 && count("ComposerView(", in: card) == 1 && count("MessageList(", in: card) == 1)
    }
}

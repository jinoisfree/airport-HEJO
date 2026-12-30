// 헤드 채팅에서 개발하기: 채팅 카드 뒤집기와 `ChatView` 통합(AC-11·13·19·22·23·26·27·30).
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

    /// 도는 중인 회전을 끝까지 돌린다.
    private func endTurn(_ state: inout DevFlipState) {
        state.reachHalf(turn: state.turn)
        state.finish(turn: state.turn)
    }

    /// 앞면 요청 하나 때문에 뒷면에서 앞면으로 와 쉬는 상태(자동 복귀 켜짐).
    private func broughtToTower() -> DevFlipState {
        var state = onDevSide()
        state.follow(requests: ["a"], held: false, reduceMotion: true)
        return state
    }

    @Test func startsOnTowerAndSyncNeverFlips() {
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

    // MARK: 앞면 요청과 자동 복귀(AC-26)

    @Test(arguments: [true, false]) func newRequestBringsTowerAndLastAnswerReturns(reduceMotion: Bool) {
        var state = onDevSide()
        let quiet = state.follow(requests: [], held: false, reduceMotion: reduceMotion)
        #expect(!quiet && state.side == .dev && !state.returnsToDev)

        let came = state.follow(requests: ["a"], held: false, reduceMotion: reduceMotion)
        #expect(came && state.returnsToDev && state.blocksInput == !reduceMotion)
        endTurn(&state)
        #expect(state.side == .tower && state.phase == .resting)

        // 하나라도 남아 있으면(처음 것이 아니어도) 앞면이다.
        for left in [["a"], ["a", "b"], ["b"]] as [Set<String>] {
            let moved = state.follow(requests: left, held: false, reduceMotion: reduceMotion)
            #expect(!moved && state.side == .tower && state.returnsToDev)
        }
        let returned = state.follow(requests: [], held: false, reduceMotion: reduceMotion)
        #expect(returned && !state.returnsToDev)
        endTurn(&state)
        #expect(state.side == .dev && state.phase == .resting)
        let again = state.follow(requests: [], held: false, reduceMotion: reduceMotion)
        #expect(!again && state.side == .dev)
    }

    @Test func requestsDuringATurnAreJudgedAfterIt() {
        // 뒷면으로 도는 중에 왔다.
        var state = paired()
        state.follow(requests: [], held: false, reduceMotion: false)
        state.flip(reduceMotion: false)
        let first = state.follow(requests: ["a"], held: false, reduceMotion: false)
        state.reachHalf(turn: state.turn)
        let second = state.follow(requests: ["a"], held: false, reduceMotion: false)
        #expect(!first && !second && state.phase == .secondHalf && !state.returnsToDev)
        state.finish(turn: state.turn)
        let after = state.follow(requests: ["a"], held: false, reduceMotion: false)
        #expect(after && state.returnsToDev && state.phase == .firstHalf)

        // 앞면으로 도는 중에 요청이 사라졌다.
        let gone = state.follow(requests: [], held: false, reduceMotion: false)
        #expect(!gone && state.returnsToDev)
        endTurn(&state)
        let back = state.follow(requests: [], held: false, reduceMotion: false)
        #expect(back && !state.returnsToDev)
        endTurn(&state)
        #expect(state.side == .dev)
    }

    @Test func flippingByHandCancelsTheReturn() {
        var state = broughtToTower()
        #expect(state.side == .tower && state.returnsToDev)
        state.flip(reduceMotion: true)
        #expect(state.side == .dev && !state.returnsToDev)

        // 요청이 남은 채 직접 왔으면 새 요청이 올 때까지 뒷면이다.
        for left in [["a"], [], []] as [Set<String>] {
            let moved = state.follow(requests: left, held: false, reduceMotion: true)
            #expect(!moved && state.side == .dev)
        }
        let came = state.follow(requests: ["b"], held: false, reduceMotion: true)
        #expect(came && state.side == .tower && state.returnsToDev)
    }

    @Test func remainingRequestDoesNotHideANewOne() {
        var state = broughtToTower()
        state.flip(reduceMotion: true)
        let old = state.follow(requests: ["a"], held: false, reduceMotion: true)
        let new = state.follow(requests: ["a", "b"], held: false, reduceMotion: true)
        #expect(!old && new && state.side == .tower)
    }

    @Test func towerSideDoesNothingByItself() {
        var state = paired()
        // 처음 올라올 때 이미 있던 요청, 보는 중에 온 요청, 모두 사라짐.
        for requests in [["a"], ["a", "b"], []] as [Set<String>] {
            let moved = state.follow(requests: requests, held: false, reduceMotion: true)
            #expect(!moved && state.side == .tower && !state.returnsToDev)
        }
        // 앞면에서 이미 본 요청은 뒷면으로 가도 새 요청이 아니다.
        state.follow(requests: ["a"], held: false, reduceMotion: true)
        state.flip(reduceMotion: true)
        let moved = state.follow(requests: ["a"], held: false, reduceMotion: true)
        #expect(!moved && state.side == .dev)
    }

    @Test func changingTopicOrLosingThePairCancelsTheReturn() {
        for (topic, pairedNow) in [("topic_b", true), ("topic_a", false)] {
            var state = broughtToTower()
            state.sync(topicID: topic, paired: pairedNow)
            #expect(state.side == .tower && !state.returnsToDev)
            state.sync(topicID: "topic_a", paired: true)
            let moved = state.follow(requests: [], held: false, reduceMotion: true)
            #expect(!moved && state.side == .tower)
        }
    }

    @Test func heldSideIsJudgedWhenReleased() {
        var state = onDevSide()
        let blocked = state.follow(requests: ["a"], held: true, reduceMotion: true)
        #expect(!blocked && state.side == .dev)
        let came = state.follow(requests: ["a"], held: false, reduceMotion: true)
        #expect(came && state.side == .tower)
        let kept = state.follow(requests: [], held: true, reduceMotion: true)
        #expect(!kept && state.side == .tower && state.returnsToDev)
        let returned = state.follow(requests: [], held: false, reduceMotion: true)
        #expect(returned && state.side == .dev)
    }

    @Test func lateStepsCannotDriveASelfTurn() {
        var state = paired()
        state.flip(reduceMotion: false)
        let old = state.turn
        endTurn(&state)
        state.follow(requests: ["a"], held: false, reduceMotion: false)
        #expect(state.phase == .firstHalf && state.side == .dev)
        let staleHalf = state.reachHalf(turn: old)
        let staleEnd = state.finish(turn: old)
        #expect(!staleHalf && !staleEnd && state.phase == .firstHalf && state.side == .dev && state.returnsToDev)
        endTurn(&state)
        #expect(state.side == .tower && state.returnsToDev)
    }

    // MARK: 고른 주제의 내용이 잠시 없음(AC-27)

    @Test func missingTopicContentKeepsTheSide() {
        var state = onDevSide()
        state.sync(topicID: "topic_a", paired: nil)
        #expect(state.side == .dev)
        #expect(state.mounted(topicID: nil, paired: false) == .tower)   // 그동안 뒷면을 그리지는 않는다
        state.sync(topicID: "topic_a", paired: true)
        #expect(state.side == .dev && state.canFlip)

        var brought = broughtToTower()
        brought.sync(topicID: "topic_a", paired: nil)
        brought.sync(topicID: "topic_a", paired: true)
        #expect(brought.side == .tower && brought.returnsToDev)

        // 내용이 없는 채 다른 주제를 골랐거나, 돌아왔는데 짝이 없으면 앞면이다.
        for (topic, back) in [("topic_b", nil), ("topic_a", false)] as [(String, Bool?)] {
            var left = onDevSide()
            left.sync(topicID: "topic_a", paired: nil)
            left.sync(topicID: topic, paired: back)
            left.sync(topicID: "topic_a", paired: true)
            #expect(left.side == .tower)
        }
    }

    @Test func missingTopicContentEndsTheTurnAtItsTarget() {
        for swapped in [false, true] {
            var state = paired()
            state.flip(reduceMotion: false)
            let old = state.turn
            if swapped { state.reachHalf(turn: old) }
            state.sync(topicID: "topic_a", paired: nil)
            #expect(state.side == .dev && state.phase == .resting)
            let lateHalf = state.reachHalf(turn: old)
            let lateEnd = state.finish(turn: old)
            #expect(!lateHalf && !lateEnd && state.side == .dev)
        }
    }

    @Test func topicsWithoutAPairLeaveTheStateAlone() {
        var state = DevFlipState()
        state.sync(topicID: "topic_b", paired: nil)
        state.sync(topicID: nil, paired: false)
        #expect(state == DevFlipState())
    }
}

// MARK: 카드

private struct FlipHost: View {
    let flip: DevFlipModel
    var blocked = false
    var onSheet: (Bool) -> Void = { _ in }

    var body: some View {
        DevFlipCard(flip: flip, active: true, onSheet: onSheet) {
            if flip.state.side == .tower { field("tower") } else { field("dev") }
        }
        .frame(width: 400, height: 300)
        .disabled(blocked)
    }

    private func field(_ id: String) -> some View {
        ComposerTextView(
            text: "", isEditable: true, keyContext: ComposerKeyContext(), caretRequest: CaretRequest(),
            onTextChange: { _, _ in }, onCaretChange: { _ in }, onKeyAction: { _ in }, accessibilityIdentifier: id)
    }
}

/// 이 뷰 아래에 올라가 있는 입력창 전부.
@MainActor private func composers(_ view: NSView?) -> [ComposerNSTextView] {
    guard let view else { return [] }
    if let text = view as? ComposerNSTextView { return [text] }
    return view.subviews.flatMap { composers($0) }
}

/// 창 차례(`oneWindow`)를 지킨다: 창 시험이 겹치면 다른 묶음의 마우스 누름이 유실된다.
@Suite(.serialized, .oneWindow) @MainActor struct DevFlipCardTests {
    private func show(_ host: FlipHost, width: CGFloat = 400) -> NSWindow {
        NSApplication.shared.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let card = NSHostingView(rootView: host)
        if width > 400 {
            // 카드 오른쪽에 카드와 상관없는 자리를 남긴다.
            card.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 300))
            window.contentView?.addSubview(card)
        } else {
            window.contentView = card
        }
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func show(_ flip: DevFlipModel) -> NSWindow { show(FlipHost(flip: flip)) }

    private func focusedID(_ window: NSWindow) -> String? {
        (window.firstResponder as? ComposerNSTextView)?.accessibilityIdentifier()
    }

    @Test func markedKoreanHoldsAutomaticTurn() async throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        let window = show(flip)
        defer { window.orderOut(nil); window.contentView = nil }
        flip.flip(reduceMotion: true) {}
        try #require(await waitUntil { focusedID(window) == "dev" })
        let field = try #require(window.firstResponder as? ComposerNSTextView)
        field.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(field.hasMarkedText())
        flip.follow(requests: ["pend"], held: false, reduceMotion: true) { Issue.record("조합 중 초점 해제") }
        #expect(flip.state.side == .dev)
        #expect(field.hasMarkedText())
        flip.flip(reduceMotion: true) { window.makeFirstResponder(nil) }
        #expect(flip.state.side == .tower)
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

    // AC-30: 뒷면을 보는 중 채팅이 뒤늦게 열리면 초점 요청이 한 번 더 나간다. 앞면이거나 도는 중이면 내지 않는다.
    @Test func lateBackChatAsksForFocusOnce() {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        flip.backReady()
        #expect(flip.focusRequest == 0)
        flip.flip(reduceMotion: false) {}
        flip.backReady()
        let swapped = flip.reachHalf(turn: flip.state.turn)
        flip.backReady()
        #expect(swapped && flip.focusRequest == 0)
        flip.finish(turn: flip.state.turn)
        #expect(flip.focusRequest == 1)
        flip.backReady()
        #expect(flip.focusRequest == 2)
    }

    // AC-30: 채팅 카드가 막혀 있으면(설정 화면에 가려짐) 뒤집기가 끝나도 초점을 주지 않는다.
    @Test func blockedCardDoesNotTakeFocus() async throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        let window = show(FlipHost(flip: flip, blocked: true))
        defer { window.orderOut(nil); window.contentView = nil }
        flip.flip(reduceMotion: true) {}
        #expect(await waitUntil { composers(window.contentView).map { $0.accessibilityIdentifier() } == ["dev"] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(flip.focusRequest == 1 && !(window.firstResponder is ComposerNSTextView))
    }

    // AC-26: 스스로 뒤집을 때도 카드 안의 초점은 보통 뒤집기처럼 떼고 옮기지만, 카드 밖에서 쓰던 글 칸의 초점은 두고 간다.
    @Test func selfTurnLeavesTypingOutsideTheCardAlone() async throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        let window = show(FlipHost(flip: flip), width: 600)
        defer { window.orderOut(nil); window.contentView = nil }
        let outside = NSTextView(frame: NSRect(x: 420, y: 20, width: 160, height: 100))
        window.contentView?.addSubview(outside)
        flip.follow(requests: [], held: false, reduceMotion: true) {}
        flip.flip(reduceMotion: true) {}
        try #require(await waitUntil { focusedID(window) == "dev" })

        var cleared = 0
        window.makeFirstResponder(outside)
        flip.follow(requests: ["a"], held: false, reduceMotion: true) { cleared += 1 }
        #expect(cleared == 0 && flip.state.side == .tower)
        #expect(await waitUntil { composers(window.contentView).map { $0.accessibilityIdentifier() } == ["tower"] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder === outside)

        window.makeFirstResponder(composers(window.contentView).first)
        flip.follow(requests: [], held: false, reduceMotion: true) { cleared += 1 }
        #expect(cleared == 1 && flip.state.side == .dev)
        #expect(await waitUntil { focusedID(window) == "dev" })
    }

    // 창에 시트가 붙고 떨어지는 것을 알린다(그동안 스스로 뒤집지 않게 하는 신호).
    @Test func sheetsAreReported() async throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "topic_a", paired: true)
        var reports: [Bool] = []
        let window = show(FlipHost(flip: flip, onSheet: { reports.append($0) }))
        defer { window.orderOut(nil); window.contentView = nil }
        try #require(await waitUntil { reports == [false] })
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet, completionHandler: nil)
        #expect(await waitUntil { reports == [false, true] })
        window.endSheet(sheet)
        #expect(await waitUntil { reports == [false, true, false] })
    }
}

// MARK: 채팅 통합

/// 짝이 있는 주제를 실제 창에 띄운 채팅 칸. 개발실 서버는 가짜이고, 연결은 `ChatView`가 꺼내 쓰는 보관함에 미리 넣는다.
@MainActor private final class PairedChat {
    static let link = DevLink(jobID: "L", topicID: "topic_dev", flight: "HJ042", title: "답 복사 버튼 추가", lead: "dev", stage: .build)

    let h: TerminalHarness
    let fake: FakeStudioSessionClient
    let session: HeadDevSession
    let window: NSWindow
    /// `navigation.context`는 약한 참조라 여기서 쥔다. 놓치면 뒷면을 다시 올릴 때 '서버 설정을 확인할 수 없어' 글이 나온다.
    private let settings: SettingsContext
    private let settingsCleanup: () -> Void

    static func topic(paired: Bool = true) -> String {
        var json = Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING")
        guard paired else { return json }
        json.removeLast()
        return json + #","dev_link":{"job_id":"L","topic_id":"topic_dev","flight":"HJ042","title":"답 복사 버튼 추가","lead":"dev","attention":null,"hold":null,"stage":"build","status":"boarding"}}"#
    }

    /// `jobs`에 짝인 작업(`L`)이 없으면 뒷면은 '여는 중'이다.
    init(jobs: [StudioDevJob] = [StudioFixture.leadJob("L")], reduceMotion: Bool = true) async {
        let topics = Fixture.page([Self.topic(), Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: Fixture.counts)
        let harness = await TerminalHarness.make { $0.plugin("GET", "/projects/proj_a/topics", .ok(topics)) }
        let (defaults, cleanup) = makeDefaults()
        let context = navigationFixture(defaults)
        harness.model.navigation.context = context
        let client = FakeStudioSessionClient()
        await client.setJobs(jobs)
        let opened = HeadDevSession(client: client, server: { "server-1" }, interval: .milliseconds(50))
        _ = harness.model.devRooms.session(topicID: "topic_a", jobID: "L") { opened }
        // 시험 기기의 화면이 꺼져 창이 가려진 것으로 보이면 `ChatView`가 붙이지 않으므로 먼저 붙인다.
        await opened.attach(Self.link)
        let shown = RowInteraction.show(
            ChatView(model: harness.model)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, reduceMotion).memoryPhotos(),
            size: CGSize(width: 520, height: 760))
        harness.model.navigation.clearFocus = { [weak shown] in shown?.makeFirstResponder(nil) }
        h = harness
        fake = client
        session = opened
        window = shown
        settings = context
        settingsCleanup = cleanup
    }

    func close() {
        RowInteraction.close(window)
        h.model.shutdown()
        h.cleanup()
        settingsCleanup()
    }

    private var flipButton: StudioViewLabels.Node? {
        StudioViewLabels.nodes(window).first { $0.identifier == DevPassPresentation.flipIdentifier && $0.enabled }
    }

    /// 쉬는 중인 면. 도는 중이거나 DEV PASS가 없으면 `nil`이다.
    var side: DevSide? {
        guard let button = flipButton else { return nil }
        return [DevSide.tower, .dev].first { button.label == DevPassPresentation.flipLabel($0) }
    }

    /// 접근성 트리를 훑는 값이라 `waitUntil`보다 드물게 본다(함께 도는 다른 창 시험을 늦추지 않게).
    func wait(for side: DevSide) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while self.side != side {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// 머리 카드의 오른쪽 칸을 누른다.
    func pressFlip() async {
        guard let before = side else { Issue.record("뒤집기 칸이 없다"); return }
        // 전체 시험의 부하에서는 보낸 누름이 유실되기도 한다. 쉬는 중이고 면이 그대로일 때만 다시 눌러 두 번 뒤집지 않는다.
        for _ in 0..<5 {
            guard let button = flipButton else { return }
            await RowInteraction.click(window, AXNode(element: button.element))
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                if side != before { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// 뒷면으로 뒤집고 글을 쓰다 만다.
    func openDevSide(draft: String) async -> Bool {
        guard await wait(for: .tower) else { return false }
        await pressFlip()
        guard await wait(for: .dev) else { return false }
        session.workspace.text = draft
        return true
    }

    func ask(_ id: String) {
        h.server.emit("approval.requested", id: "ask-" + id, data: #"{"pending":\#(Fixture.approval(id, topic: "topic_a"))}"#)
    }

    func resolve(_ id: String) {
        h.server.emit("approval.resolved", id: "done-" + id, data:
            #"{"pending_id":"\#(id)","topic_id":"topic_a","profile":"atlas","delivery_id":"dlv_1","choice":"allow_once","resolved_by":"user","resolved_at":"\#(Fixture.ts)"}"#)
    }

    /// 보관함에 남은 이 주제의 연결(없으면 새로 만들지 않는다).
    var kept: HeadDevSession? {
        h.model.devRooms.session(topicID: "topic_a", jobID: "L") { nil }
    }

    var dropView: ChatDropView? {
        func search(_ view: NSView?) -> ChatDropView? {
            guard let view else { return nil }
            if let found = view as? ChatDropView { return found }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView)
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct DevChatIntegrationTests {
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

    // MARK: 실제 창에서 뒤집기

    @Test func draftHoldsRequestUntilManualTurn() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: "쓰다 만 글"))
        chat.ask("pend_1")
        try #require(await waitUntil { !chat.h.model.pendingForSelectedTopic.isEmpty })
        try await Task.sleep(for: .milliseconds(500))
        try #require(chat.side == .dev)
        await chat.pressFlip()
        try #require(await chat.wait(for: .tower))
        await chat.pressFlip()
        try #require(await chat.wait(for: .dev))
        #expect(chat.session.workspace.text == "쓰다 만 글")
    }

    // 빈 입력창에서는 요청이 오면 앞면이 나오고 답하면 뒷면으로 돌아간다.
    @Test(arguments: [true, false]) func requestBringsTowerAndAnswerReturns(reduceMotion: Bool) async throws {
        let chat = await PairedChat(reduceMotion: reduceMotion)
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: ""))
        chat.ask("pend_1")
        #expect(await chat.wait(for: .tower))
        #expect(chat.h.model.pendingForSelectedTopic.map(\.id) == ["pend_1"])
        chat.resolve("pend_1")
        #expect(await chat.wait(for: .dev))
        #expect(chat.session.workspace.text == "")
        #expect(composers(chat.window.contentView).count == 1)
        #expect(await waitUntil { chat.window.firstResponder is ComposerNSTextView })
    }

    // AC-26: 요청 때문에 온 앞면에서 직접 뒤집으면 자동 복귀가 꺼진다. 남은 요청은 다시 앞면을 부르지 않는다.
    @Test func pressingTheHeaderCancelsTheReturn() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: ""))
        chat.ask("pend_1")
        try #require(await chat.wait(for: .tower))
        await chat.pressFlip()
        #expect(await chat.wait(for: .dev))
        await chat.pressFlip()
        try #require(await chat.wait(for: .tower))
        chat.resolve("pend_1")
        #expect(await waitUntil { chat.h.model.pendingForSelectedTopic.isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        #expect(chat.side == .tower)
    }

    // 카드(제목 바꾸기 등)가 떠 있는 동안에는 스스로 뒤집지 않고, 닫히면 그때 앞면이 나온다.
    @Test func openCardHoldsTheSelfTurn() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: ""))
        chat.h.model.overlay = .renameTopic("topic_a")
        chat.ask("pend_1")
        #expect(await waitUntil { chat.h.model.pendingForSelectedTopic.count == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(chat.side == .dev)
        chat.h.model.overlay = nil
        #expect(await chat.wait(for: .tower))
    }

    // AC-27: 필터를 바꿔 같은 주제의 내용이 잠시 없어도 보던 뒷면과 초안이 그대로다. 그동안은 갱신을 멈춘다.
    @Test func filterChangeKeepsTheBackSideAndDraft() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: "쓰다 만 글"))
        let gate = chat.h.server.gate("GET", "/projects/proj_a/topics")
        defer { gate.open() }
        chat.h.model.setFilter(.active)
        #expect(chat.h.model.selectedTopic == nil && chat.h.model.selectedTopicID == "topic_a")
        #expect(await waitUntil { chat.side == nil && !chat.session.workspace.visible })
        #expect(chat.kept === chat.session)
        gate.open()
        #expect(await chat.wait(for: .dev))
        #expect(chat.session.workspace.text == "쓰다 만 글")
    }

    // AC-27: 다른 주제에 갔다 오면 앞면에서 시작하지만 연결과 초안은 남아 있다(`closeDevRoom`이 버리지 않는다).
    @Test func leavingTheTopicKeepsTheSession() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: "쓰다 만 글"))
        chat.h.model.selectTopic("topic_b")
        #expect(await waitUntil { chat.side == nil && !chat.session.workspace.visible })
        #expect(chat.kept === chat.session)
        chat.h.model.selectTopic("topic_a")
        #expect(await chat.wait(for: .tower))
        await chat.pressFlip()
        #expect(await chat.wait(for: .dev))
        #expect(chat.kept === chat.session && chat.session.workspace.text == "쓰다 만 글")
    }

    // AC-19·27: 주제는 그대로인데 짝이 사라지면 앞면·기본 머리로 돌아오고 연결을 버린다.
    @Test func losingThePairDropsTheSession() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: "쓰다 만 글"))
        chat.h.server.emit("topic.updated", id: "unlinked", data:
            #"{"topic":\#(PairedChat.topic(paired: false)),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        #expect(await waitUntil { chat.side == nil && chat.kept == nil })
        #expect(chat.h.model.selectedTopic?.id == "topic_a" && !chat.session.workspace.visible)
        #expect(composers(chat.window.contentView).count == 1)
    }

    // T-2.1c: 보던 개발이 푸시 없이 끝나도(done·departed) 뒷면과 초안이 그대로이고, '내 답 필요'에서는 빠진다.
    @Test func finishedPairKeepsTheBackSideAndNeedsNoAnswer() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: "쓰다 만 글"))
        func update(_ id: String, _ link: String) {
            let topic = PairedChat.topic().replacingOccurrences(
                of: #""attention":null,"hold":null,"stage":"build","status":"boarding""#, with: link)
            chat.h.server.emit("topic.updated", id: id, data:
                #"{"topic":\#(topic),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        }
        update("waiting", #""attention":"start","hold":null,"stage":"plan","status":"paging""#)
        try #require(await waitUntil { chat.h.model.attentionCount == 1 })
        update("finished", #""attention":null,"hold":null,"stage":"done","status":"departed""#)
        // 머리 카드가 끝난 모양으로 다시 그려진 뒤에 면을 본다.
        #expect(await waitUntil { StudioViewLabels.collect(chat.window).contains { $0.hasSuffix("DEPARTED, 완료") } })
        #expect(chat.side == .dev)
        #expect(chat.h.model.attentionCount == 0)
        #expect(chat.kept === chat.session && chat.session.workspace.text == "쓰다 만 글")
    }

    // AC-30: 머리 카드의 명령이 실패한 안내가 뒷면에서도 보인다.
    @Test func noticeIsShownOnTheBackSide() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.openDevSide(draft: ""))
        #expect(RowInteraction.find(chat.window, identifier: "chat.devRoom.notice").isEmpty)
        let renamed = await chat.h.model.renameTopic(id: "topic_a", title: "")
        let notice = try #require(chat.h.model.notice)
        #expect(!renamed)
        #expect(await waitUntil { RowInteraction.find(chat.window, identifier: "chat.devRoom.notice").first?.text == notice })
        #expect(chat.side == .dev)
    }

    // AC-30: '여는 중'일 때 뒤집었어도 채팅이 열리면 그 입력창에 초점이 간다.
    @Test func lateBackChatTakesFocus() async throws {
        let chat = await PairedChat(jobs: [StudioFixture.leadJob("a")])
        defer { chat.close() }
        try #require(await chat.wait(for: .tower))
        await chat.pressFlip()
        try #require(await chat.wait(for: .dev))
        #expect(composers(chat.window.contentView).isEmpty && !(chat.window.firstResponder is ComposerNSTextView))
        await chat.fake.setJobs([StudioFixture.leadJob("a"), StudioFixture.leadJob("L")])
        await chat.session.attach(PairedChat.link)
        #expect(await waitUntil { chat.session.workspace.selectedID == "L" })
        #expect(await waitUntil { chat.window.firstResponder is ComposerNSTextView })
    }

    // AC-30: 뒷면을 보는 동안에만 놓기 덮개가 끌기를 넘긴다. 카드가 떠 있으면 지금처럼 받아 거절한다.
    @Test func backSideHandsDragsToItsComposer() async throws {
        let chat = await PairedChat()
        defer { chat.close() }
        try #require(await chat.wait(for: .tower))
        let drop = try #require(chat.dropView)
        #expect(drop.isEnabled && !drop.registeredDraggedTypes.isEmpty)
        await chat.pressFlip()
        try #require(await chat.wait(for: .dev))
        #expect(await waitUntil { drop.registeredDraggedTypes.isEmpty })
        chat.h.model.overlay = .renameTopic("topic_a")
        #expect(await waitUntil { !drop.registeredDraggedTypes.isEmpty && !drop.isEnabled })
        chat.h.model.overlay = nil
        #expect(await waitUntil { drop.registeredDraggedTypes.isEmpty })
        await chat.pressFlip()
        #expect(await waitUntil { drop.isEnabled && !drop.registeredDraggedTypes.isEmpty })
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
        #expect(count("DevRoomBackView(", in: chat) == 1 && count("ChatComposer(", in: card) == 1 && count("MessageList(", in: card) == 1)
    }

    // AC-26: 앞면 요청 네 가지는 앞면이 카드를 그리는 조건과 같은 글로 판정한다.
    @Test func frontRequestsUseTheConditionsOfTheFront() throws {
        let chat = try SourceFiles.terminalView("ChatView.swift")
        let front = try slice(chat, from: "@ViewBuilder private func towerSide(", to: "/// 실패 안내 한 줄")
        let requests = try slice(chat, from: "private func frontRequests(", to: "private func backReady(")
        for condition in [
            "if !light, model.isHeadSelected, !model.isHeadSpaceReadOnly {",
            "isHeadSelected: model.isHeadSelected, isHeadSpaceReadOnly: model.isHeadSpaceReadOnly,",
            "watchedTopicID: model.headSecureInputTopicID, topicID: topic.id) {",
        ] {
            #expect(front.contains(condition) && requests.contains(condition), "\(condition)")
        }
        #expect(front.contains("if !light, DeviceActivityModel.shared.request?.topicID == topic.id {"))
        #expect(try SourceFiles.terminalView("DeviceApprovalView.swift").contains("if device.state == .pending, let request = device.request {"))
        #expect(requests.contains("if !light, device.state == .pending, let request = device.request, request.topicID == topic.id {"))
        #expect(chat.contains("let pending = model.pendingForSelectedTopic") && requests.contains("model.pendingForSelectedTopic.map"))
    }

    // 채팅 내용 전체에 움직임 수식을 걸지 않는다(걸면 대화 목록의 높이 고침이 늦어진다). 대화 목록은 뒤집기 상태를 읽지 않는다.
    @Test func flipStaysOutOfTheMessageList() throws {
        let card = try SourceFiles.terminalView("DevFlipCard.swift")
        #expect(!card.contains("            .transaction") && !card.contains("            .animation("))
        let chat = try SourceFiles.terminalView("ChatView.swift")
        let list = try slice(chat, from: "struct MessageList: View {", to: "private struct LatestMessageSlot")
        for name in ["flip.", "devRooms", "vaultApproval", "secureInputs"] { #expect(!list.contains(name), "\(name)") }
    }
}

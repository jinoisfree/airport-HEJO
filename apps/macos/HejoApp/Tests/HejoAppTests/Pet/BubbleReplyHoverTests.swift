// 원본 BubbleReplyTests(AT-HF-82)의 머무름·접힘 시간과 열림 조건 기대값을 옮긴 시험.
import AppKit
import Testing
@testable import HejoApp

@Suite struct BubbleReplyHoverTests {
    @MainActor private func openedCard() -> BubbleReplyCard {
        let card = BubbleReplyCard(frame: CGRect(x: 0, y: 0, width: 400, height: 46))
        card.aim(BubbleReplyTarget(topicID: "t", profile: nil, speaker: "직원"))
        card.update(.init(), pointerOver: false)
        card.openNow()
        return card
    }

    @Test @MainActor func onlyVisibleDraftPausesExpiry() {
        let card = openedCard()
        #expect(!card.isInteracting)
        card.field.stringValue = "초안"
        #expect(card.isInteracting)
        #expect(card.escape())
        #expect(!card.isInteracting)
        card.openNow()
        #expect(card.field.stringValue == "초안")
        #expect(card.isInteracting)
        let bubble = NSView()
        bubble.addSubview(card)
        bubble.isHidden = true
        #expect(!card.isInteracting)
        bubble.isHidden = false
        card.update(.init(terminalOpen: true), pointerOver: false)
        #expect(!card.isInteracting)
    }

    @Test @MainActor func emptyFocusedFieldPausesExpiry() {
        let card = openedCard()
        let window = NSWindow(contentRect: card.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = card
        card.layoutSubtreeIfNeeded()
        #expect(window.makeFirstResponder(card.field))
        #expect(card.isInteracting)
        #expect(window.makeFirstResponder(nil))
        #expect(!card.isInteracting)
    }

    @Test @MainActor func submittingPausesExpiryEvenIfDraftIsCleared() async throws {
        let card = openedCard()
        card.field.stringValue = "보낼 글"
        card.onSubmit = { _, _ in true }
        var finished = false
        card.onGeometry = { finished = true }
        card.submit()
        card.field.stringValue = ""
        #expect(card.isInteracting)
        try await petWait("답장 전송 완료") { finished }
        #expect(!card.isInteracting)
    }

    // 규칙: 포인터가 말풍선에 0.3초 머물러야 입력줄이 열린다(0.29초는 아직).
    @Test func opensAfterDwell() {
        var hover = BubbleReplyHover()
        hover.update(now: 0, eligible: true, pointerOver: true, holds: false)
        hover.update(now: 0.29, eligible: true, pointerOver: true, holds: false)
        #expect(!hover.open)
        hover.update(now: 0.3, eligible: true, pointerOver: true, holds: false)
        #expect(hover.open)
        #expect(BubbleReply.dwell == 0.3 && BubbleReply.foldDelay == 0.6)
    }

    // 규칙: 포인터가 나가면 0.6초 뒤에 접힌다(0.59초는 아직). 초안이 있으면 접히지 않는다.
    @Test func foldsAfterLeaving() {
        var hover = BubbleReplyHover()
        hover.forceOpen()
        hover.update(now: 1, eligible: true, pointerOver: false, holds: false)
        hover.update(now: 1.59, eligible: true, pointerOver: false, holds: false)
        #expect(hover.open)
        hover.update(now: 1.6, eligible: true, pointerOver: false, holds: false)
        #expect(!hover.open)
        var held = BubbleReplyHover()
        held.forceOpen()
        held.update(now: 1, eligible: true, pointerOver: false, holds: true)
        held.update(now: 50, eligible: true, pointerOver: false, holds: true)
        #expect(held.open)
    }

    // 규칙: Esc로 접으면 포인터가 한 번 나갔다 와야 다시 열린다.
    @Test func escapeRequiresPointerToLeave() {
        var hover = BubbleReplyHover()
        hover.forceOpen()
        hover.fold()
        hover.update(now: 0, eligible: true, pointerOver: true, holds: false)
        hover.update(now: 5, eligible: true, pointerOver: true, holds: false)
        #expect(!hover.open)
        hover.update(now: 6, eligible: true, pointerOver: false, holds: false)
        hover.update(now: 7, eligible: true, pointerOver: true, holds: false)
        hover.update(now: 7.31, eligible: true, pointerOver: true, holds: false)
        #expect(hover.open)
    }

    // 규칙: 설정 꺼짐·연결 안 됨·쉬는 중·졸고 있음·터미널 열림·말풍선 숨김·받을 대상 없음이면 열리지 않는다.
    @Test func gatesBlockOpening() {
        var all = BubbleReply.Surroundings()
        #expect(BubbleReply.canOpen(all))
        for index in 0..<7 {
            var s = BubbleReply.Surroundings()
            switch index {
            case 0: s.enabled = false
            case 1: s.connected = false
            case 2: s.paused = true
            case 3: s.resting = true
            case 4: s.terminalOpen = true
            case 5: s.bubbleShown = false
            default: s.hasTarget = false
            }
            #expect(!BubbleReply.canOpen(s), "gate \(index)")
            var hover = BubbleReplyHover()
            hover.update(now: 0, eligible: BubbleReply.canOpen(s), pointerOver: true, holds: false)
            hover.update(now: 5, eligible: BubbleReply.canOpen(s), pointerOver: true, holds: false)
            #expect(!hover.open)
        }
        all.enabled = true
    }

    // 규칙: 입력줄 안내 문구는 '직원에게 답하기…'.
    @Test func placeholder() {
        #expect(BubbleReply.placeholder(BubbleReplyTarget(topicID: "t", profile: "a", speaker: "직원 A")) == "직원 A에게 답하기…")
        #expect(BubbleReply.placeholder(BubbleReplyTarget(topicID: "t", profile: nil, speaker: "")) == "직원에게 답하기…")
    }
}

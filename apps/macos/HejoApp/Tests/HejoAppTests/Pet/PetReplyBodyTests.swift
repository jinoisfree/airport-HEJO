import AppKit
import Testing
@testable import HejoApp

@MainActor
func petReplyWheel(momentum: Bool = false, ended: Bool = false) throws -> NSEvent {
    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                     wheel1: ended ? 0 : -10, wheel2: 0, wheel3: 0))
    if momentum {
        let phase: CGMomentumScrollPhase = ended ? .end : .continuous
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(phase.rawValue))
    }
    return try #require(NSEvent(cgEvent: event))
}

@MainActor @Suite struct PetReplyBodyTests {
    private func bubble(_ text: String, width: CGFloat = 400) -> FoldedBubbleView {
        let view = FoldedBubbleView(frame: .zero)
        view.actions = [.openTerminal, .dismiss]
        view.setReplyBody(text, id: "m1")
        view.frame.size = view.preferredReplySize(forWidth: width)
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test func oneFiveSixAndBlankLines() throws {
        let one = bubble("하나")
        let five = bubble("하나\n둘\n셋\n넷\n다섯")
        let six = bubble("하나\n둘\n셋\n넷\n다섯\n여섯")
        let blank = bubble("하나\n\n셋\n\n다섯")
        #expect(one.replySize.width == 400)
        #expect(one.replySize.height < five.replySize.height)
        #expect(blank.replySize == five.replySize)
        #expect(six.replySize == five.replySize)
        for view in [one, five, blank] {
            let doc = try #require(view.replyBody.documentView)
            #expect(doc.frame.height > 0)
            #expect(doc.frame.height == view.replyBody.contentSize.height)
        }
        let text = try #require(six.replyBody.documentView as? NSTextView)
        #expect(text.string.hasSuffix("여섯"))
        #expect(text.frame.height > six.replyBody.contentSize.height)
    }

    @Test func wrappedWordAndButtonRow() throws {
        let message = String(repeating: "줄바꿈없는한글", count: 60) + "\n\n마지막 문단"
        let view = bubble(message)
        let five = bubble("가\n나\n다\n라\n마")
        var previousHeight: CGFloat = 0
        for width: CGFloat in [400, 300] {
            let preferred = view.preferredReplySize(forWidth: width)
            view.replyInputHeight = 46
            view.frame.size = CGSize(width: width, height: preferred.height + 46)
            view.layoutSubtreeIfNeeded()
            let body = view.replyBody
            let doc = try #require(body.documentView as? NSTextView)
            #expect(doc.string == message)
            #expect(doc.frame.height > previousHeight)
            previousHeight = doc.frame.height
            #expect(body.frame.height == five.replyBody.frame.height)
            for button in view.buttons {
                #expect(button.frame.minY >= body.frame.maxY)
                #expect(button.frame.maxY <= preferred.height)
            }
            body.contentView.scroll(to: CGPoint(x: 0, y: doc.frame.height - body.contentSize.height))
            #expect(body.documentVisibleRect.maxY == doc.frame.height)
        }
        let original = view.replyBody.frame.height
        view.frame.size.height -= 12
        view.layoutSubtreeIfNeeded()
        #expect(view.replyBody.frame.height == original - 12)
        #expect(view.buttons.allSatisfy { $0.frame.maxY <= view.frame.height - view.replyInputHeight })
    }

    @Test func placementDoesNotSignalActivity() {
        let message = String(repeating: "한글\n", count: 20)
        let view = bubble(message)
        var signals: [Bool] = []
        view.onScrollActivity = { signals.append($0) }
        view.replyBody.contentView.scroll(to: CGPoint(x: 0, y: 30))
        view.setReplyBody(message, id: "m1")
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(view.replyBody.contentView.bounds.minY == 30)
        view.setReplyBody(message, id: "m2")
        view.layoutSubtreeIfNeeded()
        #expect(view.replyBody.contentView.bounds.minY == 0)
        #expect(signals.isEmpty)
    }

    @Test func scrollReleaseAndReplacement() throws {
        let message = String(repeating: "문단\n", count: 20)
        for momentum in [false, true] {
            let view = bubble(message)
            let body = view.replyBody
            var signals: [Bool] = []
            view.onScrollActivity = { signals.append($0) }
            var time = 3.0
            var deadline = 0.0
            var callback: (@MainActor () -> Void)?
            var cancellations = 0
            body.now = { time }
            body.schedule = { delay, action in
                deadline = time + delay
                callback = action
                return { cancellations += 1 }
            }
            let event = try petReplyWheel(momentum: momentum)
            #expect(event.momentumPhase == (momentum ? .changed : []))
            body.scrollWheel(with: event)
            time = 3.1
            body.scrollWheel(with: event)
            #expect(cancellations == 1)
            time = 3.15
            if momentum { body.scrollWheel(with: try petReplyWheel(momentum: true, ended: true)) }
            #expect(deadline == 3.1 + 0.2)
            time = 3.299
            callback?()
            #expect(signals == [true])
            time = deadline
            callback?()
            #expect(signals == [true, false])

            body.scrollWheel(with: event)
            let stale = try #require(callback)
            let before = cancellations
            view.setReplyBody(message, id: "m2")
            #expect(cancellations == before + 1)
            view.layoutSubtreeIfNeeded()
            body.scrollWheel(with: event)
            time = deadline
            stale()
            #expect(signals == [true, false, true, false, true])
            callback?()
            #expect(signals.last == false)
        }
    }
}

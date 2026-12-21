import AppKit
import HejoCore
import Testing
@testable import HejoApp

@MainActor private final class ReplyFixture: PetTerminalHost, PetStateSource, PetActions {
    var isVisible = false
    var frame = CGRect(x: 100, y: 100, width: 900, height: 700)
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { isVisible = true }
    func hide() { isVisible = false }
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }

    var petSnapshot = PetFixtures.snapshot(last: PetFixtures.message("old"))
    var time: TimeInterval = 0
    var due: TimeInterval?
    var release: (@MainActor () -> Void)?
    func advance(to value: TimeInterval) {
        time = value
        if let due, time >= due {
            self.due = nil
            let callback = release
            release = nil
            callback?()
        }
    }
    func arrive(_ id: String, at controller: PetController) {
        let text = (1...20).map { "긴 한글 답변 \($0)" }.joined(separator: "\n")
        petSnapshot = PetFixtures.snapshot(last: PetFixtures.message(id, text: text))
        controller.refresh()
        controller.pet.foldedBubble.layoutSubtreeIfNeeded()
    }
}

@Suite @MainActor struct PetReplyIntegrationTests {
    private func withPanel(_ check: (ReplyFixture, PetController) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PetSettings(defaults: defaults)
        let source = ReplyFixture()
        let controller = try PetController(host: source, source: source, actions: source, settings: settings,
                                           atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        defer { controller.tearDown() }
        controller.uptime = { source.time }
        controller.reducedMotion = { true }
        let pet = controller.pet
        pet.animationsAllowed = false
        pet.bubbleReply?.now = { source.time }
        pet.pointerLocation = { CGPoint(x: -10000, y: -10000) }
        let body = pet.foldedBubble.replyBody
        body.now = { source.time }
        body.schedule = { delay, callback in
            source.due = source.time + delay
            source.release = callback
            return { source.due = nil; source.release = nil }
        }
        controller.panel.alphaValue = 0
        controller.panel.orderFrontRegardless()
        controller.refresh()
        try check(source, controller)
    }

    @Test func automaticLayoutDoesNotPauseExpiry() throws {
        try withPanel { clock, controller in
            let pet = controller.pet
            let body = pet.foldedBubble.replyBody
            clock.arrive("first", at: controller)
            body.scrollWheel(with: try petReplyWheel())
            clock.advance(to: 1)
            #expect(!pet.reading)
            var changes = 0
            let connected = pet.onReadingChange
            pet.onReadingChange = { changes += 1; connected?() }
            clock.arrive("second", at: controller)
            #expect(body.contentView.bounds.minY == 0)
            #expect(pet.bubbleShown)
            clock.advance(to: 8.99)
            controller.refresh()
            pet.foldedBubble.layoutSubtreeIfNeeded()
            #expect(pet.bubbleNotice.id == "second")
            #expect(changes == 0 && clock.due == nil)
            clock.advance(to: 9)
            controller.refresh()
            #expect(!pet.bubbleShown && pet.bubbleNotice.replyBody == nil)
        }
    }

    @Test(arguments: [false, true])
    func wheelReleasesAndResumesRemainingTime(momentum: Bool) throws {
        try withPanel { clock, controller in
            clock.arrive("reply", at: controller)
            let pet = controller.pet
            let body = pet.foldedBubble.replyBody
            clock.advance(to: 3)
            body.scrollWheel(with: try petReplyWheel())
            clock.advance(to: 3.1)
            body.scrollWheel(with: try petReplyWheel(momentum: momentum))
            let release = 3.1 + 0.2
            clock.advance(to: release - 0.001)
            #expect(pet.reading && pet.bubbleNotice.until == nil)
            clock.advance(to: release)
            #expect(!pet.reading && pet.bubbleNotice.until == release + 5)
            clock.advance(to: release + 4.99)
            controller.refresh()
            #expect(pet.bubbleShown)
            clock.advance(to: release + 5)
            controller.refresh()
            #expect(!pet.bubbleShown)
        }
    }

    @Test func draftOutlastsHoverAndScroll() throws {
        try withPanel { clock, controller in
            clock.arrive("reply", at: controller)
            let pet = controller.pet
            let card = try #require(pet.bubbleReply)
            clock.advance(to: 3)
            pet.updateBubbleReply(pointerOver: true)
            clock.advance(to: 3.4)
            pet.updateBubbleReply(pointerOver: true)
            #expect(card.visible)
            card.field.stringValue = "작성 중인 답변"
            pet.foldedBubble.replyBody.scrollWheel(with: try petReplyWheel())
            pet.updateBubbleReply(pointerOver: false)
            clock.advance(to: 20)
            controller.refresh()
            #expect(pet.reading && card.field.stringValue == "작성 중인 답변")
            card.field.stringValue = ""
            pet.updateBubbleReply(pointerOver: false)
            #expect(pet.bubbleNotice.until == 25)
            clock.advance(to: 25)
            controller.refresh()
            #expect(pet.bubbleNotice.replyBody == nil)
        }
    }

    @Test func measuredBodyAndInputFitAtAllCorners() throws {
        try withPanel { clock, controller in
            clock.arrive("reply", at: controller)
            let pet = controller.pet
            let bubble = pet.foldedBubble
            let card = try #require(pet.bubbleReply)
            pet.updateBubbleReply(pointerOver: true)
            card.openNow()
            for width: CGFloat in [900, 324] {
                let screen = CGRect(x: 0, y: 0, width: width, height: 760)
                controller.displays = { [PetDisplay(frame: screen, visible: screen)] }
                for x in [screen.minX, screen.maxX] {
                    for y in [screen.minY, screen.maxY] {
                        controller.placePet(at: CGPoint(x: x, y: y))
                        bubble.layoutSubtreeIfNeeded()
                        let rect = try #require(controller.placementTarget?.globalBubble)
                        #expect(screen.contains(rect))
                        #expect(rect.width == (width == 900 ? 400 : 300))
                        #expect(rect.height == bubble.preferredReplySize(forWidth: rect.width).height + card.height)
                        #expect(card.frame.maxY == bubble.bounds.height)
                        #expect(bubble.buttons.count == 2)
                        for button in bubble.buttons {
                            #expect(bubble.replyBody.frame.maxY <= button.frame.minY)
                            #expect(button.frame.maxY <= card.frame.minY)
                        }
                    }
                }
            }
        }
    }
}

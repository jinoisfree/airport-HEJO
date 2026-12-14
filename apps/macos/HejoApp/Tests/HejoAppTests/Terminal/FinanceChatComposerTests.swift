import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct FinanceChatComposerTests {
    @Test func financeInputUsesReturnAndPreservesComposition() throws {
        var sends = 0
        let composer = FinanceChatComposer(
            text: .constant("@담당자 질문"), name: "직원", busy: false,
            send: { sends += 1 }, stop: { Issue.record("대기 중 정지") })
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 90),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: composer)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func findInput(_ view: NSView) -> ComposerNSTextView? {
            if let input = view as? ComposerNSTextView { return input }
            for child in view.subviews {
                if let input = findInput(child) { return input }
            }
            return nil
        }
        let input = try #require(findInput(host))
        #expect(input.resolve(.init(key: .returnKey, hasMarkedText: true)) == .passThrough)
        #expect(input.resolve(.init(key: .returnKey, shift: true)) == .insertNewline)
        #expect(input.resolve(.init(key: .slash, command: true)) == .passThrough)
        #expect(input.resolve(.init(key: .tab, shift: true)) == .passThrough)
        #expect(input.onPasteURLs == nil)
        #expect(input.onPasteImage == nil)
        input.onKeyAction?(input.resolve(.init(key: .returnKey)))
        #expect(sends == 1)
    }

    @Test func blankAndBusyCannotSendAndOnlyBusyCanStop() {
        var stops = 0
        for busy in [false, true] {
            let composer = FinanceChatComposer(
                text: .constant(busy ? "다음 질문" : " \n\t"), name: "직원", busy: busy,
                send: { Issue.record("전송 불가 상태에서 전송") }, stop: { stops += 1 })
            let field = composer.input
            field.onKeyAction(.send(.queue))
            field.onKeyAction(ComposerKeyPolicy.decide(.init(key: .escape), context: field.keyContext))
            #expect(stops == (busy ? 1 : 0))
        }
    }
}

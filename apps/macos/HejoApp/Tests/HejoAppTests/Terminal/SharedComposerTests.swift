import SwiftUI
import Testing

@testable import HejoApp

@MainActor
struct SharedComposerTests {
    private func bindings() -> ComposerBindings {
        ComposerBindings(
            text: .constant("질문"), placeholder: "입력", running: false, canSend: true,
            model: "기본", reasoning: "기본", permission: "제한", disabledReason: "금융 담당 전용",
            send: {}, stop: {})
    }

    @Test func restrictedEditorRoutesOnlySendAndStop() {
        var sends = 0
        var stops = 0
        var value = bindings()
        value.send = { sends += 1 }
        value.stop = { stops += 1 }
        let idle = SharedComposer(bindings: value).editor
        #expect(idle.preferences == nil)
        #expect(idle.onPasteURLs == nil)
        #expect(idle.onPasteImage == nil)
        idle.onKeyAction(.acceptMention)
        idle.onKeyAction(.cyclePermission)
        idle.onKeyAction(.stop)
        #expect(stops == 0 && sends == 0)
        idle.onKeyAction(.send(.queue))
        value.running = true
        let busy = SharedComposer(bindings: value).editor
        busy.onKeyAction(.send(.queue))
        busy.onKeyAction(.send(.steer))
        busy.onKeyAction(.stop)
        value.running = false
        value.canSend = false
        SharedComposer(bindings: value).editor.onKeyAction(.send(.queue))
        #expect(sends == 1 && stops == 1)
    }

    @Test func unknownUsageIsNeverShownAsZero() {
        var value = bindings()
        #expect(value.usageLabel == "알 수 없음")
        value.usage = .nan
        #expect(value.usageLabel == "알 수 없음")
        value.usage = 0
        #expect(value.usageLabel == "0%")
        value.usage = 0.25
        #expect(value.usageLabel == "25%")
    }
}

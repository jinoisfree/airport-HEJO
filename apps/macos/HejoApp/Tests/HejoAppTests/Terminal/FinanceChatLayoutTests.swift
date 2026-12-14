import CoreGraphics
import Testing

@testable import HejoApp

@Suite struct FinanceChatLayoutTests {
    @Test func defaultAndInvalidPreference() {
        #expect(FinanceChatLayout.defaultWidth == 354)
        #expect(FinanceChatLayout.clamped(.nan, windowWidth: 1280) == 354)
        #expect(FinanceChatLayout.clamped(-1, windowWidth: 1280) == 294)
    }

    @Test func roomForContentAndHandleWhenWindowShrinks() {
        #expect(FinanceChatLayout.clamped(500, windowWidth: 1280) == 500)
        #expect(FinanceChatLayout.clamped(500, windowWidth: 1200) == 433)
        #expect(FinanceChatLayout.clamped(500, windowWidth: 0) == 294)
    }
}

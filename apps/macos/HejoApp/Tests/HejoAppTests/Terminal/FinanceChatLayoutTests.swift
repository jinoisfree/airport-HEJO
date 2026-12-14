import CoreGraphics
import Testing

@testable import HejoApp

@Suite struct FinanceChatLayoutTests {
    @Test func defaultAndInvalidPreference() {
        let layout = TopicLayout(width: 1520, topics: 0, chat: .nan)
        #expect(layout.content == 486)
        #expect(layout.topics == 357)
        #expect(layout.chat == 657)
    }

    @Test func roomForContentAndHandlesWhenWindowShrinks() {
        let layout = TopicLayout(width: 1024, topics: 300, chat: 500)
        #expect(layout.content == 280)
        #expect(layout.chat == 424)
        #expect(TopicLayout(width: 0, topics: 300, chat: -1).chat == 380)
    }
}

import Testing

@testable import HejoApp

@Suite struct FinanceChatTests {
    @Test func keepsMessageMonthAndSeparatesSpeakers() throws {
        let messages = [
            ["id": "q-user", "role": "user", "month": "2026-02", "text": "예산 잔액 알려줘"],
            ["id": "q-assistant", "role": "assistant", "month": "2026-02", "text": "잔액 100원"]
        ].compactMap(FinanceChatMessage.init)
        #expect(messages.map(\.fromUser) == [true, false])
        #expect(messages.map(\.id) == ["q-user", "q-assistant"])
        let answer = try #require(messages.last)
        #expect(answer.month == "2026-02")
        #expect(answer.text == "잔액 100원")
    }

    @Test func unknownSpeakerDoesNotAppearAsFinanceAgent() {
        let row = ["id": "other", "role": "system", "month": "2026-02", "text": "알림"]
        #expect(FinanceChatMessage(row) == nil)
    }
}

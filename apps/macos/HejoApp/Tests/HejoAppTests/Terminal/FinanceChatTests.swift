import Foundation
import HejoCore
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

    @MainActor @Test func restoresDraftAndRequiresOneExplicitConfirmation() async throws {
        var selected = "a"
        var completed = false
        var revision = 1
        var commands = [[String: String]]()
        let chat = FinanceChatModel { command in
            commands.append(command.fields)
            var rows = [[String: String]]()
            switch command {
            case .state:
                rows = [["type": "chat_state", "engine": "local", "consent": "false",
                         "profile": "agent", "revision": String(revision)]]
            case .topics:
                rows = ["a", "b"].map { id in
                    ["type": "chat_topic", "topic_id": id, "title": id, "preview": "",
                     "selected": String(id == selected), "completed": String(completed && id == "a")]
                }
            case let .select(_, id):
                selected = id
                revision += 1
            case .complete, .reopen:
                completed.toggle()
                revision += 1
            case .entryPreview:
                rows = [["type": "chat_entry_preview", "amount": "4500", "date": "2026-02-03",
                         "currency": "KRW", "direction": "expense", "merchant": "커피",
                         "category": "식비", "digest": String(repeating: "a", count: 64)]]
            case .entryConfirm:
                rows = [["type": "chat_entry_result", "transaction_id": "tx"]]
            default: break
            }
            return try JSONDecoder().decode(FinanceResponse.self, from: JSONEncoder().encode(["rows": rows]))
        }
        let month = "2026-02"
        await chat.refresh()
        chat.draft = "커피 4,500원 기록해 줘"
        await chat.select("b")
        #expect(chat.draft.isEmpty)
        chat.draft = "남은 예산"
        await chat.select("a")
        #expect(chat.draft == "커피 4,500원 기록해 줘")
        await chat.toggleCompletion()
        await chat.send(month: month)
        #expect(chat.completed && chat.entry == nil)
        await chat.toggleCompletion()
        await chat.send(month: month)
        let proposal = try #require(chat.entry)
        #expect(proposal.proposal.amount == 4500)
        #expect(commands.last?["topic_id"] == "a")
        #expect(!commands.contains { $0["confirm"] != nil || $0["action"] == "chat_ask" })
        let saved = await chat.confirmEntry(id: proposal.id, month: month)
        let duplicate = await chat.confirmEntry(id: proposal.id, month: month)
        #expect(saved && !duplicate && chat.draft.isEmpty)
        #expect(commands.filter { $0["confirm"] == "true" }.count == 1)
        #expect(commands.last?["request_id"] == proposal.id)
        #expect(commands.last?["revision"] == "5")
        await chat.select("b")
        #expect(chat.draft == "남은 예산")
    }
}

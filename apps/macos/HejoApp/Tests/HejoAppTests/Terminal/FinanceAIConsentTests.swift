import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct FinanceAIConsentTests {
    private let month = "2026-02"

    @MainActor private final class Server {
        var commands = [[String: String]]()
        var legacy = false
        var previewModel = "demo"
        var offline = false
        var payload = #"{"intent":"transactions","months":[{"month":"2026-02"}],"transactions":[{"date":"2026-02-03","amount":"4200","kind":"outflow","merchant":"CU","category":"식비"}],"truncated":false}"#
        var approvals: [[String: String]] { commands.filter { $0["action"] == "chat_analyze" } }
        var interrupt: (() async -> Void)?

        func respond(_ command: FinanceChatCommand) async throws -> FinanceResponse {
            commands.append(command.fields)
            var rows = [[String: String]]()
            switch command {
            case .state:
                rows = [["type": "chat_state", "engine": "local", "consent": "false",
                         "profile": "agent", "revision": "3"],
                        ["type": "chat_agent", "profile": "agent", "name": "담당"]]
            case .capabilities:
                if legacy { throw CocoaError(.coderInvalidValue) }
                rows = [["type": "chat_capabilities", "profile": "agent", "provider": "example",
                         "model": "demo", "ready": "true", "reason": "ready"]]
            case .preview:
                rows = [["type": "chat_preview", "profile": "agent", "provider": "example",
                         "model": previewModel, "payload": payload, "digest": String(repeating: "a", count: 64)]]
            case .analyze:
                await interrupt?()
                if offline { throw URLError(.notConnectedToInternet) }
                rows = [["type": "chat_result", "engine": "local", "reason": "failed"]]
            default: break
            }
            let data = try JSONEncoder().encode(["rows": rows])
            return try JSONDecoder().decode(FinanceResponse.self, from: data)
        }
    }

    @Test(arguments: [true, false])
    func returnUsesOnlyLocalAsk(legacy: Bool) async {
        let server = Server()
        server.legacy = legacy
        let chat = FinanceChatModel(execute: server.respond)
        await chat.refresh()
        chat.draft = "이번 달 지출"
        if legacy { await chat.prepare(month: month) }
        await chat.send(month: month)
        #expect(chat.error == nil)
        #expect(server.commands.filter { $0["action"] == "chat_ask" }.count == 1)
        #expect(!server.commands.contains { $0["action"] == "chat_preview" || $0["consent"] == "true" })
    }

    @Test func cancelEditMonthAndModelChangeInvalidateConsent() async throws {
        let server = Server()
        let chat = FinanceChatModel(execute: server.respond)
        await chat.refresh()
        chat.draft = "이번 달 거래 내역"
        await chat.prepare(month: month)
        let first = try #require(chat.preview)
        chat.cancelPreview()
        await chat.approve(id: first.id, month: month)
        await chat.prepare(month: month)
        let second = try #require(chat.preview)
        await chat.approve(id: first.id, month: month)
        chat.draft = "수정된 질문"
        await chat.approve(id: second.id, month: month)
        await chat.prepare(month: month)
        let third = try #require(chat.preview)
        await chat.approve(id: third.id, month: "2026-01")
        #expect(chat.preview == nil)
        server.previewModel = "changed"
        await chat.prepare(month: month)
        #expect(chat.preview == nil)
        #expect(chat.error != nil)
        #expect(server.approvals.isEmpty)
    }

    @Test(arguments: [true, false])
    func consentBindsOnePreviewEvenAfterFailure(offline: Bool) async throws {
        let server = Server()
        server.offline = offline
        let chat = FinanceChatModel(execute: server.respond)
        await chat.refresh()
        chat.draft = "거래 내역"
        await chat.prepare(month: month)
        let review = try #require(chat.preview)
        #expect(review.target.provider == "example" && review.target.model == "demo")
        let item = try #require(review.payload.periods.first?.items.first)
        #expect(item.label == "2026-02-03 · 지출 · 식비 · CU")
        #expect(item.amount == "4,200원")
        let shown = try JSONSerialization.jsonObject(with: Data(review.payload.json.utf8)) as? NSDictionary
        let sent = try JSONSerialization.jsonObject(with: Data(server.payload.utf8)) as? NSDictionary
        #expect(shown == sent)
        #expect(server.approvals.isEmpty)
        await chat.approve(id: review.id, month: month)
        await chat.approve(id: review.id, month: month)
        #expect(chat.preview == nil)
        #expect(offline ? chat.error != nil : chat.notice?.contains("로컬 집계") == true)
        await chat.refresh()
        #expect(server.approvals == [["action": "chat_analyze", "request_id": review.id, "revision": "3",
                                     "month": month, "text": "거래 내역", "consent": "true",
                                     "digest": String(repeating: "a", count: 64)]])
    }

    @Test func monthlyValuesPreserveLabelsUnitsAndSigns() throws {
        let summary = try #require(FinanceAnalysisPayload(#"{"intent":"summary","months":[{"month":"2026-02","benefit_count":"2","net":"-1200"}],"transactions":[],"truncated":false}"#))
        let period = try #require(summary.periods.first)
        #expect(period.id == month)
        #expect(period.items.map(\.label) == ["실적 기준을 설정한 카드", "순자산"])
        #expect(period.items.map(\.amount) == ["2장", "-1,200원"])
        let totals = try #require(FinanceAnalysisPayload(#"{"intent":"merchants","months":[{"month":"2026-02","merchant_totals":{"CU":"100"}}],"transactions":[],"truncated":false}"#))
        #expect(totals.periods.first?.items.first?.label == "CU")
        #expect(totals.periods.first?.items.first?.amount == "100원")
    }

    @Test func bankEntriesAndRefundsRemainDistinctAndBounded() {
        let entry = #"{"date":"2026-02-03","amount":"4200","kind":"inflow"}"#
        func preview(_ intent: String, _ count: Int) -> FinanceAnalysisPayload? {
            let entries = Array(repeating: entry, count: count).joined(separator: ",")
            return FinanceAnalysisPayload(#"{"intent":"\#(intent)","months":[{"month":"2026-02"}],"transactions":[\#(entries)],"truncated":true}"#)
        }
        let bank = preview("cashflow", 60)
        #expect(bank?.summary.contains("일부 생략") == true)
        #expect(bank?.periods.first?.items.last?.label == "2026-02-03 · 입금")
        #expect(preview("transactions", 60)?.periods.first?.items.first?.label == "2026-02-03 · 취소·환불")
        #expect(preview("cashflow", 61) == nil)
    }

    @Test(arguments: [
        #"{"intent":"summary","months":[{"month":"2026-02","account":"123"}],"transactions":[],"truncated":false}"#,
        #"{"intent":"transactions","months":[{"month":"2026-02"}],"transactions":[{"date":"2026-02-03","amount":"4200","kind":"inflow","memo":"비공개"}],"truncated":false}"#,
        #"{"intent":"categories","months":[{"month":"2026-02","category_totals":{"식비":"비공개"}}],"transactions":[],"truncated":false}"#,
        #"{"intent":"comparison","months":[{"month":"2026-02"},{"month":"2026-01"},{"month":"2025-12"},{"month":"2025-11"}],"transactions":[],"truncated":false}"#
    ])
    func unexpectedDataCannotReachConsent(payload: String) async {
        let server = Server()
        server.payload = payload
        let chat = FinanceChatModel(execute: server.respond)
        await chat.refresh()
        chat.draft = "거래 내역"
        await chat.prepare(month: month)
        #expect(chat.error != nil)
        #expect(chat.preview == nil)
        #expect(server.approvals.isEmpty)
    }

    @Test(arguments: [true, false])
    func interruptionIgnoresLateResult(revoke: Bool) async throws {
        let server = Server()
        let chat = FinanceChatModel(execute: server.respond)
        await chat.refresh()
        chat.draft = "거래 내역"
        await chat.prepare(month: month)
        let review = try #require(chat.preview)
        server.interrupt = { [weak chat] in
            if revoke { await chat?.revoke() } else { await chat?.stop() }
        }
        await chat.approve(id: review.id, month: month)
        let action = revoke ? "chat_consent" : "chat_stop"
        let interrupt = try #require(server.commands.first { $0["action"] == action })
        #expect(revoke ? interrupt["consent"] == "false" : interrupt["request_id"] == review.id)
        #expect(chat.notice?.contains("이미 전달된") == true)
        #expect(!chat.busy && !chat.sending && chat.preview == nil)
    }
}

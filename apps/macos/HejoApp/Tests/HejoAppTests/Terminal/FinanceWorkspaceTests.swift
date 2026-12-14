import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

struct FinanceWorkspaceTests {
    private struct EmptyKeys: AgentPhotoKeys {
        func read(account: String) async throws -> Data? { nil }
        func insert(_ key: Data, account: String) async throws { Issue.record("사진 키 생성 시도") }
    }

    @MainActor @Test(arguments: [1024, 1520])
    func workspaceFitsWindow(width: Int) async throws {
        let server = PetScriptedServer()
        server.override { _ in (200, #"{"rows":[]}"#) }
        let model = FinanceModel(client: petPluginClient(server), profiles: ["nova"])
        await model.run()
        let chat = FinanceChatModel { command in
            var rows: [[String: String]] = []
            switch command {
            case .state:
                rows = [["type": "chat_state", "profile": "nova", "revision": "1",
                         "engine": "local", "consent": "false"],
                        ["type": "chat_agent", "profile": "nova", "name": "금융 담당"],
                        ["type": "chat_message", "id": "a", "role": "user", "month": model.month,
                         "text": "이번 달에 쓸 수 있는 예산이 얼마나 남았어?"],
                        ["type": "chat_message", "id": "b", "role": "assistant", "month": model.month,
                         "text": "이번 달 예산에서 345,500원이 남았어요."]]
            case .topics:
                for (i, title) in ["생활비 예산", "카드 결제 예정", "지난달 지출", "월간 결산"].enumerated() {
                    rows.append(["type": "chat_topic", "topic_id": String(i), "title": title,
                                 "selected": String(i == 0), "completed": String(i > 1),
                                 "preview": "이번 달 예산과 소비 내역"])
                }
            default: break
            }
            return try JSONDecoder().decode(FinanceResponse.self, from: JSONEncoder().encode(["rows": rows]))
        }
        await chat.refresh()
        #expect(chat.topics.count == 4)
        let view = FinanceWorkspace(model: model, chat: chat, hire: nil)
            .environment(\.agentPhotoStore, AgentPhotoStore(keys: EmptyKeys()))
            .environment(\.colorScheme, .dark)
            .frame(height: 720)
        let host = ViewProbe.host(view, width: CGFloat(width))
        #expect(host.fittingSize.width == CGFloat(width))
        #expect(host.fittingSize.height == 720)
        if let folder = ProcessInfo.processInfo.environment["HEJO_TEST_RENDER_DIR"] {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("finance-\(width).png"))
        }
    }

    @Test func flexibleBudgetExcludesFixedInvestmentAndUnassignedAndRetainsDeficit() {
        let rows = [
            ["type": "allocation", "month": "2026-02", "living": "200", "allowance": "50",
             "living_used": "240", "allowance_used": "25", "fixed_used": "300",
             "investment_used": "500", "unassigned": "42"]
        ]
        let current = FinanceOverviewData(rows: rows, month: "2026-02")
        #expect(current.remaining == -15)
        #expect(FinanceOverviewData(rows: rows, month: "2026-03").remaining == nil)
    }

    @Test func projectionUsesEachBanksOwnLinkedCardsAndOnlySelectedMonthsInstallments() {
        let rows = [
            ["type": "account", "id": "a", "name": "예금", "kind": "bank", "balance": "100"],
            ["type": "account", "id": "b", "name": "통장", "kind": "bank", "balance": "300"],
            ["type": "account", "id": "x", "kind": "credit", "linked_id": "a"],
            ["type": "account", "id": "y", "kind": "credit", "linked_id": "a"],
            ["type": "account", "id": "z", "kind": "credit", "linked_id": "b"],
            ["type": "due", "account_id": "x", "date": "2026-02-01", "amount": "80"],
            ["type": "due", "account_id": "y", "date": "2026-02-02", "amount": "50"],
            ["type": "due", "account_id": "z", "date": "2026-02-02", "amount": "100"],
            ["type": "due", "account_id": "x", "date": "2026-03-01", "amount": "80"]
        ]
        let result = FinanceOverviewData(rows: rows, month: "2026-02")
        #expect(result.projections.map(\.name) == ["예금", "통장"])
        #expect(result.projections.map(\.balance) == [-30, 200])
    }

    @Test func menuSearchFindsIntegratedActions() {
        #expect(FinancePage.allCases.filter { $0.matches("결제일정") } == [.ledger])
        #expect(FinancePage.allCases.filter { $0.matches("계좌 카드") } == [.accounts])
        #expect(FinancePage.allCases.filter { $0.matches("대조") } == [.connections])
    }
}

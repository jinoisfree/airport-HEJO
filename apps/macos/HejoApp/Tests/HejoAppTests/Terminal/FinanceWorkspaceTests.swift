import Testing
@testable import HejoApp

struct FinanceWorkspaceTests {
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

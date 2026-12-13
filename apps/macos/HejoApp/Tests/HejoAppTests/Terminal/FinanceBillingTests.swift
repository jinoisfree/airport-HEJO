import Testing
@testable import HejoApp

struct FinanceBillingTests {
    @Test func installmentUsesRemainingChargeAndOriginalTerms() {
        let entries = FinanceBillingEntry.schedule(
            dues: [["account_id": "c", "date": "2026-02-28", "amount": "20",
                    "movement_id": "m", "installment": "2"]],
            accounts: [["id": "c", "name": "생활비"]],
            movements: [["id": "m", "merchant": "문구점", "installments": "3", "amount": "300"]]
        )
        #expect(entries.first?.card == "생활비")
        #expect(entries.first?.detail == "문구점 · 2/3회차")
        #expect(entries.first?.due["amount"] == "20")
    }

    @Test func openingAndAdjustmentAreNotPurchases() {
        let entries = FinanceBillingEntry.schedule(
            dues: [["movement_id": ""], ["movement_id": "a"]],
            accounts: [], movements: [["id": "a", "kind": "adjustment"]]
        )
        #expect(entries.map(\.detail) == ["기초 미결제액", "잔액 조정"])
    }
}

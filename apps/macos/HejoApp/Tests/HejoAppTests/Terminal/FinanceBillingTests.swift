import Testing
@testable import HejoApp

struct FinanceBillingTests {
    @Test func benefitUsesSelectedMonthAndActiveCreditCardsOnly() {
        let cards = FinanceCardBenefit.cards(
            accounts: [["id": "c", "kind": "credit", "threshold": "300"],
                       ["id": "unset", "kind": "credit", "threshold": "0"],
                       ["id": "missing", "kind": "credit", "threshold": "200"],
                       ["id": "bank", "kind": "bank"],
                       ["id": "old", "kind": "credit", "archived": "true"]],
            benefits: [["account_id": "c", "month": "2026-01", "actual": "300"],
                       ["account_id": "c", "month": "2026-02", "threshold": "300",
                        "actual": "200", "remaining": "100"]],
            month: "2026-02")
        #expect(cards.map(\.id) == ["c", "unset", "missing"])
        #expect(cards.first?.percent == 66)
        #expect(cards.first?.remaining == 100)
        #expect(cards.dropFirst().first?.threshold == 0)
        #expect(cards.last?.threshold == 200)
        #expect(cards.dropFirst().allSatisfy { $0.percent == nil && $0.remaining == nil })
    }

    @Test func ringBoundsDoNotHideRefundOrExcess() {
        let refund = FinanceCardBenefit(id: "c", name: "생활비", threshold: 200, actual: -50, remaining: 250)
        let excess = FinanceCardBenefit(id: "d", name: "교통", threshold: 200, actual: 260, remaining: 0)
        #expect(refund.percent == -25)
        #expect(refund.progress == 0)
        #expect(excess.percent == 130)
        #expect(excess.progress == 1)
    }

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

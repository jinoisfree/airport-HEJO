import Testing
@testable import HejoApp

struct FinanceTransactionTests {
    private let accounts = [
        ["id": "a", "kind": "bank"], ["id": "b", "kind": "bank"],
        ["id": "c", "kind": "credit"], ["id": "w", "kind": "wallet"],
        ["id": "p", "kind": "points"]
    ]

    @Test func destinationAndUnit() {
        var draft = MovementDraft(row: ["account_id": "a", "amount": "100"], month: "2026-01")
        for (kind, id) in [(MovementKind.transfer, "b"), (.payment, "c"), (.topup, "w")] {
            draft.kind = kind
            draft.peer = "a"
            #expect(draft.request(accounts: accounts) == nil)
            draft.peer = id
            #expect(draft.request(accounts: accounts)?["peer_id"] == id)
        }
        draft.kind = .earn
        #expect(draft.request(accounts: accounts) == nil)
        draft.account = "p"
        #expect(draft.request(accounts: accounts)?["peer_id"] == "")
        draft.amount = "1.50"
        #expect(draft.request(accounts: accounts) == nil)
    }

    @Test func editingMixedPurchaseAndPartialRefund() {
        let row = ["type": "movement", "kind": "purchase", "id": "sale", "account_id": "c",
                   "amount": "5000", "points_amount": "350", "points_id": "p", "installments": "3",
                   "occurred_at": "2026-01-01T00:30:00.456+09:00", "delta": "5000"]
        let draft = MovementDraft(row: row, month: "2026-01")
        let fields = draft.request(accounts: accounts)
        #expect(fields?["id"] == "sale")
        #expect(fields?["amount"] == "5000")
        #expect(fields?["points_amount"] == "350")
        #expect(fields?["installments"] == "3")
        #expect(fields?["occurred_at"] == row["occurred_at"])
        #expect(fields?["delta"] == nil)
        var refund = MovementDraft(row: ["kind": "refund", "account_id": "c", "amount": "2000"], month: "2026-02")
        #expect(refund.request(accounts: accounts) == nil)
        refund.original = "sale"
        refund.used = "100"
        #expect(refund.request(accounts: accounts)?["original_id"] == "sale")
        #expect(refund.request(accounts: accounts)?["points_amount"] == "100")
    }

    @Test func inboxDirectionAndImmutableAmount() {
        let row = ["type": "inbox", "id": "receipt", "reason": "입금 · 확인", "amount": "1100",
                   "status": "review", "occurred_at": "2026-01-01T03:00:00Z"]
        var draft = MovementDraft(row: row, month: "2026-01", bank: true)
        draft.account = "a"
        #expect(draft.request(accounts: accounts)?["inbox_id"] == "receipt")
        #expect(draft.request(accounts: accounts)?["kind"] == "deposit")
        draft.kind = .withdraw
        #expect(draft.request(accounts: accounts) == nil)
        draft.kind = .deposit
        draft.amount = "100"
        #expect(draft.request(accounts: accounts) == nil)
    }

    @Test func protectedMovements() {
        for field in ["link_id", "inbox_id"] {
            #expect(!MovementDraft.editable(["type": "movement", "kind": "purchase", field: "reference"]))
        }
        #expect(!MovementDraft.editable(["type": "movement", "kind": "adjustment"]))
    }
}

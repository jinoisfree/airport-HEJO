import Testing
import HejoCore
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

    @Test func depositClassification() throws {
        var row = ["type": "movement", "kind": "deposit", "id": "receipt",
                   "inbox_id": "notice", "income_kind": "unclassified"]
        let income = try #require(DepositIncome(row))
        #expect(income.kind == .unclassified)
        #expect(income.request(.salary) == ["action": "income", "id": "receipt", "income_kind": "salary"])
        #expect(income.request(.other)?["income_kind"] == "other")
        #expect(income.request(.unclassified) == nil)
        row["income_kind"] = "salary"
        #expect(DepositIncome(row)?.request(.unclassified)?["income_kind"] == "unclassified")
        for field in ["link_id", "suppressed"] {
            var excluded = row
            excluded[field] = field == "link_id" ? "transfer" : "true"
            let linked = try #require(DepositIncome(excluded))
            #expect(linked.excluded)
            #expect(linked.request(.other) == nil)
        }
        row["kind"] = "withdraw"
        #expect(DepositIncome(row) == nil)
    }

    @Test func depositTransferOnlyOffersOtherBankAccounts() throws {
        let row = ["type": "movement", "kind": "deposit", "id": "deposit", "account_id": "a",
                   "amount": "1200", "income_kind": "salary", "inbox_id": "notice"]
        let deposit = try #require(DepositIncome(row))
        #expect(deposit.transfers(accounts: accounts).map(\.command) == [
            ["action": "deposit_transfer", "id": "deposit", "account_id": "b"]
        ])
        #expect(deposit.transfers(accounts: [accounts[0]]).isEmpty)
        for change in [["link_id": "peer"], ["suppressed": "true"], ["account_id": ""]] {
            let modified = try #require(DepositIncome(row.merging(change) { _, value in value }))
            #expect(modified.transfers(accounts: accounts).isEmpty)
        }
    }

    @Test func bankDirectionControlsChoices() {
        let row = ["direction": "deposit", "reason": "은행 확인 필요"]
        #expect(MovementDraft(row: row, month: "2026-01", bank: true).kinds == [.deposit])
        #expect(!MovementKind.choices(bank: true, row: ["direction": "withdraw"]).contains(.deposit))
    }

    @Test func protectedMovements() {
        for field in ["link_id", "inbox_id"] {
            #expect(!MovementDraft.editable(["type": "movement", "kind": "purchase", field: "reference"]))
        }
        #expect(!MovementDraft.editable(["type": "movement", "kind": "adjustment"]))
    }

    @Test func editingBudgetAndCardEligibility() {
        let row = ["type": "movement", "kind": "purchase", "id": "sale", "account_id": "c",
                   "amount": "5000", "bucket": "living", "eligible": "false"]
        var draft = MovementDraft(row: row, month: "2026-01")
        #expect(draft.request(accounts: accounts)?["bucket"] == "living")
        #expect(draft.request(accounts: accounts)?["eligible"] == "false")
        draft.bucket = .unassigned
        draft.eligible = true
        #expect(draft.request(accounts: accounts)?["bucket"] == "")
        #expect(draft.request(accounts: accounts)?["eligible"] == "true")
        draft.bucket = .investment
        #expect(draft.request(accounts: accounts) == nil)
        draft.account = "a"
        draft.kind = .withdraw
        #expect(draft.request(accounts: accounts) == nil)
        draft.kind = .transfer
        draft.peer = "b"
        #expect(draft.request(accounts: accounts)?["bucket"] == "investment")
        draft.bucket = .fixed
        #expect(draft.request(accounts: accounts) == nil)
    }

    @Test func archivedAccountsCannotParticipate() throws {
        let row = ["type": "movement", "id": "in", "kind": "deposit", "account_id": "a", "amount": "500"]
        let income = try #require(DepositIncome(row))
        var draft = MovementDraft(row: row, month: "2026-01")
        draft.kind = .transfer
        draft.peer = "b"
        for index in [0, 1] {
            var changed = accounts
            changed[index]["archived"] = "true"
            #expect(draft.request(accounts: changed) == nil)
            #expect(income.transfers(accounts: changed).isEmpty)
        }
        var changed = accounts
        changed[4]["archived"] = "true"
        draft.kind = .purchase
        draft.points = "p"
        draft.used = "100"
        #expect(draft.request(accounts: changed) == nil)
    }
}

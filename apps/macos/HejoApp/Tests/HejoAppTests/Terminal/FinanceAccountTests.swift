import Foundation
import Testing
@testable import HejoApp

struct FinanceAccountTests {
    @Test func bankChoicesUseActualBankAndPreserveCustomSource() {
        var draft = FinanceAccountDraft(["id": "bank", "kind": "bank", "name": "생활비", "source": "카카오뱅크"])
        #expect(draft.command?["source"] == "카카오뱅크")
        #expect(draft.bankSources == ["토스뱅크", "신한은행", "KB국민은행"])
        for bank in draft.bankSources {
            draft.source = bank
            #expect(draft.command?["source"] == bank)
        }
        draft.source = ""
        #expect(draft.command?["source"] == "")
        #expect(FinanceAccountDraft(["kind": "credit"]).bankSources.isEmpty)
    }

    @Test func debitRequiresBankAndHasNoOpeningOfItsOwn() {
        var draft = FinanceAccountDraft()
        draft.kind = "debit"
        draft.name = " 체크 "
        draft.opening = "900"
        draft.openedAt = Date(timeIntervalSince1970: 0)
        #expect(draft.command == nil)
        draft.linked = "bank"
        #expect(draft.command == ["action": "account", "kind": "debit", "name": "체크",
                                  "source": "", "opening": "0", "linked_id": "bank",
                                  "opened_at": "1970-01-01T00:00:00Z"])
    }

    @Test func creditEditLeavesOpeningUntouchedAndAllowsUnlinking() {
        var draft = FinanceAccountDraft(["id": "card", "kind": "credit", "name": "교통",
                                         "linked_id": "bank", "opening": "50", "due_day": "1"])
        draft.linked = ""
        draft.closeDay = 32
        #expect(draft.command == nil)
        draft.closeDay = 31
        #expect(draft.command == ["action": "account", "id": "card", "name": "교통",
                                  "source": "", "linked_id": "", "close_day": "31", "due_day": "1"])
    }

    @Test func reconcileUsesDisplayedBalanceAndRejectsNoChange() {
        var draft = FinanceAccountDraft(["id": "cash", "kind": "bank", "balance": "100"], comparing: true)
        draft.actual = "100"
        #expect(draft.command == nil)
        draft.actual = "1.5"
        #expect(draft.command == nil)
        draft.actual = "75"
        #expect(draft.difference == -25)
        #expect(draft.command == ["action": "reconcile", "account_id": "cash", "expected": "100", "actual": "75"])
    }
}

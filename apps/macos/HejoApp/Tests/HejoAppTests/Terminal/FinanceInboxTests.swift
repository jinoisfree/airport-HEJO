import Testing
@testable import HejoApp

@MainActor
struct FinanceInboxTests {
    @Test func paymentNoticesShowMovementAndFundingUnit() {
        let points = FinanceInboxView.Entry(row: [
            "source": "네이버페이", "kind": "earn", "funding": "points", "currency": "KRW", "amount": "50"
        ])
        #expect(points.kind == "포인트 적립")
        #expect(points.amountText == "50P")
        for (kind, title) in [("refund", "환불"), ("topup", "페이 충전"), ("payment", "카드대금 납부"),
                              ("approve", "승인"), ("cancel", "취소")] {
            let entry = FinanceInboxView.Entry(row: [
                "source": "네이버페이", "kind": kind, "currency": "KRW", "amount": "50"
            ])
            #expect(entry.kind == title)
            #expect(entry.amountText == "50 KRW")
        }
        let bank = FinanceInboxView.Entry(row: ["source": "예시은행", "direction": "deposit", "amount": "50"])
        #expect(bank.kind == "입금")
        #expect(bank.amountText == "50 (통화 미확인)")
        #expect(FinanceInboxView.Entry(row: [:]).amountText == nil)
    }

    @Test func moaAnswersUseOnlyActiveSourceBanks() throws {
        let row = ["type": "question", "id": "deposit", "account_id": "to", "amount": "500"]
        let accounts = [["id": "to", "kind": "bank"], ["id": "from", "kind": "bank"],
                        ["id": "old", "kind": "bank", "archived": "true"], ["id": "card", "kind": "credit"]]
        let question = try #require(FinanceDepositQuestion(row, accounts: accounts))
        #expect(question.transfers.map(\.command) == [
            ["action": "answer", "id": "deposit", "answer": "transfer", "account_id": "from"]
        ])
        let expected = ["salary", "other", "refund"].map { ["action": "answer", "id": "deposit", "answer": $0] }
        #expect(question.external.map(\.command) == expected)
        let missing = FinanceDepositQuestion(row, accounts: Array(accounts.dropFirst()))
        #expect(missing?.transfers.isEmpty == true)
        #expect(FinanceDepositQuestion(["type": "question"], accounts: accounts) == nil)
    }

    @Test func tossSourceDoesNotDetermineBank() {
        let row = ["source": "토스", "status": "review", "direction": "deposit"]
        let entry = FinanceInboxView.Entry(row: row)
        #expect(!entry.canProcess)
        #expect(entry.origin == "출처 토스 · 실제 은행 미확인")
        #expect(entry.kind == "입금")
        let indirect = FinanceInboxView.Entry(row: row.merging(["bank": "신한은행", "direction": "withdraw"]) { _, new in new })
        #expect(indirect.origin == "출처 토스 · 실제 은행 신한은행")
        #expect(indirect.kind == "출금")
    }

    @Test func duplicateChoicesIdentifyExistingMovements() {
        let entry = FinanceInboxView.Entry(row: ["id": "notice", "status": "review", "source": "토스"])
        let candidates = ["a", "b", "missing"].map { ["id": "notice", "peer_id": $0] }
        let movement = ["kind": "deposit", "amount": "500", "account_id": "bank"]
        let choices = entry.duplicates(candidates: candidates + [["id": "other", "peer_id": "a"]],
                                       movements: ["a": movement, "b": movement],
                                       accounts: [["id": "bank", "name": "생활비"]])
        #expect(choices.map(\.command) == [
            ["action": "duplicate", "id": "notice", "peer_id": "a"],
            ["action": "duplicate", "id": "notice", "peer_id": "b"]
        ])
        #expect(choices.first?.summary.contains("생활비 · 입금 · 500 KRW · ID a") == true)
        #expect(entry.canAssign)
    }

    @Test func duplicateCanOnlyBeRestoredEvenIfMovementIsAbsent() {
        let entry = FinanceInboxView.Entry(row: ["id": "notice", "status": "duplicate", "duplicate_id": "a"])
        #expect(entry.status == "중복 처리됨")
        #expect(!entry.canAssign)
        #expect(!entry.canProcess)
        let choices = entry.duplicates(candidates: [], movements: [:], accounts: [])
        #expect(choices.map(\.command) == [["action": "unduplicate", "id": "notice"]])
    }

    @Test func assignUnpostedWonReceipt() {
        let row = ["id": "receipt", "source": "예시은행", "status": "review", "currency": "KRW"]
        #expect(FinanceInboxView.Entry(row: row).canAssign)
        for change in [["currency": "USD"], ["status": "posted"], ["status": "failed"],
                       ["status": "test"], ["transaction_id": "posted"]] {
            let altered = row.merging(change) { _, new in new }
            #expect(!FinanceInboxView.Entry(row: altered).canAssign)
        }
    }

    @Test func onlyAssignedDepositCanStartTransfer() {
        var notice = ["id": "notice", "status": "review", "direction": "deposit", "source": "토스"]
        let deposit = ["id": "receipt", "type": "movement", "kind": "deposit",
                       "inbox_id": "notice", "account_id": "a"]
        let movements = ["receipt": deposit]
        let pending = FinanceInboxView.Entry(row: notice)
        #expect(pending.canAssign)
        #expect(pending.postedDeposit(in: movements) == nil)
        notice["transaction_id"] = "receipt"
        #expect(FinanceInboxView.Entry(row: notice).postedDeposit(in: movements) == nil)
        notice["status"] = "posted"
        let posted = FinanceInboxView.Entry(row: notice)
        #expect(posted.postedDeposit(in: movements) == deposit)
        #expect(posted.postedDeposit(in: [:]) == nil)
        for change in [["kind": "withdraw"], ["inbox_id": "other"]] {
            let other = deposit.merging(change) { _, new in new }
            #expect(posted.postedDeposit(in: ["receipt": other]) == nil)
        }
    }

    @Test func generatedWithdrawalNoticeOnEitherSide() throws {
        for peer in ["a", "z"] {
            let pairs = FinanceInboxLink.pairs(
                movements: [["id": "deposit", "link_id": peer],
                            ["id": peer, "link_id": "deposit", "generated_from": "deposit"]],
                candidates: [])
            let link = try #require(pairs.first)
            #expect(link.unlinkNotice.contains("출금만 삭제"))
            #expect(link.unlinkNotice.contains("분류를 복원"))
        }
    }

    @Test func ambiguousCandidatesKeepBothPeerChoices() {
        let proposals = ["b", "c", "missing"].map { ["id": "a", "peer_id": $0, "reason": "금액 일치"] }
        let pairs = FinanceInboxLink.pairs(movements: [["id": "a"], ["id": "b"], ["id": "c"]],
                                           candidates: proposals)
        #expect(pairs.map(\.command) == [
            ["action": "link", "id": "a", "peer_id": "b"],
            ["action": "link", "id": "a", "peer_id": "c"]
        ])
    }

    @Test func reciprocalLinksOfferOneUnlink() {
        let pairs = FinanceInboxLink.pairs(
            movements: [["id": "b", "link_id": "a"], ["id": "a", "link_id": "b"]],
            candidates: [])
        #expect(pairs.map(\.command) == [["action": "unlink", "id": "a"]])
        #expect(pairs.first?.unlinkNotice == "")
    }

    @Test(arguments: ["예시 은행", "Kb 스타 뱅킹", "스타뱅킹", "카카오뱅크", "토스뱅크", "케이뱅크"])
    func bankReviewPreservesDirection(source: String) {
        for direction in ["입금", "출금", "이체"] {
            let reason = "\(direction) · 자동 합산 제외"
            let entry = FinanceInboxView.Entry(row: ["source": source, "status": "review", "reason": reason])
            #expect(entry.reason == reason)
            #expect(!entry.canProcess)
        }
    }

    @Test func bankFailureAddsNoticeWithoutGuessingDirection() {
        let entry = FinanceInboxView.Entry(row: ["source": "예시은행", "status": "failed", "reason": "금액 미확인"])
        #expect(entry.reason == "금액 미확인 · 자동 합산 제외")
        #expect(!entry.canProcess)
    }

    @Test(arguments: ["review", "failed", "posted", "test"])
    func cardProcessingDependsOnStatus(status: String) {
        let entry = FinanceInboxView.Entry(row: ["source": "예시은행카드", "status": status, "reason": "확인"])
        #expect(entry.reason == "확인")
        #expect(entry.canProcess == (status == "review" || status == "failed"))
    }
}

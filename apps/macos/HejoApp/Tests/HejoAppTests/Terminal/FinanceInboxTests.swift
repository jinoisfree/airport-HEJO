import Testing
@testable import HejoApp

@MainActor
struct FinanceInboxTests {
    @Test func assignUnpostedWonReceipt() {
        let row = ["id": "receipt", "source": "예시은행", "status": "review", "currency": "KRW"]
        #expect(FinanceInboxView.Entry(row: row).canAssign)
        for change in [["currency": "USD"], ["status": "posted"], ["status": "failed"],
                       ["status": "test"], ["transaction_id": "posted"]] {
            let altered = row.merging(change) { _, new in new }
            #expect(!FinanceInboxView.Entry(row: altered).canAssign)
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

import Testing
@testable import HejoApp

@MainActor
struct FinanceInboxTests {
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

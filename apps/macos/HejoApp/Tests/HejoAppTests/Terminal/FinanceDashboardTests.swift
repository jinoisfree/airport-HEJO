import Testing
@testable import HejoApp

struct FinanceDashboardTests {
    @Test func allocationUsesSignedBucketAmountsAndSendsOnlyPlannedAmounts() throws {
        let row = ["salary": "100", "allowance": "0", "living": "25", "fixed": "25", "investment": "50",
                   "allowance_used": "8", "living_used": "-3", "fixed_used": "45", "investment_used": "60",
                   "unassigned": "17", "month": "2026-11", "type": "allocation"]
        let plan = try #require(FinanceAllocation(row))
        #expect(plan.parts.map(\.share) == [0, 0.25, 0.25, 0.5])
        #expect(plan.parts.map(\.progress) == [0, 0, 1, 1])
        #expect(plan.remaining == -10)
        #expect(plan.command(month: "2026-12") == [
            "month": "2026-12", "action": "allocation", "salary": "100",
            "allowance": "0", "living": "25", "fixed": "25", "investment": "50"
        ])
    }

    @Test func allocationRequiresExactWholeWonAndPositiveSalary() {
        var row = ["salary": "0", "allowance": "0", "living": "0", "fixed": "0", "investment": "0"]
        #expect(FinanceAllocation(row) == nil)
        row["salary"] = "10"
        for invalid in ["", "-1", "10.0", "10원", "9", "11"] {
            row["living"] = invalid
            #expect(FinanceAllocation(row) == nil)
        }
        row["living"] = "10"
        #expect(FinanceAllocation(row) != nil)
        #expect(FinanceAllocation.netFlow(["inflow": "30", "outflow": "45", "spending": "20"]) == -15)
        #expect(FinanceAllocation.netFlow(["inflow": "30"]) == nil)
    }

    @Test func selectedMonthShowsClassifiedIncomeSeparatelyFromUnclassifiedDeposits() throws {
        let rows = [
            ["month": "2026-10", "income": "0"],
            ["month": "2026-11", "inflow": "321500", "salary": "300000",
             "other_income": "20000", "income": "320000", "unclassified": "500"]
        ]
        let summary = try #require(FinanceAssetSummary(rows: rows, month: "2026-11"))
        let income = Dictionary(uniqueKeysWithValues: summary.income.map { ($0.title, $0.value) })
        #expect(income == ["급여": "300,000원", "기타 수입": "20,000원",
                           "수입 합계": "320,000원", "미분류 입금": "500원"])
        let previous = try #require(FinanceAssetSummary(rows: rows, month: "2026-10"))
        #expect(previous.income.map { $0.value } == ["—", "—", "0원", "—"])
    }

    @Test func selectedMonthSeparatesBankFlowsFromSpendingAndPointsFromNet() throws {
        let rows = [
            ["month": "2026-10", "spending": "100"],
            ["month": "2026-11", "assets": "1000", "debt": "1200", "net": "-200",
             "points": "350", "inflow": "800", "outflow": "700", "spending": "490", "due": "0"]
        ]
        let summary = try #require(FinanceAssetSummary(rows: rows, month: "2026-11"))
        let current = Dictionary(uniqueKeysWithValues: summary.current.map { ($0.title, $0.value) })
        let monthly = Dictionary(uniqueKeysWithValues: summary.monthly.map { ($0.title, $0.value) })
        #expect(current == ["순자산": "-200원", "은행·페이머니": "1,000원", "부채": "1,200원", "포인트": "350P"])
        #expect(monthly == ["은행 입금": "800원", "은행 출금": "700원", "순소비": "490원", "카드 결제 예정": "0원"])
        #expect(FinanceAssetSummary(rows: rows, month: "2026-12") == nil)
        #expect(FinanceAssetSummary(rows: [], month: "2026-11") == nil)
    }
}

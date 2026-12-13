import Testing
@testable import HejoApp

struct FinanceDashboardTests {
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

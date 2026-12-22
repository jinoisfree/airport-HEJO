import Foundation
import Testing
@testable import HejoApp

@Suite("아티팩트 공통 약속")
@MainActor
struct ArtifactContractTests {
    private let seoul = TimeZone(identifier: "Asia/Seoul")!

    /// 지금은 2026-12-22(화) 17:14 서울이다. 기대값은 달력으로 손으로 셌다.
    @Test(arguments: [
        ("2026-12-22T08:13:30Z", "방금"),
        ("2026-12-22T07:42:00Z", "32분 전"),
        ("2026-12-21T23:00:00Z", "오전 8:00"),
        ("2026-12-20T03:00:00Z", "일요일"),
        ("2026-12-15T03:00:00Z", "12월 15일"),
        ("2025-12-31T03:00:00Z", "2025년 12월 31일"),
    ])
    func 날짜는_가까울수록_짧게_보인다(iso: String, expected: String) {
        #expect(ArtifactDate.text(iso, now: ArtifactFixtureModel.now, timeZone: seoul) == expected)
    }

    @Test func 묶음은_서울_자정을_기준으로_나뉜다() {
        let group = { ArtifactDate.group($0, now: ArtifactFixtureModel.now, timeZone: seoul) }
        #expect(group("2026-12-21T15:00:00Z") == .today)
        #expect(group("2026-12-21T14:59:59Z") == .week)
        #expect(group("2026-12-15T15:00:00Z") == .week)
        #expect(group("2026-12-15T14:59:59Z") == .month(year: 2026, month: 12))
    }

    @Test func 글자_수는_유니코드_스칼라로_센다() {
        #expect(ArtifactLimits.count("가\u{1F468}\u{200D}\u{1F469}") == 4)
    }
}

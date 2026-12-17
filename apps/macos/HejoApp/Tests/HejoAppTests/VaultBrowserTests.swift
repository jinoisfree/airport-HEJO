import Testing
@testable import HejoApp

struct VaultBrowserTests {
    @Test func testFillUnavailable() {
        let reason = VaultBrowser.fillUnavailableReason
        #expect(reason.contains("Ego Lite"))
        #expect(reason.contains("자동 입력을 지원하지 않습니다"))
        #expect(reason.contains("탭의 현재 문서"))
    }
}

import Testing
@testable import HejoApp

struct VaultBrowserTests {
    @Test func testFillUnavailable() {
        let reason = VaultBrowser.fillUnavailableReason
        #expect(reason.contains("Ego Lite"))
        #expect(reason.contains("자동 입력을 지원하지 않습니다"))
        #expect(reason.contains("탭의 현재 문서"))
    }

    @Test func testWarningExplainsTabAndDocumentAmbiguity() {
        let reason = VaultBrowser.fillUnavailableReason
        #expect(reason.contains("같은 주소를 여러 탭"))
        #expect(reason.contains("새로 고침"))
        #expect(reason.contains("입력 시점"))
        #expect(reason.contains("출처"))
        #expect(reason.contains("비밀"))
    }
}

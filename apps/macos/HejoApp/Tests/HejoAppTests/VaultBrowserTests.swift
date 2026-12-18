import Foundation
import HejoCore
import Testing
@testable import HejoApp

struct VaultBrowserTests {
    @Test func testFillUnavailable() {
        let reason = VaultBrowser.fillUnavailableReason
        #expect(reason.contains("Ego Lite"))
        #expect(reason.contains("자동 입력을 지원하지 않습니다"))
        #expect(reason.contains("탭을 지정할 수 있지만"))
        #expect(reason.contains("Hermes 미리보기는 내장 브라우저의 탭만"))
        #expect(reason.contains("탭의 현재 문서"))
    }

    private actor BrowserTransport: HTTPTransport {
        private(set) var attempts = 0

        func send(_ request: URLRequest) async throws -> HTTPResponse {
            attempts += 1
            throw URLError(.unsupportedURL)
        }

        func openStream(_ request: URLRequest) async throws -> HTTPStream {
            attempts += 1
            throw URLError(.unsupportedURL)
        }
    }

    @Test(arguments: ["vault.preview.fill", "preview.act", "evaluate"])
    func previewCannotUseDeviceApproval(_ action: String) async {
        let transport = BrowserTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: transport)
        let challenge = VaultChallenge(
            server: "example.com", device: "device", session: "login", head: "atlas",
            profile: "worker", requester: "topic", action: action, manager: "bitwarden",
            id: "request", nonce: "challenge", expires: Int(Date().timeIntervalSince1970) + 60
        )
        await #expect(throws: VaultClientError.invalidRequest) {
            try await client.vaultDecide(challenge, decision: "approve", signature: "sample")
        }
        #expect(await transport.attempts == 0)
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

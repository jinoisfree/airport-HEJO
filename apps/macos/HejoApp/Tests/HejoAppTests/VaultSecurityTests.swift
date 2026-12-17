import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor SecurityTransport: HTTPTransport {
    private(set) var actions: [String] = []
    private var unlocked = false

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let action = try #require(body["action"] as? String)
        #expect(body["profile"] as? String == "atlas")
        actions.append(action)
        let json: String
        switch action {
        case "prepare":
            json = #"{"ticket":"sample"}"#
        case "sources":
            if actions.count == 2 { return HTTPResponse(status: 502) }
            json = #"{"sources":[{"name":"bitwarden","enabled":true,"installed":true,"unlocked":\#(unlocked)}]}"#
        case "unlock":
            unlocked = true
            json = #"{"name":"bitwarden","unlocked":true}"#
        case "lock":
            unlocked = false
            json = #"{"locked":true}"#
        default:
            throw URLError(.unsupportedURL)
        }
        return HTTPResponse(status: 200, body: Data(json.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

@MainActor struct VaultSecurityTests {
    @Test func testProfileUnlockWarning() {
        for manager in [VaultManager.onepassword, .bitwarden] {
            let warning = manager.unlockWarning(profile: "atlas")
            #expect(warning.contains("atlas"))
            #expect(warning.contains("다른 세션"))
            #expect(warning.contains("browser_vault"))
            #expect(warning.contains("HEJO 승인 없이"))
            #expect(VaultSecurityChange.unlock(manager).needsPassword)
        }
    }

    @Test func testRecoveryRecheck() async {
        let server = SecurityTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("hermes_session_at=sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        model.profile = "atlas"
        let state = VaultSecurityState()
        await state.run(model, profile: "atlas")
        #expect(state.sources.isEmpty)
        #expect(state.errorMessage != nil)
        await state.run(model, profile: "atlas")
        #expect(state.errorMessage == nil)
        #expect(state.sources.first?.unlocked == false)
        #expect(await server.actions == ["prepare", "sources", "prepare", "sources"])

        await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        #expect(state.sources.first?.unlocked == true)
        model.favorites.insert("example")
        await state.run(model, profile: "atlas", change: .lock(.bitwarden))
        #expect(model.favorites.isEmpty)
        #expect(state.sources.first?.unlocked == false)
        model.profile = "nova"
        await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        #expect(await server.actions.filter { $0 != "prepare" } ==
            ["sources", "sources", "unlock", "sources", "lock", "sources"])
    }
}

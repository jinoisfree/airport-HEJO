import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private actor VaultTransport: HTTPTransport {
    private(set) var actions: [String] = []
    private var unavailable = false
    private let delayed: Bool
    nonisolated let release = AsyncStream<Void>.makeStream()

    init(delayed: Bool = false) { self.delayed = delayed }

    func disconnect() { unavailable = true }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if request.url?.lastPathComponent == "agents" {
            if unavailable { throw URLError(.notConnectedToInternet) }
            return HTTPResponse(status: 200, body: Data(#"{"items":[{"profile":"atlas","display_name":"Atlas","role":null,"avatar_version":null}]}"#.utf8))
        }
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let action = try #require(body?["action"] as? String)
        actions.append(action)
        if action == "prepare" {
            return HTTPResponse(status: 200, body: Data(#"{"ticket":"sample"}"#.utf8))
        }
        if action == "sources" {
            return HTTPResponse(status: 200, body: Data("""
                {"sources":[{"name":"bitwarden","enabled":true,"installed":true,"unlocked":false},
                            {"name":"onepassword","enabled":true,"installed":true,"unlocked":true}]}
                """.utf8))
        }
        if delayed && action == "list" {
            for await _ in release.stream {}
            return HTTPResponse(status: 200, body: Data("""
                {"items":[{"id":"bw:item","backend":"bitwarden","kind":"login","label":"Example","origin":""}]}
                """.utf8))
        }
        return HTTPResponse(status: 200, body: Data(#"{"items":[{"id":"vault_000000000001","backend":"local","kind":"login","label":"Example","origin":"https://example.com"}]}"#.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

@MainActor
struct VaultIntegrationTests {
    @Test func lockedManagerInvalidatesEarlierList() async {
        let server = VaultTransport(delayed: true)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        model.profile = "atlas"
        model.loadConfirmed("atlas")
        for _ in 0..<200 where await server.actions.last != "list" { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await server.actions == ["prepare", "list"])
        let state = VaultSecurityState()
        await state.run(model, profile: "atlas")
        #expect(VaultManager.bitwarden.status(in: state.sources) == .locked)
        #expect(model.loading.isEmpty)
        server.release.continuation.finish()
        await Task.yield()
        #expect(model.items.isEmpty)
    }

    @Test func headLockDropsOnlyTargetListing() async {
        let server = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        model.profile = "atlas"
        model.loadConfirmed("atlas")
        #expect(await waitUntil { model.items["atlas"]?.count == 1 })
        model.favorites = ["5:atlas:local:item", "5:other:local:item"]
        model.headLockChanged("other")
        #expect(model.favorites == ["5:atlas:local:item"])
        #expect(model.items["atlas"]?.count == 1 && model.securityRevision == 0)
        model.headLockChanged("atlas")
        #expect(model.favorites.isEmpty)
        #expect(model.items.isEmpty && model.securityRevision == 1)
        #expect(await server.actions == ["prepare", "list"])
    }

    @Test func securityChangeExcludesStaleListAndRequiresNewConsent() async {
        let server = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        model.profile = "atlas"
        model.loadConfirmed("atlas")
        #expect(await waitUntil { model.items["atlas"]?.count == 1 })
        #expect(model.beginSecurityChange("atlas"))
        #expect(!model.beginSecurityChange("atlas"))
        #expect(model.items.isEmpty)
        model.loadConfirmed("atlas")
        #expect(model.loading.isEmpty)
        model.endSecurityChange("atlas")
        #expect(!model.isChangingSecurity("atlas"))
        #expect(await server.actions == ["prepare", "list"])
        model.loadConfirmed("atlas")
        #expect(await waitUntil { model.items["atlas"]?.count == 1 })
        model.favorites.insert("test")
        await server.disconnect()
        await model.loadAgents()
        #expect(model.profile == nil && model.agents.isEmpty)
        #expect(model.favorites.isEmpty && model.items.isEmpty && model.rosterError != nil)
    }

    @Test func accessDeniedClearsEntireWindow() async {
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: VaultTransport())
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        model.profile = "atlas"
        model.loadConfirmed("atlas")
        #expect(await waitUntil { model.items["atlas"]?.count == 1 })
        model.favorites.insert("sample")
        var closes = 0
        model.onAccessDenied = { closes += 1 }
        #expect(model.handleAccessDenied(VaultClientError.unauthorized))
        #expect(model.handleAccessDenied(HejoError.forbidden(ServerMessage())))
        #expect(closes == 1)
        #expect(model.agents.isEmpty && model.items.isEmpty && model.favorites.isEmpty && model.profile == nil)
    }

    @Test func conflictGuidance() {
        let message = VaultCoordinator.message(VaultClientError.revisionConflict)
        #expect(message.contains("저장하지 않았습니다"))
        #expect(message.contains("다시 조회"))
    }

    @Test func windowLifecycle() async throws {
        let transport = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: transport)
        let model = VaultCoordinator(client: client, head: "atlas")
        await model.loadAgents()
        model.profile = "atlas"
        #expect(await transport.actions.isEmpty)
        model.loadConfirmed("atlas")
        #expect(await waitUntil { model.items["atlas"]?.count == 1 })
        #expect(await transport.actions == ["prepare", "list"])
        let view = NSHostingView(rootView: VaultRoot(model: model))
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 630)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width <= 960)
        #expect(view.fittingSize.height <= 630)
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        #expect(image.pixelsWide >= 960)
        model.favorites.insert("test")
        model.loadConfirmed("atlas")
        model.close()
        await Task.yield()
        #expect(model.profile == nil)
        #expect(model.agents.isEmpty && model.items.isEmpty && model.favorites.isEmpty && model.loading.isEmpty)
    }

    @Test func validateNewLogin() {
        var draft = VaultDraft()
        draft.label = "Example"
        draft.values = ["identifier_type": "email", "identifier": "user@example.com", "password": "sample"]
        #expect(!draft.readyToAdd)
        draft.origin = "https://example.com"
        #expect(draft.readyToAdd)
        draft.values.removeValue(forKey: "password")
        #expect(!draft.readyToAdd)
    }
}

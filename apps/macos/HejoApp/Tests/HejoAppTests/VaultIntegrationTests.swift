import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private actor VaultTransport: HTTPTransport {
    private(set) var actions: [String] = []

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if request.url?.lastPathComponent == "agents" {
            return HTTPResponse(status: 200, body: Data(#"{"items":[{"profile":"atlas","display_name":"Atlas","role":null,"avatar_version":null}]}"#.utf8))
        }
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let action = try #require(body?["action"] as? String)
        actions.append(action)
        if action == "prepare" {
            return HTTPResponse(status: 200, body: Data(#"{"ticket":"sample"}"#.utf8))
        }
        return HTTPResponse(status: 200, body: Data(#"{"items":[{"id":"vault_000000000001","backend":"local","kind":"login","label":"Example","origin":"https://example.com"}]}"#.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

@MainActor
struct VaultIntegrationTests {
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

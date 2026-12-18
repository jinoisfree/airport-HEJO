import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private actor VaultTransport: HTTPTransport {
    private(set) var actions: [String] = []
    private var unavailable = false
    private var managed = true
    private var listFailed = false
    func failList() { listFailed = true }
    func unmanage() { managed = false }
    private(set) var waitingForRoster = false
    private let delayed: Bool
    nonisolated let release = AsyncStream<Void>.makeStream()

    init(delayed: Bool = false) { self.delayed = delayed }

    func disconnect() { unavailable = true }
    func delayRoster() { waitingForRoster = true }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if request.url?.lastPathComponent == "scope" {
            return HTTPResponse(status: 200, body: Data("""
                {"agents":[{"profile":"chief","display_name":"Chief","managed":true,"head":true},
                           {"profile":"atlas","display_name":"Atlas","managed":\(managed),"head":false}]}
                """.utf8))
        }
        if request.url?.lastPathComponent == "agents" {
            if waitingForRoster {
                waitingForRoster = false
                for await _ in release.stream {}
            }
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
        if listFailed && action == "list" { return HTTPResponse(status: 502) }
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
    @Test func consentIsSingleUseAndCannotSurviveContextChanges() async throws {
        let server = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        model.profile = "atlas"
        #expect(model.requestList(for: "nova") == nil)
        let first = try #require(model.requestList(for: "atlas"))
        model.profile = nil
        model.profile = "atlas"
        #expect(!model.confirmList(first))
        let second = try #require(model.requestList(for: "atlas"))
        model.security = true
        #expect(!model.confirmList(second))
        let third = try #require(model.requestList(for: "atlas"))
        model.headLockChanged("atlas", pending: true)
        #expect(!model.confirmList(third))
        #expect(model.requestList(for: "atlas") == nil)
        #expect(!model.beginSecurityChange("atlas"))
        model.headLockChanged("other")
        #expect(model.requestList(for: "atlas") == nil)
        model.headLockChanged("atlas", pending: false)
        let cancelled = try #require(model.requestList(for: "atlas"))
        model.dismissList(cancelled)
        #expect(!model.confirmList(cancelled))
        let beforeLock = try #require(model.requestList(for: "atlas"))
        #expect(model.confirmList(beforeLock))
        model.headLockChanged("atlas")
        await Task.yield()
        let final = try #require(model.requestList(for: "atlas"))
        #expect(await server.actions.isEmpty)
        #expect(model.confirmList(final))
        #expect(!model.confirmList(final))
        for _ in 0..<200 where !model.loading.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await server.actions == ["prepare", "list"])
        #expect(model.items["atlas"] != nil)
        model.profile = "nova"
        model.profile = "atlas"
        #expect(model.items["atlas"] == nil)
        model.security = false
        let library = try #require(model.requestList(for: "atlas"))
        #expect(model.confirmList(library))
        for _ in 0..<200 where !model.loading.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        model.profile = nil
        #expect(model.items["atlas"] != nil)
    }

    @Test func failedListClearsPreviousCountsWithoutRetrying() async {
        let server = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        model.loadConfirmed("atlas")
        for _ in 0..<200 where !model.loading.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.returnedCount(for: .bitwarden, profile: "atlas") == 0)
        await server.failList()
        model.loadConfirmed("atlas")
        for _ in 0..<200 where !model.loading.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.errors["atlas"] != nil && model.items["atlas"] == nil)
        #expect(model.returnedCount(for: .bitwarden, profile: "atlas") == nil)
        #expect(await server.actions == ["prepare", "list", "prepare", "list"])
    }

    @Test func managerCountsRequireConsentAndRemainScopedToEmployee() async {
        let server = VaultTransport(delayed: true)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        #expect(model.returnedCount(for: .bitwarden, profile: "atlas") == nil)
        model.loadConfirmed("atlas")
        server.release.continuation.finish()
        for _ in 0..<200 where !model.loading.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.returnedCount(for: .bitwarden, profile: "atlas") == 1)
        #expect(model.returnedCount(for: .onepassword, profile: "atlas") == 0)
        #expect(model.returnedCount(for: .bitwarden, profile: "nova") == nil)
        model.headLockChanged("atlas")
        #expect(model.returnedCount(for: .bitwarden, profile: "atlas") == nil)
        #expect(await server.actions == ["prepare", "list"])
    }

    @Test func staleRosterCannotReopenPreviousEmployee() async {
        let server = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: "chief")
        await server.delayRoster()
        model.requestSecurity(for: "atlas")
        let first = Task { await model.loadAgents() }
        for _ in 0..<200 where await server.waitingForRoster { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await !server.waitingForRoster)
        model.requestSecurity(for: "removed")
        server.release.continuation.finish()
        await first.value
        #expect(model.openingEmployee && model.profile == nil)
        await model.loadAgents()
        #expect(model.profile == nil && model.rosterError != nil && !model.openingEmployee)
        #expect(await server.actions.isEmpty)
    }

    @Test func directManagementRequiresCurrentEmployeeAndNoAutomaticAction() async {
        let server = VaultTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: "chief")
        model.requestSecurity(for: "atlas")
        #expect(model.profile == nil && model.openingEmployee)
        await model.loadAgents()
        #expect(model.profile == "atlas" && model.security && !model.openingEmployee)
        await server.unmanage()
        model.requestSecurity(for: "atlas")
        await model.loadAgents()
        #expect(model.profile == nil && model.rosterError?.contains("관리 범위") == true)
        model.requestSecurity(for: "removed")
        await model.loadAgents()
        #expect(model.profile == nil && model.rosterError != nil)
        await server.disconnect()
        model.requestSecurity(for: "atlas")
        await model.loadAgents()
        #expect(model.profile == nil && model.agents.isEmpty)
        #expect(await server.actions.isEmpty)
    }

    @Test func expiryClearsSelectedRequestWithoutSendingDecision() async throws {
        struct TestSigner: VaultSigner {
            func currentKey() async throws -> VaultDeviceKey? {
                VaultDeviceKey(fingerprint: String(repeating: "a", count: 64), publicKey: "sample")
            }
            func createKey() async throws -> VaultDeviceKey { throw VaultSigningError.unavailable }
            func sign(_ challenge: VaultChallenge, decision: String) async throws -> String {
                Issue.record("유효하지 않은 요청에 서명 시도")
                throw VaultSigningError.invalidChallenge
            }
        }
        let expiry = Int(Date().timeIntervalSince1970) + 60
        let device = String(repeating: "a", count: 64)
        let pending = #"{"registered":true,"items":[{"server":"example.com","head":"atlas","profile":"worker","device":"\#(device)","session":"login","requester":"topic","action":"lock","manager":"bitwarden","id":"request","nonce":"challenge","expires":\#(expiry)}]}"#
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault", .ok(pending))
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let state = VaultApprovalState(signer: TestSigner())
        #expect(!state.registered && state.registration == nil)
        await state.refresh(client: client, head: "atlas")
        #expect(state.registered)
        let item = try #require(state.items.first)
        state.select(item, .approve)
        state.discardExpired(at: expiry - 1)
        #expect(state.selection != nil)
        state.discardExpired(at: expiry)
        #expect(state.selection == nil && state.items.isEmpty)
        await state.confirm(client: client, head: "atlas")
        #expect(harness.server.sent("POST", "/vault").count == 2)
        await state.refresh(client: client, head: "atlas")
        state.select(item, .approve)
        let changed = pending.replacingOccurrences(of: "challenge", with: "changed")
        harness.server.plugin("POST", "/vault", .ok(changed))
        await state.confirm(client: client, head: "atlas")
        #expect(state.registered && state.items.isEmpty && state.selection == nil)
        #expect(harness.server.sent("POST", "/vault").count == 5)
        await state.refresh(client: client, head: "atlas")
        state.select(try #require(state.items.first), .deny)
        harness.server.plugin("POST", "/vault", .ok(#"{"registered":false,"items":[]}"#))
        await state.confirm(client: client, head: "atlas")
        #expect(state.registration == false && state.items.isEmpty)
        #expect(harness.server.sent("POST", "/vault").count == 8)
        harness.server.plugin("POST", "/vault", .ok("{}"))
        await state.refresh(client: client, head: "atlas")
        #expect(state.registration == nil && state.items.isEmpty)
        #expect(harness.server.sent("POST", "/vault").count == 10)
    }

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

    @Test func registrationResponseLifetime() async {
        struct Signer: VaultRegistrationSigner {
            func signEnrollment(nonce: String, fingerprint: String) async throws -> String { "sample-response" }
            func signRegistration(nonce: String, fingerprint: String) async throws -> String { "check" }
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copy = VaultResponseCopy(pasteboard: board)
        var instant = ContinuousClock.now
        let state = VaultRegistrationState(signer: Signer(), now: { instant })
        let key = VaultDeviceKey(fingerprint: "sample", publicKey: "sample")
        state.code = String(repeating: "a", count: 64)
        await state.sign(key: key, enrolling: true)
        state.copyResponse(to: copy)
        #expect(board.string(forType: .string) == "sample-response")
        instant = instant.advanced(by: .seconds(60))
        state.discardExpired()
        #expect(board.string(forType: .string) == nil)
        #expect(state.copied == nil)
        state.copyResponse(to: copy)
        #expect(board.string(forType: .string) == nil)
        let panel = NSHostingView(rootView: VaultRegistrationView(key: key, enrolling: true).frame(width: 440))
        panel.layoutSubtreeIfNeeded()
        #expect(panel.fittingSize.width == 440)
        #expect(panel.fittingSize.height > 100)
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

import Foundation
import Testing
@testable import HejoCore

@Suite("직원 금고 요청")
struct VaultClientTests {
    private func client(_ server: MockServer, url: String = "https://example.com") -> PluginClient {
        PluginClient(baseURL: URL(string: url)!, credential: .sessionCookie("hermes_session_at=sample"),
                     transport: server.transport)
    }

    @Test func revisionFromListing() async throws {
        let server = MockServer()
        let api = client(server)
        server.stub { request in
            switch request.bodyJSON?["action"] {
            case .string("prepare"): return .json(200, #"{"ticket":"once"}"#)
            case .string("list"): return .json(200, """
                {"items":[{"id":"vault_000000000001","backend":"local","kind":"login","label":"A","origin":"","revision":7}]}
                """)
            default: return .json(409, #"{"error":{"code":"vault_revision_conflict"}}"#)
            }
        }
        let items = try await api.vaultItems(profile: "atlas", confirmed: true)
        let item = try #require(items.first)
        #expect(item.revision == 7)
        await #expect(throws: VaultClientError.revisionConflict) {
            try await api.vaultUpdate(profile: "atlas", item: item, label: "B", origin: nil, secret: nil)
        }
        #expect(server.requests.count == 4)
        let request = try #require(server.requests.last)
        #expect(request.bodyJSON?["params"] == .object([
            "label": .string("B"), "id": .string(item.id), "expected_revision": .number(7)]))
    }

    @Test func testProfileIsolation() async throws {
        let server = MockServer()
        let api = client(server)
        server.stub { request in
            switch request.bodyJSON?["action"] {
            case .string("prepare"): return .json(200, #"{"ticket":"once"}"#)
            case .string("list"): return .json(200, """
                {"items":[
                {"id":"vault_000000000001","backend":"local","kind":"login","label":"A","origin":""},
                {"id":"op:1","backend":"onepassword","kind":"login","label":"B","origin":""},
                {"id":"other","backend":"browser:chrome","kind":"login","label":"C","origin":""}]}
                """)
            case .string("update"): return .json(200, #"{"id":"vault_000000000001"}"#)
            case .string("remove"): return .json(200, #"{"removed":true}"#)
            default: return .failure(.badServerResponse)
            }
        }
        await #expect(throws: VaultClientError.invalidRequest) {
            try await api.vaultItems(profile: "atlas", confirmed: false)
        }
        #expect(server.requests.isEmpty)
        let first = try await api.vaultItems(profile: "atlas", confirmed: true)
        let second = try await api.vaultItems(profile: "nova", confirmed: true)
        try #require(first.map(\.label) == ["A", "B"])
        try #require(second.map(\.label) == ["A", "B"])
        for item in [first[0], second[1]] {
            await #expect(throws: VaultClientError.invalidRequest) {
                try await api.vaultRemove(profile: "nova", item: item)
            }
            await #expect(throws: VaultClientError.invalidRequest) {
                try await api.vaultUpdate(profile: "nova", item: item, label: "Z", origin: nil, secret: nil)
            }
        }
        #expect(server.requests.count == 4)
        try await api.vaultUpdate(profile: "nova", item: second[0], label: "Z", origin: nil, secret: nil)
        #expect(server.requests.last?.bodyJSON?["params"] == .object(["label": .string("Z"), "id": .string("vault_000000000001")]))
        try await api.vaultRemove(profile: "atlas", item: first[0])
        let requests = server.requests
        try #require(requests.count == 8)
        for (index, action) in ["list", "list", "update", "remove"].enumerated() {
            let profile = ["atlas", "nova", "nova", "atlas"][index]
            #expect(requests[2 * index].bodyJSON == .object([
                "action": .string("prepare"), "profile": .string(profile), "params": .object(["action": .string(action)])
            ]))
            let call = requests[2 * index + 1].bodyJSON
            #expect(call?["action"] == .string(action))
            #expect(call?["profile"] == .string(profile))
            #expect(call?["ticket"] == .string("once"))
        }
    }

    @Test func testNoSecretDiagnostics() async {
        let server = MockServer()
        let api = client(server, url: "http://127.0.0.1")
        let marker = "sample-only-opaque"
        for outcome in [MockOutcome.json(502, marker), .json(200, marker), .failure(.timedOut), .json(307, marker)] {
            server.stub { request in
                request.bodyJSON?["action"] == .string("prepare") ? .json(200, #"{"ticket":"once"}"#) : outcome
            }
            do {
                try await api.vaultUnlock(profile: "atlas", name: "bitwarden", password: marker)
                Issue.record("실패한 잠금 해제")
            } catch {
                #expect(error is VaultClientError)
                #expect(!String(reflecting: error).contains(marker))
            }
        }
        #expect(server.requests.count == 8)
        for (index, request) in server.requests.enumerated() {
            #expect(request.method == "POST")
            #expect(request.path == "/api/plugins/hejo_app/vault")
            #expect(request.url.query == nil)
            #expect(request.header("X-Hejo-Vault") == "1")
            #expect(request.header("Cache-Control") == "no-store")
            #expect(request.header("Cookie") == "hermes_session_at=sample")
            #expect(!request.headers.values.contains { $0.contains(marker) })
            let inBody = request.bodyJSON?["params"]?["password"] == .string(marker)
            #expect(inBody == !index.isMultiple(of: 2))
        }
    }

    @Test func testTransportPolicy() async {
        let server = MockServer()
        for url in ["http://example.com", "https://example.com?extra", "https://localhost@example.com"] {
            await #expect(throws: VaultClientError.unsafeConnection) {
                try await client(server, url: url).vaultSources(profile: "atlas")
            }
        }
        await #expect(throws: VaultClientError.unauthorized) {
            try await PluginClient(transport: server.transport).vaultSources(profile: "atlas")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func testSourceActions() async throws {
        let server = MockServer()
        let api = client(server)
        server.stub { request in
            switch request.bodyJSON?["action"] {
            case .string("prepare"): return .json(200, #"{"ticket":"once"}"#)
            case .string("sources"): return .json(200, #"{"sources":[{"name":"local","installed":true,"enabled":true,"unlocked":true}]}"#)
            case .string("source.set"): return .json(200, #"{"name":"onepassword","enabled":true}"#)
            case .string("unlock"): return .json(200, #"{"name":"onepassword","unlocked":true}"#)
            case .string("lock"): return .json(200, #"{"locked":true}"#)
            default: return .failure(.badServerResponse)
            }
        }
        let sources = try await api.vaultSources(profile: "atlas")
        #expect(sources.map(\.name) == ["local"])
        try await api.vaultSetSource(profile: "atlas", name: "onepassword", enabled: true)
        try await api.vaultUnlock(profile: "atlas", name: "onepassword", password: "example")
        try await api.vaultLock(profile: "atlas", name: "onepassword")
        #expect(server.requests.count == 8)
    }

    @Test func testFailedPrepareAndBodyLimit() async throws {
        let server = MockServer()
        let api = client(server)
        server.stub(.json(404, #"{"error":{"code":"profile_not_found"}}"#))
        await #expect(throws: VaultClientError.unknownProfile) {
            try await api.vaultItems(profile: "atlas", confirmed: true)
        }
        #expect(server.requests.count == 1)
        server.stub { request in
            request.bodyJSON?["action"] == .string("prepare")
                ? .json(200, #"{"ticket":"once"}"#) : .json(200, #"{"id":"vault_000000000001"}"#)
        }
        await #expect(throws: VaultClientError.invalidRequest) {
            try await api.vaultAdd(profile: "atlas", kind: "login", label: "A", origin: nil,
                                   secret: ["password": String(repeating: "가", count: 12000)])
        }
        #expect(server.requests.count == 2)
        try await api.vaultAdd(profile: "atlas", kind: "login", label: "A", origin: nil,
                               secret: ["password": "example"])
        #expect(server.requests.count == 4)
        #expect(server.requests.last?.bodyJSON?["action"] == .string("add"))
    }
}

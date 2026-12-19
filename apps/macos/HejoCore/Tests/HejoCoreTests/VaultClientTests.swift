import CryptoKit
import Foundation
import Testing
@testable import HejoCore

@Suite("직원 금고 요청")
struct VaultClientTests {
    @Test func approvalWireFormat() async throws {
        let device = String(repeating: "0", count: 64)
        let item = VaultChallenge(server: "server-a", device: device, session: "session-a", head: "head",
            profile: "직원", requester: "requester-a", action: "lock", manager: "bitwarden",
            id: "id-a", nonce: "nonce-a", expires: 1900000000)
        let bytes = try item.signingData(decision: "approve")
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "d2774a7a2bb72b2ce411cf52dfec8d829b1098b2468fc6aad0ef856fb6fe4477")
        let server = MockServer()
        let api = client(server)
        let json = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        server.stub { request in
            if request.bodyJSON?["action"] == .string("approval.pending") {
                return .json(200, "{\"registered\":true,\"items\":[\(json)]}")
            }
            return .failure(.networkConnectionLost)
        }
        let pending = try await api.vaultPending(head: "head", device: device)
        #expect(pending.items == [item])
        let live = VaultChallenge(server: item.server, device: device, session: item.session, head: item.head,
            profile: item.profile, requester: item.requester, action: item.action, manager: item.manager,
            id: item.id, nonce: item.nonce, expires: Int(Date().timeIntervalSince1970) + 60)
        await #expect(throws: VaultClientError.self) {
            try await api.vaultDecide(live, decision: "deny", signature: "sample")
        }
        #expect(server.requests.count == 2)
        #expect(server.requests.last?.bodyJSON?["action"] == .string("approval.decide"))
        #expect(server.requests.last?.bodyJSON?["ticket"] == nil)
    }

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

@Test func vaultPaymentSigningBoundaries() throws {
    let item: [String: Any] = [
        "server":"s", "device":"d", "session":"session", "head":"head", "profile":"staff", "requester":"r",
        "topicRef":"t", "deliveryRef":"delivery", "generation":1, "sourceRef":"source", "action":"payment.use",
        "manager":"local", "id":"id", "nonce":"n", "expires":1, "origin":"https://example.com:8443",
        "instrumentRef":"card", "last4":"1234", "operation":"execute", "targetDigest":String(repeating:"a", count:64),
        "pendingRef":"pending", "payee":"merchant", "product":"item", "currency":"KRW", "amountMinor":"49000"
    ]
    func sign(_ input: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: input)
        return try JSONDecoder().decode(VaultChallengeV2.self, from: data).signingData(decision: "approve")
    }
    let bytes = try sign(item)
    func summary(_ changes: [String: String]) throws -> String? {
        let data = try JSONSerialization.data(withJSONObject: item.merging(changes) { _, new in new })
        return try JSONDecoder().decode(VaultChallengeV2.self, from: data).paymentSummary
    }
    #expect(try summary([:]) == "수취인 merchant\n상품 item\n금액 49,000 KRW")
    #expect(try summary(["amountMinor": "1", "currency": "USD"])?.hasSuffix("0.01 USD") == true)
    #expect(try summary(["amountMinor": "9007199254740993", "currency": "EUR"])?.hasSuffix("90,071,992,547,409.93 EUR") == true)
    #expect(try summary(["currency": "XYZ"]) == nil)
    #expect(try summary(["product": "0000 0000 0000 0000"]) == nil)
    #expect(try summary(["payee": " merchant"]) == nil)
    #expect(!bytes.isEmpty)
    for amount in ["0", "-1", "1.0", "１", "1e2", " 1", "01", 1] as [Any] {
        var invalid = item
        invalid["amountMinor"] = amount
        #expect(throws: VaultClientError.invalidRequest) { _ = try sign(invalid) }
    }
    var fill = item
    fill["operation"] = "fill"
    for key in ["pendingRef", "payee", "product", "currency", "amountMinor"] { fill[key] = "" }
    #expect(try sign(fill) != bytes)
    for original in [item, fill] {
        for (key, value) in [("last4", "１２３４"), ("last4", "12345"), ("last4", "123"),
                             ("targetDigest", String(repeating: "F", count: 64)),
                             ("targetDigest", String(repeating: "g", count: 64)),
                             ("targetDigest", String(repeating: "0", count: 63)), ("instrumentRef", " ")] {
            var invalid = original
            invalid[key] = value
            #expect(throws: VaultClientError.invalidRequest) { _ = try sign(invalid) }
        }
    }
    for key in ["pendingRef", "payee", "product", "currency"] {
        var invalid = item
        invalid[key] = "   "
        #expect(throws: VaultClientError.invalidRequest) { _ = try sign(invalid) }
    }
    for origin in ["http://example.com", "https://user@example.com", "https://example.com/",
                   "https://example.com?", "https://example.com#x", "https://example.com:65536",
                   "https://example.com:443", "https://example..com", "https://example.com%2f"] {
        for var invalid in [item, fill] {
            invalid["origin"] = origin
            #expect(throws: VaultClientError.invalidRequest) { _ = try sign(invalid) }
        }
    }
}

@Test func vaultV2SharedVector() throws {
    struct Fixture: Decodable {
        struct Vector: Decodable { let decision, hex, sha256: String }
        let response: VaultPendingV2
        let vector: Vector
    }
    var base = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { base.deleteLastPathComponent() }
    let data = try Data(contentsOf: base.appendingPathComponent("docs/api-examples/plugin/vault-v2-signing.json"))
    let example = try JSONDecoder().decode(Fixture.self, from: data)
    let item = try #require(example.response.items.first)
    let bytes = try item.signingData(decision: example.vector.decision)
    #expect(bytes.map { String(format: "%02x", $0) }.joined() == example.vector.hex)
    #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == example.vector.sha256)
    #expect(try item.signingData(decision: "deny") != bytes)
    let bad = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"generation\": 1", with: "\"generation\": -1")
    #expect(throws: (any Error).self) { try JSONDecoder().decode(Fixture.self, from: Data(bad.utf8)) }
}

// 공통 벡터 파일의 요청을 결제 요청으로 바꿔 플러그인 signing_data_v2와 같은 바이트인지 확인한다.
// 기대 해시는 plugin/hejo_app/vault_types.py의 signing_data_v2로 같은 입력을 직렬화해 얻은 값이다.
@Test(arguments: [
    ("execute", "9c719588cd4b0389d93692204380d37353f2fd5de86cb2b154e456f14c06b650", 512),
    ("fill", "c3e9fe7cf1d11a2a35b114e4bc4342687bb3e5473059a442ca7573622ff1205e", 482),
])
func vaultV2PaymentVector(operation: String, sha256: String, length: Int) throws {
    var base = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { base.deleteLastPathComponent() }
    let data = try Data(contentsOf: base.appendingPathComponent("docs/api-examples/plugin/vault-v2-signing.json"))
    let example = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let response = try #require(example["response"] as? [String: Any])
    var item = try #require((response["items"] as? [[String: Any]])?.first)
    item["scope"] = nil
    item["leaseSeconds"] = nil
    let execute = operation == "execute"
    item.merge([
        "action": "payment.use", "manager": "local", "origin": "https://example.com", "instrumentRef": "card",
        "last4": "1234", "operation": operation, "targetDigest": String(repeating: "d", count: 64),
        "pendingRef": execute ? "pending" : "", "payee": execute ? "merchant" : "",
        "product": execute ? "item" : "", "currency": execute ? "KRW" : "", "amountMinor": execute ? "49000" : "",
    ]) { _, new in new }
    let challenge = try JSONDecoder().decode(VaultChallengeV2.self, from: JSONSerialization.data(withJSONObject: item))
    let bytes = try challenge.signingData(decision: "approve")
    #expect(bytes.count == length)
    #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha256)
    #expect(try challenge.signingData(decision: "deny") != bytes)
    // 승인 화면은 실행 동작이고 조건을 모두 표시할 수 있을 때만 요약을 만든다.
    #expect((challenge.paymentSummary != nil) == execute)
}

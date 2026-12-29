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
        let own = VaultChallenge(server: item.server, device: device, session: item.session, head: item.head,
            profile: item.head, requester: item.requester, action: item.action, manager: item.manager,
            id: item.id, nonce: item.nonce, expires: item.expires)
        #expect(throws: VaultClientError.invalidRequest) { try own.signingData(decision: "approve") }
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

    @Test func headHistoryAcceptsOnlyConsentAlongsideStaff() async throws {
        let device = String(repeating: "a", count: 64)
        for action in ["vault.consent", "payment.use", "vault.unlock", "login.use"] {
            let server = MockServer()
            server.stub { _ in
                .json(200, """
                    {"registered":true,"items":[],"results":[
                      {"id":"a","profile":"atlas","action":"\(action)","decision":"denied","state":"not_started","at":2},
                      {"id":"b","profile":"beta","action":"vault.unlock","decision":"approved","state":"succeeded","at":1}
                    ]}
                    """)
            }
            let api = client(server)
            if action == "vault.consent" {
                let page = try await api.vaultPendingV2(head: "atlas", device: device)
                #expect(page.results.map(\.profile) == ["atlas", "beta"])
            } else {
                await #expect(throws: VaultClientError.failed) {
                    try await api.vaultPendingV2(head: "atlas", device: device)
                }
            }
        }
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

    /// 연결된 앱은 `SessionTransport`로 보낸다. 거기서도 금고의 시간 초과는 다른 실패와 구별된다.
    @Test func timeoutThroughSessionTransport() async throws {
        let server = MockServer()
        server.stub(.failure(.timedOut))
        let url = try #require(URL(string: "https://example.com"))
        let credential = HermesCredential.sessionCookie("hermes_session_at=sample")
        let session = SessionTransport(
            base: server.transport, server: url, credential: credential, store: InMemoryCredentialStore(credential))
        await #expect(throws: VaultClientError.timedOut) {
            try await PluginClient(baseURL: url, credential: credential, transport: session).vaultSources(profile: "atlas")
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
        var own = original
        own["profile"] = original["head"]
        #expect(throws: VaultClientError.invalidRequest) { try sign(own) }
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
}

// MARK: - 카드 입력 허용(vault.consent)

private func examplesBase() -> URL {
    var base = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { base.deleteLastPathComponent() }
    return base.appendingPathComponent("docs/api-examples/plugin")
}

private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

private func consentFields(digest: String = "none", screen: Any = NSNull()) throws -> [String: Any] {
    let data = try Data(contentsOf: examplesBase().appendingPathComponent("vault-consent.json"))
    let example = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let response = try #require(example["response"] as? [String: Any])
    var item = try #require((response["items"] as? [[String: Any]])?.first)
    item["screenDigest"] = digest
    item["screen"] = screen
    return item
}

private func consent(_ fields: [String: Any]) throws -> VaultChallengeV2 {
    try JSONDecoder().decode(VaultChallengeV2.self, from: JSONSerialization.data(withJSONObject: fields))
}

@Test func vaultConsentHeadVector() throws {
    struct Fixture: Decodable { let response: VaultPendingV2 }
    let data = try Data(contentsOf: examplesBase().appendingPathComponent("vault-consent-head.json"))
    let page = try JSONDecoder().decode(Fixture.self, from: data).response
    let item = try #require(page.items.first)
    #expect(item.profile == item.head)
    let approve = try item.signingData(decision: "approve")
    #expect(approve.count == 404)
    #expect(hex(Data(SHA256.hash(data: approve))) == "6830119b46f3a87afa440ac14e4c8cf12a7f96b6707b3cc9566c49bdf3c3f558")
    let deny = try item.signingData(decision: "deny")
    #expect(deny.count == 401)
    #expect(hex(Data(SHA256.hash(data: deny))) == "1262b854a06a944a94d9a3f6c93d816c3b3bb84b522b171e6dc0854a8a0820d5")
    for manager in ["onepassword", "bitwarden"] {
        var fields = try consentFields()
        fields["profile"] = fields["head"]
        fields["manager"] = manager
        #expect(throws: VaultClientError.invalidRequest) { try consent(fields) }
    }
}

@Test func vaultConsentExampleDecodesWithoutScreen() throws {
    struct Fixture: Decodable { let response: VaultPendingV2 }
    let data = try Data(contentsOf: examplesBase().appendingPathComponent("vault-consent.json"))
    let page = try JSONDecoder().decode(Fixture.self, from: data).response
    let item = try #require(page.items.first)
    #expect(item.action == "vault.consent")
    #expect(item.manager == "local")
    #expect(item.consentTarget?.origin == "https://example.com")
    #expect(item.consentTarget?.label == "개인 카드")
    #expect(item["screenDigest"] == "none")
    #expect(item.consentScreen == VaultConsentScreen.none)
    // 기대 해시는 plugin/hejo_app/vault_types.py의 signing_data_v2에 유형별 필드
    // "origin label screenDigest"를 더해 같은 항목(screen 제외)을 직렬화해 얻은 값이다.
    let approve = try item.signingData(decision: "approve")
    #expect(approve.count == 403)
    #expect(hex(Data(SHA256.hash(data: approve))) == "179367d15fd25ec5ddf313f9a9f852bca1e843299adeaca0f523aefc1b1f3871")
    let deny = try item.signingData(decision: "deny")
    #expect(deny.count == 400)
    #expect(hex(Data(SHA256.hash(data: deny))) == "0047521c48ded3fea4f67ad770462716d14e8a0f32de51f75cc3686f7315dd1c")
}

@Test func vaultConsentSigningOrderUsesSignedFieldsOnly() throws {
    let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 0xff, 0xd9])
    let digest = hex(Data(SHA256.hash(data: jpeg)))
    let fields = try consentFields(digest: digest, screen: ["mime": "image/jpeg", "data": jpeg.base64EncodedString()])
    let item = try consent(fields)
    let bytes = try item.signingData(decision: "approve")
    // 길이 접두(4바이트 빅엔디언) 값을 차례로 읽어 계약 순서와 같은지 본다.
    var values: [String] = []
    var index = bytes.startIndex
    while index < bytes.endIndex {
        let length = bytes[index..<index + 4].reduce(0) { $0 << 8 | Int($1) }
        index += 4
        values.append(String(decoding: bytes[index..<index + length], as: UTF8.self))
        index += length
    }
    #expect(values == ["HEJO-Vault-v2", "s", fields["device"] as? String, "session", "atlas", "beta", "requester",
                       "topic", "delivery", "1", "consent", "vault.consent", "local", fields["id"] as? String,
                       "https://example.com", "개인 카드", digest, "approve", fields["nonce"] as? String, "1900000000"])
    // 화면 자체는 서명에 들어가지 않는다. 같은 해시면 화면 유무와 관계없이 같은 바이트다.
    let withoutScreen = try consent(consentFields(digest: digest))
    #expect(try withoutScreen.signingData(decision: "approve") == bytes)
    #expect(withoutScreen == item)
}

@Test func vaultConsentSharedVector() throws {
    // vault-v2-signing.json의 공통 항목을 카드 입력 허용으로 바꿔 플러그인과 같은 바이트인지 확인한다.
    let data = try Data(contentsOf: examplesBase().appendingPathComponent("vault-v2-signing.json"))
    let example = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let response = try #require(example["response"] as? [String: Any])
    var item = try #require((response["items"] as? [[String: Any]])?.first)
    item["scope"] = nil
    item["leaseSeconds"] = nil
    for (digest, length, sha) in [
        ("none", 397, "52f6d6d32fe5b5eed5a83f5e380110d43aa23efa88627e4b844bab773f47ae2c"),
        (String(repeating: "ab", count: 32), 457, "930d9afc8ac4e1d7f0ea48d3552ca04229760a4b99996b1918c2b1eda302ed49"),
    ] {
        var fields = item
        fields.merge(["action": "vault.consent", "manager": "local", "origin": "https://example.com",
                      "label": "개인 카드", "screenDigest": digest, "screen": NSNull()]) { _, new in new }
        let bytes = try consent(fields).signingData(decision: "approve")
        #expect(bytes.count == length)
        #expect(hex(Data(SHA256.hash(data: bytes))) == sha)
    }
}

@Test func vaultConsentScreenIsShownOnlyWhenItMatchesTheSignedDigest() throws {
    let jpeg = Data([0xff, 0xd8, 0xff, 0xe0]) + Data(repeating: 7, count: 100) + Data([0xff, 0xd9])
    let digest = hex(Data(SHA256.hash(data: jpeg)))
    let good: [String: Any] = ["mime": "image/jpeg", "data": jpeg.base64EncodedString()]
    #expect(try consent(consentFields(digest: digest, screen: good)).consentScreen == .valid(jpeg))
    // 화면 없음 표시는 화면을 함께 보내도 보이지 않는다.
    #expect(try consent(consentFields(digest: "none", screen: good)).consentScreen == VaultConsentScreen.none)
    let other = String(repeating: "0", count: 64)
    let oversized = Data(repeating: 1, count: VaultConsentScreen.maxBytes + 1)
    let unverifiable: [(String, Any)] = [
        (other, good),                                                  // 해시 불일치
        (digest, NSNull()),                                             // 해시는 있는데 화면 없음
        (digest, ["mime": "image/png", "data": jpeg.base64EncodedString()]),
        (digest, ["mime": "image/jpeg", "data": "!!!"]),
        (digest, ["mime": "image/jpeg", "data": jpeg.base64EncodedString(options: .lineLength64Characters) + "\n"]),
        (digest, ["mime": "image/jpeg"]),
        (digest, ["mime": "image/jpeg", "data": jpeg.base64EncodedString(), "extra": 1]),
        (digest, "screen"),
        (hex(Data(SHA256.hash(data: oversized))), ["mime": "image/jpeg", "data": oversized.base64EncodedString()]),
    ]
    for (value, screen) in unverifiable {
        let item = try consent(consentFields(digest: value, screen: screen))
        #expect(item.consentScreen == .unverifiable)
        // 화면이 맞지 않아도 서명할 항목 자체는 유효하다(허용은 경고와 함께 가능).
        _ = try item.signingData(decision: "approve")
    }
    // 한도 정확히 512 KiB는 받는다.
    let limit = Data(repeating: 2, count: VaultConsentScreen.maxBytes)
    let atLimit = try consent(consentFields(digest: hex(Data(SHA256.hash(data: limit))),
                                            screen: ["mime": "image/jpeg", "data": limit.base64EncodedString()]))
    #expect(atLimit.consentScreen == .valid(limit))
}

@Test func vaultConsentRejectsInvalidSignedFields() throws {
    for (key, value) in [("manager", "bitwarden"), ("screenDigest", String(repeating: "A", count: 64)),
                         ("screenDigest", "None"), ("screenDigest", ""), ("label", ""),
                         ("label", "카드\n"), ("origin", "http://example.com"), ("origin", "https://example.com/")] as [(String, Any)] {
        var fields = try consentFields()
        fields[key] = value
        #expect(throws: (any Error).self) { try consent(fields) }
    }
    var extra = try consentFields()
    extra["amountMinor"] = "1"
    #expect(throws: (any Error).self) { try consent(extra) }
    var missing = try consentFields()
    missing["label"] = nil
    #expect(throws: (any Error).self) { try consent(missing) }
    // screen 키가 없어도 화면 없음(null)과 같이 받는다.
    var absent = try consentFields()
    absent["screen"] = nil
    #expect(try consent(absent).consentScreen == VaultConsentScreen.none)
    // 다른 유형은 서명 밖 screen 필드를 받지 않는다.
    let data = try Data(contentsOf: examplesBase().appendingPathComponent("vault-v2-signing.json"))
    let example = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var unlock = try #require(((example["response"] as? [String: Any])?["items"] as? [[String: Any]])?.first)
    #expect(try consent(unlock).consentScreen == nil)
    var own = unlock
    own["profile"] = unlock["head"]
    #expect(throws: VaultClientError.invalidRequest) { try consent(own) }
    unlock["screen"] = NSNull()
    #expect(throws: (any Error).self) { try consent(unlock) }
}

@Test func vaultConsentCapturedAtIsDecodedOutsideTheSignature() throws {
    // 예제의 capturedAt은 서명 밖 정수 Unix 초다. 서명 바이트에는 들어가지 않는다.
    let fields = try consentFields()
    #expect(fields["capturedAt"] as? Int == 1899996400)
    let item = try consent(fields)
    #expect(item.capturedAt == 1899996400)
    var absent = fields
    absent["capturedAt"] = nil
    let withoutCapture = try consent(absent)
    #expect(withoutCapture.capturedAt == nil)
    #expect(try withoutCapture.signingData(decision: "approve") == item.signingData(decision: "approve"))
    #expect(withoutCapture == item)
    var other = fields
    other["capturedAt"] = 1899999999
    #expect(try consent(other).signingData(decision: "approve") == item.signingData(decision: "approve"))
    // 형식이 틀리면 찍은 시각만 모르는 것으로 다룬다(서명할 항목은 유효).
    for bad in ["1899996400", 1.5, NSNull(), -1] as [Any] {
        var fields = fields
        fields["capturedAt"] = bad
        #expect(try consent(fields).capturedAt == nil)
    }
    // 다른 유형은 서명 밖 capturedAt 필드를 받지 않는다.
    let data = try Data(contentsOf: examplesBase().appendingPathComponent("vault-v2-signing.json"))
    let example = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var unlock = try #require(((example["response"] as? [String: Any])?["items"] as? [[String: Any]])?.first)
    #expect(try consent(unlock).capturedAt == nil)
    unlock["capturedAt"] = 1899996400
    #expect(throws: (any Error).self) { try consent(unlock) }
}

@Test func vaultLifetimeIsPerAction() {
    #expect(VaultChallengeV2.maxLifetime(action: "vault.consent") == 3600)
    for action in ["vault.unlock", "login.use", "password.fill", "payment.use", "manager.auth", "identity.verify"] {
        #expect(VaultChallengeV2.maxLifetime(action: action) == 60)
    }
}

@Test func delegationLinkScreenAttachmentIsOptional() throws {
    let report = #"{"id":"dlg_1","role":"report","profile":"kite","project_id":"proj_b","topic_id":"topic_z","flight_code":"HJ003","title":"결제","screen_attachment_id":"att_example_1"}"#
    let link = try JSONDecoder().decode(DelegationLink.self, from: Data(report.utf8))
    #expect(link.screenAttachmentID == "att_example_1")
    #expect(link.isReport)
    let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(link)) as? [String: Any])
    #expect(encoded["screen_attachment_id"] as? String == "att_example_1")
    #expect(try JSONDecoder().decode(DelegationLink.self, from: JSONEncoder().encode(link)) == link)
    // 없으면 nil이고, 인코딩에도 키를 넣지 않는다(기존 모양 그대로).
    let sent = #"{"id":"dlg_2","role":"sent","profile":"kite","project_id":"proj_b","topic_id":"topic_z","flight_code":"HJ003","title":""}"#
    let plain = try JSONDecoder().decode(DelegationLink.self, from: Data(sent.utf8))
    #expect(plain.screenAttachmentID == nil)
    #expect(plain == DelegationLink(id: "dlg_2", role: "sent", profile: "kite", projectID: "proj_b",
                                    topicID: "topic_z", flightCode: "HJ003", title: ""))
    let plainEncoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
    #expect(plainEncoded["screen_attachment_id"] == nil)
    #expect(Set(plainEncoded.keys) == ["id", "role", "profile", "project_id", "topic_id", "flight_code", "title"])
}

@Suite("브라우저 미리보기 화면 주인")
struct BrowserPreviewOwnerTests {
    private let server = MockServer()

    private func frame(_ json: String) async throws -> BrowserPreviewFrame? {
        server.stub { _ in .json(200, json) }
        let api = PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
        return try await api.browserPreviewFrame(topicID: "t1", deliveryID: "d2")
    }

    @Test func decodesOptionalProfile() async throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0, 0xff, 0xd9])
        let encoded = jpeg.base64EncodedString()
        let owned = try await frame(#"{"frame":"\#(encoded)","profile":"beta"}"#)
        #expect(owned == BrowserPreviewFrame(jpeg: jpeg, profile: "beta"))
        #expect(try await frame(#"{"frame":"\#(encoded)"}"#) == BrowserPreviewFrame(jpeg: jpeg, profile: nil))
        // 형식이 틀린 주인 표시는 화면을 막지 않고 생략한다.
        for bad in [#""profile":1"#, #""profile":"""#, #""profile":"  ""#, #""profile":"a\u0007""#] {
            #expect(try await frame(#"{"frame":"\#(encoded)",\#(bad)}"#)?.profile == nil)
        }
        #expect(try await frame(#"{"frame":null,"profile":"beta"}"#) == nil)
        let path = try #require(server.requests.last?.path)
        #expect(path == "/api/plugins/hejo_app/topics/t1/deliveries/d2/browser-preview")
    }
}

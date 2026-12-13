import Foundation
import Testing
import CryptoKit
import HejoCore
@testable import HejoApp

private struct ConsentTransport: HTTPTransport {
    let session: StudioConsentSession

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        guard request.httpMethod == "PUT", request.url?.path.hasSuffix("/agents/atlas/studio/connections") == true,
              let body = request.httpBody else { return HTTPResponse(status: 404, headers: [:], body: Data()) }
        let fields = try JSONSerialization.jsonObject(with: body)
        let data = try JSONSerialization.data(withJSONObject: [
            "profile": "atlas", "operation": "connections", "body": fields
        ], options: [.sortedKeys, .withoutEscapingSlashes])
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let id = UUID().uuidString.lowercased()
        let frame = try JSONSerialization.data(withJSONObject: [
            "version": 1, "id": id, "action": "consume-consent", "payload": ["sha256": digest]
        ])
        for expected in [200, 403] {
            let response = try await session.reply(to: frame, boundServerID: session.serverID)
            let decoded = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            #expect(decoded["id"] as? String == id)
            #expect(decoded["status"] as? Int == expected)
            if expected == 200 { #expect(decoded["result"] as? [String: String] == ["consumed": digest]) }
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"],
            body: Data(#"{"revision":3,"items":[{"service":"calendar","scopes":["read"]}]}"#.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw StudioConsentError.changed }
}

@MainActor struct StudioConsentTests {
    let change = StudioConsentChange(profile: "atlas", operation: "connections",
        body: .init(revision: 2, service: "calendar", scopes: ["read"]))

    @Test func pythonFingerprints() throws {
        // Python consent.fingerprint로 생성한 합성 요청의 고정 기댓값.
        #expect(try change.digest() == "74c50723a874b565b6ce6b585f172f85a789ea4fca20205d0b42e5f7ba19e7eb")
        let revoke = StudioConsentChange(profile: "atlas", operation: "disconnect",
            body: .init(revision: 2, service: "calendar"))
        #expect(try revoke.digest() == "2f90a864b02e51f4ea5d042108571186b73613fab9848f6238b7601f1df6c0c2")
        for (action, expected) in [
            "grant": "2e44b832e908d80abfece5250d3b1b1e0205c16fc736dbd69443e900751d9263",
            "update": "93c5f3963f80b48c79a7392e163e6e256703097b7cc7cca6d780f32a32c70dda",
            "rollback": "6306ca83ccd97d51d803270318a09aaecc48374029d3d3c4c5c4e5f02389e216",
            "revoke": "2490e1fe14df08b8a672a902ea48a56e9e1294fa5681a7d43ad02f0a4cd2cd37"
        ] {
            let item = StudioConsentChange(profile: "atlas", operation: "grants",
                body: .init(revision: 0, kind: "skill", name: "demo", version: "1.0.0", action: action))
            #expect(try item.digest() == expected)
        }
    }

    @Test func singleUse() async throws {
        let session = StudioConsentSession(serverID: "one")
        let digest = try change.digest()
        try await session.perform(change, serverID: "one", current: { true }) {
            #expect(!session.consume(serverID: "two", digest: digest))
            #expect(!session.consume(serverID: "one", digest: "changed"))
            #expect(session.consume(serverID: "one", digest: digest))
            #expect(!session.consume(serverID: "one", digest: digest))
        }
        #expect(!session.consume(serverID: "one", digest: digest))
    }

    @Test func expiryAndMissingConsumption() async throws {
        var clock = ContinuousClock.now
        let session = StudioConsentSession(serverID: "one", now: { clock })
        let digest = try change.digest()
        for reason in ["expired", "missing", "stale"] {
            var valid = true
            do {
                try await session.perform(change, serverID: "one", current: { valid }) {
                    if reason == "expired" { clock += .seconds(30) }
                    if reason == "stale" { valid = false }
                    if reason != "missing" { #expect(!session.consume(serverID: "one", digest: digest)) }
                }
                Issue.record("무효 동의가 처리됨")
            } catch StudioConsentError.changed {}
            #expect(!session.consume(serverID: "one", digest: digest))
        }
    }

    @Test func noBrokerNoWrite() async throws {
        let server = PetScriptedServer()
        let client = petPluginClient(server)
        let api = PluginSettingsAPI(plugin: { client }, hermesStatus: { nil })
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        do {
            _ = try await model.confirmStudioConnection(profile: "atlas", serverID: client.studioServerID,
                service: "calendar", scopes: nil, revision: 2, isCurrent: { true })
            Issue.record("미연결 중계로 요청함")
        } catch StudioConsentError.unavailable {}
        #expect(server.requests.isEmpty)
    }

    @Test func confirmedHTTPBodyAndRelayAgree() async throws {
        let session = StudioConsentSession(serverID: petPluginClient(PetScriptedServer()).studioServerID)
        let client = PluginClient(baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: ConsentTransport(session: session))
        let api = PluginSettingsAPI(plugin: { client }, hermesStatus: { nil })
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation(), studioConsentProvider: { session })
        await model.select("atlas")
        let result = try await model.confirmStudioConnection(profile: "atlas", serverID: client.studioServerID,
            service: "calendar", scopes: ["read"], revision: 2, isCurrent: { true })
        #expect(result.revision == 3)
    }
}

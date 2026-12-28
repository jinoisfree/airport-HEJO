import Foundation
import Testing
@testable import HejoCore

@Test func studioUsesScopedPathsAndExplicitRevisions() async throws {
    let server = MockServer()
    server.stub(.json(200, #"{"revision":3,"items":[]}"#))
    let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
    let result = try await client.changeStudioConnection(profile: "atlas", service: "reports", scopes: nil, revision: 2, consent: nil)
    let request = try #require(server.requests.first)
    #expect(request.method == "DELETE")
    #expect(request.path == "/api/plugins/hejo_app/agents/atlas/studio/connections")
    #expect(result.revision == 3 && result.items.isEmpty)
    let fields = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    #expect(Set(fields.keys) == ["revision", "service"])
    #expect(fields["revision"] as? Int == 2)
}

import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 5절 `AgentConfig`의 `format_guide`·`format_guide_set`, 6절 `PUT /agents/{profile}/config`의 `format_guide`(true·false·null).
// 응답 디코드(두 키가 있을 때·없을 때)와 요청 본문의 세 상태(생략·null·값)를 모의 전송이 잡은 실제 요청으로 확인한다.

private let base = "/api/plugins/hejo_app"

private func configJSON(_ extra: String) -> String {
    """
    {"profile": "atlas", "model": null, "reasoning": null, "approvals": {"mode": "smart", "timeout": 300},
     "toolsets": [], "skills": []\(extra)}
    """
}

@Suite("직원별 서식 안내(AgentConfig.format_guide)", .serialized)
struct AgentFormatGuideTests {
    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private func jsonBody(_ request: RecordedRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    }

    @Test("두 키가 있으면 그대로 읽고, 재인코드에도 늘 싣는다")
    func decodesFields() async throws {
        let (plugin, _) = client(.json(200, configJSON(#", "format_guide": false, "format_guide_set": true"#)))
        let config = try await plugin.agentConfig(profile: "atlas")
        #expect(config.formatGuide == false && config.formatGuideSet == true)

        let encoded = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        #expect(encoded["format_guide"] as? Bool == false)
        #expect(encoded["format_guide_set"] as? Bool == true)
    }

    @Test("두 키가 없는 옛 서버 응답은 켬·직원별 값 없음으로 읽는다")
    func olderServerDefaults() async throws {
        let (plugin, _) = client(.json(200, configJSON("")))
        let config = try await plugin.agentConfig(profile: "atlas")
        #expect(config.formatGuide == true && config.formatGuideSet == false)
    }

    @Test("PUT 본문: 생략·명시적 null·값을 구분한다(confirm 키 없음)")
    func updateEncodesThreeStates() async throws {
        let (plugin, server) = client(.json(200, configJSON(#", "format_guide": true, "format_guide_set": false"#)))
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(reasoning: "high"))
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: .followCommonFormatGuide)
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(formatGuide: false))
        _ = try await plugin.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(formatGuide: true))
        #expect(server.requests.count == 4)
        #expect(server.requests.allSatisfy { $0.method == "PUT" && $0.path == base + "/agents/atlas/config" })

        let omitted = try jsonBody(server.requests[0])
        #expect(omitted.keys.sorted() == ["reasoning"])

        let cleared = try jsonBody(server.requests[1])
        #expect(cleared.keys.sorted() == ["format_guide"])
        #expect(cleared["format_guide"] is NSNull)

        let off = try jsonBody(server.requests[2])
        #expect(off.keys.sorted() == ["format_guide"])
        #expect(off["format_guide"] as? Bool == false)

        let on = try jsonBody(server.requests[3])
        #expect(on.keys.sorted() == ["format_guide"])
        #expect(on["format_guide"] as? Bool == true)
    }

    @Test("isEmpty: 서식 안내만 보내는 갱신(null 포함)은 비어 있지 않다")
    func isEmptyCountsFormatGuide() {
        #expect(AgentConfigUpdate().isEmpty)
        #expect(!AgentConfigUpdate.followCommonFormatGuide.isEmpty)
        #expect(!AgentConfigUpdate(formatGuide: false).isEmpty)
    }
}

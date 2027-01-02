import Foundation
import HejoCore
import Testing
@testable import HejoApp

struct StudioModelEvidenceDisplayTests {
    @Test func confirmedEvidenceIgnoresSettingsAndMissingEvidenceShowsUnknown() throws {
        let saved = StudioFixture.paseo("work")
        var job = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        job["model"] = "configured-model"
        job["reasoning"] = "high"
        job["execution"] = ["provider": "codex", "model": "observed-model",
                            "reasoning": NSNull(), "source": "primary_turn"] as [String: Any]
        job["usage"] = ["used": 83, "max": 100]
        job["usage_gauge"] = ["product": "codex", "remaining_percent": 65, "observed_at": "2026-01-01T00:10:00Z",
                              "resets_at": "2026-01-01T00:20:00Z"] as [String: Any]
        let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        let evidence = StudioModelEvidence(execution: decoded.execution, usageGauge: decoded.usageGauge)
        let current = StudioModelEvidenceText(evidence: evidence)
        #expect(current.execution == "주 실행에서 관측 · Codex · observed-model · 추론 미확인")
        #expect(current.usage == "Codex 잔여 한도 65% · 관측 2026-01-01T00:10:00Z · 초기화 2026-01-01T00:20:00Z")

        let failed = StudioModelEvidenceText(evidence: StudioModelEvidence())
        #expect(failed.execution == "실제 실행 제공자·모델·추론 미확인")
        #expect(failed.usage == "구독 잔여 한도 미확인")
    }
}

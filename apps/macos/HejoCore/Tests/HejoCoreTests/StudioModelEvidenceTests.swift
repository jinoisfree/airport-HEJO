import Foundation
import Testing
@testable import HejoCore

struct StudioModelEvidenceTests {
    private func exampleJob() throws -> [String: Any] {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        url.appendPathComponent("docs/api-examples/plugin/studio-jobs-post-status-flow.json")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let response = try #require(object["response"] as? [String: Any])
        return try #require(response["job"] as? [String: Any])
    }

    @Test func approvedStatusExampleRoundTripsModelEvidenceAndQuota() throws {
        let job = try exampleJob()
        let value = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(value.execution?.provider == "example" && value.execution?.model == "example-main")
        #expect(value.execution?.reasoning == "high" && value.execution?.source == "primary_turn")
        let gauge = try #require(value.usageGauge)
        #expect(gauge.product == "example" && gauge.remainingPercent == 65)
        let observed = try #require(Timestamp.date(from: "2026-01-01T00:10:00Z"))
        let resets = try #require(Timestamp.date(from: "2026-01-02T00:00:00Z"))
        #expect(gauge.canDisplay(at: observed))
        #expect(!gauge.canDisplay(at: observed.addingTimeInterval(-1)))
        #expect(gauge.canDisplay(at: observed.addingTimeInterval(300)))
        #expect(!gauge.canDisplay(at: observed.addingTimeInterval(301)))
        #expect(!gauge.canDisplay(at: resets))
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSDictionary)
        #expect(encoded == job as NSDictionary)
    }

    @Test func olderOrMalformedOptionalEvidenceLeavesTheJobReadable() throws {
        var job = try exampleJob()
        job.removeValue(forKey: "execution")
        job["usage_gauge"] = ["remaining_percent": "undetermined"]
        let value = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(value.jobID == "job_example_1")
        #expect(value.execution == nil && value.usageGauge == nil)
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        #expect(encoded["execution"] == nil && encoded["usage_gauge"] == nil)
    }

    @Test func missingReasoningRemainsNullAndDoesNotUseJobConfiguration() throws {
        var job = try exampleJob()
        job["reasoning"] = "configured"
        job["execution"] = ["provider": "example", "model": "example-main",
                            "source": "primary_turn", "reasoning": NSNull()] as [String: Any]
        let value = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(value.execution?.model == "example-main" && value.execution?.reasoning == nil)
        #expect(value.reasoning == "configured")
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        let execution = try #require(encoded["execution"] as? [String: Any])
        #expect(execution["reasoning"] is NSNull)
    }
}

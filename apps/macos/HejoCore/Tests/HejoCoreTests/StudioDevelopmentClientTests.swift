import Foundation
import Testing
@testable import HejoCore

@Suite("개발 작업 자료형(계약 개발 작업 문단)")
struct StudioDevelopmentClientTests {
    private func example(_ name: String) throws -> [String: Any] {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        let data = try Data(contentsOf: url.appendingPathComponent("docs/api-examples/plugin/\(name)"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("사용률은 검증된 쌍일 때만 비율이 된다")
    func usageFraction() {
        #expect(StudioDevUsage(used: 25, max: 100).fraction == 0.25)
        #expect(StudioDevUsage(used: 10, max: 100).fraction == 0.10)
        #expect(StudioDevUsage(used: 0, max: 0).fraction == nil)
        #expect(StudioDevUsage(used: 101, max: 100).fraction == nil)
        #expect(StudioDevUsage(used: -1, max: 100).fraction == nil)
    }

    @Test("응답 복원: 없는 값은 nil이고 다시 싣을 때 null을 유지한다")
    func jobRoundTrip() throws {
        let response = try #require(try example("studio-jobs-post-ok.json")["response"] as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: response)
        let box = try JSONDecoder().decode(StudioDevJobBox.self, from: data)
        #expect(box.job.usage == nil && box.job.session == nil && box.job.conflict == nil)
        #expect(box.job.can("message") && !box.job.can("prepare_push"))
        #expect(box.job.models.first?.reasoning.map(\.id) == ["medium"])
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(box)) as? NSDictionary)
        #expect(again == response as NSDictionary)
    }

    @Test("푸시 요청 본문에는 승인 여부 칸이 없다")
    func pushBodyHasNoApprovalFlag() throws {
        let body = try #require((try example("studio-jobs-push-post-ok.json")["request"] as? [String: Any])?["body"] as? [String: Any])
        #expect(Set(body.keys) == ["request_id", "job_id", "revision", "approval_id", "target", "remote", "branch", "commit", "base", "checks_sha256"])
    }

    @Test("목록 응답의 모델 목록은 없어도 복원된다")
    func listModelsOptional() throws {
        struct Items: Decodable { let items: [StudioDevJob]; let models: [StudioDevModel]? }
        #expect(try JSONDecoder().decode(Items.self, from: Data(#"{"items":[]}"#.utf8)).models == nil)
        let full = try JSONDecoder().decode(Items.self, from: Data(#"{"items":[],"models":[{"id":"m","label":"M","reasoning":[],"default_reasoning":null}]}"#.utf8))
        #expect(full.models?.first?.id == "m")
    }
}

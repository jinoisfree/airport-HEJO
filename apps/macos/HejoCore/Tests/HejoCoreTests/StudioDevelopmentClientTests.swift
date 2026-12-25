import Foundation
import Testing
import CryptoKit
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

    @Test("대화 모드 작업과 준비 상태가 복원되고 다시 싣을 때 같은 모양이다")
    func chatModeRoundTrip() throws {
        let response = try #require(try example("studio-jobs-post-list-chat.json")["response"] as? [String: Any])
        let items = try #require(response["items"] as? [[String: Any]])
        let job = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: items[0]))
        #expect(job.isChat && job.topicID == "topic_example_1" && job.models.isEmpty && job.model == nil)
        #expect(!job.can("prepare_push") && !job.can("compact"))
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? NSDictionary)
        #expect(again == items[0] as NSDictionary)
        let readiness = try JSONDecoder().decode(StudioDevReadiness.self,
            from: JSONSerialization.data(withJSONObject: try #require(response["readiness"])))
        #expect(!readiness.isReady && readiness.state == "paseo_missing" && readiness.guideURL == "https://paseo.sh/download")
        let none = try JSONDecoder().decode(StudioDevReadiness.self, from: Data(#"{"state":"ready","message":"m","guide_url":null}"#.utf8))
        #expect(none.isReady && none.guideURL == nil)
    }

    @Test("mode가 없는 이전 서버 응답은 개발 모드로 복원된다")
    func legacyJobIsDevelop() throws {
        var job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        job.removeValue(forKey: "mode"); job.removeValue(forKey: "topic_id")
        let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(decoded.mode == "develop" && !decoded.isChat && decoded.topicID == nil)
    }

    @Test("범위 승인 응답: 확정 범위와 세대가 복원되고 다시 싣을 때 같은 모양이다")
    func scopeRoundTrip() throws {
        let response = try #require(try example("studio-jobs-post-approve-scope.json")["response"] as? [String: Any])
        let box = try JSONDecoder().decode(StudioDevJobBox.self, from: JSONSerialization.data(withJSONObject: response))
        #expect(box.job.scope.isApproved && box.job.scope.files.count == 2 && box.job.access == "approve")
        #expect(!box.job.scope.awaitsApproval)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(box)) as? NSDictionary)
        #expect(again == response as NSDictionary)
    }

    @Test("access·scope가 없는 이전 서버 응답은 사용자 승인·범위 없음으로 복원된다")
    func legacyScope() throws {
        var job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        job.removeValue(forKey: "access"); job.removeValue(forKey: "scope")
        let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(decoded.access == "approve" && decoded.scope == .none)
    }

    @Test("Paseo 흐름 상태: flow·카드 타임라인이 복원되고 다시 싣을 때 같은 모양이다")
    func flowRoundTrip() throws {
        let response = try #require(try example("studio-jobs-post-status-flow.json")["response"] as? [String: Any])
        let status = try JSONDecoder().decode(StudioDevStatus.self, from: JSONSerialization.data(withJSONObject: response))
        let flow = try #require(status.job.flow)
        #expect(status.job.runtime == "paseo" && flow.contract == 12 && flow.awaitsStart && flow.start.choice == nil)
        #expect(status.timeline.first?.text == "엑셀 파일을 분석하는 도구를 만들어 줘" && status.timeline.last?.card?.kind == "mode-picker")
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(status)) as? NSDictionary)
        #expect(again == response as NSDictionary)
    }

    @Test("runtime이 없는 이전 서버 응답: develop은 isolated, chat은 nil이고 flow·questions는 비어 있다")
    func legacyRuntime() throws {
        var job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        for k in ["runtime", "flow", "flow_note", "questions"] { job.removeValue(forKey: k) }
        let dev = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(dev.runtime == "isolated" && dev.flow == nil && dev.questions.isEmpty && !dev.isPaseo)
        job["mode"] = "chat"
        let chat = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(chat.runtime == nil)
    }

    @Test("archived·tabs가 없는 이전 서버 응답은 nil이고 다시 싣을 때도 칸이 없다")
    func legacyArchiveAndTabs() throws {
        var job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        job.removeValue(forKey: "archived"); job.removeValue(forKey: "tabs")
        let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
        #expect(decoded.archived == nil && decoded.tabs == nil && !decoded.isArchived)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
        #expect(again == job as NSDictionary)
    }

    @Test("finished: 키가 없으면 거짓이고 다시 싣을 때도 칸이 없으며, true는 그대로 복원된다")
    func finishedJob() throws {
        var job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        for finished in [false, true] {
            if finished { job["finished"] = true } else { job.removeValue(forKey: "finished") }
            let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
            #expect(decoded.finished == finished)
            let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
            #expect(again == job as NSDictionary)
        }
    }

    @Test("보관·탭 응답: archived와 tabs가 복원되고 탭 조회에만 tab·tab_questions가 있다")
    func archiveAndTabs() throws {
        let archived = try #require(try example("studio-jobs-post-archive.json")["response"] as? [String: Any])
        let box = try JSONDecoder().decode(StudioDevJobBox.self, from: JSONSerialization.data(withJSONObject: archived))
        #expect(box.job.isArchived && box.job.tabs == [] && !box.job.can("message"))
        let response = try #require(try example("studio-jobs-post-status-tab.json")["response"] as? [String: Any])
        let status = try JSONDecoder().decode(StudioDevStatus.self, from: JSONSerialization.data(withJSONObject: response))
        #expect(status.tab == "ses_example_2" && status.tabQuestions == [])
        let tabs = try #require(status.job.tabs)
        #expect(tabs.map(\.id) == ["ses_example_1", "ses_example_2"] && tabs[0].main && !tabs[1].main)
        #expect(tabs[0].isRunning && !tabs[1].isRunning && tabs[1].pending == 0)
        let plain = try #require(try example("studio-jobs-post-status-flow.json")["response"] as? [String: Any])
        let main = try JSONDecoder().decode(StudioDevStatus.self, from: JSONSerialization.data(withJSONObject: plain))
        #expect(main.tab == nil && main.tabQuestions == nil)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(main)) as? NSDictionary)
        #expect(again == plain as NSDictionary)
    }

    @Test("seed 응답의 각 파일 해시가 본문과 같다")
    func seedHashes() throws {
        let response = try #require(try example("studio-jobs-post-seed.json")["response"] as? [String: Any])
        let seed = try JSONDecoder().decode(StudioDevSeed.self, from: JSONSerialization.data(withJSONObject: response))
        for file in seed.files {
            let hex = SHA256.hash(data: Data(file.content.utf8)).map { String(format: "%02x", $0) }.joined()
            #expect(hex == file.sha256)
        }
    }
}

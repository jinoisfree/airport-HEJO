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
        #expect(box.job.usage == nil && box.job.session == nil)
        #expect(box.job.can("message") && !box.job.can("prepare_push"))
        #expect(box.job.models.first?.reasoning.map(\.id) == ["medium"])
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(box)) as? NSDictionary)
        #expect(again == response as NSDictionary)
    }

    @Test("푸시 승인은 번호와 서명만 보내고, 응답이 없거나 5xx여도 다시 보내지 않는다")
    func approvalIsSentOnce() async throws {
        for outcome in [MockOutcome.failure(.timedOut), .failure(.networkConnectionLost), .json(502, "")] {
            let server = MockServer()
            server.stub(outcome)
            let client = PluginClient(transport: server.transport)
            await #expect(throws: HejoError.self) {
                try await client.approveStudioPush(approvalID: "apr_example_1",
                    consent: StudioConsentProof(device: "d", nonce: "n", expires: 1, signature: "s"))
            }
            #expect(server.requests.count == 1)
            #expect(server.requests.first?.bodyJSON == .object(["approval_id": .string("apr_example_1"), "consent": .object([
                "device": .string("d"), "nonce": .string("n"), "expires": .number(1), "signature": .string("s")])]))
        }
    }

    @Test("말로 지시한 푸시의 승인에만 그 글의 id를 싣는다")
    func approvalCarriesTheMessage() async throws {
        let server = MockServer()
        server.stub(.json(502, ""))
        let client = PluginClient(transport: server.transport)
        await #expect(throws: HejoError.self) {
            try await client.approveStudioPush(approvalID: "apr_example_1",
                consent: StudioConsentProof(device: "d", nonce: "n", expires: 1, signature: "s"), messageID: "msg_example_40")
        }
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.bodyJSON == .object(["approval_id": .string("apr_example_1"),
            "message_id": .string("msg_example_40"), "consent": .object([
                "device": .string("d"), "nonce": .string("n"), "expires": .number(1), "signature": .string("s")])]))
    }

    @Test("푸시 검토와 승인은 서버가 원격을 두 번 읽는 40초보다 오래 기다린다")
    func pushWaitsForRemoteReads() async throws {
        let late = ScheduleFakeTransport { _ in throw URLError(.timedOut) }
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("hermes_session_at=sample"), transport: late)
        let consent = StudioConsentProof(device: "d", nonce: "n", expires: 1, signature: "s")
        _ = try? await client.prepareStudioJobPush(requestID: "r", jobID: "j", revision: 0)
        _ = try? await client.approveStudioPush(approvalID: "apr_example_1", consent: consent)
        #expect(late.requests.count == 2 && late.requests.allSatisfy { $0.timeoutInterval > 40 })
    }

    @Test("기본값은 모델 목록을 새로 읽는 요청만 오래 기다린다")
    func defaultsWaitForModelList() async throws {
        let late = ScheduleFakeTransport { _ in throw URLError(.timedOut) }
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("hermes_session_at=sample"), transport: late)
        let worker = StudioDevWorker(provider: "claude", model: "model-example", thinking: "high")
        let current = StudioDevDefaults(values: .init(method: "solo", build: nil, plan: .init(model: "model-example", thinking: "high"),
                                                      implement: worker, review: worker), revision: 0)
        var values = current.values
        values.review = nil
        _ = try? await client.studioDefaults()
        _ = try? await client.studioDefaults(choices: true)
        _ = try? await client.changeStudioDefaults(from: current, to: values)
        #expect(late.requests.map(\.timeoutInterval) == [HTTPCore.requestTimeout, 60, 60])
    }

    @Test("푸시 결과의 모르는 state는 반영된 것으로 보지 않는다")
    func pushStateIsClosed() {
        for (state, pushed) in [("pushed", true), ("unknown", false), ("not_pushed", false), ("later", false)] {
            #expect(StudioDevPushState(state: state, commit: nil).isPushed == pushed)
        }
    }

    @Test("푸시 검토: 못 읽은 커밋과 모르는 이유 코드도 읽고 다시 싣을 때 null을 유지한다")
    func blockedPushRoundTrip() throws {
        let response = try #require(try example("studio-jobs-post-prepare-push-blocked.json")["response"] as? [String: Any])
        var push = try #require(response["push"] as? [String: Any])
        push["commit"] = NSNull(); push["base"] = NSNull()
        push["reasons"] = [["code": "someday", "title": "막혔어요.", "action": "기다리세요.", "say": NSNull()]]
        let decoded = try JSONDecoder().decode(StudioDevPush.self, from: JSONSerialization.data(withJSONObject: push))
        #expect(decoded.commit == nil && decoded.base == nil && decoded.approval == nil && decoded.expiresAt == nil)
        #expect(decoded.reasons.map(\.title) == ["막혔어요."] && decoded.reasons[0].say == nil)
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
        #expect(again == push as NSDictionary)
    }

    @Test("승인 거절(409)의 details.reasons를 푸시 검토의 이유와 같은 형식으로 읽는다")
    func staleReasons() throws {
        let response = try #require(try example("studio-approvals-post-stale.json")["response"])
        let error = HejoError.classify(status: 409, body: try JSONSerialization.data(withJSONObject: response))
        guard case .conflict(.other, let message) = error else { Issue.record("\(error)"); return }
        let reasons = try JSONDecoder().decode([StudioDevPushReason].self, from: JSONEncoder().encode(message.details["reasons"]))
        #expect(reasons.map(\.code) == ["remote_moved"] && reasons[0].title == "원격 main이 이 작업보다 앞서 있어요.")
        #expect(reasons[0].say?.isEmpty == false)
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

    @Test("이전 서버가 보내는 recommendation은 어떤 모양이어도 읽기를 막지 않고 다시 싣지 않는다")
    func legacyRecommendation() throws {
        let job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        let old: [String: Any] = ["method": "cross", "build": "single", "reason": "검증이 필요합니다.",
                                  "model": ["provider": "codex", "model": "model-example", "thinking": "medium"]]
        for value in [old, NSNull(), "cross"] as [Any] {
            let sent = job.merging(["recommendation": value]) { $1 }
            let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: sent))
            let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
            #expect(again == job as NSDictionary)
        }
    }

    @Test("개발 기본값 바꾸기: 달라진 항목만 싣고, 끈 검증은 null, 그대로인 검증은 키가 없다")
    func defaultsChangeBody() async throws {
        let response = try #require(try example("studio-defaults-get-ok.json")["response"])
        let stored = try JSONDecoder().decode(StudioDevDefaults.self, from: JSONSerialization.data(withJSONObject: response))
        let reviewer = StudioDevWorker(provider: "claude", model: "model-example", thinking: nil)
        var off = stored.values
        off.review = nil
        let withoutReview = StudioDevDefaults(values: off, revision: 4)
        var cross = off
        cross.method = "cross"; cross.build = "single"
        var plan = off
        plan.plan = .init(model: "model-example-2", thinking: "high")
        var on = off
        on.review = reviewer

        let cases: [(from: StudioDevDefaults, to: StudioDevDefaults.Values, body: String)] = [
            (stored, off, #"{"revision":0,"values":{"review":null}}"#),
            (withoutReview, plan, #"{"revision":4,"values":{"plan":{"model":"model-example-2","thinking":"high"}}}"#),
            (withoutReview, on, #"{"revision":4,"values":{"review":{"provider":"claude","model":"model-example","thinking":null}}}"#),
            (withoutReview, cross, #"{"revision":4,"values":{"method":"cross","build":"single"}}"#),
            (StudioDevDefaults(values: cross, revision: 5), off, #"{"revision":5,"values":{"method":"parallel","build":null}}"#),
        ]
        for (from, to, body) in cases {
            let server = MockServer()
            server.stub(.json(200, String(decoding: try JSONEncoder().encode(StudioDevDefaults(values: to, revision: from.revision + 1)),
                                          as: UTF8.self)))
            let client = PluginClient(transport: server.transport)
            let changed = try await client.changeStudioDefaults(from: from, to: to)
            #expect(changed.values == to && changed.revision == from.revision + 1)
            #expect(server.requests.first?.bodyJSON == (try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))))
        }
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

    @Test("finished·pushed: 키가 없으면 거짓이고 다시 싣을 때도 칸이 없으며, true는 그대로 복원된다", arguments: ["finished", "pushed"])
    func flagsPresentOnlyWhenTrue(key: String) throws {
        var job = try #require((try example("studio-jobs-post-ok.json")["response"] as? [String: Any])?["job"] as? [String: Any])
        for value in [false, true] {
            if value { job[key] = true } else { job.removeValue(forKey: key) }
            let decoded = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: job))
            #expect((key == "finished" ? decoded.finished : decoded.pushed) == value)
            #expect(!(key == "finished" ? decoded.pushed : decoded.finished))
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

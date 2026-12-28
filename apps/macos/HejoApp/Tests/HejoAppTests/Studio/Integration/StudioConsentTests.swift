import CryptoKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 부여·연결 변경의 기기 서명. 보내는 요청과 서명은 모두 모의 서버에서 잰다.
@MainActor struct StudioConsentTests {
    let keys = SoftwareConsentKeys(registered: true)
    let server = PetScriptedServer()

    private var publicKey: P256.Signing.PublicKey { get throws { try #require(try keys.publicKey()) } }
    private var deviceID: String { get throws { StudioDevice(try publicKey).id } }

    private func settings(signer: Bool = true) async -> (AgentSettingsModel, serverID: String) {
        let client = petPluginClient(server)
        let api = PluginSettingsAPI(plugin: { client }, hermesStatus: { nil })
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation(),
                                       studioSigner: signer ? StudioConsentSigner(keys: keys) : nil)
        await model.select("atlas")
        return (model, client.studioServerID)
    }

    private func reply(_ method: String, _ path: String, _ body: String) {
        server.override { $0.method == method && $0.path.hasSuffix(path) ? (200, body) : nil }
    }

    private func changes(_ path: String) -> [PetRecordedRequest] { server.changes.filter { $0.path.hasSuffix(path) } }

    @Test func grantIsSignedOnceWithTheShownValues() async throws {
        let item = try JSONDecoder().decode(StudioPackage.self, from: Data(#"""
        {"kind":"skill","name":"demo","version":"1.0.0","description":"","features":[],"dependencies":[],
         "service":"","scopes":[],"sha256":"","commit":""}
        """#.utf8))
        server.registerDevices([try deviceID])
        let (model, serverID) = await settings()
        // 서버(Python)의 지문 함수로 만든 고정 값.
        for (action, digest) in [
            "grant": "2e44b832e908d80abfece5250d3b1b1e0205c16fc736dbd69443e900751d9263",
            "update": "93c5f3963f80b48c79a7392e163e6e256703097b7cc7cca6d780f32a32c70dda",
            "rollback": "6306ca83ccd97d51d803270318a09aaecc48374029d3d3c4c5c4e5f02389e216",
            "revoke": "2490e1fe14df08b8a672a902ea48a56e9e1294fa5681a7d43ad02f0a4cd2cd37"
        ] {
            let items = action == "revoke" ? "" : #"{"kind":"skill","name":"demo","version":"1.0.0","previous":null}"#
            reply("PUT", "/agents/atlas/studio/grants", #"{"revision":1,"items":[\#(items)]}"#)
            let sent = changes("/studio/grants").count, signed = keys.signatures
            let result = try await model.confirmStudioGrant(profile: "atlas", serverID: serverID, package: item,
                                                            action: action, revision: 0, isCurrent: { true })
            #expect(result.revision == 1)
            #expect(changes("/studio/grants").count == sent + 1 && keys.signatures == signed + 1)
            let body = try #require(changes("/studio/grants").last?.json)
            #expect(body["action"] as? String == action)
            let consent = try #require(body["consent"] as? [String: Any])
            #expect(try ConsentFixtures.verifies(consent, digest: digest, key: publicKey))
        }
    }

    @Test func connectionAndDisconnectionAreSigned() async throws {
        server.registerDevices([try deviceID])
        let (model, serverID) = await settings()
        for (method, scopes, items, digest) in [
            ("PUT", ["read"] as [String]?, #"{"service":"calendar","scopes":["read"]}"#,
             "74c50723a874b565b6ce6b585f172f85a789ea4fca20205d0b42e5f7ba19e7eb"),
            ("DELETE", nil, "", "2f90a864b02e51f4ea5d042108571186b73613fab9848f6238b7601f1df6c0c2")
        ] {
            reply(method, "/agents/atlas/studio/connections", #"{"revision":3,"items":[\#(items)]}"#)
            _ = try await model.confirmStudioConnection(profile: "atlas", serverID: serverID, service: "calendar",
                                                        scopes: scopes, revision: 2, isCurrent: { true })
            let request = try #require(changes("/studio/connections").last)
            #expect(request.method == method)
            let consent = try #require(request.json?["consent"] as? [String: Any])
            #expect(try ConsentFixtures.verifies(consent, digest: digest, key: publicKey))
        }
        #expect(changes("/studio/connections").count == 2 && keys.signatures == 2)
    }

    /// 등록 전, 번호 응답에 이 Mac이 없음, 등록부가 넘침. 어느 쪽이든 서명도 변경 요청도 없다.
    @Test func nothingIsSignedOrSentUntilTheServerListsThisMac() async throws {
        let (model, serverID) = await settings()
        let before = server.changes.count
        func refused(_ expected: StudioEnrollment) async {
            await #expect(throws: StudioConsentError.notEnrolled(expected)) {
                try await model.confirmStudioConnection(profile: "atlas", serverID: serverID, service: "calendar",
                                                        scopes: nil, revision: 2, isCurrent: { true })
            }
        }
        server.registerDevices([])
        await refused(.notRegistered)
        server.registerDevices(ConsentFixtures.others(3))
        await refused(.notRegistered)
        server.registerDevices(ConsentFixtures.others(16) + [try deviceID])
        await refused(.tooManyDevices)
        #expect(keys.signatures == 0 && server.changes.count == before)
        // 등록이 확인되면 같은 단추로 보낸다.
        server.registerDevices(ConsentFixtures.others(15) + [try deviceID])
        reply("DELETE", "/agents/atlas/studio/connections", #"{"revision":3,"items":[]}"#)
        _ = try await model.confirmStudioConnection(profile: "atlas", serverID: serverID, service: "calendar",
                                                    scopes: nil, revision: 2, isCurrent: { true })
        #expect(keys.signatures == 1 && server.changes.count == before + 1)
        // 열쇠를 지우면 서버에 아직 등록돼 있어도 바로 서명하지 못한다.
        try await model.studioSigner?.removeKey()
        await refused(.notRegistered)
        #expect(keys.signatures == 1 && server.changes.count == before + 1)
    }

    @Test func withoutASignerNothingIsRequested() async throws {
        let (model, serverID) = await settings(signer: false)
        let before = server.requests.count
        await #expect(throws: StudioConsentError.unavailable) {
            try await model.confirmStudioConnection(profile: "atlas", serverID: serverID, service: "calendar",
                                                    scopes: nil, revision: 2, isCurrent: { true })
        }
        #expect(server.requests.count == before)
    }

    @Test func aChangedScreenOrServerStopsTheRequest() async throws {
        server.registerDevices([try deviceID])
        let (model, serverID) = await settings()
        let before = server.changes.count
        await #expect(throws: StudioConsentError.changed) {
            try await model.confirmStudioConnection(profile: "atlas", serverID: "different", service: "calendar",
                                                    scopes: nil, revision: 2, isCurrent: { true })
        }
        // 번호를 받는 사이 화면의 값이 바뀌었다.
        var checks = 0
        await #expect(throws: StudioConsentError.changed) {
            try await model.confirmStudioConnection(profile: "atlas", serverID: serverID, service: "calendar",
                                                    scopes: nil, revision: 2, isCurrent: { checks += 1; return checks == 1 })
        }
        #expect(server.changes.count == before)
    }
}

/// 푸시 검토와 승인. 응답은 계약 예시를 쓰고 보여 준 때만 지금으로 바꾼다.
@MainActor struct ServerPushReviewClientTests {
    let keys = SoftwareConsentKeys(registered: true)
    let server = PetScriptedServer()

    private var publicKey: P256.Signing.PublicKey { get throws { try #require(try keys.publicKey()) } }
    private var client: ServerPushReviewClient {
        ServerPushReviewClient(server: petPluginClient(server), signer: StudioConsentSigner(keys: keys))
    }

    private func approvals() -> [PetRecordedRequest] { server.requests.filter { $0.path.hasSuffix("/studio/approvals") } }

    /// 예시 검토를 서버에 걸고 검토한다. change로 승인 기록을, push로 나머지 푸시 내용을 바꾼다.
    private func review(shownAt: Date = Date(), example: String = "studio-jobs-post-prepare-push",
                        change: [String: Any] = [:], push extra: [String: Any] = [:],
                        devices: [String]? = nil) async throws -> StudioPushReview {
        var response = try ConsentFixtures.example(example).response
        var push = try #require(response["push"] as? [String: Any])
        if var approval = push["approval"] as? [String: Any] {
            approval["shown_at"] = Int(shownAt.timeIntervalSince1970)
            push["approval"] = approval.merging(change) { $1 }
        }
        response["push"] = push.merging(extra) { $1 }
        let body = try ConsentFixtures.text(response)
        server.override { $0.path.hasSuffix("/studio/jobs") ? (200, body) : nil }
        server.registerDevices(try devices ?? [StudioDevice(publicKey).id])
        let job = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: try #require(response["job"])))
        return try await client.prepare(requestID: "req_example_3", job: job)
    }

    private func answerApproval(_ example: String) throws {
        let (status, response) = try ConsentFixtures.example(example)
        let body = try ConsentFixtures.text(response)
        server.override { $0.path.hasSuffix("/studio/approvals") ? (status, body) : nil }
    }

    @Test func approvalSignsTheShownRecordAndIsSentOnce() async throws {
        let review = try await review()
        #expect(review.enrollment == .ready && keys.signatures == 0 && approvals().isEmpty)
        try answerApproval("studio-approvals-post-ok")
        let result = try await client.confirm(review)
        #expect(result.push.isPushed && result.job.completed)
        #expect(approvals().count == 1 && keys.signatures == 1)
        let body = try #require(approvals().first?.json)
        #expect(Set(body.keys) == ["approval_id", "consent"])
        let approval = try #require(review.push.approval)
        #expect(body["approval_id"] as? String == approval.approvalID)
        let digest = StudioConsent.digest(profile: "dev", operation: .push, body: .push(approval, messageID: nil))
        #expect(try ConsentFixtures.verifies(try #require(body["consent"] as? [String: Any]), digest: digest, key: publicKey))
    }

    @Test func onlyAnUnexpiredPushRecordOfThisServerIsSigned() async throws {
        let other = try await review(change: ["kind": "session"])
        let expired = try await review(shownAt: Date().addingTimeInterval(-24 * 60 * 60 - 1))
        let blocked = try await review(example: "studio-jobs-post-prepare-push-blocked")
        #expect(blocked.push.approval == nil && !blocked.push.reasons.isEmpty)
        let shown = try await review()
        let moved = StudioPushReview(job: shown.job, push: shown.push, enrollment: .ready, serverID: "different")
        let before = server.requests.count
        for (review, error) in [(other, PushConfirmError.notSent), (expired, .invalidated([])), (blocked, .notSent), (moved, .notSent)] {
            await #expect(throws: error) { try await client.confirm(review) }
        }
        #expect(keys.signatures == 0 && server.requests.count == before)
    }

    @Test func aRecordThatDiffersFromTheShownPushIsRefused() async throws {
        for change: [String: Any] in [["commit": String(repeating: "1", count: 40)], ["branch": "other"], ["remote": "other"],
                                      ["target": "public"], ["base": NSNull()], ["job_id": "job_example_9"],
                                      ["checks_sha256": String(repeating: "2", count: 64)]] {
            await #expect(throws: HejoError.self, "\(change)") { try await review(change: change) }
        }
    }

    @Test func reviewTellsWhetherThisMacCanApprove() async throws {
        let others = ConsentFixtures.others(17)
        #expect(try await review(devices: []).enrollment == .notRegistered)
        #expect(try await review(devices: Array(others.prefix(2))).enrollment == .notRegistered)
        #expect(try await review(devices: others).enrollment == .tooManyDevices)
        // 등록부에 모양이 틀린 파일이 섞여 넘치면 이유로만 알 수 있다.
        let full = ["code": "too_many_devices", "title": "t", "action": "a", "say": NSNull()] as [String: Any]
        #expect(try await review(push: ["reasons": [full]]).enrollment == .tooManyDevices)
        // 검토한 뒤 이 Mac의 등록이 사라졌으면 서명도 요청도 없다.
        let shown = try await review()
        server.registerDevices(Array(others.prefix(1)))
        await #expect(throws: PushConfirmError.notEnrolled(.notRegistered)) { try await client.confirm(shown) }
        #expect(keys.signatures == 0 && approvals().isEmpty)
    }

    @Test func failuresAreClassifiedWithoutASecondRequest() async throws {
        let reasons = try JSONDecoder().decode([StudioDevPushReason].self, from: Data(#"""
        [{"code":"remote_moved","title":"원격 main이 이 작업보다 앞서 있어요.",
          "action":"아래 문장을 이 개발의 Paseo 대화에 보내 최신 main에 맞추게 하세요.",
          "say":"원격 main이 앞서 있으니 최신 main에 맞추고 시험한 뒤 푸시 대상을 다시 보고해 줘."}]
        """#.utf8))
        for (example, expected) in [("studio-approvals-post-stale", PushConfirmError.invalidated(reasons)),
                                    ("studio-approvals-post-unsigned", .rejected(status: 403)),
                                    ("studio-approvals-post-error", .unknown)] {
            let review = try await review(), sent = approvals().count
            try answerApproval(example)
            await #expect(throws: expected) { try await client.confirm(review) }
            #expect(approvals().count == sent + 1)
        }
        // 다른 작업의 결과나 읽을 수 없는 응답은 결과 불명이다.
        var (_, wrong) = try ConsentFixtures.example("studio-approvals-post-ok")
        var job = try #require(wrong["job"] as? [String: Any])
        job["job_id"] = "job_example_9"
        wrong["job"] = job
        for body in [try ConsentFixtures.text(wrong), "{"] {
            let review = try await review(), sent = approvals().count
            server.override { $0.path.hasSuffix("/studio/approvals") ? (200, body) : nil }
            await #expect(throws: PushConfirmError.unknown) { try await client.confirm(review) }
            #expect(approvals().count == sent + 1)
        }
        // 번호를 받지 못하면 보내지 않은 것이다.
        let review = try await review(), sent = approvals().count, signed = keys.signatures
        server.override { $0.path.hasSuffix("/studio/consent") ? (503, "{}") : nil }
        await #expect(throws: PushConfirmError.notSent) { try await client.confirm(review) }
        #expect(approvals().count == sent && keys.signatures == signed)
    }

    @Test func aLostAnswerIsUnknownAndOnlyStatusIsRead() async throws {
        let review = try await review()
        let losing = LosingTransport(base: server)
        let plugin = PluginClient(baseURL: PetScriptedServer.baseURL,
                                  credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: losing)
        let client = ServerPushReviewClient(server: plugin, signer: StudioConsentSigner(keys: keys))
        await #expect(throws: PushConfirmError.unknown) { try await client.confirm(review) }
        #expect(approvals().count == 1 && keys.signatures == 1)
        let status = try ConsentFixtures.text(["job": try #require(try ConsentFixtures.example("studio-approvals-post-ok").response["job"]),
                                               "timeline": [String](), "changes": ["files": [String](), "commits": [String]()]])
        server.override { $0.path.hasSuffix("/studio/jobs") ? (200, status) : nil }
        #expect(try await client.status(jobID: review.job.jobID).completed)
        #expect(server.requests.last?.json?["command"] as? String == "status")
        #expect(approvals().count == 1 && keys.signatures == 1)
    }
}

/// 승인 요청은 서버에 닿지만 응답을 잃는다.
private struct LosingTransport: HTTPTransport {
    let base: PetScriptedServer
    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let response = try await base.send(request)
        if request.url?.path.hasSuffix("/studio/approvals") == true { throw URLError(.networkConnectionLost) }
        return response
    }
    func openStream(_ request: URLRequest) async throws -> HTTPStream { try await base.openStream(request) }
}

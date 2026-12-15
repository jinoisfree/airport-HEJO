import CryptoKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioPushReviewTests {
    @Test func failedCheckBlocksFinalButton() async {
        let server = FakePushServer()
        await server.configure(failingCheck: true)
        let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server))
        await model.prepare()
        #expect(model.phase == .ready)
        #expect(!model.canConfirm())
        #expect(model.blockers().contains { $0.contains("실패한 검사") && $0.contains("unit") })
        await model.confirm()
        #expect(await server.confirms.isEmpty)
    }

    @Test func conflictBlocksFinalButton() async {
        let server = FakePushServer()
        await server.configure(conflicts: ["같은 폴더를 다른 작업이 수정 중"])
        let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server))
        await model.prepare()
        #expect(!model.canConfirm())
        #expect(model.blockers().contains { $0.contains("같은 폴더") })
        await model.confirm()
        #expect(await server.confirms.isEmpty)
    }

    @Test func expiryBlocksAndRequiresPrepare() async {
        // 서버 대역과 모델이 같은 주입 시계를 쓴다. 실제 경과 시간(전체 병렬 실행의 부하)은 결과에 끼어들지 않는다.
        // 승인 만료 표기(ISO8601)는 소수 초를 버리므로 정수 초에서 시작한다.
        var clock = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let server = FakePushServer()
        await server.configure(expiresIn: 3600, now: clock)
        let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server), now: { clock })
        await model.prepare()
        #expect(model.canConfirm())
        #expect((29...30).contains(model.remaining()))
        clock += 31
        #expect(model.isExpired() && !model.canConfirm())
        #expect(model.blockers().contains { $0.contains("시간이 지났") })
        await model.confirm()
        #expect(await server.confirms.isEmpty)
        await model.prepare()
        #expect(model.push?.approvalID == "ap_2" && model.canConfirm())
        // 서버 만료가 30초보다 이르면 서버 값을 따른다(모델 자체 한도는 30초 뒤).
        await server.configure(expiresIn: 5, now: clock)
        await model.prepare()
        #expect(model.canConfirm() && model.remaining() == 5)
        #expect(model.canConfirm(at: clock + 4))
        clock += 6
        #expect(!model.canConfirm())
    }

    @Test func changedTargetInvalidatesApprovalAndReprepares() async {
        let server = FakePushServer()
        let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server))
        await model.prepare()
        await server.configure(changedTarget: true)
        await model.confirm()
        #expect(model.invalidated)
        #expect(model.notice?.contains("무효") == true)
        #expect(await server.executions == 0)
        #expect(await server.prepares == 2)
        #expect(model.phase == .ready && model.push?.approvalID == "ap_2")
        // 새 승인도 사용자가 버튼을 다시 눌러야만 보낸다.
        #expect(await server.confirms.count == 1)
        await server.configure(changedTarget: false)
        await model.confirm()
        #expect(model.phase == .pushed && !model.invalidated)
        #expect(await server.confirms.map(\.approval) == ["ap_1", "ap_2"])
    }

    @Test func labelsNeverContainRepositoryNames() async {
        let invented = "demo-tools-repo"
        for (target, label) in [("tool", "도구 저장소"), ("skill", "스킬 저장소"), ("public", "공개 저장소")] {
            let client = StaticPushClient(push: PushFixtures.push(target: target))
            let model = StudioPushReviewModel(job: PushFixtures.job(), client: client)
            await model.prepare()
            #expect(model.targetLabel == label)
            #expect(model.targetLabel?.contains(invented) == false)
            #expect(model.canConfirm())
        }
        let unknown = StudioPushReviewModel(job: PushFixtures.job(),
                                            client: StaticPushClient(push: PushFixtures.push(target: invented)))
        await unknown.prepare()
        #expect(unknown.targetLabel == nil && !unknown.canConfirm())
        let short = StudioPushReviewModel(job: PushFixtures.job(),
                                          client: StaticPushClient(push: PushFixtures.push(commit: "abc1234")))
        await short.prepare()
        #expect(!short.canConfirm())
    }

    // MARK: ServerPushReviewClient

    private func serverClient(_ transport: PushTransport, session: StudioConsentSession?) -> ServerPushReviewClient {
        ServerPushReviewClient(server: PluginClient(baseURL: URL(string: "https://example.com")!, transport: transport),
                               consent: { session })
    }

    @Test func serverClientRegistersFingerprintOnceAndSendsOnce() async throws {
        let transport = PushTransport()
        let server = PluginClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let session = StudioConsentSession(serverID: server.studioServerID)
        transport.session = session
        let client = serverClient(transport, session: session)
        let result = try await client.confirm(requestID: "req-1", job: PushFixtures.job(), push: PushFixtures.push())
        #expect(result.push.state == "pushed")
        #expect(transport.requests == 1)
        #expect(transport.consumed == [200, 403])
        #expect(transport.keys == ["approval_id", "base", "branch", "checks_sha256", "commit", "job_id", "remote",
                                   "request_id", "revision", "target"])
    }

    @Test func serverClientMapsOutcomesWithoutRetry() async throws {
        for (mode, expected) in [("lost", PushConfirmError.unknown), ("409", .invalidated), ("403", .rejected(status: 403)),
                                 ("500", .unknown), ("garbage", .unknown)] {
            let transport = PushTransport()
            transport.mode = mode
            let server = PluginClient(baseURL: URL(string: "https://example.com")!, transport: transport)
            let session = StudioConsentSession(serverID: server.studioServerID)
            transport.session = session
            do {
                _ = try await serverClient(transport, session: session)
                    .confirm(requestID: "req-1", job: PushFixtures.job(), push: PushFixtures.push())
                Issue.record("오류가 나야 함: \(mode)")
            } catch let error as PushConfirmError {
                #expect(error == expected)
            }
            #expect(transport.requests == 1)
        }
    }

    @Test func serverClientWithoutTrustedSessionSendsNothing() async throws {
        let transport = PushTransport()
        let other = StudioConsentSession(serverID: "different")
        let invalidPush = PushFixtures.push(commit: "abc")
        let matching = StudioConsentSession(serverID: PluginClient(baseURL: URL(string: "https://example.com")!,
                                                                   transport: transport).studioServerID)
        let cases: [(StudioConsentSession?, StudioDevPush)] = [(nil, PushFixtures.push()), (other, PushFixtures.push()),
                                                               (matching, invalidPush)]
        for (session, push) in cases {
            do {
                _ = try await serverClient(transport, session: session)
                    .confirm(requestID: "req-1", job: PushFixtures.job(), push: push)
                Issue.record("보내지 않아야 함")
            } catch let error as PushConfirmError {
                #expect(error == .notSent)
            }
        }
        #expect(transport.requests == 0)
    }
}

/// 항상 같은 준비 결과를 주는 클라이언트(표시 시험용).
private struct StaticPushClient: PushReviewClient {
    let push: StudioDevPush
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioDevPrepared { PushFixtures.prepared(push, job: job) }
    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) async throws -> StudioDevPushResult {
        PushFixtures.result("pushed", job: job)
    }
    func recheck(job: StudioDevJob) async throws -> StudioDevPushResult { PushFixtures.result("unknown", job: job) }
}

/// /studio/jobs/push만 받는 서버 대역. 본문으로 지문을 다시 계산해 신뢰 중계로 소비한다(서버와 같은 순서).
@MainActor
private final class PushTransport: HTTPTransport {
    var session: StudioConsentSession?
    var mode = "ok"
    var requests = 0
    var consumed = [Int]()
    var keys = [String]()

    nonisolated func send(_ request: URLRequest) async throws -> HTTPResponse { try await handle(request) }
    nonisolated func openStream(_ request: URLRequest) async throws -> HTTPStream { throw StudioConsentError.changed }

    private func handle(_ request: URLRequest) async throws -> HTTPResponse {
        guard request.httpMethod == "POST", request.url?.path.hasSuffix("/studio/jobs/push") == true,
              let data = request.httpBody,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return HTTPResponse(status: 404)
        }
        requests += 1
        keys = body.keys.sorted()
        if mode == "409" { return HTTPResponse(status: 409, body: Data(#"{"detail":"changed"}"#.utf8)) }
        if mode == "403" { return HTTPResponse(status: 403, body: Data(#"{"detail":"no consent"}"#.utf8)) }
        let canonical = try JSONSerialization.data(withJSONObject: ["profile": "atlas", "operation": "push", "body": body],
                                                   options: [.sortedKeys, .withoutEscapingSlashes])
        let digest = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        if let session {
            for _ in 0..<2 {
                let id = UUID().uuidString.lowercased()
                let frame = try JSONSerialization.data(withJSONObject: [
                    "version": 1, "id": id, "action": "consume-consent", "payload": ["sha256": digest]])
                let reply = try session.reply(to: frame, boundServerID: session.serverID)
                let decoded = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
                consumed.append(decoded?["status"] as? Int ?? 0)
            }
        }
        guard consumed.first == 200 else { return HTTPResponse(status: 403) }
        switch mode {
        case "lost": throw URLError(.networkConnectionLost)
        case "500": return HTTPResponse(status: 500)
        case "garbage": return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data("{".utf8))
        default:
            let result = PushFixtures.result("pushed", job: PushFixtures.job())
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"],
                                body: try JSONEncoder().encode(result))
        }
    }
}

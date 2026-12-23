// 질문 카드가 열린 대화에서 보내는 방식: 아티팩트 고치기는 새 전달로 가고, 그 밖의 글은 끼워 넣어 카드에 답한다. 모의 서버만 쓴다.
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("보내는 방식 · 열린 질문 카드")
struct ArtifactSendModeTests {
    /// `topic_a`는 진행 중이고, 결과물을 만든 직원(nova)이 질문 카드를 띄우고 기다린다.
    private func scene() async -> TerminalHarness {
        let harness = await TerminalHarness.make {
            ArtifactRoutes.install($0)
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
                Fixture.message("msg_a1", seq: 2, profile: "nova", text: "만드는 중", state: "streaming"),
            ])))
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.question("pnd_q", topic: "topic_a")])))
            $0.plugin("POST", "/topics/topic_a/messages", .created(Fixture.sendResult(
                message: Fixture.message("msg_new", topic: "topic_a", seq: 9, user: true, text: "더 짧게"),
                deliveries: [Fixture.delivery("dlv_new", message: "msg_new", profile: "nova", state: "running")])))
            $0.plugin("POST", "/pending/pnd_q/respond", .ok(
                #"{"id":"pnd_q","kind":"question","state":"resolved","answers":{"q1":"답","q2":"답"},"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        await harness.loadComposer()
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        #expect(model.isRunning)
        return harness
    }

    @Test("아티팩트 고치기는 방식을 보내지 않고 질문 카드를 그대로 둔다", arguments: [SendMode?.none, .queue, .steer])
    func reviseIsAlwaysANewDelivery(requested: SendMode?) async throws {
        let harness = await scene()
        defer { harness.cleanup() }
        let model = harness.model
        model.openArtifacts()
        model.artifacts.isVisible = true
        await model.artifacts.open("doc", version: nil)
        model.setDraftText("더 짧게")
        #expect(await model.sendDraft(mode: requested))

        let sent = harness.server.sent("POST", "/topics/topic_a/messages")
        #expect(sent.count == 1)
        let body = try #require(sent.first?.json)
        #expect(body["mode"] == nil)
        #expect(body["artifact_context"] != nil)
        #expect(body["to"] == .array([.string("nova")]))
        #expect(harness.server.sent("POST", "/pending/pnd_q/respond").isEmpty)
        #expect(model.pendingForSelectedTopic.count == 1)
    }

    @Test("채팅에서 그 직원에게 보낸 글은 끼워 넣고 질문 카드를 닫는다")
    func chatReplyAnswersTheQuestion() async throws {
        let harness = await scene()
        defer { harness.cleanup() }
        let model = harness.model
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        model.leaveArtifacts()
        model.setDraftText("@nova 둘 다 말고 분기별로")
        #expect(await model.sendDraft(mode: .queue))

        let body = try #require(harness.server.sent("POST", "/topics/topic_a/messages").first?.json)
        #expect(body["mode"] == .string("steer"))
        #expect(body["artifact_context"] == nil)
        #expect(harness.server.sent("POST", "/pending/pnd_q/respond").count == 1)
        #expect(model.pendingForSelectedTopic.isEmpty)
    }
}

// head-settings T-7(AC-13): 헤드에게 보낸 설정 글은 앱이 가로채지 않고 서버로 보낸다. 다른 직원 대화는 예전 그대로다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("헤드 대화의 설정 글(head-settings)")
struct HeadNaturalControlTests {
    /// 관제실과 일반 주제에 보내기를 받아 주는 서버. 헤드는 `default`, 일반 주제의 받는 직원은 `atlas`다.
    private func harness(head: Bool = true) async -> TerminalHarness {
        await TerminalHarness.make { server in
            if head { ControlRoomScene.install(server) }
            for topic in [ControlRoomScene.topicID, "topic_a"] {
                server.plugin("POST", "/topics/\(topic)/messages") { request in
                    let id = "msg_" + (request.json["client_message_id"]?.stringValue ?? "x")
                    return .created(Fixture.sendResult(
                        message: Fixture.message(id, topic: topic, seq: 9, user: true, text: "보낸 글"),
                        deliveries: [Fixture.delivery("dlv_\(id)", message: id, state: "queued")]))
                }
            }
        }
    }

    private func sentTexts(_ h: TerminalHarness, topic: String) -> [String] {
        h.server.sent("POST", "/topics/\(topic)/messages").compactMap { $0.json["text"]?.stringValue }
    }

    @Test("헤드에게 보낸 조회와 변경은 서버로 가고 앱 설정은 그대로다")
    func headGetsEverySettingSentence() async throws {
        let h = await harness()
        defer { h.cleanup() }
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        h.model.navigation.context = context
        #expect(await h.model.enterHead())
        #expect(await waitUntil { h.model.selectedTopic?.defaultRecipient?.profile == "default" })

        // 조회를 먼저 본다. 앱이 가로채면 다음의 변경 문장은 확인창을 띄워 시험이 멈추므로 여기서 끝낸다.
        for text in ["지금 테마 알려줘", "테마 다크로 바꿔줘"] {
            h.model.setDraftText(text)
            #expect(await h.model.sendDraft())
            try #require(sentTexts(h, topic: ControlRoomScene.topicID).last == text)
            #expect(h.model.notice == nil && h.model.draft.text.isEmpty)
        }
        #expect(context.store.theme == .system)
    }

    @Test("다른 직원에게 보낸 설정 글은 예전처럼 앱이 처리한다", arguments: [true, false])
    func otherAgentsAreUnchanged(hasHead: Bool) async {
        let h = await harness(head: hasHead)
        defer { h.cleanup() }
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        h.model.navigation.context = context
        if hasHead { #expect(await waitUntil { h.model.head?.isAssigned == true }) }
        #expect(h.model.selectedTopic?.defaultRecipient?.profile == "atlas")

        // 값이 이미 같은 변경은 확인창 없이 지금 값을 답한다.
        for text in ["지금 테마 알려줘", "테마 시스템으로 바꿔줘"] {
            h.model.setDraftText(text)
            #expect(await h.model.sendDraft())
            #expect(h.model.notice?.contains("시스템 따름") == true)
            #expect(h.model.draft.text.isEmpty)
        }
        #expect(sentTexts(h, topic: "topic_a").isEmpty)

        // 멘션으로 받는 직원을 정하면 앱이 처리하지 않는다.
        h.model.setDraftText("@atlas 지금 테마 알려줘")
        #expect(await h.model.sendDraft())
        #expect(sentTexts(h, topic: "topic_a").count == 1)
    }
}

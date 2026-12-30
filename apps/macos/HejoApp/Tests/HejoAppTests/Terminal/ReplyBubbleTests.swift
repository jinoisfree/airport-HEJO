import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct ReplyBubbleTests {
    @Test func singlePreludeCopiesItsTextAndEmptyReplyDoesNotWrite() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let model = h.model
        let clipboard = RecordingClipboard()
        model.clipboard = clipboard
        let activity = Fixture.activity("read", name: "read_file", state: "running", ended: nil)
        let json = EventJSON.activity(message: "msg_run", activity)
        let data = String(json.dropLast()) + #","prelude":{"index":0,"text":"확인할게요.","in_text":false}}"#
        h.server.emit("message.activity", id: "a", data: data)
        try #require(await waitUntil { model.messages.items.last?.preludes?.count == 1 })
        let message = try #require(model.messages.items.last)
        #expect(!AgentRowRules.showsCopyButton(for: message))
        await model.perform(.copyMessage(messageID: message.id))
        let feedback = MessageCopyFeedback()
        await feedback.copy(message, in: model, hold: .milliseconds(1))
        #expect(!feedback.copied)
        #expect(clipboard.copied.isEmpty)

        var selected: Int?
        func capture(_ index: Int?) -> EmptyView {
            selected = index
            return EmptyView()
        }
        let bubbles = AnswerBubbles(texts: model.replyBubbles.texts(for: message), isStreaming: true,
                                    artifacts: [], reveal: nil) { _, index, _ in capture(index) }
        _ = bubbles.body
        await model.perform(.copyMessage(messageID: message.id, bubbleIndex: selected))
        #expect(clipboard.copied == ["확인할게요."])
    }

    /// 조각과 활동을 한꺼번에 받아도 그린 횟수와 관계없이 짧은 말 두 개와 마지막 보고가 나뉜다.
    @Test func toolAndSkillSeparateBubblesInOneReply() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let model = h.model
        func delta(_ index: Int, _ text: String) {
            h.server.emit("message.delta", id: "d-\(index)", data:
                #"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(index),"text":"\#(text)"}"#)
        }
        func start(_ id: String, kind: String, prelude: String? = nil) {
            let activity = Fixture.activity(id, kind: kind, name: id, state: "running", ended: nil)
            var data = EventJSON.activity(message: "msg_run", activity)
            if let prelude { data = String(data.dropLast()) + #","prelude":\#(prelude)}"# }
            h.server.emit("message.activity", id: "a-\(id)", data: data)
        }
        func height(_ message: Message) -> CGFloat {
            let view = MessageRow(message: message, members: [], gate: "G1", model: model, reveal: AnswerRevealTracker())
            return ViewProbe.fittingHeight(of: view, width: 900)
        }
        func checkRow(_ message: Message) {
            #expect(model.replyBubbles.texts(for: message) == ["잠깐만요.", "확인할게요.", "결과입니다. 두 문장입니다."])
            var unobserved = message
            unobserved.id = "other"
            unobserved.preludes = nil
            // 같은 한 줄 길이 본문에 말풍선 두 개의 여백과 높이가 더 생겨야 한다.
            #expect(height(message) >= height(unobserved) + 60)
        }
        delta(0, "잠깐")
        delta(1, "만요.")
        start("read_file", kind: "tool", prelude: #"{"index":0,"text":"잠깐만요.","in_text":true}"#)
        delta(2, "확인할게요.")
        start("skill_view", kind: "skill", prelude: #"{"index":1,"text":"확인할게요.","in_text":true}"#)
        delta(3, "결과입니다.")
        start("thinking", kind: "thinking")
        delta(4, " 두 문장입니다.")
        let text = "잠깐만요.확인할게요.결과입니다. 두 문장입니다."
        try #require(await waitUntil { model.messages.items.last?.text == text })
        let streaming = try #require(model.messages.items.last)
        checkRow(streaming)
        #expect(ReplyBubbles().texts(for: streaming) == ["잠깐만요.", "확인할게요.", "결과입니다. 두 문장입니다."])

        let report = "결과입니다. 두 문장입니다."
        let base = Fixture.message("msg_run", seq: 2, text: report, delivery: "dlv_run", activities: [
            Fixture.activity("read_file", name: "read_file"), Fixture.activity("skill_view", kind: "skill", name: "skill_view"),
            Fixture.activity("thinking", kind: "thinking", name: "thinking"),
        ])
        let done = String(base.dropLast()) + #","preludes":[{"index":0,"text":"잠깐만요.","in_text":false},{"index":1,"text":"확인할게요.","in_text":false}]}"#
        h.server.emit("message.completed", id: "end", data: EventJSON.completed(
            message: done, delivery: Fixture.delivery("dlv_run", message: "msg_u1", state: "done", reply: "msg_run")))
        try #require(await waitUntil { model.messages.items.last?.state == .completed })
        let completed = try #require(model.messages.items.last)
        checkRow(completed)
        #expect(model.chatRows.count == 2)
        await model.perform(.copyMessage(messageID: completed.id))
        #expect((model.clipboard as? RecordingClipboard)?.copied == [report])
        await model.perform(.copyMessage(messageID: completed.id, bubbleIndex: 1))
        await model.perform(.copyMessage(messageID: completed.id, bubbleIndex: 2))
        #expect((model.clipboard as? RecordingClipboard)?.copied == [report, "확인할게요.", report])

        h.server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([done])))
        let generation = model.messages.generation
        await model.messagesLoader?.reload()
        try #require(await waitUntil { model.messages.generation > generation })
        let refreshed = try #require(model.messages.items.last)
        checkRow(refreshed)
        #expect(refreshed.text == report)
        #expect(ReplyBubbles().texts(for: refreshed) == ["잠깐만요.", "확인할게요.", report])
    }

    @Test func unstreamedPreludeAppearsOnceAndSurvivesReplay() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let activity = Fixture.activity("read", name: "read_file", state: "running", ended: nil)
        let json = EventJSON.activity(message: "msg_run", activity)
        let data = String(json.dropLast()) + #","prelude":{"index":0,"text":"확인할게요.","in_text":false}}"#
        for id in ["a", "b"] { h.server.emit("message.activity", id: id, data: data) }
        h.server.emit("message.delta", id: "delta", data:
            #"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":0,"text":"확인할게요. 보고"}"#)
        try #require(await waitUntil { h.model.messages.items.last?.text == "확인할게요. 보고" })
        let message = try #require(h.model.messages.items.last)
        #expect(ReplyBubbles().texts(for: message) == ["확인할게요.", "확인할게요. 보고"])
    }

    @Test func alreadyDrawnTextIsNotWaitingForAnotherFrame() {
        let tracker = AnswerRevealTracker()
        _ = tracker.frame("a", total: 240, phase: .streaming, reduceMotion: false, now: 0, sourceLength: 596)
        tracker.received("a", length: 596, now: 0.1)
        tracker.received("a", length: 994, now: 1.4)
        let later = tracker.frame("a", total: 400, phase: .streaming, reduceMotion: false, now: 1.41, sourceLength: 994)
        #expect(later.shown >= 240 && later.shown < 280)
    }

    @Test func customerChannelStaysTogether() async throws {
        let h = await TerminalHarness.make { server in
            runningScene(server)
            let topic = Fixture.customerTopic("topic_a", title: "고객 A", no: 1, source: "naver_talk")
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([topic], counts: Fixture.counts)))
        }
        defer { h.cleanup() }
        try #require(h.model.selectedTopic?.isCustomer == true)
        for (index, text) in ["안내", "입니다."].enumerated() {
            h.server.emit("message.delta", id: "d-\(index)", data:
                #"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(index),"text":"\#(text)"}"#)
            if index == 0 {
                let activity = Fixture.activity("a", name: "read_file", state: "running", ended: nil)
                h.server.emit("message.activity", id: "a", data: EventJSON.activity(message: "msg_run", activity))
            }
        }
        try #require(await waitUntil { h.model.messages.items.last?.text == "안내입니다." })
        let message = try #require(h.model.messages.items.last)
        #expect(h.model.replyBubbles.texts(for: message) == ["안내입니다."])
    }

    @Test func repeatedAndReplayedActivityCannotSplitAReport() {
        var bubbles = ReplyBubbles()
        var reply = Message(id: "m", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas",
                            deliveryID: "d", text: "", state: .streaming, createdAt: Fixture.ts)
        func delta(_ index: Int, _ text: String) {
            reply.text += text
            bubbles.received(.init(topicID: "t", messageID: "m", deliveryID: "d", authorProfile: "atlas", index: index, text: text))
        }
        func activity(_ id: String, _ state: ActivityState = .running) {
            let item = Activity(id: id, kind: .tool, name: "read_file", label: "읽기", state: state, startedAt: Fixture.ts)
            let data = MessageActivityData(topicID: "t", messageID: "m", deliveryID: "d", authorProfile: "atlas", activity: item)
            if bubbles.needsText(data) { bubbles.record(data, before: reply) }
            ActivityMerge.merging(item, into: &reply)
        }
        delta(0, "볼게요 👩‍💻")
        activity("a")
        activity("b")
        delta(1, "\n")
        activity("c")
        #expect(bubbles.texts(for: reply) == ["볼게요 👩‍💻"])
        delta(2, "결과")
        activity("a")
        activity("a", .done)
        activity("d", .failed)
        bubbles.reconnected()
        activity("e")
        delta(3, "입니다.\n\n두 번째 문단.")
        #expect(bubbles.texts(for: reply) == ["볼게요 👩‍💻", "\n결과입니다.\n\n두 번째 문단."])
        delta(4, "\n```swift\n")
        activity("f")
        delta(5, "let x = 1\n```")
        #expect(bubbles.texts(for: reply).count == 2)
        reply.state = .completed
        reply.text = "다시 작성한 보고입니다.\n\n문단이 여럿입니다."
        bubbles.completed(reply)
        #expect(bubbles.texts(for: reply) == [reply.text])
    }

    @Test func revealCountsAcrossBubblesAndKeepsArtifactInReport() {
        let report = "결론\n````hejo-artifact id=\"a\" type=\"document\" title=\"결과\"\n내용\n````\n끝"
        let reply = AnswerRevealParts(source: report, isStreaming: true, artifacts: [], earlier: ["**먼저**", "다음"])
        #expect(reply.total == 8)
        #expect(reply.visible(in: .init(shown: 2, solid: 2, alphas: [])).count == 1)
        #expect(reply.visible(in: .init(shown: 4, solid: 4, alphas: [])).count == 2)
        #expect(reply.visible(in: .all).count == 5)
        #expect(AnswerRevealParts(source: String(repeating: "글", count: 19_998), isStreaming: true,
                                  artifacts: [], earlier: ["앞말"]).isImmediate)
    }
}

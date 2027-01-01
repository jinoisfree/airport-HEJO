import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct ReplyBubbleTests {
    @Test(arguments: ["topic", "session", "stream"])
    func leavingConversationCancelsRepair(change: String) async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let loader = try #require(h.model.messagesLoader)
        let path = "/topics/topic_a/messages"
        let before = h.server.sent("GET", path).count
        let delta = MessageDeltaData(topicID: "topic_a", messageID: "msg_run", deliveryID: "dlv_run",
                                     authorProfile: "atlas", index: 3, text: "나")
        await loader.apply(.messageDelta(delta), topicID: "topic_a")
        // 첫 복구는 즉시 시작한다. 다음 조각이 예약한 3초 뒤 조회만 이탈 시 취소한다.
        try #require(await waitUntil { h.server.sent("GET", path).count == before + 1 })
        await loader.apply(.messageDelta(delta), topicID: "topic_a")
        // 재연결의 정상 목록 조회와 이전 연결의 복구 타이머를 구분한다.
        let reconnect = change == "stream" ? h.server.gate("GET", "/projects") : nil
        defer { reconnect?.open() }
        switch change {
        case "topic": h.model.selectTopic("topic_b")
        case "session": h.model.shutdown()
        default:
            h.server.endEventStream()
            try #require(await waitUntil { h.model.eventStream != .live })
        }
        try await Task.sleep(for: .milliseconds(3300))
        #expect(h.server.sent("GET", path).count == before + 1)
        if let reconnect {
            reconnect.open()
            try #require(await waitUntil { h.server.sent("GET", path).count == before + 2 })
        }
        // 화면 밖에도 로더를 참조하는 작업이 남아 있을 수 있다.
        #expect(await loader.state.hasLoadedInitialPage)
    }

    @Test func fourthBufferedOld() async throws {
        let h = await TerminalHarness.make { server in
            runningScene(server)
            server.plugin("GET","/health",.ok(Fixture.health(epoch:server.epoch,split:true)))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let before = h.server.sent("GET","/projects").count
        let gate = h.server.gate("GET","/projects")
        defer { gate.open() }
        h.server.endEventStream()
        try #require(await waitUntil(timeout:.seconds(6)) { h.server.sent("GET","/projects").count > before })
        let running = Fixture.delivery("dlv_run",message:"msg_u1",state:"running",reply:"msg_run")
        let old = Fixture.message("msg_run",seq:2,text:"",state:"streaming",delivery:"dlv_run")
        let reset = Fixture.message("msg_run",seq:4,text:"",state:"streaming",delivery:"dlv_run")
        let question = Fixture.message("b",seq:3,user:true,text:"다음 질문")
        let part = String(Fixture.message("p",seq:2,text:"옛글",delivery:"dlv_run").dropLast()) + #","reply_part":true}"#
        let current = Fixture.message("msg_run",seq:4,text:"새",state:"streaming",delivery:"dlv_run")
        func delta(_ n:Int,_ index:Int,_ text:String) {
            h.server.emit("message.delta",id:"aa-\(n)",data:#"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(index),"text":"\#(text)"}"#)
        }
        func created(_ n:Int,_ item:String) {
            h.server.emit("message.created",id:"aa-\(n)",data:#"{"topic_id":"topic_a","message":\#(item),"deliveries":[]}"#)
        }
        h.server.emit("message.completed",id:"aa-10",data:EventJSON.completed(topic:"topic_a",message:old,delivery:running))
        delta(11,0,"옛")
        delta(12,1,"글")
        created(13,question)
        h.server.emit("message.completed",id:"aa-14",data:EventJSON.completed(topic:"topic_a",message:reset,delivery:running))
        created(15,part)
        delta(16,0,"새")
        h.server.plugin("GET","/topics/topic_a/messages",.ok(Fixture.page([Fixture.message("msg_u1",seq:1,user:true,text:"처음 질문"),part,question,current])))
        gate.open()
        h.server.emit("message.activity",id:"aa-17",data:EventJSON.activity(message:"msg_run",Fixture.activity("barrier", name:"read_file",state:"running",ended:nil)))
        try #require(await waitUntil { h.model.messages.items.last?.activities.last?.id == "barrier" })
        print("BUFFER",h.model.messages.items.map(\.text))
        #expect(h.model.messages.items.last?.text == "새")
        delta(18,1,"답")
        h.server.emit("message.activity",id:"aa-19",data:EventJSON.activity(message:"msg_run",Fixture.activity("second", name:"read_file",state:"running",ended:nil)))
        try #require(await waitUntil { h.model.messages.items.last?.activities.last?.id == "second" })
        print("AFTER",h.model.messages.items.map(\.text))
        #expect(h.model.messages.items.last?.text == "새답")
        h.server.emit("message.completed",id:"aa-20",data:EventJSON.completed(topic:"topic_a",message:Fixture.message("msg_run",seq:4,text:"새답",delivery:"dlv_run"),delivery:Fixture.delivery("dlv_run",message:"msg_u1",state:"done",reply:"msg_run")))
        #expect(await waitUntil { h.model.messages.items.last?.text == "새답" })
    }

    @Test func reconnectOverlapKeepsRepeatedText() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let path = "/topics/topic_a/messages"
        let before = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        let current = Fixture.message("msg_run", seq: 4, text: "셋", state: "streaming", delivery: "dlv_run")
        h.server.plugin("GET", path, .ok(Fixture.page([current])))
        h.server.endEventStream()
        try #require(await waitUntil { h.server.sent("GET", path).count > before })
        let reset = Fixture.message("msg_run", seq: 4, text: "", state: "streaming", delivery: "dlv_run")
        let running = Fixture.delivery("dlv_run", message: "msg_u1", state: "running", reply: "msg_run")
        h.server.emit("message.completed", id: "aa-10", data: EventJSON.completed(topic: "topic_a", message: reset, delivery: running))
        func emit(_ index: Int) {
            h.server.emit("message.delta", id: "aa-\(11 + index)", data:
                #"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(index),"text":"셋"}"#)
        }
        emit(0)
        gate.open()
        emit(1)
        h.server.emit("message.activity", id: "aa-13", data: EventJSON.activity(message: "msg_run",
            Fixture.activity("barrier", name: "read_file", state: "running", ended: nil)))
        try #require(await waitUntil { h.model.messages.items.last?.activities.last?.id == "barrier" })
        #expect(h.model.messages.items.last?.text == "셋셋")
    }

    @Test func reconnectMidstreamUsesOneFreshPageForBurst() async throws {
        let path = "/topics/topic_a/messages"
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let before = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        func serve(_ text: String) {
            h.server.plugin("GET", path, .ok(Fixture.page([
                Fixture.message("msg_run", seq: 2, text: text, state: "streaming", delivery: "dlv_run")])))
        }
        serve("가가")
        h.server.endEventStream()
        try #require(await waitUntil { h.server.sent("GET", path).count > before })
        func emit(_ index: Int) {
            h.server.emit("message.delta", id: "aa-\(10 + index)", data:
                #"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(index),"text":"가"}"#)
        }
        // 첫 GET은 이미 두 글자 응답을 잡고 있다. 그 요청이 끝나기 전에 세 조각을 모두 보낸다.
        emit(1)
        emit(2)
        emit(3)
        serve("가가가가")
        gate.open()
        let refreshed = await waitUntil(timeout: .seconds(4)) { h.model.messages.items.last?.text == "가가가가" }
        #expect(refreshed)
        #expect(h.model.messages.generation == 2)
        #expect(h.server.sent("GET", path).count == before + 2)
    }

    @Test func missingSplitRefreshesOnce() async throws {
        let path = "/topics/topic_a/messages"
        let old = Fixture.message("msg_run", seq: 2, text: "앞", state: "streaming", delivery: "dlv_run")
        let h = await TerminalHarness.make { $0.plugin("GET", path, .ok(Fixture.page([old]))) }
        defer { h.cleanup() }
        let before = h.server.sent("GET", path).count
        let part = String(Fixture.message("p", seq: 2, text: "앞", delivery: "dlv_run").dropLast()) + #","reply_part":true}"#
        let later = Fixture.message("msg_run", seq: 4, text: "뒤뒤", state: "streaming", delivery: "dlv_run")
        h.server.plugin("GET", path, .ok(Fixture.page([part, later])))
        for i in 0..<2 {
            h.server.emit("message.created", id: "aa-\(i+10)", data:
                #"{"topic_id":"topic_a","message":\#(part),"deliveries":[]}"#)
        }
        for i in 0..<2 {
            h.server.emit("message.delta", id: "aa-\(i+12)", data:
                #"{"topic_id":"topic_a","message_id":"msg_run","delivery_id":"dlv_run","author_profile":"atlas","index":\#(i),"text":"뒤"}"#)
        }
        let synced = await waitUntil(timeout: .seconds(4)) { h.model.messages.items.map(\.text) == ["앞", "뒤뒤"] }
        #expect(synced)
        #expect(h.server.sent("GET", path).count == before + 1)
    }

    @Test func savedPartsStayInOrderAcrossReload() throws {
        let json = #"{"id":"p","topic_id":"t","seq":2,"author_kind":"agent","delivery_id":"d","author_profile":"atlas","state":"completed","reply_part":true,"text":"하나둘","preludes":[{"index":0,"text":"하나","in_text":true},{"index":1,"text":"둘","in_text":true}],"cleared":false,"created_at":""}"#
        let part = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        func user(_ text: String, _ seq: Int) -> Message {
            Message(id: text, topicID: "t", seq: seq, authorKind: .user, text: text, state: .completed, createdAt: "")
        }
        var final = Message(id: "r", topicID: "t", seq: 5, authorKind: .agent, authorProfile: "atlas", deliveryID: "d",
                            text: "끝", state: .completed, createdAt: "")
        final.preludes = try JSONDecoder().decode([MessagePrelude].self, from: Data(#"[{"index":0,"text":"셋","in_text":false}]"#.utf8))
        let page = [user("A", 1), part, user("B", 3), user("C", 4), final]
        let saved = try JSONDecoder().decode([Message].self, from: JSONEncoder().encode(page))
        #expect(saved.flatMap { ReplyBubbles().texts(for: $0) } == ["A", "하나", "둘", "B", "C", "셋", "끝"])
        #expect(!AnswerRatingModel.canRate(part))
        var tracker = ReplyReadTracker()
        tracker.observe(part, projectID: nil)
        #expect(!tracker.hasUnreadReply("t"))
        tracker.observe(final, projectID: nil)
        #expect(tracker.hasUnreadReply("t"))
    }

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

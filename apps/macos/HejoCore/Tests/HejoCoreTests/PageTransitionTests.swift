import Testing

@testable import HejoCore

@Suite("페이지 전환")
struct PageTransitionTests {
    @Test("취소된 첫 페이지가 늦게 도착해도 돌아왔을 때 첫 페이지를 다시 요청한다")
    func cancelledInitialPageCanBeLoadedAgain() async {
        let source = FakeList(count: 4, pageSize: 2)
        let loader = PageLoader<TestItem>(configuration: .init(pageSize: 2), fetch: source.fetch)
        source.gate(onRequest: 0)

        let opening = Task { await loader.loadInitial() }
        await source.waitForRequestCount(1)
        opening.cancel()
        source.release(request: 0)
        await opening.value

        let cancelled = await loader.state
        #expect(cancelled.items.isEmpty && !cancelled.hasLoadedInitialPage)
        #expect(cancelled.phase == .idle && cancelled.failure == nil && cancelled.generation == 0)

        source.replaceAll([5, 6])
        await loader.loadInitial()
        #expect(source.requests == [PageRequest(limit: 2), PageRequest(limit: 2)])
        #expect(await loader.state.items.map(\.id) == [5, 6])
    }

    @Test("늦은 복구가 떠난 주제를 바꾸지 않고 새 주제의 재전송한 완료는 한 번만 보인다")
    func lateRecoveryAfterTopicSwitch() async {
        let previous = "topic_old"
        let current = "topic_new"
        let source = FakeList(count: 4, pageSize: 2)
        source.gate(onRequest: 1)
        let reads = LockedBox(0)
        let oldReply = message("old_reply", topicID: previous, seq: 2, text: "앞부분", state: .streaming)
        let oldLoader = PageLoader<Message>(replyClock: ReplyReadClock(sleepUntil: { _ in })) { request in
            let initial = reads.withLock {
                $0 += 1
                return $0 == 1
            }
            _ = try await source.fetch(request)
            var row = oldReply
            if !initial { row.text = "앞부분과 늦은 본문" }
            return Page(items: [row], page: PageInfo(limit: 2))
        }
        await oldLoader.loadInitial()
        await oldLoader.apply(.messageDelta(.init(
            topicID: previous, messageID: oldReply.id, deliveryID: "dlv_old",
            authorProfile: "atlas", index: 1, text: "뒷부분")), topicID: previous)
        await source.waitForRequestCount(2)
        let recovery = await oldLoader.replyRefresh?.task

        await oldLoader.stopReplyRecovery()
        let question = message("new_question", topicID: current, seq: 1, text: "질문", authorKind: .user)
        let reply = message("new_reply", topicID: current, seq: 2, text: "", state: .streaming)
        let newLoader = PageLoader<Message> { _ in
            Page(items: [question, reply], page: PageInfo(limit: 2))
        }
        await newLoader.loadInitial()
        let answer = message(reply.id, topicID: current, seq: 2, text: "완료")
        let delivery = Delivery(id: "dlv_new", messageID: question.id, recipientProfile: "atlas",
                                topicSessionID: "session_new", state: .done, replyMessageID: answer.id)
        let completed = HejoEvent.messageCompleted(.init(topicID: current, message: answer, delivery: delivery))
        await newLoader.apply(completed, topicID: current)

        source.release(request: 1)
        await recovery?.value
        await newLoader.apply(completed, topicID: current)
        #expect(recovery != nil)
        #expect(await oldLoader.state.items == [oldReply])
        #expect(await newLoader.state.items == [question, answer])
        #expect(await oldLoader.replyRefresh == nil)
        #expect(reads.withLock { $0 } == 2)
    }

    private func message(
        _ id: String, topicID: String, seq: Int, text: String,
        state: MessageState = .completed, authorKind: AuthorKind = .agent
    ) -> Message {
        Message(id: id, topicID: topicID, seq: seq, authorKind: authorKind, authorProfile: "atlas",
                text: text, state: state, createdAt: "2026-01-01T00:00:00Z")
    }
}

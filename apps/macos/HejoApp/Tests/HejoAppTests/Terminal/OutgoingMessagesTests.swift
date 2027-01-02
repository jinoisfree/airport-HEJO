// 보내는 중인 글의 순수 규칙 시험(받아들임·실패, 자리, 화면용 id 유지, 치우기).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite struct OutgoingMessagesTests {
    private func user(_ id: String, _ seq: Int, text: String = "글", topic: String = "t") -> Message {
        Message(id: id, topicID: topic, seq: seq, authorKind: .user, text: text, state: .completed, createdAt: "")
    }

    private func answer(_ id: String, _ seq: Int, _ state: MessageState = .streaming) -> Message {
        Message(id: id, topicID: "t", seq: seq, authorKind: .agent, authorProfile: "mira", text: "답", state: state, createdAt: "")
    }

    private func typed(_ id: String, before: [String] = [], text: String = "글", topic: String = "t") -> OutgoingMessage {
        var snapshot = TopicDraft()
        snapshot.text = text
        return OutgoingMessage(id: id, topicID: topic, snapshot: snapshot, message: user(id, 0, text: text, topic: topic), before: before)
    }

    private func outgoing(_ items: OutgoingMessage...) -> OutgoingMessages {
        var outgoing = OutgoingMessages()
        for item in items { outgoing.add(item) }
        return outgoing
    }

    private func ids(_ outgoing: OutgoingMessages, _ items: [Message], topic: String = "t") -> [String] {
        outgoing.rows(topicID: topic, items: items).map(\.id)
    }

    // 규칙: 로컬 글이 없으면 서버 목록 그대로다.
    @Test func withoutLocalMessagesRowsMirrorServerList() {
        let items = [user("u1", 1), answer("a1", 2)]
        #expect(OutgoingMessages().rows(topicID: "t", items: items) == items.map { ChatRow(id: $0.id, message: $0, isLocal: false) })
        #expect(OutgoingMessages().rows(topicID: "t", items: []).isEmpty)
    }

    // 규칙: 받아들인 글은 목록에 들어올 때까지 로컬로 그리고, 들어온 뒤에도 화면용 id가 같고 한 줄이다. 치운 뒤에도 같다.
    @Test func acceptedMessageKeepsOneRowAndItsID() {
        var state = outgoing(typed("c1"))
        #expect(state.isSending(topicID: "t"))
        #expect(state.rows(topicID: "t", items: [user("u1", 1)]).last == ChatRow(id: "c1", message: user("c1", 0), isLocal: true))

        let saved = user("u2", 2)
        state.accept(id: "c1", as: saved)
        #expect(!state.isSending(topicID: "t") && !state.isSending(topicID: nil))
        #expect(state.rows(topicID: "t", items: [user("u1", 1)]).last == ChatRow(id: "c1", message: saved, isLocal: true))

        let items = [user("u1", 1), saved]
        let listed = [ChatRow(id: "u1", message: items[0], isLocal: false), ChatRow(id: "c1", message: saved, isLocal: false)]
        #expect(state.rows(topicID: "t", items: items) == listed)
        state.prune(topicID: "t", items: items, isLoaded: true)
        #expect(state.rows(topicID: "t", items: items) == listed)
    }

    // 규칙: 응답과 이벤트 가운데 무엇이 먼저 와도, 그 사이 목록에 들어가고 치워졌어도 두 번째는 아무것도 바꾸지 않는다.
    @Test func secondAcceptChangesNothing() {
        let saved = user("u1", 1)
        var state = outgoing(typed("c1"))
        state.accept(id: "c1", as: saved)
        let once = state
        state.accept(id: "c1", as: saved)
        #expect(state == once)
        state.prune(topicID: "t", items: [saved], isLoaded: true)
        let pruned = state
        state.accept(id: "c1", as: saved)
        #expect(state == pruned && ids(state, [saved]) == ["c1"])
    }

    // 규칙: 모르는 id(펫 답장·다른 기기의 글)는 무시한다.
    @Test func unknownIDIsIgnored() {
        var state = outgoing(typed("c1"))
        let before = state
        state.accept(id: "다른 id", as: user("u1", 1))
        #expect(state == before && ids(state, [user("u1", 1)]) == ["u1", "c1"])
        let failed = state.fail(id: "다른 id")
        #expect(failed == nil && state == before)
    }

    // 규칙: 받아들여진 글은 실패로 되돌리지 않는다(이벤트가 온 뒤의 시간 초과). 치운 뒤에도 같다.
    @Test func failAfterAcceptReturnsNil() {
        let saved = user("u1", 1)
        var state = outgoing(typed("c1"))
        state.accept(id: "c1", as: saved)
        let first = state.fail(id: "c1")
        #expect(first == nil && ids(state, []) == ["c1"])
        state.prune(topicID: "t", items: [saved], isLoaded: true)
        let second = state.fail(id: "c1")
        #expect(second == nil && ids(state, [saved]) == ["c1"])
    }

    // 규칙: 실패하면 그 글만 빠지고 초안이 돌아온다. 되돌린 뒤 늦게 온 이벤트는 서버 글 한 줄로만 보인다.
    @Test func failRemovesRowAndReturnsSnapshot() {
        var state = outgoing(typed("c1", text: "하나"), typed("c2", text: "둘"))
        let failed = state.fail(id: "c1")
        #expect(failed?.snapshot.text == "하나" && ids(state, []) == ["c2"])
        let again = state.fail(id: "c1")
        #expect(again == nil)
        state.accept(id: "c1", as: user("u1", 1))
        #expect(ids(state, [user("u1", 1)]) == ["u1", "c2"])
    }

    // 규칙: 같은 id를 다시 더하면 한 줄이고 새 내용으로 다시 보내는 중이다. 아직 빠지지 않은 글이면 자리도 지킨다.
    @Test func addingSameIDAgainReplacesIt() {
        var state = outgoing(typed("c1", text: "하나"), typed("c2"))
        state.add(typed("c1", text: "하나 다시"))
        #expect(ids(state, []) == ["c1", "c2"])
        #expect(state.rows(topicID: "t", items: []).first?.message.text == "하나 다시")

        _ = state.fail(id: "c1")
        state.add(typed("c1", text: "하나"))
        #expect(ids(state, []) == ["c2", "c1"])

        let saved = user("u1", 1)
        state.accept(id: "c1", as: saved)
        state.add(typed("c1", text: "또"))
        let failed = state.fail(id: "c2")
        #expect(failed != nil && state.isSending(topicID: "t"))
        #expect(ids(state, []) == ["c1"] && ids(state, [saved]) == ["c1"])
    }

    // 규칙: 연달아 보낸 글은 친 순서를 지킨다. 앞 글부터 하나씩 서버 글로 바뀌어도 순서와 id가 그대로다.
    @Test func consecutiveMessagesKeepTypedOrder() {
        var state = outgoing(typed("c1"), typed("c2"), typed("c3"))
        let expected = ["u1", "c1", "c2", "c3"]
        var items = [user("u1", 1)]
        #expect(ids(state, items) == expected)
        for (offset, id) in ["c1", "c2", "c3"].enumerated() {
            let saved = user("s\(offset)", offset + 2)
            state.accept(id: id, as: saved)
            #expect(ids(state, items) == expected)
            items.append(saved)
            #expect(ids(state, items) == expected)
            state.prune(topicID: "t", items: items, isLoaded: true)
            #expect(ids(state, items) == expected)
        }
    }

    // 규칙: 끼어든 글은 진행 중인 답 앞이다. 받아들인 뒤 답이 아직 옮겨지지 않았어도, 옮겨진 뒤에도 자리가 같다.
    @Test func steeredMessageStaysAboveAnswerThroughMove() {
        var state = outgoing(typed("c1", before: ["a1"]))
        let old = [user("u1", 1), answer("a1", 2)]
        let expected = ["u1", "c1", "a1"]
        #expect(ids(state, old) == expected)
        let saved = user("u2", 3)
        state.accept(id: "c1", as: saved)
        #expect(ids(state, old) == expected)
        #expect(ids(state, [user("u1", 1), answer("a1", 4)]) == expected)
        let moved = [user("u1", 1), saved, answer("a1", 4)]
        #expect(ids(state, moved) == expected)
        state.prune(topicID: "t", items: moved, isLoaded: true)
        #expect(ids(state, moved) == expected)
    }

    // 규칙: 두 번 끼어들면 첫 글, 둘째 글, 셋째 글, 답이다. 앞 글만 먼저 저장돼도 같다.
    @Test func twoSteeredMessagesStayAboveAnswer() {
        var state = outgoing(typed("c1", before: ["a1"]), typed("c2", before: ["a1"]))
        let expected = ["u1", "c1", "c2", "a1"]
        #expect(ids(state, [user("u1", 1), answer("a1", 2)]) == expected)
        let first = user("u2", 3)
        state.accept(id: "c1", as: first)
        #expect(ids(state, [user("u1", 1), answer("a1", 2)]) == expected)
        #expect(ids(state, [user("u1", 1), first, answer("a1", 4)]) == expected)
        state.accept(id: "c2", as: user("u3", 5))
        #expect(ids(state, [user("u1", 1), first, answer("a1", 4)]) == expected)
        #expect(ids(state, [user("u1", 1), first, user("u3", 5), answer("a1", 6)]) == expected)
    }

    // 규칙: 답이 여럿이면 가장 앞의 답 바로 앞이고 답끼리의 앞뒤는 그대로다. 목록에 없는 답은 보지 않는다.
    @Test func steeringSeveralAnswersKeepsTheirOrder() {
        let state = outgoing(typed("c1", before: ["a2", "없는 답", "a1"]))
        #expect(ids(state, [user("u1", 1), answer("a1", 2), answer("a2", 3)]) == ["u1", "c1", "a1", "a2"])
        #expect(ids(state, [user("u1", 1), answer("a2", 3)]) == ["u1", "c1", "a2"])
        #expect(ids(state, [user("u1", 1), answer("a3", 2)]) == ["u1", "a3", "c1"])
    }

    // 규칙: 답 뒤에 대기 글이 이미 있으면 서버처럼 답이 대기 글보다 아래로 간다. 저장된 뒤에도 순서가 같다.
    @Test func steeringPastQueuedMessageMatchesServerOrder() {
        var state = outgoing(typed("c1", before: ["a1"]))
        let expected = ["u1", "q1", "c1", "a1"]
        let old = [user("u1", 1), answer("a1", 2), user("q1", 3)]
        #expect(ids(state, old) == expected)
        let saved = user("u2", 4)
        state.accept(id: "c1", as: saved)
        #expect(ids(state, old) == expected)
        #expect(ids(state, [user("u1", 1), user("q1", 3), saved, answer("a1", 5)]) == expected)
    }

    // 규칙: 끼어든 글과 대기 글이 섞여도 친 순서다.
    @Test func mixedModesKeepTypedOrder() {
        let items = [user("u1", 1), answer("a1", 2)]
        #expect(ids(outgoing(typed("대기"), typed("끼움", before: ["a1"])), items) == ["u1", "대기", "끼움", "a1"])
        #expect(ids(outgoing(typed("끼움", before: ["a1"]), typed("대기")), items) == ["u1", "끼움", "a1", "대기"])
    }

    // 규칙: 보내는 사이 답이 끝나도 자리를 지키고, 서버가 답을 옮기지 않은 것이 확인되면 `seq` 자리로 한 번만 간다.
    @Test func answerFinishedWhileSending() {
        var state = outgoing(typed("c1", before: ["a1"]))
        let finished = [user("u1", 1), answer("a1", 2, .completed)]
        #expect(ids(state, finished) == ["u1", "c1", "a1"])
        // 끼어든 뒤에 끝난 답은 새 자리에서 끝난다.
        var steered = state
        steered.accept(id: "c1", as: user("u2", 3))
        #expect(ids(steered, [user("u1", 1), answer("a1", 4, .completed)]) == ["u1", "c1", "a1"])
        // 끼어들기 전에 끝난 답은 옮겨지지 않는다.
        let saved = user("u2", 3)
        state.accept(id: "c1", as: saved)
        #expect(ids(state, finished) == ["u1", "a1", "c1"])
        #expect(ids(state, finished + [saved]) == ["u1", "a1", "c1"])
    }

    // 규칙: 받아들인 글은 목록에 없는 동안 서버의 `seq` 자리에 놓인다(응답보다 직원 답이 먼저 붙은 경우).
    @Test func acceptedMessageUsesServerSeq() {
        var state = outgoing(typed("c1"), typed("c2"))
        state.accept(id: "c1", as: user("u2", 2))
        #expect(ids(state, [user("u1", 1), answer("a1", 3)]) == ["u1", "c1", "a1", "c2"])
    }

    @Test func acceptedMessageAndBothRepliesKeepServerOrderWhenThePageReturns() {
        var state = outgoing(typed("c1"))
        let old = user("u1", 1)
        let saved = user("u2", 2)
        let followup = Message(
            id: "background", topicID: "t", seq: 3, authorKind: .agent, authorProfile: "mira",
            text: "후속 답", state: .completed, createdAt: "", followUp: true
        )
        let ordinary = answer("ordinary", 4, .completed)

        state.accept(id: "c1", as: saved)
        #expect(ids(state, [old, ordinary]) == ["u1", "c1", "ordinary"])
        let refreshed = [old, saved, followup, ordinary]
        state.prune(topicID: "t", items: refreshed, isLoaded: true)
        state.accept(id: "c1", as: saved)
        #expect(ids(state, refreshed) == ["u1", "c1", "background", "ordinary"])
    }

    // 규칙: 다른 주제의 글은 보이지 않고, 보내는 중 판정도 주제별이다.
    @Test func topicsAreSeparate() {
        var state = outgoing(typed("c1"), typed("d1", topic: "other"))
        #expect(ids(state, []) == ["c1"] && ids(state, [], topic: "other") == ["d1"])
        state.accept(id: "c1", as: user("u1", 1))
        #expect(!state.isSending(topicID: "t") && state.isSending(topicID: "other") && state.isSending(topicID: nil))
    }

    // 규칙: 주제를 바꿔 목록이 비어 있는 동안에는 치우지 않는다. 다른 주제의 목록으로도 이 주제의 받아들인 글을 치우지 않는다.
    @Test func pruneWaitsForLoadedList() {
        let saved = user("u1", 1)
        var state = outgoing(typed("c1"))
        state.accept(id: "c1", as: saved)
        let accepted = state
        state.prune(topicID: "t", items: [], isLoaded: false)
        #expect(state == accepted)
        state.prune(topicID: "other", items: [user("o1", 1, topic: "other")], isLoaded: true)
        #expect(state == accepted)
        state.prune(topicID: "t", items: [], isLoaded: true)
        #expect(state == accepted)

        state.prune(topicID: "t", items: [saved], isLoaded: true)
        let listed = state
        state.prune(topicID: "t", items: [], isLoaded: false)
        #expect(state == listed && ids(state, [saved]) == ["c1"])
    }

    // 규칙: 보내는 중인 글은 치우지 않고, 치울 것이 없으면 값이 같다. 목록을 떠난 글의 대응은 남기지 않는다.
    @Test func pruneIsStableAndDropsOldAliases() {
        let saved = user("u1", 1)
        var state = outgoing(typed("c1"))
        let sending = state
        state.prune(topicID: "t", items: [saved], isLoaded: true)
        #expect(state == sending)
        state.accept(id: "c1", as: saved)
        state.prune(topicID: "t", items: [saved], isLoaded: true)
        let once = state
        state.prune(topicID: "t", items: [saved, answer("a1", 2)], isLoaded: true)
        #expect(state == once && state != OutgoingMessages())
        state.prune(topicID: "t", items: [user("u9", 9)], isLoaded: true)
        #expect(state == OutgoingMessages())
    }

    // 규칙: 불러온 목록보다 위쪽 페이지에 있을 글은 목록 맨 위에 끌어오지 않고 치운다. 바로 앞 번호면 이어 그린다.
    @Test func acceptedMessageAboveLoadedPageIsDropped() {
        var state = outgoing(typed("c1"))
        state.accept(id: "c1", as: user("u1", 1))
        #expect(ids(state, [answer("a1", 2)]) == ["c1", "a1"])
        let later = [user("u50", 50), answer("a50", 51)]
        #expect(ids(state, later) == ["u50", "a50"])
        state.prune(topicID: "t", items: later, isLoaded: true)
        #expect(state == OutgoingMessages())
    }

    // 규칙: 주제를 지우면 그 주제의 글과 대응만, 연결을 바꾸면 전부 버린다.
    @Test func forgetAndReset() {
        let saved = user("u1", 1)
        var state = outgoing(typed("c1"), typed("c2"), typed("d1", topic: "other"))
        state.accept(id: "c1", as: saved)
        state.forget(topicID: "t")
        #expect(state == outgoing(typed("d1", topic: "other")) && ids(state, [saved]) == ["u1"])
        state.reset()
        #expect(state == OutgoingMessages())
    }
}

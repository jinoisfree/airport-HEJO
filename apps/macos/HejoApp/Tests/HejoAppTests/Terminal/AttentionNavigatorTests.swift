// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import Testing
@testable import HejoApp

/// '내 답 필요 N' 이동 순서: HOLDING·PAGING 주제를 차례로, 끝에서 처음으로 순환.
@Suite struct AttentionNavigatorTests {
    private func approval(_ id: String, project: String, topic: String) -> Pending {
        .approval(ApprovalPending(
            id: id, projectID: project, topicID: topic, flightCode: "HJ001", profile: "atlas", deliveryID: "dlv_" + id,
            command: "ls", description: "", createdAt: "2026-01-01T00:00:00Z"))
    }

    private func question(_ id: String, project: String, topic: String) -> Pending {
        .question(QuestionPending(
            id: id, projectID: project, topicID: topic, flightCode: "HJ001", profile: "nova", deliveryID: "dlv_" + id,
            questions: [PendingQuestion(qid: "q1", question: "어느 쪽?")], createdAt: "2026-01-01T00:00:00Z"))
    }

    private var board: PendingBoard {
        PendingBoard(items: [
            approval("p1", project: "proj_a", topic: "top_2"),
            question("p2", project: "proj_a", topic: "top_1"),
            approval("p3", project: "proj_a", topic: "top_2"),
            approval("p4", project: "proj_b", topic: "top_9"),
        ])
    }

    // 규칙: 이동 대상은 주제별로 한 번, 대기 목록에서 처음 나온 순서이고 개수는 '내 답 필요 N'과 같다.
    @Test func targetsFollowPendingOrderOncePerTopic() {
        let targets = AttentionNavigator.targets(from: board)
        #expect(targets == [
            AttentionTarget(projectID: "proj_a", topicID: "top_2"),
            AttentionTarget(projectID: "proj_a", topicID: "top_1"),
            AttentionTarget(projectID: "proj_b", topicID: "top_9"),
        ])
        #expect(targets.count == board.needsAnswerCount)
    }

    // 규칙: 누를 때마다 다음 주제로 가고, 마지막에서 누르면 첫 주제로 돌아온다.
    @Test func nextAdvancesAndWrapsAround() {
        let targets = AttentionNavigator.targets(from: board)
        #expect(AttentionNavigator.next(after: nil, in: targets)?.topicID == "top_2")
        #expect(AttentionNavigator.next(after: "top_2", in: targets)?.topicID == "top_1")
        #expect(AttentionNavigator.next(after: "top_1", in: targets)?.topicID == "top_9")
        #expect(AttentionNavigator.next(after: "top_9", in: targets)?.topicID == "top_2")
    }

    // 규칙: 지금 보는 주제가 대상이 아니면 첫 대상으로 간다. 프로젝트도 함께 알려 준다.
    @Test func currentTopicNotInTargetsGoesToFirst() {
        let targets = AttentionNavigator.targets(from: board)
        let next = AttentionNavigator.next(after: "top_unrelated", in: targets)
        #expect(next == AttentionTarget(projectID: "proj_a", topicID: "top_2"))
    }

    // 규칙: 대기 항목이 없으면 이동하지 않고, 하나뿐이면 같은 주제에 머문다.
    @Test func emptyAndSingleTarget() {
        #expect(AttentionNavigator.next(after: "top_1", in: []) == nil)
        let single = [AttentionTarget(projectID: "proj_a", topicID: "top_1")]
        #expect(AttentionNavigator.next(after: "top_1", in: single)?.topicID == "top_1")
        #expect(AttentionNavigator.targets(from: PendingBoard()).isEmpty)
    }

    // T-A1(hejo-v1-4 AC-10): 대기 항목의 주제들 다음에 카드 대기 주제들. 카드 대기 주제는 CardTopic의 프로젝트로 간다.
    @Test func t_a1_cardTopicsFollowPendingTopicsAndUseCardProject() {
        let mixed = PendingBoard(
            items: [approval("p1", project: "P1", topic: "A")],
            cardTopics: [CardTopic(projectID: "P2", topicID: "B", createdAt: "2026-01-01T00:00:00Z")])
        let targets = AttentionNavigator.targets(from: mixed)
        #expect(targets == [AttentionTarget(projectID: "P1", topicID: "A"), AttentionTarget(projectID: "P2", topicID: "B")])
        #expect(AttentionNavigator.next(after: nil, in: targets)?.topicID == "A")
        #expect(AttentionNavigator.next(after: "A", in: targets)?.topicID == "B")
        #expect(AttentionNavigator.next(after: "B", in: targets)?.topicID == "A")

        let cardsOnly = PendingBoard(cardTopics: [CardTopic(projectID: "P2", topicID: "B", createdAt: "2026-01-01T00:00:00Z")])
        #expect(AttentionNavigator.targets(from: cardsOnly) == [AttentionTarget(projectID: "P2", topicID: "B")])
    }

    // 규칙(d7a1a6d8 REQ-02 AC-01·02): 헤드가 넘긴 일의 대기는 원래 주제와 그 프로젝트가 대상이고 한 번만 센다. 직접 쓴 글의 대기는 직원 주제 그대로다.
    @Test func delegatedPendingTargetsTheOriginTopicOnce() {
        func delegated(_ id: String, topic: String) -> Pending {
            guard case .approval(var item) = approval(id, project: "proj_a", topic: topic) else { fatalError("허락이 아니다") }
            item.origin = PendingOrigin(topicID: "top_head", projectID: "proj_head", messageID: "msg_1")
            return .approval(item)
        }
        let board = PendingBoard(items: [
            delegated("p1", topic: "top_1"), approval("p2", project: "proj_a", topic: "top_1"), delegated("p3", topic: "top_2"),
        ])
        let targets = AttentionNavigator.targets(from: board)
        #expect(targets == [
            AttentionTarget(projectID: "proj_head", topicID: "top_head"), AttentionTarget(projectID: "proj_a", topicID: "top_1"),
        ])
        #expect(targets.count == board.needsAnswerCount)
    }

    // 규칙: 응답으로 대기가 풀리면 그 주제는 이동 대상에서 빠진다.
    @Test func resolvedTopicLeavesTheCycle() {
        var board = board
        board.remove(pendingID: "p2")
        #expect(AttentionNavigator.targets(from: board).map(\.topicID) == ["top_2", "top_9"])
    }
}

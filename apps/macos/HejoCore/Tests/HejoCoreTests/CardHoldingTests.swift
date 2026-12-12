// hejo-v1-4: 고객 카드 승인 대기 주제를 '내 답 필요 N'에 센다(인계서 8절 T-C1~C3, 계약 6절 `GET /pending`·8절 파생 규칙).
import Foundation
import Testing
@testable import HejoCore

@Suite("고객 카드 대기(card_topics)")
struct CardHoldingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func approval(_ id: String, project: String = "proj_1", topic: String) -> Pending {
        .approval(ApprovalPending(
            id: id, projectID: project, topicID: topic, flightCode: "HJ001", profile: "atlas", deliveryID: "dlv_" + id,
            command: "ls", description: "x", createdAt: "2026-01-01T00:05:00Z"))
    }

    private func topic(
        _ id: String, project: String = "proj_1", status: TopicStatus, archived: Bool = false, pendingCount: Int = 0,
        createdAt: String
    ) -> Topic {
        Topic(id: id, projectID: project, title: id, flightNo: 1, flightCode: "HJ001", status: status, archived: archived,
              pendingCount: pendingCount, createdAt: createdAt, updatedAt: "2026-01-03T00:00:00Z")
    }

    private func updated(_ topic: Topic) -> HejoEvent {
        .topicUpdated(TopicUpdatedData(topic: topic, previousStatus: .departed, reason: .status, takeoff: false))
    }

    private let early = "2026-01-01T00:00:00Z"
    private let late = "2026-01-02T00:00:00Z"

    // T-C1(AC-12): `card_topics` 디코드. 순서·createdAt 유지, 키가 없으면 [], 예시의 수.
    @Test("T-C1 card_topics를 순서대로 읽고, 키가 없으면 []로 읽는다")
    func t_c1_decodesCardTopicsAndDefaultsToEmpty() throws {
        let list = try decode(PendingList.self, """
        {"items":[],"count":0,"truncated":false,"card_topics":[
          {"project_id":"proj_2","topic_id":"topic_b","created_at":"2026-01-02T00:00:00Z"},
          {"project_id":"proj_1","topic_id":"topic_a","created_at":"2026-01-01T00:00:00Z"}]}
        """)
        #expect(list.cardTopics == [
            CardTopic(projectID: "proj_2", topicID: "topic_b", createdAt: "2026-01-02T00:00:00Z"),
            CardTopic(projectID: "proj_1", topicID: "topic_a", createdAt: "2026-01-01T00:00:00Z"),
        ])

        let old = try decode(PendingList.self, #"{"items":[],"count":0,"truncated":false}"#)
        #expect(old.cardTopics == [])
        #expect(PendingBoard(list: old).cardTopics == [])

        let example = try ExampleFiles.load("plugin", "pending-list-ok.json")
        let fromExample = try JSONDecoder().decode(PendingList.self, from: JSONEncoder().encode(example.response))
        guard case .array(let expected)? = example.response["card_topics"] else {
            Issue.record("예시에 card_topics 배열이 없다")
            return
        }
        #expect(fromExample.cardTopics.count == expected.count)
        #expect(fromExample.cardTopics.count == 1)
    }

    // T-C2(AC-10): 대기 항목의 주제들 다음에 카드 대기 주제들, 중복 없이.
    @Test("T-C2 대기 항목 주제 A + 카드 대기 [A, B] → [A, B], N = 2")
    func t_c2_unionOfPendingAndCardTopics() {
        let board = PendingBoard(items: [approval("a1", topic: "topic_a")], cardTopics: [
            CardTopic(projectID: "proj_1", topicID: "topic_a", createdAt: early),
            CardTopic(projectID: "proj_2", topicID: "topic_b", createdAt: late),
        ])
        #expect(board.topicIDsNeedingAnswer == ["topic_a", "topic_b"])
        #expect(board.needsAnswerCount == 2)
    }

    // T-C3(AC-11) (가)~(마): topic.updated로 넣고 뺀다.
    @Test("T-C3 가~마 topic.updated로 카드 대기 목록을 넣고 뺀다")
    func t_c3_topicUpdatedAddsAndRemoves() {
        var board = PendingBoard()
        // (가) 보관 안 됨·HOLDING·pendingCount 0 → 들어간다. 같은 이벤트를 다시 넣어도 하나.
        let holding = updated(topic("topic_a", status: .holding, createdAt: early))
        board.apply(holding)
        board.apply(holding)
        #expect(board.cardTopics == [CardTopic(projectID: "proj_1", topicID: "topic_a", createdAt: early)])
        #expect(board.needsAnswerCount == 1)

        // (나) 같은 주제 BOARDING → 빠진다.
        board.apply(updated(topic("topic_a", status: .boarding, createdAt: early)))
        #expect(board.cardTopics.isEmpty && board.needsAnswerCount == 0)

        // (다) HOLDING·pendingCount 1 → 들어가지 않는다. 있었으면 빠진다.
        board.apply(updated(topic("topic_a", status: .holding, pendingCount: 1, createdAt: early)))
        #expect(board.cardTopics.isEmpty)
        board.apply(holding)
        #expect(board.cardTopics.count == 1)
        board.apply(updated(topic("topic_a", status: .holding, pendingCount: 1, createdAt: early)))
        #expect(board.cardTopics.isEmpty)

        // (라) 보관됨·HOLDING·pendingCount 0 → 빠진다.
        board.apply(holding)
        board.apply(updated(topic("topic_a", status: .holding, archived: true, createdAt: early)))
        #expect(board.cardTopics.isEmpty)

        // (마) PAGING·DEPARTED → 빠진다.
        for status in [TopicStatus.paging, .departed] {
            board.apply(holding)
            #expect(board.cardTopics.count == 1)
            board.apply(updated(topic("topic_a", status: status, createdAt: early)))
            #expect(board.cardTopics.isEmpty, "\(status)")
        }
    }

    // T-C3 (바)·(사): 도착 순서와 무관하게 (createdAt, topicID) 순서이고, 재연결 전후가 같다.
    @Test("T-C3 바·사 넣는 자리는 주제 created_at·id 순서이고 GET /pending으로 만든 보드와 같다")
    func t_c3_insertionOrderMatchesServerOrder() {
        var board = PendingBoard()
        // (바) B의 이벤트가 먼저, A(이른 created_at)의 이벤트가 나중.
        board.apply(updated(topic("topic_b", project: "proj_2", status: .holding, createdAt: late)))
        board.apply(updated(topic("topic_a", status: .holding, createdAt: early)))
        #expect(board.cardTopics.map(\.topicID) == ["topic_a", "topic_b"])
        // 이미 [A, B]일 때 A가 다시 와도 [A, B].
        board.apply(updated(topic("topic_a", status: .holding, createdAt: early)))
        #expect(board.cardTopics.map(\.topicID) == ["topic_a", "topic_b"])

        // created_at이 같으면 topicID 오름차순.
        var tie = PendingBoard()
        tie.apply(updated(topic("topic_y", status: .holding, createdAt: early)))
        tie.apply(updated(topic("topic_x", status: .holding, createdAt: early)))
        #expect(tie.cardTopics.map(\.topicID) == ["topic_x", "topic_y"])

        // (사) 재연결 전후 일치: 서버 순서 [A, B]의 PendingList에서 만든 보드와 같다.
        let list = PendingList(items: [], cardTopics: [
            CardTopic(projectID: "proj_1", topicID: "topic_a", createdAt: early),
            CardTopic(projectID: "proj_2", topicID: "topic_b", createdAt: late),
        ])
        let reloaded = PendingBoard(list: list)
        #expect(board.topicIDsNeedingAnswer == reloaded.topicIDsNeedingAnswer)
        #expect(board.cardTopics == reloaded.cardTopics)
    }
}

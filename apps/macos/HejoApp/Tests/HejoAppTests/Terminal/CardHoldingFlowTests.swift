// hejo-v1-4 T-A3(AC-10·11): 고객 카드 대기 주제가 '내 답 필요 N'에 들어오고, topic.updated로 이어 가며,
// 다시 연결해 GET /pending으로 받은 목록과 순서가 같다. 모의 서버만 쓴다(실제 키체인·`~/.hermes`를 쓰지 않는다).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 시험이 바꿀 수 있는 `GET /pending` 응답 본문.
private final class PendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var body: String
    init(_ body: String) { self.body = body }
    var value: String {
        get { lock.withLock { body } }
        set { lock.withLock { body = newValue } }
    }
}

private enum CardFixture {
    static let early = "2025-12-31T00:00:00Z"

    static func card(_ topic: String, project: String, createdAt: String = Fixture.ts) -> String {
        #"{"project_id":"\#(project)","topic_id":"\#(topic)","created_at":"\#(createdAt)"}"#
    }

    static func pending(cards: [String]) -> String {
        #"{"items":[],"count":0,"truncated":false,"card_topics":[\#(cards.joined(separator: ","))]}"#
    }

    /// `topic.updated`의 data. 주제 JSON은 `Fixture.topic`이고 `created_at`만 바꾼다(`pending_count`는 0).
    static func updated(_ id: String, project: String, title: String, no: Int, status: String, createdAt: String = Fixture.ts) -> String {
        let topic = Fixture.topic(id, project: project, title: title, no: no, status: status)
            .replacingOccurrences(of: #""created_at":"\#(Fixture.ts)""#, with: #""created_at":"\#(createdAt)""#)
        return #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#
    }
}

@MainActor
@Suite struct CardHoldingFlowTests {
    @Test func t_a3_cardTopicsCountJumpFollowEventsAndMatchReload() async {
        let reply = PendingReply(CardFixture.pending(cards: [CardFixture.card("topic_z", project: "proj_b")]))
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/pending") { _ in .ok(reply.value) }
            server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
            server.plugin("GET", "/projects/proj_b", .ok(Fixture.project(
                "proj_b", "가계부 자동화", lead: nil, members: [Fixture.member("nova", "Nova", role: "researcher")])))
        }
        defer { h.cleanup() }
        let m = h.model

        // GET /pending의 card_topics 하나 → N = 1, 누르면 그 프로젝트·주제로 간다.
        #expect(await waitUntil { m.attentionCount == 1 })
        #expect(m.petSnapshot.cardTopicIDs == ["topic_z"])
        #expect(m.petSnapshot.attentionCount == 1)
        #expect(PetSignals(m.petSnapshot).asked == false)
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        m.navigation.context = context
        m.openHeadMemory()  // 설정의 기록부 탭이 채팅을 덮고 있어도 '내 답 필요'는 설정을 닫고 그 주제를 보인다(head-control-room)
        #expect(m.navigation.showingSettings && context.navigation.selected == .headMemory)
        m.jumpToNextAttention()
        #expect(m.selectedProjectID == "proj_b" && m.selectedTopicID == "topic_z")
        #expect(!m.navigation.showingSettings)
        #expect(m.presentation.pendingFocusTopicID == "topic_z")  // 읽던 자리가 아니라 카드가 있는 맨 아래를 보인다
        m.presentation.pendingFocusTopicID = nil

        // 그 주제가 BOARDING이 되면 빠진다.
        h.server.emit("topic.updated", id: "e-card-1", data: CardFixture.updated(
            "topic_z", project: "proj_b", title: "월 지출", no: 3, status: "BOARDING"))
        #expect(await waitUntil { m.attentionCount == 0 })
        #expect(m.petSnapshot.cardTopicIDs.isEmpty)
        m.focusPending(topicID: "topic_z")
        #expect(m.presentation.pendingFocusTopicID == nil)  // 답할 것이 없으면 옮기지 않는다

        // B(topic_z, 늦게 만들어짐)가 먼저, A(topic_b, 일찍 만들어짐)가 나중에 HOLDING·pending_count 0이 된다.
        h.server.emit("topic.updated", id: "e-card-2", data: CardFixture.updated(
            "topic_z", project: "proj_b", title: "월 지출", no: 3, status: "HOLDING"))
        h.server.emit("topic.updated", id: "e-card-3", data: CardFixture.updated(
            "topic_b", project: "proj_a", title: "견적 정리", no: 2, status: "HOLDING", createdAt: CardFixture.early))
        #expect(await waitUntil { m.attentionCount == 2 })
        #expect(m.pending.topicIDsNeedingAnswer == ["topic_b", "topic_z"])
        #expect(m.petSnapshot.cardTopicIDs == ["topic_b", "topic_z"])

        // 지금 B(topic_z)에 있으므로 A → B → A.
        var visited: [String?] = []
        for _ in 0..<3 {
            m.jumpToNextAttention()
            visited.append(m.selectedTopicID)
        }
        #expect(visited == ["topic_b", "topic_z", "topic_b"])

        // 서버가 [A, B]를 주게 하고 다시 연결(전체 다시 읽기) → 같은 순서.
        reply.value = CardFixture.pending(cards: [
            CardFixture.card("topic_b", project: "proj_a", createdAt: CardFixture.early),
            CardFixture.card("topic_z", project: "proj_b"),
        ])
        let pendingRequests = h.server.sent("GET", "/pending").count
        m.reconnect()
        #expect(await waitUntil {
            h.server.sent("GET", "/pending").count > pendingRequests && m.phase.isConnected && m.attentionCount == 2
                && m.selectedTopicID == "topic_a"
        })
        #expect(m.pending.topicIDsNeedingAnswer == ["topic_b", "topic_z"])
        #expect(m.petSnapshot.cardTopicIDs == ["topic_b", "topic_z"])

        // 다시 연결 뒤에는 첫 주제(topic_a, 대상 아님)에서 시작해 A → B → A.
        var afterReload: [AttentionTarget] = []
        for _ in 0..<3 {
            m.jumpToNextAttention()
            afterReload.append(AttentionTarget(projectID: m.selectedProjectID ?? "", topicID: m.selectedTopicID ?? ""))
        }
        #expect(afterReload == [
            AttentionTarget(projectID: "proj_a", topicID: "topic_b"),
            AttentionTarget(projectID: "proj_b", topicID: "topic_z"),
            AttentionTarget(projectID: "proj_a", topicID: "topic_b"),
        ])
    }
}

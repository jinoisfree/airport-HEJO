// 헤드가 바꾸는 설정(계약 5절 `SettingChange`·`AppSettings`, 6절): 읽기·다시 내보내기, 요청 본문, '내 답 필요' 집계.
import Foundation
import Testing
@testable import HejoCore

@Suite("헤드가 바꾸는 설정")
struct SettingChangeTests {
    private let server = MockServer()
    private var api: PluginClient {
        PluginClient(baseURL: URL(string: "https://example.com")!,
                     credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    private func topic(waiting: Bool = false, archived: Bool = false) -> Topic {
        Topic(id: "topic_1", projectID: "proj_1", title: "주제", flightNo: 1, flightCode: "HJ001", status: .departed, archived: archived,
              createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z", settingWaiting: waiting)
    }

    private func updated(_ topic: Topic) throws -> HejoEvent {
        .topicUpdated(TopicUpdatedData(topic: topic, previousStatus: topic.status, reason: .status, takeoff: false))
    }

    @Test("모르는 상태는 단추 없는 줄로 읽고 메시지는 보인다")
    func unknownState() throws {
        let json = #"{"id":"set_1","card_id":null,"key":"x","label":"x","target_label":"","before_label":"a","after_label":"b","area":"server","state":"later","can_undo":false,"created_at":"2026-01-01T00:00:00Z","resolved_at":null}"#
        let change = try JSONDecoder().decode(SettingChange.self, from: Data(json.utf8))
        #expect(change.state == .unknown && !change.macOnly && change.note == nil)
    }

    @Test("설정 줄을 읽지 못해도 메시지는 읽는다")
    func brokenChangesKeepMessage() throws {
        let json = #"{"id":"m","topic_id":"t","seq":1,"author_kind":"agent","text":"답","state":"completed","cleared":false,"created_at":"2026-01-01T00:00:00Z","setting_changes":[{"id":1}]}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        #expect(message.text == "답" && message.settingChanges == nil)
    }

    @Test("표시가 없는 주제는 두 키를 내지 않는다")
    func absentMarks() throws {
        guard case .object(let object) = try encodedJSON(topic()) else { Issue.record("객체가 아니다"); return }
        #expect(object["setting_waiting"] == nil && object["app_request"] == nil)
    }

    @Test("설정 카드가 기다리는 주제를 '내 답 필요'에 세고, 처리하거나 보관하면 뺀다")
    func pendingBoard() throws {
        var board = PendingBoard()
        board.apply(try updated(topic(waiting: true)))
        #expect(board.topicIDsNeedingAnswer == ["topic_1"])
        board.apply(try updated(topic(waiting: true, archived: true)))
        #expect(board.needsAnswerCount == 0)
        board.apply(try updated(topic(waiting: true)))
        board.apply(try updated(topic()))
        #expect(board.needsAnswerCount == 0)
    }

    @Test("카드 답은 이 맥의 값과 고른 줄을 싣고, 없는 값은 키를 내지 않는다")
    func cardBody() async throws {
        server.stub(.json(200, #"{"changes":[],"topic":null}"#))
        let result = try await api.answerSettingCard(id: "scd_1", action: .apply, only: ["set_1"], deviceID: "mac-1")
        #expect(result.changes.isEmpty && result.topic == nil)
        #expect(server.requests.last?.bodyJSON == .object([
            "action": .string("apply"), "only": .array([.string("set_1")]), "device_id": .string("mac-1")]))
        server.stub(.json(200, #"{"changes":[],"topic":null}"#))
        _ = try await api.answerSettingCard(id: "scd_1", action: .deny)
        #expect(server.requests.last?.bodyJSON == .object(["action": .string("deny")]))
    }
}

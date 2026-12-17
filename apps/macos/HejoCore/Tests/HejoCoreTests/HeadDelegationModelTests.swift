// head-delegation(V7.7) 앱 모델: `Message.delegations`, `MessageRoute.authored`, `Pending.origin`, `PendingBoard.items(forTopic:)`.
// 기대값 원본은 docs/changes/head-delegation/handoff.md 2절 REQ-HDG-04·05(새 필드는 모두 선택, 옛 응답도 그대로 읽힌다)와 계약 5절.
import Foundation
import Testing

@testable import HejoCore

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func encodedObject<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private enum DGJSON {
    static let ts = "2026-01-01T00:00:00Z"

    /// 직원 답(또는 사용자 글). `extra`는 마지막 `}` 앞에 붙는 키들(앞에 쉼표 포함).
    static func message(user: Bool = false, extra: String = "") -> String {
        let author = user ? "null" : #""default""#
        let delivery = user ? "null" : #""dlv_1""#
        let recipients = user ? #"["atlas"]"# : "null"
        return #"{"id":"msg_1","topic_id":"topic_o","seq":2,"author_kind":"\#(user ? "user" : "agent")","author_profile":\#(author),"delivery_id":\#(delivery),"text":"넘겼어요","state":"completed","recipients":\#(recipients),"cleared":false,"error":null,"created_at":"\#(ts)","completed_at":"\#(ts)","activities":[],"activities_truncated":false\#(extra)}"#
    }

    static func link(_ id: String, role: String) -> String {
        #"{"id":"\#(id)","role":"\#(role)","profile":"atlas","project_id":"proj_a","topic_id":"topic_t","flight_code":"HJ007","title":"견적 정리"}"#
    }

    static let origin = #","origin":{"topic_id":"topic_o","project_id":"proj_twr","message_id":"msg_u"}"#

    static func approval(_ id: String = "pnd_1", topic: String = "topic_t", extra: String = "") -> String {
        #"{"id":"\#(id)","kind":"approval","state":"pending","project_id":"proj_a","topic_id":"\#(topic)","flight_code":"HJ007","profile":"atlas","delivery_id":"dlv_t","tool_name":"terminal","command":"ls","description":"목록 보기","pattern_key":null,"choices":["allow_once","allow_always_topic","deny"],"created_at":"\#(ts)"\#(extra)}"#
    }

    static func question(_ id: String = "pnd_q", topic: String = "topic_t", extra: String = "") -> String {
        #"{"id":"\#(id)","kind":"question","state":"pending","project_id":"proj_a","topic_id":"\#(topic)","flight_code":"HJ007","profile":"atlas","delivery_id":"dlv_t","questions":[{"qid":"q1","question":"어느 쪽?","choices":["가","나"],"multi_select":false}],"created_at":"\#(ts)"\#(extra)}"#
    }
}

@Suite("헤드 위임 모델(V7.7, REQ-HDG-05 AC-05)")
struct HeadDelegationModelTests {
    @Test("delegations가 있는 직원 답: 위임 줄을 순서대로 읽고 sent·report를 가른다")
    func decodesDelegations() throws {
        let json = DGJSON.message(extra: #","delegations":[\#(DGJSON.link("dlg_1", role: "sent")),\#(DGJSON.link("dlg_2", role: "report"))]"#)
        let message = try decode(Message.self, json)
        let links = try #require(message.delegations)
        #expect(links.map(\.id) == ["dlg_1", "dlg_2"])
        #expect(links[0] == DelegationLink(id: "dlg_1", role: "sent", profile: "atlas", projectID: "proj_a", topicID: "topic_t", flightCode: "HJ007", title: "견적 정리"))
        #expect(!links[0].isReport && links[1].isReport)
    }

    @Test("delegations 키가 없는 옛 응답은 nil, 인코딩하면 키가 없다")
    func oldMessageHasNoDelegations() throws {
        let message = try decode(Message.self, DGJSON.message())
        #expect(message.delegations == nil)
        #expect(message.route == nil)
        let object = try encodedObject(message)
        #expect(object["delegations"] == nil)
        #expect(object["route"] == nil)
    }

    @Test("모르는 role 값도 읽고, 보고로 보지 않는다")
    func unknownRoleDecodes() throws {
        let message = try decode(Message.self, DGJSON.message(extra: #","delegations":[\#(DGJSON.link("dlg_x", role: "forwarded"))]"#))
        let link = try #require(message.delegations?.first)
        #expect(link.role == "forwarded")
        #expect(!link.isReport)
    }

    @Test("인코딩 왕복: delegations는 그대로 돌아오고, 빈 배열이면 키를 내지 않는다")
    func delegationsRoundTrip() throws {
        let message = try decode(Message.self, DGJSON.message(extra: #","delegations":[\#(DGJSON.link("dlg_1", role: "report"))]"#))
        let again = try JSONDecoder().decode(Message.self, from: try JSONEncoder().encode(message))
        #expect(again == message)
        let object = try encodedObject(message)
        let links = try #require(object["delegations"] as? [[String: Any]])
        #expect(links.first?["flight_code"] as? String == "HJ007")
        #expect(links.first?["topic_id"] as? String == "topic_t")
        var empty = message
        empty.delegations = []
        #expect(try encodedObject(empty)["delegations"] == nil)
    }

    @Test("route.authored: head면 대신 쓴 지시, 키가 없으면 nil이고 인코딩에도 없다")
    func routeAuthored() throws {
        let authored = try decode(Message.self, DGJSON.message(user: true, extra: #","route":{"head_profile":"default","origin_topic_id":"topic_o","origin_message_id":"msg_u","authored":"head"}"#))
        let route = try #require(authored.route)
        #expect(route.authored == "head" && route.isHeadAuthored)
        let routeObject = try #require(try encodedObject(authored)["route"] as? [String: Any])
        #expect(routeObject["authored"] as? String == "head")

        let plain = try decode(Message.self, DGJSON.message(user: true, extra: #","route":{"head_profile":"default","origin_topic_id":"topic_o","origin_message_id":"msg_u"}"#))
        let plainRoute = try #require(plain.route)
        #expect(plainRoute.authored == nil && !plainRoute.isHeadAuthored)
        let plainObject = try #require(try encodedObject(plain)["route"] as? [String: Any])
        #expect(plainObject["authored"] == nil)
        #expect(Set(plainObject.keys) == ["head_profile", "origin_topic_id", "origin_message_id"])
    }

    @Test("허락 대기의 origin: 있으면 읽고, 없으면 nil이며 인코딩에 키가 없다")
    func approvalOrigin() throws {
        let with = try decode(Pending.self, DGJSON.approval(extra: DGJSON.origin))
        #expect(with.origin == PendingOrigin(topicID: "topic_o", projectID: "proj_twr", messageID: "msg_u"))
        guard case .approval(let approval) = with else { Issue.record("허락이 아니다"); return }
        #expect(approval.origin?.topicID == "topic_o")
        let object = try encodedObject(with)
        let origin = try #require(object["origin"] as? [String: Any])
        #expect(origin["topic_id"] as? String == "topic_o" && origin["project_id"] as? String == "proj_twr" && origin["message_id"] as? String == "msg_u")

        let without = try decode(Pending.self, DGJSON.approval())
        #expect(without.origin == nil)
        #expect(try encodedObject(without)["origin"] == nil)
    }

    @Test("질문 대기의 origin: 있으면 읽고, 없으면 nil이며 인코딩에 키가 없다")
    func questionOrigin() throws {
        let with = try decode(Pending.self, DGJSON.question(extra: DGJSON.origin))
        guard case .question(let question) = with else { Issue.record("질문이 아니다"); return }
        #expect(question.origin == PendingOrigin(topicID: "topic_o", projectID: "proj_twr", messageID: "msg_u"))
        #expect(try JSONDecoder().decode(Pending.self, from: try JSONEncoder().encode(with)) == with)

        let without = try decode(Pending.self, DGJSON.question())
        #expect(without.origin == nil)
        #expect(try encodedObject(without)["origin"] == nil)
    }

    @Test("PendingBoard.items(forTopic:): 그 주제의 대기와 origin이 그 주제인 대기를 함께 돌려주고, 지우면 두 주제에서 모두 빠진다")
    func boardIncludesOriginTopic() throws {
        let routed = try decode(Pending.self, DGJSON.approval("pnd_o", topic: "topic_t", extra: DGJSON.origin))
        let own = try decode(Pending.self, DGJSON.question("pnd_own", topic: "topic_o"))
        let other = try decode(Pending.self, DGJSON.approval("pnd_x", topic: "topic_x"))
        var board = PendingBoard(items: [routed, own, other])
        #expect(board.items(forTopic: "topic_o").map(\.id) == ["pnd_o", "pnd_own"])
        #expect(board.items(forTopic: "topic_t").map(\.id) == ["pnd_o"])
        #expect(board.items(forTopic: "topic_x").map(\.id) == ["pnd_x"])
        board.remove(pendingID: "pnd_o")
        #expect(board.items(forTopic: "topic_o").map(\.id) == ["pnd_own"])
        #expect(board.items(forTopic: "topic_t").isEmpty)
    }

    @Test("대기 목록 응답에서도 origin이 있는 것과 없는 것이 함께 읽힌다")
    func pendingListMixed() throws {
        let list = try decode(PendingList.self, #"{"items":[\#(DGJSON.approval(extra: DGJSON.origin)),\#(DGJSON.question())],"count":2,"truncated":false}"#)
        #expect(list.items.map(\.origin?.topicID) == ["topic_o", nil])
    }
}

import Foundation
import Testing

@testable import HejoCore

@Suite struct TopicGroupTests {
    private func topic(_ groupID: String) throws -> Topic {
        let json = """
            {"id":"topic_example_1","project_id":"proj_example_1","title":"알림 점검","flight_no":1,"flight_code":"HJ001","status":"DEPARTED",
             "archived":false,"agents":[],"default_recipient":null,"pending_count":0,"created_at":"2026-01-01T00:00:00Z",
             "updated_at":"2026-01-01T00:00:00Z","last_message_at":null,"origin":null,"dev_link":null\(groupID)}
            """
        return try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
    }

    @Test("소속의 세 가지(키 없음, 미분류, 묶음)를 구별해 읽고 그대로 다시 쓴다")
    func membershipKeepsTheDifferenceBetweenNoKeyAndNull() throws {
        for (json, wanted) in [("", nil), (#","group_id":null"#, .ungrouped), (#","group_id":"tgrp_1""#, .group("tgrp_1"))] as [(String, TopicMembership?)] {
            let read = try topic(json)
            #expect(read.membership == wanted)
            #expect(try JSONDecoder().decode(Topic.self, from: JSONEncoder().encode(read)) == read)
        }
    }

    @Test("미분류로 옮길 때는 group_id를 null로 보내고 순서 바꾸기는 묶음 전부를 보낸다")
    func changeBodies() throws {
        func body(_ change: TopicGroupChange) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(TopicGroupChangeBody(revision: 4, change: change))) as? NSDictionary)
        }
        #expect(try body(.move(topicIDs: ["a", "b"], groupID: nil)) == ["revision": 4, "op": "move", "topic_ids": ["a", "b"], "group_id": NSNull()])
        #expect(try body(.reorder(groupIDs: ["y", "x"])) == ["revision": 4, "op": "reorder", "group_ids": ["y", "x"]])
        #expect(try body(.rename(groupID: "x", name: "다음 호")) == ["revision": 4, "op": "rename", "group_id": "x", "name": "다음 호"])
    }
}

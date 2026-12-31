import Foundation
import Testing
@testable import HejoCore

@Test func topicSubtaskCompatibility() throws {
    let topic = Topic(id: "t", projectID: "p", title: "테스트", flightNo: 98, flightCode: "HJ098",
                      status: .boarding, createdAt: "", updatedAt: "")
    let data = try JSONEncoder().encode(topic)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["subtasks"] == nil)
    #expect(try JSONDecoder().decode(Topic.self, from: data).subtasks == nil)
    func read(_ items: [Any]) throws -> Topic {
        json["subtasks"] = ["revision": "r", "items": items]
        return try JSONDecoder().decode(Topic.self, from: JSONSerialization.data(withJSONObject: json))
    }
    #expect(try read([]).subtasks == nil)
    let result = try read([1, ["id":"a","title":"검사","state":"working","phase":"reviewing","started_at":"now","instructed_at":"2026-12-31T02:01:00Z"],
                           ["id":"b","title":"다음","state":"future","phase":"other"]])
    let tasks = try #require(result.subtasks)
    #expect(tasks.items.map(\.state) == [.working, .unknown])
    #expect(tasks.items.first?.startedAt == "now")
    #expect(tasks.items.first?.instructedAt == "2026-12-31T02:01:00Z")
    #expect(tasks.items.last?.instructedAt == nil)
    #expect(tasks.items.last?.phase == nil)
}

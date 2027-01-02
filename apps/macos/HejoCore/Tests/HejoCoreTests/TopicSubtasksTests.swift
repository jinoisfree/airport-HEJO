import Foundation
import HejoCore
import Testing

struct TopicSubtasksTests {
    @Test func instructionIDIsOptionalAndRoundTripsWithoutChangingTime() throws {
        let data = Data(#"""
        {"revision":"sample","items":[
          {"id":"first","title":"갈래","state":"waiting","instructed_at":"2026-01-01T00:00:00Z","instruction_id":"ins_one"},
          {"id":"second","title":"갈래","state":"working","instructed_at":"2026-01-01T00:00:00Z","instruction_id":"ins_two"},
          {"id":"legacy","title":"갈래","state":"waiting","instructed_at":"2026-01-01T00:00:00Z"},
          {"id":"unknown","title":"갈래","state":"waiting","instruction_id":23}
        ]}
        """#.utf8)
        let tasks = try JSONDecoder().decode(TopicSubtasks.self, from: data)
        #expect(tasks.items.map(\.instructionID) == ["ins_one", "ins_two", nil, nil])
        #expect(tasks.items[0].instructedAt == tasks.items[1].instructedAt)
        let encoded = try JSONEncoder().encode(tasks)
        #expect(try JSONDecoder().decode(TopicSubtasks.self, from: encoded) == tasks)
    }
}

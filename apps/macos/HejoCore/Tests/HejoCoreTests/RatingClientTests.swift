import Foundation
import Testing
@testable import HejoCore

struct RatingClientTests {
    private let server = MockServer()
    private var api: PluginClient {
        PluginClient(baseURL: URL(string: "https://example.com")!,
                     credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    @Test func messageRatingPresence() throws {
        let old = #"{"id":"m","topic_id":"t","seq":1,"author_kind":"agent","text":"답","state":"completed","cleared":false,"created_at":"2026-01-01T00:00:00Z","activities":[],"activities_truncated":false}"#
        let decoder = JSONDecoder()
        var message = try decoder.decode(Message.self, from: Data(old.utf8))
        #expect(!message.ratingProvided)
        message.rating = .good
        #expect(message.ratingProvided)
        message.rating = nil
        let data = try JSONEncoder().encode(message)
        let reread = try decoder.decode(Message.self, from: data)
        #expect(reread.ratingProvided && reread.rating == nil)
    }

    @Test(arguments: [AnswerRating.good, .neutral, .bad, nil])
    func setRating(_ value: AnswerRating?) async throws {
        let body = try JSONEncoder().encode(["rating": value])
        server.stub(.json(200, String(decoding: body, as: UTF8.self)))
        #expect(try await api.setMessageRating(id: "m", rating: value) == value)
        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.path == "/api/plugins/hejo_app/messages/m/rating")
        #expect(request.bodyJSON == .object(["rating": value.map { .string($0.rawValue) } ?? .null]))
    }

    @Test func missingRatingIsNotConfirmationOfCancellation() async {
        server.stub(.json(200, "{}"))
        await #expect(throws: HejoError.self) {
            try await api.setMessageRating(id: "m", rating: nil)
        }
    }

    @Test func feedback() async throws {
        server.stub(.json(200, #"{"enabled":true}"#))
        #expect(try await api.ratingFeedback())
        server.stub(.json(200, #"{"enabled":false}"#))
        let enabled = try await api.setRatingFeedback(enabled: false)
        #expect(!enabled)
        #expect(server.requests.map(\.method) == ["GET", "PUT"])
        #expect(server.requests.allSatisfy { $0.path == "/api/plugins/hejo_app/ratings/feedback" })
        #expect(server.requests.last?.bodyJSON == .object(["enabled": .bool(false)]))
    }

    @Test func panel() async throws {
        server.stub(.json(200, #"{"recent":3,"unused":4,"archived":1}"#))
        #expect(try await api.headUsage() == HeadUsage(recent: 3, unused: 4, archived: 1))
        server.stub(.json(200, #"{"items":[{"name":"example","description":"","is_new":true}]}"#))
        #expect(try await api.headSkills() == [HeadSkill(name: "example", description: "", isNew: true)])
        server.stub(.json(200, """
            {"overall":{"count":20,"score":42.5},"employees":[{"profile":"mira","count":9,"score":null},
             {"profile":"atlas","count":11,"score":0}],
             "head_with_memory":{"count":10,"score":0},"head_without_memory":{"count":1,"score":null},
             "bad_memories":[{"id":"m1","line":"예시"}]}
            """))
        let summary = try await api.ratingSummary()
        #expect(summary.overall == RatingAggregate(count: 20, score: 42.5))
        #expect(summary.employees == [EmployeeRating(profile: "mira", count: 9, score: nil),
                                      EmployeeRating(profile: "atlas", count: 11, score: 0)])
        #expect(summary.headWithMemory == RatingAggregate(count: 10, score: 0))
        #expect(summary.headWithoutMemory == RatingAggregate(count: 1, score: nil))
        #expect(summary.badMemories == [BadMemory(id: "m1", line: "예시")])
        #expect(server.requests.allSatisfy { $0.method == "GET" })
        #expect(server.requests.map(\.path) == ["head/usage", "head/skills", "ratings/summary"].map {
            "/api/plugins/hejo_app/" + $0
        })
    }
}

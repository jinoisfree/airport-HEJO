import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite("직원 답 평가 D-1")
struct AnswerRatingTests {
    private let path = "/messages/msg_a1/rating"

    @Test("직원 답 아래에만 세 선택지를 보이고 선택, 변경, 취소를 서버와 맞춘다")
    func choices() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let model = harness.model
        let user = try #require(model.messages.items.first)
        var answer = try #require(model.messages.items.last)
        #expect(AnswerRatingModel.canRate(answer))
        #expect(!AnswerRatingModel.canRate(user))
        #expect(AnswerRating.allCases.map { AnswerRatingView.title($0) } == ["좋았다", "보통이다", "별로다"])
        #expect(ViewProbe.fittingHeight(of: AnswerRatingView(message: answer, model: model), width: 240) > 0)
        let rating = AnswerRatingModel()
        await rating.toggle(.bad, for: user, in: model)
        answer.state = .streaming
        #expect(!AnswerRatingModel.canRate(answer))
        await rating.toggle(.good, for: answer, in: model)
        #expect(harness.server.writes.allSatisfy { !$0.pluginPath.hasSuffix("/rating") })

        harness.server.plugin("PUT", path) { .ok($0.bodyText) }
        let steps: [(AnswerRating, AnswerRating?)] = [(.good, .good), (.neutral, .neutral), (.bad, .bad), (.bad, nil)]
        for (choice, expected) in steps {
            let current = try #require(model.messages.items.last)
            await rating.toggle(choice, for: current, in: model)
            #expect(await waitUntil { model.messages.items.last?.rating == expected })
            #expect(model.messages.items.last?.ratingProvided == true)
        }
        #expect(harness.server.sent("PUT", path).map { $0.json["rating"] } ==
            [.string("good"), .string("neutral"), .string("bad"), .null])
    }

    @Test("저장 중 같은 답에 대한 중복 요청을 막는다")
    func inFlight() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let model = harness.model
        let answer = try #require(model.messages.items.last)
        let rating = AnswerRatingModel()
        harness.server.plugin("PUT", path, .ok(#"{"rating":"good"}"#))
        let gate = harness.server.gate("PUT", path)
        defer { gate.open() }
        let first = Task { await rating.toggle(.good, for: answer, in: model) }
        try #require(await waitUntil { harness.server.sent("PUT", path).count == 1 })
        #expect(rating.saving)
        Task { @MainActor in gate.open() }
        await rating.toggle(.bad, for: answer, in: model)
        await first.value
        #expect(harness.server.sent("PUT", path).count == 1)
        #expect(!rating.saving)
    }

    @Test("다시 불러온 평가를 유지하고 저장 실패 뒤 다시 누를 수 있다")
    func reloadAndFailure() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let model = harness.model
        let reply = Fixture.message("msg_a1", seq: 2, profile: "head", text: "정리했어요")
        let rated = String(reply.dropLast()) + #","rating":"neutral"}"#
        harness.server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([rated])))
        await model.messagesLoader?.reload()
        try #require(await waitUntil { model.messages.items.last?.rating == .neutral })
        let answer = try #require(model.messages.items.last)
        let rating = AnswerRatingModel()
        harness.server.plugin("PUT", path, .error(400, code: "invalid_value"))
        await rating.toggle(.good, for: answer, in: model)
        #expect(rating.failed && !rating.saving)
        #expect(model.messages.items.last?.rating == .neutral)
        harness.server.plugin("PUT", path, .ok(#"{"rating":null}"#))
        await rating.toggle(.neutral, for: answer, in: model)
        #expect(!rating.failed)
        #expect(harness.server.sent("PUT", path).last?.json["rating"] == .null)
        #expect(await waitUntil { model.messages.items.last?.rating == nil })
    }
}

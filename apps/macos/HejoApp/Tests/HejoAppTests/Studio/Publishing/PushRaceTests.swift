import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 같은 승인이 두 번 실행되지 않고, 결과를 모르는 푸시를 다시 보내지 않는지. 서버 대역의 실행 횟수로 대조한다.
@MainActor
struct PushRaceTests {
    private func model(_ server: FakePushServer) -> StudioPushReviewModel {
        StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server))
    }

    @Test func doubleClickSendsOneApproval() async throws {
        let server = FakePushServer()
        let model = model(server)
        await model.prepare()
        try #require(model.canConfirm)
        async let first: Void = model.confirm()
        async let second: Void = model.confirm()
        _ = await (first, second)
        await model.confirm()
        #expect(model.phase == .pushed)
        #expect(await server.confirms == ["ap_1"])
        #expect(await server.executions == 1)
    }

    @Test func twoWindowsWithTheSameApprovalPushOnce() async throws {
        let server = FakePushServer()
        let one = model(server), two = model(server)
        await one.prepare()
        await two.prepare()
        try #require(one.review?.push.approval != nil && one.review?.push.approval == two.review?.push.approval)
        // 푸시가 끝나도 상태는 아직 그대로라고 답하게 해, 진 창이 새로 준비하는 길을 본다.
        await server.configure { $0.answer = .unknown }
        async let a: Void = one.confirm()
        async let b: Void = two.confirm()
        async let c: Void = two.confirm()
        _ = await (a, b, c)
        #expect(await server.executions == 1)
        #expect(await server.confirms == ["ap_1", "ap_1"])
        let models = [one, two]
        #expect(models.filter { $0.phase == .unknown }.count == 1)
        // 진 창은 보내지 않았다고 알리고 새로 준비할 뿐이다.
        let loser = try #require(models.first { $0.phase != .unknown })
        #expect(loser.notice?.contains("푸시하지 않았어요") == true)
        #expect(loser.phase == .ready && loser.review?.push.approval?.approvalID == "ap_2")
        #expect(await server.confirms.count == 2)
    }

    @Test func unknownResultIsNeverSentAgain() async {
        let server = FakePushServer()
        await server.configure { $0.answer = .unknown }
        let model = model(server)
        await model.prepare()
        await model.confirm()
        #expect(model.phase == .unknown && !model.canConfirm && !model.canPrepare)
        await model.confirm()
        await model.prepare()
        #expect(model.phase == .unknown)
        #expect(await server.confirms.count == 1)
        #expect(await server.prepares == 1)
    }

    @Test func lostAnswerIsSettledByStatusOnly() async {
        for outcome in [FakePushServer.Outcome.pushed, .checking, .open, .finished] {
            let server = FakePushServer()
            await server.configure { $0.answer = .lost }
            let model = model(server)
            await model.prepare()
            await server.configure { $0.outcome = outcome }
            await model.confirm()
            // 어느 쪽이든 실행 요청은 한 번이다.
            #expect(await server.confirms == ["ap_1"])
            #expect(await server.executions == 1)
            switch outcome {
            case .pushed: #expect(model.phase == .pushed)
            case .checking:
                #expect(model.phase == .unknown)
                #expect(await server.prepares == 1)
            case .open:
                // 반영되지 않은 것이 확인됐다. 새 승인을 받아 두고 사용자가 다시 누를 때만 보낸다.
                #expect(model.phase == .ready && model.canConfirm)
                #expect(model.notice?.contains("푸시하지 않았어요") == true)
                #expect(model.review?.push.approval?.approvalID == "ap_2")
                await server.configure { $0.answer = .pushed }
                await model.confirm()
                #expect(model.phase == .pushed)
                #expect(await server.confirms == ["ap_1", "ap_2"])
            case .finished:
                #expect(model.phase == .failed(StudioPushReviewTests.finishedByHand))
                #expect(await server.prepares == 1)
            }
        }
    }

    @Test func lostAnswerStaysUnknownWhenStatusCannotBeRead() async {
        let server = FakePushServer()
        let model = model(server)
        await model.prepare()
        await server.configure { $0.answer = .lost; $0.statusError = HejoError.connectionFailed(.timeout) }
        await model.confirm()
        #expect(model.phase == .unknown)
        await model.confirm()
        await model.prepare()
        #expect(await server.confirms.count == 1)
        #expect(await server.prepares == 1)
    }

    /// 요청이 서버에 닿지 않았으면 서버는 같은 승인을 다시 준다. 늦게 닿을 수도 있어 이 창에서는 다시 보내지 않는다.
    @Test func anApprovalThatMayHaveArrivedIsNotReusedInThisWindow() async {
        let server = FakePushServer()
        await server.configure { $0.answer = .dropped }
        let first = model(server)
        await first.prepare()
        await first.confirm()
        #expect(first.phase == .ready && first.review?.push.approval?.approvalID == "ap_1")
        #expect(!first.canConfirm && first.blockers.contains { $0.contains("다시 열어 주세요") })
        await first.confirm()
        #expect(await server.confirms.count == 1)
        // 창을 다시 열면 승인할 수 있다. 한 번만 쓰는 것은 서버가 지킨다.
        await server.configure { $0.answer = .pushed }
        let second = model(server)
        await second.prepare()
        await second.confirm()
        #expect(second.phase == .pushed)
        #expect(await server.executions == 1)
    }
}

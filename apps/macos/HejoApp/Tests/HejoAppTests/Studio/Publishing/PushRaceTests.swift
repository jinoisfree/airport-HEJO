import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// AT06-B·AT06 응답 유실 보충. 가짜 서버의 실행 횟수로 대조한다.
@MainActor
struct PushRaceTests {
    @Test func testDoubleClick() async throws {
        let server = FakePushServer()
        let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server))
        await model.prepare()
        try #require(model.phase == .ready && model.canConfirm())
        async let first: Void = model.confirm()
        async let second: Void = model.confirm()
        _ = await (first, second)
        await model.confirm()
        #expect(model.phase == .pushed)
        #expect(model.confirmCalls == 1)
        #expect(await server.confirms.count == 1)
        #expect(await server.executions == 1)
    }

    @Test func testTwoWindowApproval() async throws {
        let server = FakePushServer()
        await server.configure(sameApproval: true)
        let client = FakePushClient(server: server)
        let one = StudioPushReviewModel(job: PushFixtures.job(), client: client)
        let two = StudioPushReviewModel(job: PushFixtures.job(), client: client)
        await one.prepare()
        await two.prepare()
        try #require(one.push?.approvalID == two.push?.approvalID)
        async let a: Void = one.confirm()
        async let b: Void = two.confirm()
        async let c: Void = two.confirm()
        _ = await (a, b, c)
        #expect(await server.executions == 1)
        #expect(await server.confirms.map(\.approval) == ["ap_1", "ap_1"])
        #expect(one.confirmCalls == 1 && two.confirmCalls == 1)
        let models = [one, two]
        #expect(models.filter { $0.phase == .pushed }.count == 1)
        let loser = try #require(models.first { $0.phase != .pushed })
        #expect(loser.invalidated)
        #expect(loser.notice?.contains("무효") == true)
        // 같은 승인으로는 다시 보낼 수 없다.
        await loser.confirm()
        #expect(await server.confirms.count == 2)
    }

    @Test func testLostResponseRequiresNewApproval() async throws {
        for forced in ["pushed", "not_pushed", "unknown"] {
            let server = FakePushServer()
            await server.configure(loseResponse: true, recheckState: forced)
            let model = StudioPushReviewModel(job: PushFixtures.job(), client: FakePushClient(server: server))
            await model.prepare()
            await model.confirm()
            #expect(model.phase == .unknown)
            #expect(await server.executions == 1)
            // 결과 불명에서는 준비·실행이 모두 막힌다.
            await model.confirm()
            await model.prepare()
            #expect(await server.confirms.count == 1)
            #expect(await server.prepares == 1)
            await model.recheck()
            #expect(await server.rechecks == 1)
            // 세 경우 모두 기존 승인으로 인한 추가 실행 요청은 0회.
            #expect(await server.confirms.count == 1)
            switch forced {
            case "pushed":
                #expect(model.phase == .pushed)
            case "unknown":
                #expect(model.phase == .unknown)
                await model.confirm()
                await model.prepare()
                #expect(await server.confirms.count == 1)
                #expect(await server.prepares == 1)
            default:
                // 새 approval_id를 받고 사용자가 최종 버튼을 다시 눌러야만 실행된다.
                #expect(model.phase == .ready)
                #expect(model.push?.approvalID == "ap_2")
                #expect(await server.prepares == 2)
                #expect(await server.confirms.count == 1)
                await server.configure(loseResponse: false)
                await model.confirm()
                #expect(model.phase == .pushed)
                #expect(await server.confirms.map(\.approval) == ["ap_1", "ap_2"])
                #expect(await server.executions == 2)
            }
        }
    }
}

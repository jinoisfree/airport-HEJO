// 22.AC-08 ③ 다시 연결할 때의 단건 조회: 늦게 온 결과가 더 새로운 이벤트를 덮지 않고, 지난 차례의 결과는 버린다.
// 규칙 시험은 가짜 장면 계산, 모델 시험은 응답을 붙잡아 둘 수 있는 모의 서버를 쓴다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite @MainActor struct RunwayLookupTests {
    private func topic(_ id: String, project: String = "proj_1", status: TopicStatus) -> Topic {
        Topic(
            id: id, projectID: project, title: "주제 \(id)", flightNo: 1, flightCode: "HJ-\(id)", status: status,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
    }

    private func make() -> (RunwayStage, FakeRunwayScript) {
        let script = FakeRunwayScript()
        let stage = RunwayStage.fake(script)
        stage.windowVisibilityChanged(true)
        return (stage, script)
    }

    // 제외 주제가 조회 중에 이벤트로 DELAYED가 됨 → 먼저 시작한 조회의 BOARDING 결과는 버린다("끝남 확인"이 지워지지 않는다).
    // 맡은 주제도 같다: DELAYED로 놓인 뒤 늦은 BOARDING 결과가 기록을 지우지 않는다.
    @Test func lateResultAfterAnEventIsIgnored() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        let round = stage.beginVerification(stage.topicsToVerify(listed: []))
        stage.topicUpdated(topic("b", status: .delayed), takeoff: false)
        stage.topicUpdated(topic("a", status: .delayed), takeoff: false)
        #expect(script.cancels("a") == 1)
        stage.verified(topicID: "b", round: round, .found(topic("b", status: .boarding)))
        stage.verified(topicID: "a", round: round, .found(topic("a", status: .boarding)))
        #expect(stage.director.exclusions["b"]?.endConfirmed == true)
        #expect(stage.director.exclusions["a"]?.endConfirmed == true)
        #expect(script.scenes("a") == 1 && script.scenes("b") == 0)
    }

    // 스냅샷에서 그 주제를 이미 본 뒤에 온 결과도 버린다.
    @Test func lateResultAfterASnapshotIsIgnored() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        let round = stage.beginVerification(["a"])
        stage.snapshot([topic("a", status: .paging)])
        stage.verified(topicID: "a", round: round, .notFound)
        #expect(script.cancels("a") == 0)
        #expect(stage.director.claim?.topicID == "a")
    }

    // 새 차례가 시작되면 앞 차례의 결과는 버리고, 지금 차례의 결과만 반영한다. 쉬는 상태가 되어도 차례가 끝난다.
    @Test func supersededRoundIsIgnored() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        let first = stage.beginVerification(["a"])
        let second = stage.beginVerification(["a"])
        #expect(!stage.isCurrentVerification(first) && stage.isCurrentVerification(second))
        stage.verified(topicID: "a", round: first, .notFound)
        #expect(script.cancels("a") == 0)
        stage.verified(topicID: "a", round: second, .notFound)
        #expect(script.cancels("a") == 1)
        // 같은 차례의 같은 주제 결과는 한 번만 반영한다.
        stage.settle(script)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        let third = stage.beginVerification(["b"])
        stage.verified(topicID: "b", round: third, .failed)
        stage.verified(topicID: "b", round: third, .notFound)
        #expect(stage.director.claim?.topicID == "b")
    }

    // 기다리는 주제 기록은 한 차례의 대상만 담고, 이벤트·놓기·새 차례·쉬기에서 줄거나 비워진다.
    @Test func awaitedLookupsStayBounded() {
        let script = FakeRunwayScript()
        let clock = ManualRestClock()
        let stage = RunwayStage.fake(script, clock: clock)
        stage.windowVisibilityChanged(true)
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        for index in 0..<50 { stage.topicUpdated(topic("x\(index)", status: .boarding), takeoff: false) }
        for _ in 0..<10 { _ = stage.beginVerification(stage.topicsToVerify(listed: [])) }
        #expect(stage.director.awaitingLookup.count == 51)
        stage.topicUpdated(topic("x0", status: .holding), takeoff: false)
        #expect(stage.director.awaitingLookup.count == 50)
        stage.projectDeleted("proj_1")
        #expect(stage.director.awaitingLookup.isEmpty)
        stage.topicUpdated(topic("c", status: .boarding), takeoff: false)
        _ = stage.beginVerification(["c"])
        #expect(stage.director.awaitingLookup == ["c"])
        _ = stage.beginVerification([])
        #expect(stage.director.awaitingLookup.isEmpty)
        let round = stage.beginVerification(["c"])
        stage.windowVisibilityChanged(false)
        clock.advance(by: 31)
        #expect(stage.director.awaitingLookup.isEmpty)
        #expect(!stage.isCurrentVerification(round))
    }
}

@Suite(.serialized) @MainActor struct RunwayLookupModelTests {
    // 제외된 topic_n의 단건 조회가 늦어지는 사이 이벤트로 DELAYED가 옴 → 그 뒤 도착한 BOARDING 결과는 반영하지 않는다.
    @Test func lateBoardingResultDoesNotOverrideADelayedEvent() async {
        let h = await RunwayHarness.make {
            $0.plugin("GET", "/topics/topic_m", .ok(RunwayHarness.topicJSON("topic_m", project: "proj_m", no: 41, status: "PAGING")))
            $0.plugin("GET", "/topics/topic_n", .ok(RunwayHarness.topicJSON("topic_n", project: "proj_m", no: 42, status: "BOARDING")))
        }
        defer { h.terminal.cleanup() }
        let held = h.server.gate("GET", "/topics/topic_n")
        await h.emit("e1-1", "topic_m", project: "proj_m", no: 41, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_n", project: "proj_m", no: 42, status: "BOARDING", from: "DEPARTED")
        await h.reconnect()
        #expect(await waitUntil { h.lookups("topic_n") == 1 })
        await h.emit("e2-1", "topic_n", project: "proj_m", no: 42, status: "DELAYED", from: "BOARDING")
        #expect(h.stage.director.exclusions["topic_n"]?.endConfirmed == true)
        held.open()
        let stage = h.stage
        #expect(await waitUntil { stage.director.awaitingLookup.isEmpty })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(h.stage.director.exclusions["topic_n"]?.endConfirmed == true)
        #expect(h.script.cancels("topic_m") == 0)
    }

    // 조회가 붙잡혀 있는 동안 다시 연결 → 지난 차례의 404 결과는 버리고 지금 차례의 결과(진행 중)만 반영한다. 다시 연결마다 1회씩이다.
    @Test func resultFromASupersededReconnectIsIgnored() async {
        let h = await RunwayHarness.make {
            $0.plugin("GET", "/topics/topic_m", .ok(RunwayHarness.topicJSON("topic_m", project: "proj_m", no: 41, status: "PAGING")))
            $0.plugin("GET", "/topics/topic_n", .error(404, code: "topic_not_found", message: "없음"))
        }
        defer { h.terminal.cleanup() }
        let held = h.server.gate("GET", "/topics/topic_n")
        await h.emit("e1-1", "topic_m", project: "proj_m", no: 41, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_n", project: "proj_m", no: 42, status: "BOARDING", from: "DEPARTED")
        await h.reconnect()
        #expect(await waitUntil { h.lookups("topic_n") == 1 })
        h.server.plugin("GET", "/topics/topic_n", .ok(RunwayHarness.topicJSON("topic_n", project: "proj_m", no: 42, status: "HOLDING")))
        await h.reconnect()
        #expect(await waitUntil { h.lookups("topic_n") == 2 })
        #expect(h.lookups("topic_m") == 2)
        held.open()
        let stage = h.stage
        #expect(await waitUntil { stage.director.awaitingLookup.isEmpty })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(h.stage.director.exclusions["topic_n"]?.endConfirmed == false)
        #expect(h.lookups("topic_n") == 2)
    }
}

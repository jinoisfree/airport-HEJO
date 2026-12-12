// 22.AC-10: 창이 연속 30초 넘게 보이지 않으면 활주로가 쉬는 상태가 된다. 시간은 손으로 돌리는 시계로 흘린다(실제로 기다리지 않는다).
// 무대 시험은 가짜 장면 계산, 엔진 시험은 씨앗을 고정한 실제 장면 계산, 모델 시험은 모의 서버를 쓴다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite @MainActor struct RunwayRestTests {
    private func topic(_ id: String, project: String = "proj_1", status: TopicStatus) -> Topic {
        Topic(
            id: id, projectID: project, title: "주제 \(id)", flightNo: 1, flightCode: "HJ-\(id)", status: status,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
    }

    /// 창이 보이는 상태에서 시작하는 무대.
    private func make() -> (RunwayStage, FakeRunwayScript, ManualRestClock) {
        let script = FakeRunwayScript()
        let clock = ManualRestClock()
        let stage = RunwayStage.fake(script, clock: clock)
        stage.windowVisibilityChanged(true)
        return (stage, script, clock)
    }

    @Test func restingThresholdIsThirtySeconds() {
        #expect(RunwayTuning.restAfterHidden == 30)
    }

    // ① A를 맡은 채 31초 보이지 않음 → 놓임(이륙 없음). 그 뒤 A의 이륙은 장면을 만들지 않고, 창을 다시 열면 평소 상태.
    @Test func hiddenOverThirtySecondsReleasesTheHeldScene() {
        let (stage, script, clock) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        #expect(stage.director.claim?.topicID == "a")
        stage.windowVisibilityChanged(false)
        clock.advance(by: 31)
        #expect(stage.resting)
        #expect(stage.director.claim == nil)
        #expect(stage.director.exclusions.isEmpty)
        #expect(script.rests == 1)
        #expect(stage.sceneIdle)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        #expect(script.scenes("a") == 1)
        #expect(script.takeoffs.isEmpty)
        stage.windowVisibilityChanged(true)
        #expect(!stage.resting)
        stage.step(dt: 0.1, reduceMotion: false)
        #expect(stage.sceneIdle)
        #expect(script.takeoffs.isEmpty)
    }

    // ② 29초만 가려졌다 다시 보임 → 장면 유지. 짧은 가림이 여러 번이어도 '연속'이 아니면 쉬지 않는다.
    @Test func briefOcclusionKeepsTheScene() {
        let (stage, script, clock) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.windowVisibilityChanged(false)
        clock.advance(by: 29)
        stage.windowVisibilityChanged(true)
        #expect(clock.pending == 0)
        clock.advance(by: 60)
        stage.windowVisibilityChanged(false)
        clock.advance(by: 20)
        stage.windowVisibilityChanged(true)
        clock.advance(by: 20)
        #expect(!stage.resting)
        #expect(stage.director.claim?.topicID == "a")
        #expect(script.rests == 0)
        #expect(script.cancels("a") == 0)
    }

    // ③ 이륙 이벤트를 받은 뒤(강도 하차 대기 중, 이륙 중, 새 기체 도착 중) 쉬는 상태가 됨 → 다시 열었을 때 이륙 장면이 나오지 않고 평소 상태.
    @Test func receivedTakeoffEndsInPlaceWhenResting() {
        // 강도 하차 대기 중: 이륙 신호는 받았지만 아직 이륙하지 않았다.
        let (held, heldScript, heldClock) = make()
        heldScript.holdTakeoff = true
        held.topicUpdated(topic("a", status: .boarding), takeoff: false)
        held.topicUpdated(topic("a", status: .departed), takeoff: true)
        #expect(held.director.claim?.takeoffReceived == true)
        held.windowVisibilityChanged(false)
        heldClock.advance(by: 31)
        #expect(held.director.claim == nil)
        heldScript.holdTakeoff = false
        held.windowVisibilityChanged(true)
        held.step(dt: 0.1, reduceMotion: false)
        held.step(dt: 0.1, reduceMotion: false)
        #expect(heldScript.takeoffs.isEmpty)
        #expect(held.sceneIdle)
        #expect(heldScript.cancels("a") == 0)

        // 이륙 중: 쉬는 상태가 되면 그 자리에서 끝나고 다시 이륙하지 않는다.
        let (flying, flyingScript, flyingClock) = make()
        flying.topicUpdated(topic("a", status: .boarding), takeoff: false)
        flying.topicUpdated(topic("a", status: .departed), takeoff: true)
        #expect(flyingScript.takeoffs == ["a"])
        flying.windowVisibilityChanged(false)
        flyingClock.advance(by: 31)
        flying.windowVisibilityChanged(true)
        flying.step(dt: 0.1, reduceMotion: false)
        #expect(flying.sceneIdle)
        #expect(flying.director.claim == nil)
        #expect(flyingScript.takeoffs == ["a"])
    }

    // ③(실제 장면 계산) 강도 하차 대기·이륙 중·새 기체 도착 중 어느 때 쉬어도 곧바로 평소 상태이고, 그 뒤 오래 돌려도 이륙이 생기지 않는다.
    @Test func realEngineRestsInPlaceWithoutLaterTakeoff() {
        // 강도 하차 대기(우주선, 소동 있음).
        var waiting = RunwayTestDriver.engine(craft: .rocket, heist: true, robbers: 7)
        RunwayTestDriver.start(&waiting)
        RunwayTestDriver.run(&waiting, until: { $0.flow.phase == .ready && $0.incident.heist != nil })
        waiting.apply(.finish(topicID: "top_a"))
        #expect(waiting.flow.wantGo)
        #expect(waiting.scene.heistHoldsTakeoff)
        waiting.rest()
        #expect(waiting.scene.phase == .idle)
        #expect(waiting.topicID == nil)
        #expect(waiting.incident.heist == nil)
        RunwayTestDriver.run(&waiting, 30)
        #expect(waiting.flow.takeoffs == 0)
        #expect(waiting.scene.phase == .idle)

        // 이륙 중: 떠난 기체 대신 새 기체가 서 있고, 이륙 수는 그대로다.
        var flying = RunwayTestDriver.engine(craft: .jet)
        flying.apply(.startAndFinish(topicID: "top_b", title: "끝난 일", flightCode: "HJ002"))
        RunwayTestDriver.run(&flying, 1)
        #expect(flying.scene.phase == .takeoff)
        flying.rest()
        #expect(flying.scene.phase == .idle)
        #expect(flying.flow.craft != .jet)
        #expect(flying.flow.planeX == RunwayTuning.planeX && flying.flow.planeY == 0)
        RunwayTestDriver.run(&flying, 30)
        #expect(flying.flow.takeoffs == 1)

        // 새 기체 도착 중.
        var arriving = RunwayTestDriver.engine(craft: .jet)
        arriving.apply(.startAndFinish(topicID: "top_c", title: "끝난 일", flightCode: "HJ003"))
        RunwayTestDriver.run(&arriving, until: { $0.flow.phase == .arrive })
        let craft = arriving.flow.craft
        arriving.rest()
        #expect(arriving.scene.phase == .idle)
        #expect(arriving.flow.craft == craft)
        #expect(arriving.flow.planeX == RunwayTuning.planeX)
        RunwayTestDriver.run(&arriving, 30)
        #expect(arriving.flow.takeoffs == 1)
    }

    // ④ 쉬는 동안 B가 시작하고 끝남(이륙 포함) → 장면 0회, 제외 목록 비어 있음.
    @Test func startsAndTakeoffsWhileRestingMakeNoSceneAndNoExclusion() {
        let (stage, script, clock) = make()
        stage.windowVisibilityChanged(false)
        clock.advance(by: 31)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        #expect(stage.director.claim == nil)
        #expect(stage.director.exclusions.isEmpty)
        stage.topicUpdated(topic("b", status: .departed), takeoff: true)
        stage.topicUpdated(topic("d", status: .holding), takeoff: false)
        stage.topicUpdated(topic("d", status: .delayed), takeoff: false)
        stage.snapshot([topic("e", status: .boarding)])
        #expect(script.applied.isEmpty)
        #expect(stage.director.exclusions.isEmpty)
        #expect(stage.topicsToVerify(listed: []).isEmpty)
    }

    // ⑤ 쉬는 동안 C가 시작하고, 창을 연 뒤 C의 이륙이 옴 → 시작을 보지 못한 주제이므로 곧바로 이륙 1회.
    @Test func unseenStartDuringRestTakesOffImmediatelyAfterReopening() {
        let (stage, script, clock) = make()
        stage.windowVisibilityChanged(false)
        clock.advance(by: 31)
        stage.topicUpdated(topic("c", status: .boarding), takeoff: false)
        stage.windowVisibilityChanged(true)
        stage.step(dt: 0.1, reduceMotion: false)
        stage.topicUpdated(topic("c", status: .departed), takeoff: true)
        #expect(script.applied == [.startAndFinish(topicID: "c", title: "주제 c", flightCode: "HJ-c")])
        #expect(script.takeoffs == ["c"])
    }

    // ⑦ 쉬는 상태 전환은 걸음(화면 갱신) 없이 시간만으로 일어난다. 무대가 만들어진 뒤 한 번도 보이지 않았어도 같다.
    @Test func restingHappensWithoutAnyFrame() {
        let script = FakeRunwayScript()
        let clock = ManualRestClock()
        let stage = RunwayStage.fake(script, clock: clock)
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        clock.advance(by: 29)
        #expect(!stage.resting)
        clock.advance(by: 2)
        #expect(stage.resting)
        #expect(stage.stepCount == 0)
        #expect(stage.director.claim == nil)
        #expect(script.rests == 1)
    }

    // ⑦ 실제 시계는 화면 갱신과 무관한 작업으로 울리고, 취소하면 울리지 않는다(짧은 시간으로 시계 자체만 본다).
    @Test func taskClockFiresOnTimeAloneAndCancels() async {
        var fired: [String] = []
        let clock = TaskRestClock()
        _ = clock.schedule(after: 0.01) { fired.append("kept") }
        let cancel = clock.schedule(after: 0.01) { fired.append("cancelled") }
        cancel()
        #expect(await waitUntil { fired.contains("kept") })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(fired == ["kept"])
    }
}

@Suite(.serialized) @MainActor struct RunwayRestModelTests {
    // ① 모델: A를 맡은 채 31초 보이지 않음 → 놓임. A의 이륙 이벤트는 장면 0회, TODAY 1 증가, 펫 알림 1회. 창을 다시 열면 평소.
    @Test func restingReleasesButCountsAndNotifies() async {
        let h = await RunwayHarness.make()
        defer { h.terminal.cleanup() }
        h.stage.windowVisibilityChanged(true)
        await h.emit("e1-1", "topic_a", no: 1, status: "HOLDING", from: "BOARDING")
        #expect(h.stage.director.claim?.topicID == "topic_a")
        let today = h.model.takeoff.todayCount
        h.stage.windowVisibilityChanged(false)
        h.clock.advance(by: 31)
        #expect(h.stage.director.claim == nil)
        await h.emit("e1-2", "topic_a", no: 1, status: "DEPARTED", from: "HOLDING", takeoff: true)
        #expect(h.script.scenes("topic_a") == 1)
        #expect(h.script.applied.filter { $0 == .finish(topicID: "topic_a") }.isEmpty)
        #expect(h.script.takeoffs.isEmpty)
        #expect(h.model.takeoff.todayCount == today + 1)
        #expect(h.model.takeoff.noticeBacklog.map(\.topicID) == ["topic_a"])
        #expect(h.model.petSnapshot.takeoff?.flightCode == "HJ001")
        h.stage.windowVisibilityChanged(true)
        h.stage.step(dt: 0.1, reduceMotion: false)
        #expect(h.stage.sceneIdle)
        #expect(h.script.takeoffs.isEmpty)
    }

    // ⑤ 모델: 쉬는 동안 C가 시작하고, 창을 연 뒤 C의 이륙 이벤트가 옴 → 곧바로 이륙 1회.
    @Test func unseenStartDuringRestTakesOffAfterReopening() async {
        let h = await RunwayHarness.make()
        defer { h.terminal.cleanup() }
        h.clock.advance(by: 31)
        #expect(h.stage.resting)
        await h.emit("e1-1", "topic_c", no: 3, status: "BOARDING", from: "DEPARTED")
        #expect(h.script.applied.isEmpty)
        h.stage.windowVisibilityChanged(true)
        await h.emit("e1-2", "topic_c", no: 3, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(h.script.applied == [.startAndFinish(topicID: "topic_c", title: "주제 topic_c", flightCode: "HJ003")])
        #expect(h.script.takeoffs == ["topic_c"])
    }

    // ⑥ 쉬는 동안 다시 연결 → 단건 조회 0회(맡은 주제·제외 주제가 목록에 없어도).
    @Test func reconnectWhileRestingLooksNothingUp() async {
        let h = await RunwayHarness.make {
            $0.plugin("GET", "/topics/topic_m", .ok(RunwayHarness.topicJSON("topic_m", project: "proj_m", no: 41, status: "BOARDING")))
            $0.plugin("GET", "/topics/topic_n", .ok(RunwayHarness.topicJSON("topic_n", project: "proj_m", no: 42, status: "BOARDING")))
        }
        defer { h.terminal.cleanup() }
        h.stage.windowVisibilityChanged(true)
        await h.emit("e1-1", "topic_m", project: "proj_m", no: 41, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_n", project: "proj_m", no: 42, status: "BOARDING", from: "DEPARTED")
        #expect(h.stage.topicsToVerify(listed: []) == ["topic_m", "topic_n"])
        h.stage.windowVisibilityChanged(false)
        h.clock.advance(by: 31)
        await h.reconnect()
        await h.reconnect(expire: true)
        await h.flush("e2-1")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(h.lookups("topic_m") == 0 && h.lookups("topic_n") == 0)
    }
}

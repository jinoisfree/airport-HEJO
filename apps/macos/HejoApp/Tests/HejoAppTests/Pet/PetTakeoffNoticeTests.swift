// 22.AC-09: 펫의 이륙 알림은 활주로 장면과 별개로 이륙 이벤트마다 한 번 나온다(장면을 만든 이륙, 겹쳐서 장면을 만들지 않은 이륙 모두).
// 같은 이벤트 id를 다시 받아도 알림이 늘지 않는다. 모델(모의 서버) → `petSnapshot` → `PetNoticeEngine`까지 이어서 본다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite(.serialized) @MainActor struct PetTakeoffNoticeTests {
    /// 알림 엔진을 한 번 돌리고, 새 이륙 알림이 나왔으면 그 알림을 돌려준다.
    private func pump(_ engine: inout PetNoticeEngine, _ model: TerminalModel, now: TimeInterval) -> PetNotice? {
        let fresh = engine.update(model.petSnapshot, now: now, paused: false, terminalOpen: false)
        guard fresh, engine.notice.id?.hasPrefix("takeoff:") == true else { return nil }
        return engine.notice
    }

    @Test func everyTakeoffEventGivesOneNoticeWithOrWithoutAScene() async {
        let h = await RunwayHarness.make(configure: { $0.takeoffNoticeDuration = .milliseconds(100) })
        defer { h.terminal.cleanup() }
        var engine = PetNoticeEngine()
        #expect(pump(&engine, h.model, now: 0) == nil)      // 연결된 첫 상태를 기준으로 삼는다

        // A가 장면을 맡고, 그동안 B(다른 프로젝트)가 시작해 제외된다.
        await h.emit("e1-1", "topic_p", project: "proj_a", no: 61, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_r", project: "proj_b", no: 62, status: "BOARDING", from: "DEPARTED")
        #expect(pump(&engine, h.model, now: 1) == nil)

        // A의 이륙(장면 있음) → 알림 1.
        await h.emit("e1-3", "topic_p", project: "proj_a", no: 61, status: "DEPARTED", from: "BOARDING", takeoff: true)
        let first = pump(&engine, h.model, now: 2)
        #expect(first?.headline == "HJ061 · 이륙")
        #expect(first?.detail == "작업이 끝났어요")
        #expect(first?.actions == [.openTerminal, .dismiss])
        h.stage.settle(h.script)

        // B의 이륙(겹쳐서 장면 없음) → 알림 1.
        await h.emit("e1-4", "topic_r", project: "proj_b", no: 62, status: "DEPARTED", from: "BOARDING", takeoff: true)
        let model = h.model
        #expect(await waitUntil { model.petSnapshot.takeoff?.flightCode == "HJ062" })
        let second = pump(&engine, h.model, now: 3)
        #expect(second?.headline == "HJ062 · 이륙")
        #expect(second?.id != first?.id)
        #expect(h.script.scenes("topic_p") == 1 && h.script.scenes("topic_r") == 0)

        // 같은 이벤트 id 재생 → 알림 없음.
        await h.emit("e1-4", "topic_r", project: "proj_b", no: 62, status: "DEPARTED", from: "BOARDING", takeoff: true, wait: false)
        await h.emit("e1-3", "topic_p", project: "proj_a", no: 61, status: "DEPARTED", from: "BOARDING", takeoff: true, wait: false)
        await h.flush("e1-5")
        #expect(pump(&engine, h.model, now: 4) == nil)
        #expect(h.model.takeoff.todayCount == 5)
    }

    // 세션이 바뀌어도(관측기를 새로 만들어도) 새 이륙의 알림 번호가 앞의 것과 겹치지 않아 알림이 빠지지 않는다.
    @Test func noticeAfterNewSessionIsNotMistakenForTheOldOne() async {
        let h = await RunwayHarness.make()
        defer { h.terminal.cleanup() }
        var engine = PetNoticeEngine()
        _ = pump(&engine, h.model, now: 0)
        await h.emit("e1-1", "topic_p", no: 71, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(pump(&engine, h.model, now: 1) != nil)
        await h.model.connectAndLoad()
        let model = h.model
        let ready = await waitUntil { model.eventStream == .live && model.takeoff.todayCount == 3 }
        #expect(ready)
        await h.emit("e2-1", "topic_q", no: 72, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(pump(&engine, h.model, now: 2)?.headline == "HJ072 · 이륙")
    }

    // 이륙 3개가 연달아 오면 펫 스냅샷의 이륙이 도착 순서대로 세 번 서로 다르게 바뀌어 알림이 3번 나온다. 재생은 늘지 않는다.
    // 알림 하나의 시간은 줄이되 전체 시험으로 메인 스레드가 밀려도 놓치지 않을 만큼 둔다(고정 대기 없이 바뀌는 것을 기다린다).
    @Test func backToBackTakeoffsEachGetTheirTurn() async {
        let h = await RunwayHarness.make(configure: { $0.takeoffNoticeDuration = .seconds(3) })
        defer { h.terminal.cleanup() }
        #expect(TerminalModel.takeoffNoticeDuration == .seconds(10))
        let model = h.model
        var engine = PetNoticeEngine()
        _ = pump(&engine, model, now: 0)
        var shown: [String] = []
        var ids: [Int] = []
        func see(_ code: String, now: TimeInterval) async {
            #expect(await waitUntil { model.petSnapshot.takeoff?.flightCode == code })
            if let id = model.petSnapshot.takeoff?.id { ids.append(id) }
            if let notice = pump(&engine, model, now: now) { shown.append(notice.headline) }
        }
        await h.emit("e1-1", "topic_s1", no: 81, status: "DEPARTED", from: "BOARDING", takeoff: true)
        await see("HJ081", now: 1)
        await h.emit("e1-2", "topic_s2", project: "proj_b", no: 82, status: "DEPARTED", from: "HOLDING", takeoff: true)
        await h.emit("e1-3", "topic_s3", no: 83, status: "DEPARTED", from: "PAGING", takeoff: true)
        // 같은 이벤트 재생은 차례 목록을 늘리지 않는다.
        await h.emit("e1-2", "topic_s2", project: "proj_b", no: 82, status: "DEPARTED", from: "HOLDING", takeoff: true, wait: false)
        await h.flush("e1-4")
        #expect(model.takeoff.noticeBacklog.map(\.flightCode).filter { $0 == "HJ082" }.count <= 1)
        await see("HJ082", now: 2)
        await see("HJ083", now: 3)
        #expect(shown == ["HJ081 · 이륙", "HJ082 · 이륙", "HJ083 · 이륙"])
        #expect(Set(ids).count == 3)
        #expect(await waitUntil { model.petSnapshot.takeoff == nil })
        #expect(pump(&engine, model, now: 10) == nil)
        #expect(model.takeoff.todayCount == 6)
    }

    // 이륙 3개가 연달아 온 직후 같은 서버로 세션을 새로 시작(다시 로그인·다시 연결)해도 이미 받은 알림 3개가 도착 순서대로
    // 한 번씩 나온다(아직 보이지 않은 것이 빠지거나, 이미 나온 것이 다시 나오지 않는다).
    // 알림 차례는 실제 시계로 넘어가고 이 시험은 다시 연결(connectAndLoad)이 끝난 뒤에야 펫을 본다. 전체 시험을 병렬로 돌릴 때
    // 다시 연결이 알림 두 개의 시간보다 오래 걸리면 가운데 알림이 보이지 않은 채 지나가므로, 알림 시간을 다시 연결보다 넉넉히 둔다.
    @Test func pendingNoticesSurviveASessionResetToTheSameServer() async {
        let h = await RunwayHarness.make(configure: { $0.takeoffNoticeDuration = .seconds(2) })
        defer { h.terminal.cleanup() }
        let model = h.model
        var engine = PetNoticeEngine()
        var now: TimeInterval = 0
        _ = pump(&engine, model, now: now)
        var sequence: [Int] = []
        var shown: [String] = []
        func record() {
            if let takeoff = model.petSnapshot.takeoff, sequence.last != takeoff.id { sequence.append(takeoff.id) }
            now += 1
            if let notice = pump(&engine, model, now: now) { shown.append(notice.headline) }
        }
        await h.emit("e1-1", "topic_s1", no: 91, status: "DEPARTED", from: "BOARDING", takeoff: true)
        record()
        await h.emit("e1-2", "topic_s2", no: 92, status: "DEPARTED", from: "HOLDING", takeoff: true)
        await h.emit("e1-3", "topic_s3", no: 93, status: "DEPARTED", from: "PAGING", takeoff: true)
        record()    // 세션을 새로 시작하기 직전에 보이는 알림(맨 앞)은 이미 펫에 나온 것이다
        await model.connectAndLoad()
        #expect(h.model.takeoff.noticeBacklog.isEmpty == false)
        record()
        #expect(await waitUntil {
            record()
            return model.petSnapshot.takeoff == nil
        })
        #expect(shown == ["HJ091 · 이륙", "HJ092 · 이륙", "HJ093 · 이륙"])
        #expect(sequence.count == 3 && Set(sequence).count == 3)
        // 새 세션의 첫 이륙은 앞의 것과 번호가 겹치지 않는다.
        _ = await waitUntil { model.eventStream == .live }
        await h.emit("e2-1", "topic_s4", no: 94, status: "DEPARTED", from: "BOARDING", takeoff: true)
        record()
        #expect(shown.last == "HJ094 · 이륙")
        #expect(Set(sequence).count == 4)
    }

    // 이륙 3개가 연달아 온 직후 다른 서버로 바꾸면, 앞 서버의 아직 보이지 않은 알림은 나오지 않는다. 새 서버의 이륙은 곧바로 나온다.
    @Test func pendingNoticesAreDroppedWhenSwitchingToAnotherServer() async {
        let h = await RunwayHarness.make(configure: { $0.takeoffNoticeDuration = .milliseconds(600) })
        defer { h.terminal.cleanup() }
        let model = h.model
        var engine = PetNoticeEngine()
        _ = pump(&engine, model, now: 0)
        await h.emit("e1-1", "topic_s1", no: 91, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(pump(&engine, model, now: 1)?.headline == "HJ091 · 이륙")
        await h.emit("e1-2", "topic_s2", no: 92, status: "DEPARTED", from: "HOLDING", takeoff: true)
        await h.emit("e1-3", "topic_s3", no: 93, status: "DEPARTED", from: "PAGING", takeoff: true)
        #expect(await model.changeAddress("http://localhost:9119") == nil)
        #expect(model.takeoff.noticeBacklog.isEmpty)
        #expect(model.petSnapshot.takeoff == nil)
        #expect(pump(&engine, model, now: 2) == nil)
        _ = await waitUntil { model.eventStream == .live }
        await h.emit("e2-1", "topic_s4", no: 94, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(model.takeoff.noticeBacklog.map(\.flightCode) == ["HJ094"])
        #expect(pump(&engine, model, now: 3)?.headline == "HJ094 · 이륙")
    }
}

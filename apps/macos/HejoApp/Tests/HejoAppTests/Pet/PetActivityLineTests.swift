// 작업 중 자세·말풍선 '작성 중'에 붙는 최신 활동 이름(`message.activity`의 `activity.label`) 시험. 순수 로직과 터미널 모델 사본까지.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

private func activity(_ id: String, _ kind: ActivityKind = .tool, name: String, label: String? = nil, state: ActivityState = .running,
                      context: String? = nil) -> Activity {
    Activity(id: id, kind: kind, name: name, label: label ?? name, context: context, state: state,
             startedAt: "2026-01-01T00:00:00Z", endedAt: state == .running ? nil : "2026-01-01T00:00:05Z")
}

@Suite struct PetActivityLineTests {
    // 규칙: 가장 최근에 시작한 '진행 중' 활동의 이름만 쓴다. 끝난 활동·활동 없음은 `nil`이다.
    @Test func latestRunningActivityWins() {
        let list = [activity("a1", name: "web_search", state: .done), activity("a2", .skill, name: "skill_view"), activity("a3", name: "terminal")]
        #expect(ActivityLine.latest(in: list) == ActivityLine(kind: .tool, text: "terminal"))
        #expect(ActivityLine.latest(in: Array(list.dropLast()))?.kind == .skill)
        #expect(ActivityLine.latest(in: [activity("a1", name: "x", state: .done), activity("a2", name: "y", state: .failed)]) == nil)
        #expect(ActivityLine.latest(in: []) == nil)
    }

    // 규칙: 생각 활동은 '생각 중'이라는 라벨로 보인다. 도구 인자·context는 말풍선에 쓰지 않는다.
    @Test func thinkingShowsLabelAndContextIsIgnored() {
        let thinking = Activity(id: "a1", kind: .thinking, name: "thinking", label: "생각 중", context: nil, state: .running, startedAt: "t")
        #expect(ActivityLine.latest(in: [thinking])?.text == "생각 중")
        let tool = activity("a2", name: "terminal", context: "비밀일 수 있는 긴 설명")
        #expect(ActivityLine.latest(in: [tool])?.text == "terminal")
    }

    // 규칙: 공백은 정리하고, 24자를 넘으면 23자 + …로 줄인다. 라벨이 비면 이름을 쓴다.
    @Test func textIsCleanedAndClipped() {
        #expect(ActivityLine.latest(in: [activity("a", name: "n", label: "  skill_view \n  x ")])?.text == "skill_view x")
        let long = String(repeating: "가", count: 40)
        let clipped = ActivityLine.latest(in: [activity("a", name: long)])?.text
        #expect(clipped == String(repeating: "가", count: 23) + "…" && clipped?.count == 24)
        #expect(ActivityLine.latest(in: [activity("a", name: "terminal", label: "")])?.text == "terminal")
    }

    // 규칙: 활동 이름은 작업 중이거나 답을 기다릴 때만 신호에 실린다. 연결이 없거나 쉬는 상태면 `nil`.
    @Test func signalsCarryActivityOnlyWhileWorking() {
        var snapshot = PetFixtures.snapshot(projects: [PetFixtures.project(.boarding)])
        snapshot.activity = ActivityLine(kind: .tool, text: "web_search")
        #expect(PetSignals(snapshot).activityName == "web_search" && PetSignals(snapshot).working)
        var idle = PetFixtures.snapshot(projects: [PetFixtures.project(.open)])
        idle.activity = ActivityLine(kind: .tool, text: "web_search")
        #expect(PetSignals(idle).activityName == nil)
        var offline = snapshot; offline.connected = false
        #expect(PetSignals(offline) == PetSignals())
        var streaming = PetFixtures.snapshot(last: PetFixtures.message("m1", state: .streaming), streaming: true)
        streaming.activity = ActivityLine(kind: .thinking, text: "생각 중")
        #expect(PetSignals(streaming).awaitingReply && PetSignals(streaming).activityName == "생각 중")
    }

    // 규칙: '작성 중' 말풍선(내 말의 답을 기다리는 중)은 종류가 그대로 writing이고, 줄 끝에 ' · 활동 이름'이 붙는다. 새 종류는 없다.
    @Test func writingBubbleShowsActivityName() {
        var snapshot = PetFixtures.snapshot(projects: [PetFixtures.project(.boarding, boarding: ["직원 A"])],
                                            last: PetFixtures.message("m1", state: .streaming), streaming: true)
        var engine = PetNoticeEngine()
        engine.update(snapshot, now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .writing && engine.notice.detail == "직원 A 작성 중…")
        snapshot.activity = ActivityLine(kind: .tool, text: "web_search")
        engine.update(snapshot, now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .writing && engine.notice.headline == "답변을 생각하고 있어요")
        #expect(engine.notice.detail == "직원 A 작성 중… · web_search")
        snapshot.activity = ActivityLine(kind: .skill, text: "skill_view")
        engine.update(snapshot, now: 2, paused: false, terminalOpen: false)
        #expect(engine.notice.detail == "직원 A 작성 중… · skill_view")
        snapshot.activity = nil
        engine.update(snapshot, now: 3, paused: false, terminalOpen: false)
        #expect(engine.notice.detail == "직원 A 작성 중…")
    }

    // 규칙: 그냥 도는 작업('프로젝트 · 작업 중')의 말풍선에도 같은 활동 이름이 붙는다. 활동이 없으면 이전 문구 그대로.
    @Test func runningProjectBubbleShowsActivityName() {
        var snapshot = PetFixtures.snapshot(projects: [PetFixtures.project(.boarding, boarding: ["직원 A", "직원 B"])])
        var engine = PetNoticeEngine()
        engine.update(snapshot, now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .writing && engine.notice.workState == .running && engine.notice.detail == "직원 A, 직원 B 작성 중…")
        snapshot.activity = ActivityLine(kind: .tool, text: "terminal")
        engine.update(snapshot, now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.headline == "프로젝트 A · 작업 중" && engine.notice.detail == "직원 A, 직원 B 작성 중… · terminal")
    }

    // 규칙: 허락 대기·오류 말풍선에는 활동 이름을 붙이지 않는다(그쪽이 우선이다).
    @Test func approvalAndFailureBubblesIgnoreActivity() {
        var snapshot = PetFixtures.snapshot(projects: [PetFixtures.project(.boarding)], pending: [PetFixtures.approval()])
        snapshot.activity = ActivityLine(kind: .tool, text: "terminal")
        var engine = PetNoticeEngine()
        engine.update(snapshot, now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .approval && !engine.notice.detail.contains("terminal"))
    }
}

@Suite @MainActor struct PetActivitySnapshotTests {
    // 규칙: 터미널 모델이 읽어 온 '쓰는 중인 직원 답'의 진행 중 활동 중 가장 최근 것이 펫 사본에 실린다. 끝난 답의 활동은 싣지 않는다.
    @Test func snapshotReadsStreamingMessageActivities() async throws {
        let server = PetScriptedServer()
        server.messagesJSON = #"""
        {"items":[{"id":"msg_example_13","topic_id":"topic_example_5","seq":6,"author_kind":"agent","author_profile":"atlas","delivery_id":"dlv_example_12","text":"작업 중","state":"streaming","recipients":null,"cleared":false,"error":null,"created_at":"2026-01-01T00:00:00Z","completed_at":null,"activities":[{"id":"act_example_3","kind":"tool","name":"web_search","label":"web_search","context":"검색어","state":"done","started_at":"2026-01-01T00:01:00Z","ended_at":"2026-01-01T00:02:00Z"},{"id":"act_example_4","kind":"skill","name":"skill_view","label":"skill_view","context":null,"state":"running","started_at":"2026-01-01T00:03:00Z","ended_at":null}],"activities_truncated":false}],"page":{"limit":50,"before":null,"after":null,"bytes_capped":false}}
        """#
        let model = try await petConnectedModel(server)
        defer { model.shutdown() }
        model.selectTopic("topic_example_5")
        try await petWait("메시지 읽기") { model.messages.items.count == 1 }
        #expect(model.petSnapshot.activity == ActivityLine(kind: .skill, text: "skill_view"))

        let finished = PetScriptedServer()
        finished.messagesJSON = server.messagesJSON.replacingOccurrences(of: "\"state\":\"streaming\"", with: "\"state\":\"completed\"")
        let other = try await petConnectedModel(finished)
        defer { other.shutdown() }
        other.selectTopic("topic_example_5")
        try await petWait("메시지 읽기") { other.messages.items.count == 1 }
        #expect(other.petSnapshot.activity == nil)
    }
}

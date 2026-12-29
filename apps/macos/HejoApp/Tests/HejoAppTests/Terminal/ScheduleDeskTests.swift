// 예약 화면이 실제 터미널 모델·채팅에 붙은 자리(REQ-SP-01·05·07). 모의 서버만 쓴다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 예약 경로를 흉내 내는 응답. atlas의 예약 하나가 `topic_b`로 결과를 보낸다.
private enum ScheduleRoutes {
    static let id = "a1b2c3d4e5f6"
    static let job = ScheduleID.job(profile: "atlas", jobID: id)

    static func jobs(status: String = "completed") -> String {
        #"[{"id":"\#(id)","profile":"atlas","name":"아침 브리핑","prompt":"정리해 줘","schedule":{"kind":"cron","expr":"0 9 * * *","display":"0 9 * * *"},"schedule_display":"0 9 * * *","enabled":true,"state":"scheduled","next_run_at":"2099-01-03T09:00:00+09:00","last_run_at":"2026-01-02T09:01:10+09:00","last_status":"\#(status == "completed" ? "ok" : "error")","deliver":"local","timezone":"Asia/Seoul","scheduler_heartbeat_age_s":9,"latest_execution":{"id":"exec_1","job_id":"\#(id)","source":"scheduler","status":"\#(status)","started_at":"2026-01-02T00:00:03+00:00","finished_at":"2026-01-02T00:01:10+00:00","error":null,"delivery_outcome":null},"live_execution":null}]"#
    }

    static func install(_ server: MockHejoServer, status: String = "completed") {
        ControlRoomScene.install(server)
        server.plugin("GET", "/agents", .ok(#"{"items":[{"profile":"atlas","display_name":"Atlas","role":null,"avatar_version":null},{"profile":"nova","display_name":"Nova","role":null,"avatar_version":null}]}"#))
        server.route("GET", "/api/cron/jobs") { .ok($0.query["profile"] == "atlas" ? jobs(status: status) : "[]") }
        server.route("GET", "/api/cron/jobs/\(id)/runs", .ok(#"{"runs":[],"limit":20}"#))
        server.plugin("GET", "/schedules", .ok(
            #"{"schedules":[{"profile":"atlas","job_id":"\#(id)","name":"아침 브리핑","destination":"topic","topic_id":"topic_b","pause_note":null,"paused_at":null,"seen_execution_id":null}],"moving":0}"#))
        server.plugin("GET", "/topics/topic_b", .ok(Fixture.topic("topic_b", title: "견적 정리", no: 2)))
    }

    static func result(_ id: String, topic: String, seq: Int) -> String {
        let base = Fixture.message(id, topic: topic, seq: seq, text: "정리했어요")
        return #"{"schedule":{"profile":"atlas","job_id":"\#(Self.id)","name":"아침 브리핑","ok":true},"# + base.dropFirst()
    }
}

@MainActor
@Suite("예약 화면과 터미널", .serialized)
struct ScheduleDeskTests {
    private func opened(status: String = "completed") async -> TerminalHarness {
        let harness = await TerminalHarness.make { ScheduleRoutes.install($0, status: status) }
        let model = harness.model
        #expect(await waitUntil { model.schedules.state.phase == .ready && model.headProject != nil })
        return harness
    }

    @Test("화면을 열지 않아도 연결되면 확인이 필요한 수를 읽는다")
    func badgeIsReadOnConnect() async {
        let harness = await opened(status: "failed")
        defer { harness.cleanup() }
        #expect(harness.model.schedules.state.attentionCount == 1)
        #expect(!harness.model.navigation.showingSchedule)
    }

    @Test("매일 새로 만들기가 40개를 넘으면 다음 쪽도 읽는다")
    func allDailyArtifacts() async throws {
        let items = LibraryBench.many(41).map { item in
            var item = item
            item.daily = true
            return item
        }
        func page(_ rows: [Artifact], after: String?) throws -> String {
            let result = ArtifactPage(items: rows, page: .init(limit: 40, after: after), total: items.count)
            return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        }
        let first = try page(Array(items.prefix(40)), after: "more")
        let last = try page(Array(items.suffix(1)), after: nil)
        let harness = await TerminalHarness.make { server in
            ScheduleRoutes.install(server)
            server.plugin("GET", "/artifacts") { req in .ok(req.query["after"] == "more" ? last : first) }
        }
        defer { harness.cleanup() }
        let schedules = harness.model.schedules
        #expect(await waitUntil { schedules.state.phase == .ready })
        #expect(schedules.state.list.total == 42)
        schedules.send(.select(.artifact("a41")))
        #expect(schedules.state.detail?.name == items.last?.title)
    }

    @Test("쪽 표시가 되풀이되면 끝없이 읽지 않고 멈춘다", .timeLimit(.minutes(1)))
    func repeatedArtifactPage() async throws {
        var item = LibraryBench.many(1)[0]
        item.daily = true
        let page = ArtifactPage(items: [item], page: .init(limit: 40, after: "same"), total: 1)
        let body = String(decoding: try JSONEncoder().encode(page), as: UTF8.self)
        let harness = await TerminalHarness.make { server in
            ScheduleRoutes.install(server)
            server.plugin("GET", "/artifacts") { _ in .ok(body) }
        }
        defer { harness.cleanup() }
        let schedules = harness.model.schedules
        #expect(await waitUntil { schedules.state.phase == .ready })
        #expect(schedules.state.list.total == 1)  // 읽지 못한 아티팩트만 빠지고 예약 목록은 보인다
    }

    @Test("헤드에게 말하기는 실제 관제실 대화를 열고, 닫거나 나가면 보던 대화로 돌아간다")
    func talkToHeadAndBack() async {
        let harness = await opened()
        defer { harness.cleanup() }
        let model = harness.model
        model.selectTopic("topic_b")
        model.openSchedule()
        #expect(model.navigation.showingSchedule && model.selectedTopicID == "topic_b")

        model.schedules.send(.talkToHead)
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        #expect(model.showsScheduleTalk(.head) && model.navigation.showingSchedule)

        model.schedules.send(.closeTalk)
        #expect(await waitUntil { model.selectedTopicID == "topic_b" })
        #expect(model.schedules.state.talk == nil && model.navigation.showingSchedule)

        model.schedules.send(.talkToHead)
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        model.navigation.leave { model.navigation.showChat() }
        #expect(!model.navigation.showingSchedule)
        #expect(await waitUntil { model.selectedProjectID == "proj_a" && model.selectedTopicID == "topic_b" })
    }

    @Test("결과가 온 대화를 옆 칸에 연다. 그 대화를 읽지 못하면 다른 대화를 보이지 않는다")
    func resultTopicOpensBeside() async {
        let harness = await opened()
        defer { harness.cleanup() }
        let model = harness.model
        #expect(model.selectedTopicID == "topic_a")
        model.openSchedule()
        model.schedules.send(.openTopic(ScheduleRoutes.job))
        #expect(await waitUntil { model.selectedTopicID == "topic_b" })
        guard let talk = model.schedules.state.talk else { Issue.record("대화 칸이 열리지 않았다"); return }
        #expect(model.showsScheduleTalk(talk))
        model.schedules.send(.closeTalk)
        #expect(await waitUntil { model.selectedTopicID == "topic_a" })

        harness.server.plugin("GET", "/topics/topic_b", .json(404, #"{"error":{"code":"topic_not_found","message":"없음"}}"#))
        model.schedules.send(.openTopic(ScheduleRoutes.job))
        #expect(await waitUntil { model.scheduleTalkFailed })
        #expect(model.selectedTopicID == "topic_a")
        #expect(model.schedules.state.talk.map(model.showsScheduleTalk) != true)
    }

    @Test("대화 칸이 열려 있지 않으면 예약 화면에서 보이지 않는 대화로 글이 가지 않는다")
    func hiddenConversationReceivesNothing() async {
        let harness = await opened()
        defer { harness.cleanup() }
        let model = harness.model
        model.setDraftText("보내지 않을 글")
        model.openSchedule()
        #expect(await model.sendDraft() == false)
        #expect(harness.server.writes.isEmpty)
    }

    @Test("결과 글의 표시를 누르면 그 예약이 골라진 예약 화면이 열린다")
    func markOpensTheSchedule() async throws {
        let harness = await opened()
        defer { harness.cleanup() }
        let model = harness.model
        harness.server.emit("message.created", id: "90", data:
            #"{"project_id":"proj_a","topic_id":"topic_a","message":\#(ScheduleRoutes.result("msg_result", topic: "topic_a", seq: 50)),"deliveries":[]}"#)
        #expect(await waitUntil { model.messages.items.contains { $0.schedule != nil } })
        let mark = try #require(model.messages.items.first { $0.schedule != nil }?.schedule)
        model.openSchedule(of: mark)
        #expect(model.navigation.showingSchedule)
        #expect(await waitUntil { model.schedules.state.selected == ScheduleRoutes.job && model.schedules.state.detail?.id == ScheduleRoutes.job })
    }

    @Test("쓰던 예약이 있으면 채팅으로 가기 전에 묻는다")
    func leavingAsksWhileWriting() async {
        let harness = await opened()
        defer { harness.cleanup() }
        let model = harness.model
        model.openSchedule()
        model.schedules.send(.newSchedule(text: "", profile: nil))
        #expect(await waitUntil { model.schedules.state.editor != nil })
        model.schedules.send(.setEditorDirty(true))
        var left = false
        model.navigation.leave { left = true }
        #expect(model.schedules.state.prompt == .discardDraft && !left && model.navigation.showingSchedule)
        model.schedules.send(.cancelPrompt)
        #expect(!left && model.schedules.state.editor != nil)
        model.navigation.leave { left = true }
        model.schedules.send(.confirmPrompt)
        #expect(left && !model.navigation.showingSchedule && model.schedules.state.editor == nil)
    }

    @Test("예약 작성 중 대화 이동을 취소하면 복귀할 곳이 유지되고, 확인하면 선택한 대화로 간다", arguments: [true, false])
    func changingChatWhileWriting(cancel: Bool) async throws {
        let harness = await opened()
        defer { harness.cleanup() }
        let model = harness.model
        model.selectTopic("topic_b")
        model.openSchedule()
        model.schedules.send(.talkToHead)
        try #require(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        model.schedules.send(.newSchedule(text: "", profile: nil))
        try #require(await waitUntil { model.schedules.state.editor != nil })
        model.schedules.send(.setEditorDirty(true))
        let moved = model.openInChat { $0.selectProject("proj_a", topic: "topic_a") }
        #expect(!moved && model.schedules.state.prompt == .discardDraft)
        if cancel {
            model.schedules.send(.cancelPrompt)
            #expect(model.navigation.showingSchedule && model.deskReturn?.topicID == "topic_b")
            model.navigation.leave { model.navigation.showChat() }
        }
        model.schedules.send(.confirmPrompt)
        let destination = cancel ? "topic_b" : "topic_a"
        #expect(await waitUntil { model.navigation.screen == .chat && model.selectedTopicID == destination })
    }

    @Test("받을 대화 목록은 관제실이 맨 앞이고 보관한 대화와 고객 대화는 없다")
    func topicChoices() async {
        let harness = await TerminalHarness.make { server in
            ScheduleRoutes.install(server)
            let customer = #"{"origin":{"kind":"customer","source":"instagram","hermes_session_id":"instagram_0000000000000000000000000000a001"},"# + Fixture.topic("topic_c", title: "고객", no: 3).dropFirst()
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "헤드라인 후보", no: 1), Fixture.topic("topic_old", title: "지난 일", no: 4, archived: true), customer],
                counts: Fixture.counts)))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.headProject != nil })
        let choices = await model.schedules.host.topics()
        #expect(choices.first?.id == ControlRoomScene.topicID && choices.first?.isHead == true)
        #expect(choices.contains { $0.id == "topic_a" })
        #expect(!choices.contains { ["topic_old", "topic_c"].contains($0.id) })
    }
}

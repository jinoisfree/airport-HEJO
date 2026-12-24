// 서버 이벤트와 응답 → 화면 모델 → 탑승권 상태를 실제 부품으로 이어 본다(docs/changes/head-voice-ticket).
// 모의 서버와 메모리 사진 저장소만 쓴다. 시각은 시험이 정하고, 정하지 않은 시험은 실제 시계로 0.3초 거르기까지 본다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 헤드가 topic_a에서 맡기고 직원이 topic_z에서 일하는 장면. 맡긴 일 `dlg_N`의 전달은 `dlv_N`이다.
enum TicketScene {
    struct Entry {
        var n = 1
        var state = "working"
        var stopped = false
        var delivery = true

        var json: String {
            #"{"delegation_id":"dlg_\#(n)","profile":"nova","topic_id":"topic_z","state":"\#(state)""#
                + (delivery ? #","delivery_id":"dlv_\#(n)""# : "") + (stopped ? #","stopped":true"# : "") + "}"
        }
    }

    static func link(_ n: Int = 1, role: String = "sent") -> DelegationLink {
        DelegationLink(
            id: "dlg_\(n)", role: role, profile: "nova", projectID: "proj_b", topicID: "topic_z", flightCode: "HJ00\(n + 2)", title: "자료 조사 \(n)")
    }

    static func topic(_ entries: [Entry], id: String = "topic_a", status: String = "BOARDING") -> String {
        let base = Fixture.topic(id, title: "행사 준비", no: 1, status: status)
        return entries.isEmpty ? base : base.dropLast() + #","waiting_on":[\#(entries.map(\.json).joined(separator: ","))]}"#
    }

    static func topics(_ entries: [Entry]) -> MockReply {
        .ok(Fixture.page([topic(entries), Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: Fixture.counts))
    }

    /// 맡겼다는 헤드의 답. 위임 줄 `count`개를 단다.
    static func answer(_ id: String = "msg_head", seq: Int, count: Int = 1, text: String = "맡겼어요") -> String {
        let links = (1...count).map { link($0) }.map {
            #"{"id":"\#($0.id)","role":"sent","profile":"nova","project_id":"proj_b","topic_id":"topic_z","flight_code":"\#($0.flightCode)","title":"\#($0.title)"}"#
        }
        return Fixture.message(id, seq: seq, text: text).dropLast() + #","delegations":[\#(links.joined(separator: ","))]}"#
    }

    /// 직원이 쓰는 중인 답.
    static func work(_ activities: [String], n: Int = 1, state: String = "streaming") -> String {
        Fixture.message("msg_w\(n)", topic: "topic_z", seq: n + 1, profile: "nova", text: "", state: state, delivery: "dlv_\(n)", activities: activities)
    }

    static func running(_ id: String, _ name: String, started: String = "2026-01-01T00:00:05Z") -> String {
        Fixture.activity(id, name: name, state: "running", started: started, ended: nil)
    }

    static func approval(_ n: Int = 1) -> String {
        Fixture.approval("pnd_\(n)", project: "proj_b", topic: "topic_z").replacingOccurrences(of: #""dlv_1""#, with: #""dlv_\#(n)""#)
    }

    static func install(_ server: MockHejoServer, _ entries: [Entry], count: Int = 1, work: [String] = []) {
        server.plugin("GET", "/projects/proj_a/topics", topics(entries))
        server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
            Fixture.message("msg_u1", seq: 1, user: true, text: "나눠서 맡겨 줘"), answer(seq: 2, count: count),
        ])))
        server.plugin("GET", "/topics/topic_z/messages", .ok(Fixture.page(work)))
    }
}

@MainActor
private final class TicketFlow {
    let h: TerminalHarness
    private var number = 0
    var model: TerminalModel { h.model }

    init(_ entries: [TicketScene.Entry], count: Int = 1, work: [String] = [], customize: (MockHejoServer) -> Void = { _ in }) async {
        h = await TerminalHarness.make {
            TicketScene.install($0, entries, count: count, work: work)
            customize($0)
        }
    }

    func close() {
        model.shutdown()
        h.cleanup()
    }

    func emit(_ name: String, _ data: String) {
        number += 1
        h.server.emit(name, id: "ticket_\(number)", data: data)
    }

    func update(_ entries: [TicketScene.Entry], status: String = "BOARDING") {
        emit("topic.updated", #"{"topic":\#(TicketScene.topic(entries, status: status)),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
    }

    func activity(_ activity: String, delivery: String = "dlv_1") {
        emit("message.activity", EventJSON.activity(topic: "topic_z", message: "msg_w1", delivery: delivery, activity))
    }

    func holder(_ n: Int = 1) -> TicketHolder {
        model.ticketHolders(links: [TicketScene.link(n)], headTopicID: "topic_a")[0]
    }

    var phase: TicketPhase? { holder().phase }
    var step: String? { holder().activity?.name }

    func reaches(_ phase: TicketPhase?) async -> Bool { await waitUntil { self.phase == phase } }
}

@Suite(.serialized) @MainActor struct VoiceTicketFlowTests {
    private typealias Entry = TicketScene.Entry

    // 맡김 → 단계 → 허락 → 결과 → 접힘(AC-1.1~1.4).
    @Test func delegationSpeaksFromStartToFinish() async throws {
        let f = await TicketFlow([], work: [TicketScene.work([TicketScene.running("act_1", "web_search")])])
        defer { f.close() }
        #expect(f.phase == nil)
        f.update([Entry()])
        #expect(await f.reaches(.working))
        #expect(await waitUntil { f.step == "web_search" }, "이미 하던 단계를 읽지 못했다")
        #expect(f.h.server.sent("GET", "/topics/topic_z/messages").count == 1)

        f.activity(Fixture.activity("act_1", name: "web_search"))
        #expect(await waitUntil { f.step == nil })
        f.activity(TicketScene.running("act_2", "read_file", started: "2026-01-01T00:00:09Z"))
        #expect(await waitUntil { f.step == "read_file" })

        f.emit("approval.requested", #"{"pending":\#(TicketScene.approval())}"#)
        #expect(await f.reaches(.asking(question: false)))
        f.emit("approval.resolved", #"{"pending_id":"pnd_1","topic_id":"topic_z","profile":"nova","delivery_id":"dlv_1","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#)
        #expect(await f.reaches(.working))

        f.update([Entry(state: "reporting")])
        #expect(await f.reaches(.arrived))
        f.update([], status: "DEPARTED")
        #expect(await f.reaches(nil))
        #expect(f.model.ticketMessageIDs(f.model.messages.items).isEmpty)
    }

    // 실패, 사용자가 멈춤, 건너뜀, 전달 번호가 없는 예전 서버(REQ-4).
    @Test func otherEndings() async {
        let f = await TicketFlow([Entry()])
        defer { f.close() }
        #expect(await f.reaches(.working))
        f.update([Entry(state: "failed")])
        #expect(await f.reaches(.failed))
        f.update([Entry(state: "reporting", stopped: true)])
        #expect(await f.reaches(.stopped))
        f.update([Entry(delivery: false)])
        #expect(await f.reaches(.working))
        #expect(f.step == nil)
        f.update([Entry(state: "reporting", delivery: false)])
        #expect(await f.reaches(.arrived))
        f.update([Entry()])
        #expect(await f.reaches(.working))
        f.update([])
        #expect(await f.reaches(nil), "건너뛴 일은 바로 접힌다")
    }

    // 같은 직원이 같은 주제에서 하는 다른 일은 말하지 않는다(AC-1.5).
    @Test func onlyTheDelegatedDeliverySpeaks() async {
        let f = await TicketFlow([Entry(), Entry(n: 2)], count: 2, work: [
            TicketScene.work([TicketScene.running("act_1", "web_search")]), TicketScene.work([TicketScene.running("act_2", "terminal")], n: 2),
        ])
        defer { f.close() }
        #expect(await waitUntil { f.step == "web_search" && f.holder(2).activity?.name == "terminal" })
        #expect(f.h.server.sent("GET", "/topics/topic_z/messages").count == 1, "같은 주제는 한 번만 읽는다")
        f.activity(TicketScene.running("act_9", "patch", started: "2026-01-01T00:01:00Z"), delivery: "dlv_other")
        f.activity(TicketScene.running("act_3", "read_file", started: "2026-01-01T00:01:00Z"), delivery: "dlv_2")
        #expect(await waitUntil { f.holder(2).activity?.name == "read_file" })
        #expect(f.step == "web_search")
    }

    // 항목이 잠깐 사라졌다 돌아오면 접히지 않고, 0.3초가 지나면 접힌다. 보고를 다시 시도하면 같은 위임으로 돌아온다(AC-1.1·1.6).
    @Test func briefDisappearanceIsIgnored() async {
        let f = await TicketFlow([Entry(state: "reporting")])
        defer { f.close() }
        var now: TimeInterval = 1000
        f.model.tickets.clock = { now }
        #expect(await f.reaches(.arrived))
        f.update([])
        #expect(await waitUntil { f.model.selectedTopic?.waitingOn.isEmpty == true })
        now += 0.2
        #expect(f.phase == .arrived)
        f.update([Entry(state: "reporting")])
        #expect(await waitUntil { f.model.selectedTopic?.waitingOn.isEmpty == false })
        now += 5
        try? await Task.sleep(for: .milliseconds(400))
        #expect(f.phase == .arrived)

        f.update([])
        #expect(await waitUntil { f.model.selectedTopic?.waitingOn.isEmpty == true })
        now += 0.31
        #expect(await f.reaches(nil))
        f.update([Entry(state: "reporting")])
        #expect(await f.reaches(.arrived))
    }

    // 주제를 나갔다 돌아오면 바로 지금 상태이고 단계를 다시 읽는다. 다른 주제의 줄은 상태를 모른다(AC-1.4).
    @Test func comingBackReadsAgain() async {
        let f = await TicketFlow([Entry()], work: [TicketScene.work([TicketScene.running("act_1", "web_search")])])
        defer { f.close() }
        #expect(await waitUntil { f.step == "web_search" })
        f.model.selectTopic("topic_b")
        #expect(f.phase == nil)
        f.h.server.plugin("GET", "/topics/topic_z/messages", .ok(Fixture.page([TicketScene.work([TicketScene.running("act_2", "patch")])])))
        f.model.selectTopic("topic_a")
        #expect(f.phase == .working)
        #expect(await waitUntil { f.step == "patch" })
        #expect(f.model.ticketHolders(links: [TicketScene.link()], headTopicID: "topic_b")[0].phase == nil)
        #expect(f.model.ticketHolders(links: [TicketScene.link()], headTopicID: nil)[0].phase == nil)
    }

    // 직원의 답을 읽지 못해도 안내 없이 일하는 중이다(AC-1.4).
    @Test func failedReadStaysQuiet() async {
        let f = await TicketFlow([Entry()]) {
            $0.plugin("GET", "/topics/topic_z/messages", .error(500, code: "internal", message: "오류"))
        }
        defer { f.close() }
        #expect(await waitUntil { !f.h.server.sent("GET", "/topics/topic_z/messages").isEmpty })
        #expect(await f.reaches(.working))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(f.step == nil && f.model.notice == nil)
    }

    // 다시 연결하면 놓친 단계를 다시 읽는다(AC-1.4).
    @Test func reconnectingReadsMissedSteps() async throws {
        let link = DroppableStreamServer(inner: MockHejoServer())
        let server = link.inner
        Fixture.installStandard(server)
        TicketScene.install(server, [Entry()], work: [TicketScene.work([TicketScene.running("act_1", "web_search")])])
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: link, credentialStore: InMemoryCredentialStore(.sessionCookie("sample")))
        let (settings, _, cleanup) = TestDefaults.make("ticket")
        defer { cleanup() }
        let model = TerminalModel(dependencies: TerminalDependencies(connector: connector).memoryPhotos(), settingsDefaults: settings)
        defer { model.shutdown() }
        await model.connectAndLoad()
        func step() -> String? { model.ticketHolders(links: [TicketScene.link()], headTopicID: "topic_a")[0].activity?.name }
        try #require(await waitUntil { step() == "web_search" && model.eventStream == .live && model.pendingLoaded })
        server.plugin("GET", "/topics/topic_z/messages", .ok(Fixture.page([
            TicketScene.work([Fixture.activity("act_1", name: "web_search"), TicketScene.running("act_2", "terminal", started: "2026-01-01T00:00:09Z")]),
        ])))
        link.expire()
        #expect(await waitUntil { step() == "terminal" })
    }

    // MARK: 먼저 온 알림

    // 주제 하나를 읽는 동안 보고 끝이 먼저 오면, 늦은 응답이 탑승권을 되살리지 않는다.
    @Test func lateTopicResponseDoesNotRevive() async throws {
        let f = await TicketFlow([]) {
            $0.plugin("GET", "/topics/topic_c", .ok(TicketScene.topic([Entry()], id: "topic_c")))
            $0.plugin("GET", "/topics/topic_c/messages", .ok(Fixture.page([])))
        }
        defer { f.close() }
        let gate = f.h.server.gate("GET", "/topics/topic_c")
        f.model.selectTopic("topic_c")
        try #require(await waitUntil { !f.h.server.sent("GET", "/topics/topic_c").isEmpty })
        #expect(f.model.selectedTopic == nil)
        f.emit("topic.updated", #"{"topic":\#(TicketScene.topic([], id: "topic_c", status: "DEPARTED")),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { f.model.selectedTopic?.status == .departed })
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.selectedTopic?.waitingOn.isEmpty == true)
        #expect(f.model.ticketHolders(links: [TicketScene.link()], headTopicID: "topic_c")[0].phase == nil)
    }

    // 목록을 읽는 동안에도 같다. 필터를 바꿔 내용이 잠깐 비어도 상태를 잃지 않는다(R-3).
    @Test func lateListResponseDoesNotRevive() async throws {
        let f = await TicketFlow([Entry(state: "reporting")])
        defer { f.close() }
        #expect(await f.reaches(.arrived))
        let gate = f.h.server.gate("GET", "/projects/proj_a/topics")
        f.model.setFilter(.active)
        try await Task.sleep(for: .milliseconds(500))
        #expect(f.phase == .arrived, "내용을 읽는 동안을 끝난 것으로 보았다")
        f.update([])
        #expect(await f.reaches(nil))
        gate.open()
        try #require(await waitUntil { f.model.topics.hasLoadedInitialPage })
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.phase == nil)
        #expect(f.model.topics.items.first { $0.id == "topic_a" }?.waitingOn.isEmpty == true)
    }

    // 내용이 늦게 와도 처음부터 허락을 기다리는 탑승권이다.
    @Test func lateTopicOpensAsAsking() async throws {
        let f = await TicketFlow([]) {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([TicketScene.approval()])))
            $0.plugin("GET", "/topics/topic_c", .ok(TicketScene.topic([Entry()], id: "topic_c")))
            $0.plugin("GET", "/topics/topic_c/messages", .ok(Fixture.page([])))
        }
        defer { f.close() }
        try #require(await waitUntil { !f.model.pending.items.isEmpty })
        // 시계가 멈춰 있어 0.3초를 기다려야 보이는 값은 끝내 보이지 않는다.
        f.model.tickets.clock = { 1000 }
        let gate = f.h.server.gate("GET", "/topics/topic_c")
        f.model.selectTopic("topic_c")
        try await Task.sleep(for: .milliseconds(100))
        gate.open()
        #expect(await waitUntil {
            f.model.ticketHolders(links: [TicketScene.link()], headTopicID: "topic_c")[0].phase == .asking(question: false)
        })
    }

    // 따라가기 신호는 한 답의 모두가 끝날 때 한 번만 바뀐다(R-2).
    @Test func followSignalChangesWhenTheTicketFolds() async {
        let f = await TicketFlow([Entry(), Entry(n: 2), Entry(n: 3)], count: 3)
        defer { f.close() }
        func mark() -> [String] { f.model.ticketMessageIDs(f.model.messages.items) }
        #expect(await waitUntil { mark() == ["msg_head"] })
        f.update([Entry(n: 2), Entry(n: 3)])
        #expect(await f.reaches(nil))
        #expect(mark() == ["msg_head"])
        f.update([])
        #expect(await waitUntil { mark().isEmpty })
    }
}

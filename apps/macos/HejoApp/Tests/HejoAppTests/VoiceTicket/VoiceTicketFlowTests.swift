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

    // 목록을 읽는 동안 다른 주제로 옮긴 뒤 온 마지막 알림도 지킨다. 돌아왔을 때 끝난 일이 되살아나지 않는다.
    @Test func lateListResponseKeepsTheLastUpdateAfterLeaving() async throws {
        let f = await TicketFlow([Entry()])
        defer { f.close() }
        #expect(await f.reaches(.working))
        let gate = f.h.server.gate("GET", "/projects/proj_a/topics")
        f.model.setFilter(.active)
        try await Task.sleep(for: .milliseconds(300))
        f.update([Entry(state: "reporting")])
        #expect(await f.reaches(.arrived))
        f.model.selectTopic("topic_b")
        f.update([])
        try await Task.sleep(for: .milliseconds(300))
        f.h.server.plugin("GET", "/projects/proj_a/topics", TicketScene.topics([]))
        gate.open()
        try #require(await waitUntil { f.model.topics.hasLoadedInitialPage })
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.topics.items.first { $0.id == "topic_a" }?.waitingOn.isEmpty == true)
    }

    // 필터를 바꿔 내용이 0.3초 넘게 비었다 같은 값으로 돌아와도 하던 말을 잃지 않는다.
    @Test func filterChangeKeepsTheStep() async throws {
        let f = await TicketFlow([Entry()], work: [TicketScene.work([TicketScene.running("act_1", "web_search")])])
        defer { f.close() }
        #expect(await waitUntil { f.step == "web_search" })
        // 다시 읽어서가 아니라 지켜서 남아야 한다.
        f.h.server.plugin("GET", "/topics/topic_z/messages", .ok(Fixture.page([])))
        let gate = f.h.server.gate("GET", "/projects/proj_a/topics")
        f.model.setFilter(.active)
        try await Task.sleep(for: .milliseconds(500))
        #expect(f.phase == .working && f.step == "web_search")
        gate.open()
        try #require(await waitUntil { f.model.topics.hasLoadedInitialPage })
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.phase == .working && f.step == "web_search")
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

    // 보고가 실패해 접혔다가 다시 시도하면 같은 위임의 탑승권이 돌아오고, 이미 보인 뒤집힘은 되풀이하지 않는다(AC-1.1·1.6).
    @Test func retriedReportDoesNotFlipTwice() async {
        let f = await TicketFlow([Entry()])
        defer { f.close() }
        #expect(await f.reaches(.working))
        var memory = Set<String>()
        func draw(_ tracker: TicketTracker, _ time: TimeInterval) -> TicketTracker {
            let next = tracker.updated(
                holders: [f.holder()], showsTools: true, visible: true, reduceMotion: false, pressedID: nil, seen: memory,
                now: Date(timeIntervalSinceReferenceDate: time))
            memory.formUnion(next.shown)
            return next
        }
        let working = draw(TicketTracker(), 0)
        f.update([Entry(state: "reporting")])
        #expect(await f.reaches(.arrived))
        #expect(draw(working, 5).flippedAt != nil)
        f.update([])
        #expect(await f.reaches(nil))
        f.update([Entry()])
        #expect(await f.reaches(.working))
        let again = draw(TicketTracker(), 20)
        f.update([Entry(state: "reporting")])
        #expect(await f.reaches(.arrived))
        #expect(draw(again, 25).flippedAt == nil)
    }

    // 가벼운 창은 `topicID`를 비워 결제 후 화면을 읽지 않지만, 상태는 `headTopicID`로 찾아 같은 탑승권을 보인다(AC-3.4).
    @Test func lightWindowShowsTheSameTicket() async {
        let f = await TicketFlow([Entry()])
        defer { f.close() }
        #expect(await f.reaches(.working))
        func height(_ headTopicID: String?) -> CGFloat {
            ViewProbe.fittingHeight(
                of: DelegationLinksView(links: [TicketScene.link()], model: f.model, topicID: "", headTopicID: headTopicID).memoryPhotos(), width: 448)
        }
        #expect(height("topic_a") == VoiceTicketCard.height)
        #expect(height("topic_b") == ClosedDelegationRow.height)
        #expect(height(nil) == ClosedDelegationRow.height)
    }
}


/// 실제 채팅 창에서 탑승권이 나타나고 접힐 때의 스크롤 자리와 누르기(AC-3.2, AC-1.8).
@Suite(.serialized, .oneWindow) @MainActor struct VoiceTicketWindowTests {
    private typealias Entry = TicketScene.Entry
    private static let tolerance: CGFloat = 8

    private func flow(_ entries: [Entry], count: Int) async -> TicketFlow {
        await TicketFlow(entries, count: count) { server in
            var items = (1...40).map { seq in
                Fixture.message("m\(seq)", seq: seq, user: seq % 2 == 1, text: "지난 대화 \(seq)입니다. 창보다 긴 목록을 만들려고 한 줄을 조금 길게 씁니다.")
            }
            items.append(TicketScene.answer(seq: 41, count: count))
            server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page(items)))
        }
    }

    private func show(_ model: TerminalModel) -> NSWindow {
        RowInteraction.show(TerminalRootView(model: model).environment(\.ticketFlipMemory, TicketFlipMemory()), size: CGSize(width: 1280, height: 768))
    }

    private func scrollView(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
        return view.subviews.lazy.compactMap { scrollView($0) }.first
    }

    /// 문서 높이, 보이는 영역의 위 끝, 맨 아래까지 남은 거리(목록 하단 여백 12를 뺀다).
    private func place(_ window: NSWindow) -> (height: CGFloat, top: CGFloat, distance: CGFloat)? {
        guard let scroll = scrollView(window.contentView), let document = scroll.documentView else { return nil }
        let (visible, height) = (scroll.documentVisibleRect, document.frame.height)
        let top = document.isFlipped ? visible.minY : height - visible.maxY
        return (height, top, height - 12 - top - visible.height)
    }

    private func settle(_ window: NSWindow) async throws -> (height: CGFloat, top: CGFloat, distance: CGFloat) {
        #expect(await waitUntil(timeout: .seconds(8)) { (place(window)?.distance ?? .infinity) <= Self.tolerance })
        try await Task.sleep(for: .milliseconds(900))
        return try #require(place(window))
    }

    // 새 메시지 없이 접히거나 나타나도 맨 아래에 머문다. 한 명은 낮아지고 세 명은 줄이 늘어 높아진다.
    @Test(arguments: [1, 3]) func stayingAtTheBottom(_ count: Int) async throws {
        let entries = (1...count).map { Entry(n: $0, state: "reporting") }
        let f = await flow(entries, count: count)
        defer { f.close() }
        let window = show(f.model)
        defer { RowInteraction.close(window) }
        let ticket = try await settle(window)
        #expect(ticket.distance <= Self.tolerance)

        f.update([])
        #expect(await f.reaches(nil))
        #expect(await waitUntil(timeout: .seconds(5)) { (place(window)?.height ?? ticket.height) != ticket.height })
        let folded = try await settle(window)
        #expect(folded.distance <= Self.tolerance)
        let rows = CGFloat(count) * ClosedDelegationRow.height + CGFloat(count - 1) * 5
        #expect(abs(folded.height - ticket.height - (rows - VoiceTicketCard.height)) <= 1)

        f.update(entries)
        #expect(await f.reaches(.arrived))
        #expect(await waitUntil(timeout: .seconds(5)) { place(window)?.height == ticket.height })
        #expect(try await settle(window).distance <= Self.tolerance)
    }

    // 위를 읽는 중이고 탑승권이 보이는 영역이나 그 아래에 있으면 보던 첫 줄이 움직이지 않는다.
    @Test(arguments: [40.0, 500.0]) func readingAboveStaysPut(_ amount: CGFloat) async throws {
        let f = await flow([Entry(state: "reporting")], count: 1)
        defer { f.close() }
        let window = show(f.model)
        defer { RowInteraction.close(window) }
        let start = try await settle(window)
        let scroll = try #require(scrollView(window.contentView))
        let document = try #require(scroll.documentView)
        let top = start.top - amount
        let y = document.isFlipped ? top : document.frame.height - scroll.contentView.bounds.height - top
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(300))
        let moved = try #require(place(window))
        try #require(moved.distance > Self.tolerance)

        f.update([])
        #expect(await f.reaches(nil))
        try await Task.sleep(for: .milliseconds(900))
        #expect(abs(try #require(place(window)).top - moved.top) <= 1)
        f.update([Entry()])
        #expect(await f.reaches(.working))
        try await Task.sleep(for: .milliseconds(900))
        #expect(abs(try #require(place(window)).top - moved.top) <= 1)
    }

    // 탑승권을 누르면 그 직원의 주제로 간다. 접힌 줄도 같다.
    @Test(arguments: ["reporting", nil]) func pressingOpensTheTopic(_ state: String?) async throws {
        let f = await flow(state.map { [Entry(state: $0)] } ?? [], count: 1)
        defer { f.close() }
        let window = show(f.model)
        defer { RowInteraction.close(window) }
        _ = try await settle(window)
        let nodes = RowInteraction.find(window, identifier: DelegationLinksView.accessibilityID)
        #expect(nodes.count == 1)
        await RowInteraction.click(window, try #require(nodes.first))
        #expect(await waitUntil { f.model.selectedTopicID == "topic_z" })
    }

    // 창이 보이고, 다른 화면이 덮지 않고, 스크롤 안에 있을 때만 움직인다. 보인 결과 도착은 기억에 남는다(AC-1.6·3.3).
    @Test(arguments: ["보임", "가려진 창", "덮은 화면", "스크롤 밖"]) func movesOnlyWhileVisible(_ place: String) async throws {
        let memory = TicketFlipMemory()
        let card = VoiceTicketCard(
            holders: [TicketHolder(link: TicketScene.link(), phase: .arrived)], showsTools: true, displayName: { _ in "Nova" }, open: { _ in })
        let view = ScrollView {
            VStack(spacing: 0) { Color.clear.frame(height: place == "스크롤 밖" ? 400 : 0); card }
        }
        .disabled(place == "덮은 화면").environment(\.ticketFlipMemory, memory).memoryPhotos()
        let window = CoverableWindow(
            contentRect: NSRect(x: 80, y: 80, width: 448, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isCovered = place == "가려진 창"
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        defer { RowInteraction.close(window) }
        if place == "보임" {
            #expect(await waitUntil(timeout: .seconds(8)) { memory.seen == ["dlg_1"] })
        } else {
            try await Task.sleep(for: .seconds(1))
            #expect(memory.seen.isEmpty)
        }
    }

    // 가벼운 창의 실제 채팅에서도 접힌 줄이 아니라 탑승권이다(AC-3.4).
    @Test func lightChatShowsTheTicket() async throws {
        let f = await TicketFlow([Entry()])
        defer { f.close() }
        #expect(await f.reaches(.working))
        let window = RowInteraction.show(
            ChatView(model: f.model).environment(\.isLightTerminal, true).memoryPhotos(), size: CGSize(width: 448, height: 700))
        defer { RowInteraction.close(window) }
        #expect(await waitUntil(timeout: .seconds(8)) {
            RowInteraction.find(window, identifier: DelegationLinksView.accessibilityID).contains { $0.label?.hasSuffix(TicketSpeech.idle) == true }
        })
    }

    // 작은 사진을 누르는 사이 3초 교대가 와도 누르던 직원의 주제가 열린다(AC-1.8).
    @Test func pressingAMateOutlastsTheTurn() async throws {
        var opened: [String] = []
        let holders = [1, 2].map { TicketHolder(link: TicketScene.link($0), phase: .working) }
        let card = VoiceTicketCard(holders: holders, showsTools: true, displayName: { _ in "Nova" }) { opened.append($0.id) }
            .environment(\.ticketFlipMemory, TicketFlipMemory()).memoryPhotos()
        let window = CoverableWindow(
            contentRect: NSRect(x: 80, y: 80, width: 470, height: 44), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: card)
        window.orderFront(nil)
        defer { RowInteraction.close(window) }
        func send(_ type: NSEvent.EventType, _ x: CGFloat) throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: 22), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        func turn() -> Double { Date.timeIntervalSinceReferenceDate / TicketTracker.turnLength }
        try await Task.sleep(for: .milliseconds(500))
        // 작은 사진의 자리를 찾는다. 앞자리가 바뀌어도 자리는 같다.
        var spot: CGFloat?
        for x in stride(from: CGFloat(150), to: 420, by: 5) where spot == nil {
            // 교대 바로 앞에서는 누른 직원과 앞자리를 견줄 수 없다.
            while turn().truncatingRemainder(dividingBy: 1) > 0.8 { try await Task.sleep(for: .milliseconds(50)) }
            opened = []
            let front = Int(turn().rounded(.down)) % 2
            try send(.leftMouseDown, x); try await Task.sleep(for: .milliseconds(30)); try send(.leftMouseUp, x)
            try await Task.sleep(for: .milliseconds(30))
            if let id = opened.first, id != holders[front].id { spot = x + 5 }
        }
        let x = try #require(spot)
        while !(0.75..<0.9).contains(turn().truncatingRemainder(dividingBy: 1)) { try await Task.sleep(for: .milliseconds(20)) }
        let mate = holders[1 - Int(turn().rounded(.down)) % 2].id
        opened = []
        try send(.leftMouseDown, x)
        try await Task.sleep(for: .seconds(1.2))
        try send(.leftMouseUp, x)
        #expect(await waitUntil(timeout: .seconds(3)) { !opened.isEmpty })
        #expect(opened == [mate])
    }

    // 여러 명이면 앞 직원의 자리는 그 직원, 작은 사진은 그 사진의 직원을 연다. 실제 조각을 넣어도 높이와 폭은 그대로다.
    @Test(arguments: [300.0, 470.0]) func pressingFrontAndMates(_ width: CGFloat) async throws {
        var opened: [String] = []
        let holders = [
            TicketHolder(link: TicketScene.link(1), phase: .working), TicketHolder(link: TicketScene.link(2), phase: .arrived),
            TicketHolder(link: TicketScene.link(3), phase: nil),
        ]
        let card = VoiceTicketCard(holders: holders, showsTools: true, displayName: { _ in "Nova" }) { opened.append($0.id) }
            .environment(\.ticketFlipMemory, TicketFlipMemory()).memoryPhotos()
        #expect(ViewProbe.fittingHeight(of: card, width: width) == VoiceTicketCard.height)
        let window = RowInteraction.show(card, size: CGSize(width: width, height: VoiceTicketCard.height))
        defer { RowInteraction.close(window) }
        try await Task.sleep(for: .milliseconds(300))
        func click(_ x: CGFloat) async {
            await RowInteraction.click(window, screenPoint: window.convertPoint(toScreen: CGPoint(x: x, y: 22)))
        }
        await click(20)
        #expect(await waitUntil(timeout: .seconds(5)) { opened == ["dlg_2"] })
        opened = []
        // 앞자리부터 오른쪽으로 훑는다. 맡긴 순서대로 작은 사진 둘이 있고, 조각은 다시 앞 직원이다.
        for x in stride(from: 20, to: width, by: 6) { await click(x) }
        let order = opened.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }.filter { $0 != "dlg_2" }
        #expect(order == ["dlg_1", "dlg_3"])
        #expect(opened.first == "dlg_2" && opened.last == "dlg_2")
    }
}

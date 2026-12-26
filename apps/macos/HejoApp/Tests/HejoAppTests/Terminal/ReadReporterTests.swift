// 읽은 순번을 서버에 알리는 규칙과 화면 모델의 연결을 본다. 입력 시각과 기다리기는 모두 시험이 정한다.
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 이미 줄 선 메인 스레드 일을 돌린다. '보내지 않는다'를 볼 때 쓴다.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// 입력 없는 시간과 확인 간격을 시험이 움직인다.
@MainActor
private final class Desk {
    var idle: TimeInterval = 0
    private(set) var checks = 0
    private var sleepers: [CheckedContinuation<Void, Never>] = []

    func attach(_ reporter: ReadReporter) {
        reporter.idle = { self.idle }
        reporter.wait = { _ in
            self.checks += 1
            await withCheckedContinuation { self.sleepers.append($0) }
        }
    }

    /// 확인할 때가 됐다. 다시 기다리기 시작했거나 끝날 때까지 돌린다.
    func tick() async {
        let due = sleepers
        sleepers = []
        for sleeper in due { sleeper.resume() }
        await settle()
    }
}

@MainActor
private final class Bench {
    struct Sent: Equatable { var topicID: String, seq: Int }
    let desk = Desk()
    var open: Set<String> = ["t"]
    var fails = false
    /// 켜면 `finish`를 부를 때까지 전송이 끝나지 않는다.
    var holds = false
    private(set) var sent: [Sent] = []
    private var flights: [CheckedContinuation<Void, Never>] = []
    private(set) var reporter: ReadReporter!

    init() {
        reporter = ReadReporter(
            isOpen: { [unowned self] in open.contains($0) },
            send: { [unowned self] topicID, seq in
                sent.append(Sent(topicID: topicID, seq: seq))
                if holds { await withCheckedContinuation { self.flights.append($0) } }
                if fails { throw HejoError.unexpected("시험") }
            })
        desk.attach(reporter)
    }

    var seqs: [Int] { sent.map(\.seq) }

    func show(_ seqs: Int..., topic: String = "t") async {
        for seq in seqs { reporter.shown(topicID: topic, seq: seq) }
        await settle()
    }

    func finish() async {
        let landing = flights
        flights = []
        for flight in landing { flight.resume() }
        await settle()
    }
}

@Suite @MainActor struct ReadReporterTests {
    // MARK: 규칙 1. 모아서 한 번

    @Test func rowsShownTogetherGoOnceAndNeverAgain() async {
        let b = Bench()
        await b.show(2, 5, 3)
        #expect(b.seqs == [5])
        await b.show(5, 4)
        #expect(b.seqs == [5])
        await b.show(6)
        await b.show(1, topic: "other")
        #expect(b.sent == [.init(topicID: "t", seq: 5), .init(topicID: "t", seq: 6), .init(topicID: "other", seq: 1)])
        #expect(b.desk.checks == 0, "자리를 비우지 않았으면 확인하는 반복이 없다")
    }

    @Test func readsDuringASendFollowOnceAtTheLargest() async {
        let b = Bench()
        b.holds = true
        await b.show(1)
        await b.show(2)
        await b.show(4)
        await b.show(3)
        #expect(b.seqs == [1])
        b.holds = false
        await b.finish()
        #expect(b.seqs == [1, 4])
    }

    // MARK: 규칙 2. 자리를 비움

    @Test func awayReadsWaitForInputThenGoOnce() async {
        let b = Bench()
        b.desk.idle = ReadReporter.awayAfter
        await b.show(1)
        #expect(b.seqs == [1], "딱 2분까지는 자리에 있는 것이다")
        b.desk.idle = ReadReporter.awayAfter + 1
        await b.show(2, 3)
        await b.desk.tick()
        await b.desk.tick()
        #expect(b.seqs == [1])
        #expect(b.desk.checks == 3)
        b.desk.idle = 1
        await b.desk.tick()
        #expect(b.seqs == [1, 3])
        await b.desk.tick()
        #expect(b.desk.checks == 3, "보낸 뒤에는 반복이 멈춘다")
    }

    @Test func awayReadsAreDroppedWhenNoLongerVisible() async {
        let b = Bench()
        b.desk.idle = 1000
        // 화면에서 사라진 글
        await b.show(2)
        b.reporter.hidden(topicID: "t", seq: 2)
        await b.desk.tick()
        #expect(b.desk.checks == 1, "남은 것이 없으면 자리를 비운 채여도 반복이 멈춘다")
        // 닫힌 대화
        await b.show(3)
        b.open = []
        b.desk.idle = 0
        await b.desk.tick()
        #expect(b.sent.isEmpty)
        // 버린 것이지 알린 것이 아니다.
        b.open = ["t"]
        await b.show(3)
        #expect(b.seqs == [3])
    }

    @Test func realIdleTimeNeedsNoPermission() {
        #expect(ReadReporter.systemIdle() >= 0)
    }

    // MARK: 규칙 3. 실패

    @Test func failureWaitsForTheNextShownRow() async {
        let b = Bench()
        b.fails = true
        await b.show(5)
        #expect(b.seqs == [5], "바로 되풀이하지 않는다")
        await b.show(4)
        #expect(b.seqs == [5, 5], "앞의 글이 보여도 읽은 마지막 순번을 보낸다")
        b.fails = false
        await b.show(5)
        await b.show(5)
        #expect(b.seqs == [5, 5, 5])
    }

    @Test func rowsReadDuringAFailingSendGoOnce() async {
        let b = Bench()
        b.fails = true
        b.holds = true
        await b.show(5)
        await b.show(5)
        await b.show(6)
        b.holds = false
        await b.finish()
        #expect(b.seqs == [5, 6])
    }

    // MARK: 규칙 4. 연결과 삭제

    @Test(arguments: [false, true])
    func droppedStateIgnoresLateResults(onlyTopic: Bool) async {
        let b = Bench()
        b.holds = true
        await b.show(5)
        await b.show(7)
        if onlyTopic { b.reporter.remove(topicID: "t") } else { b.reporter.reset() }
        await b.show(5)
        #expect(b.seqs == [5, 5])
        b.holds = false
        b.fails = true
        await b.finish()
        #expect(b.seqs == [5, 5], "옛 상태의 7은 나가지 않는다")
        b.fails = false
        await b.show(5)
        #expect(b.seqs == [5, 5, 5], "옛 전송의 결과가 새 상태를 알린 것으로 만들지 않는다")
    }

    @Test(arguments: [false, true])
    func droppedStateForgetsAwayReads(onlyTopic: Bool) async {
        let b = Bench()
        b.desk.idle = 1000
        await b.show(5)
        if onlyTopic { b.reporter.remove(topicID: "t") } else { b.reporter.reset() }
        b.desk.idle = 0
        await b.desk.tick()
        #expect(b.sent.isEmpty && b.desk.checks == 1)
    }

    @Test func heardAnswersIgnoreIdleTime() async {
        let b = Bench()
        b.desk.idle = 1000
        await b.show(4)
        b.reporter.heard(topicID: "t", seq: 4)
        await settle()
        #expect(b.seqs == [4])
        await b.desk.tick()
        #expect(b.desk.checks == 1, "이미 알린 글을 기다리지 않는다")
    }

    // MARK: 화면 모델

    private static let readPath = "/topics/topic_a/read"

    private func posted(_ h: TerminalHarness, _ path: String = readPath) -> [JSONValue?] {
        h.server.sent("POST", path).map { $0.json["seq"] }
    }

    private func message(_ seq: Int, delivery: String? = nil, author: AuthorKind = .agent, state: MessageState = .completed) -> Message {
        Message(
            id: "m\(seq)", topicID: "topic_a", seq: seq, authorKind: author, authorProfile: "atlas", deliveryID: delivery,
            text: "글", state: state, createdAt: Fixture.ts)
    }

    @Test func customerRowsAreReportedButLeaveTheUnreadMarkAlone() async throws {
        let h = await TerminalHarness.make { $0.plugin("POST", Self.readPath, .ok(#"{"topic_id":"topic_a","seq":1}"#)) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let desk = Desk()
        desk.attach(model.readReporter)
        h.server.emit("message.completed", id: "done", data: EventJSON.completed(
            message: Fixture.message("reply_7", seq: 7, text: "답"),
            delivery: Fixture.delivery("dlv_reply_7", message: "request", state: "done", reply: "reply_7")))
        try #require(await waitUntil { model.hasUnreadReply("topic_a") })

        model.replyDisplayed(message(8))
        #expect(await waitUntil { posted(h) == [.number(8)] })
        #expect(model.hasUnreadReply("topic_a"), "전달 없는 글은 이 앱의 새 글 표시를 바꾸지 않는다")

        model.replyDisplayed(message(9, delivery: "dlv_9"))
        #expect(!model.hasUnreadReply("topic_a"))
        #expect(await waitUntil { posted(h) == [.number(8), .number(9)] })

        // 내 글과 끝나지 않은 글, 창에 덮인 글은 알리지 않는다.
        model.replyDisplayed(message(10, author: .user))
        model.replyDisplayed(message(11, state: .streaming))
        model.overlay = .newTopic
        model.replyDisplayed(message(12))
        await settle()
        #expect(posted(h).count == 2)
    }

    /// 실제 목록이 전달 없는 글을 알리고, 자리를 비운 사이 창이 뒤로 가면 버린다.
    @Test func visibleRowsReportAndInactiveWindowsDoNot() async throws {
        let customer = Fixture.message("customer_9", seq: 9, text: "고객 문의")
            .replacingOccurrences(of: #""delivery_id":"dlv_customer_9""#, with: #""delivery_id":null"#)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([customer])))
            $0.plugin("POST", Self.readPath, .ok(#"{"topic_id":"topic_a","seq":9}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let desk = Desk()
        desk.attach(model.readReporter)
        desk.idle = 1000
        let topic = try #require(model.selectedTopic)
        func list(active: Bool) -> AnyView {
            AnyView(MessageList(model: model, topic: topic).frame(width: 480, height: 400)
                .environment(\.appearsActive, active)
                .environment(\.palette, TerminalPalette.make(isDark: true)))
        }
        let host = NSHostingView(rootView: list(active: true))
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 400)
        try #require(await waitUntil { host.layoutSubtreeIfNeeded(); return desk.checks == 1 })
        #expect(posted(h).isEmpty)

        host.rootView = list(active: false)
        // 뒤로 간 것이 화면에 반영되면 남은 것이 없어 반복이 멈춘다.
        for _ in 0..<20 { host.layoutSubtreeIfNeeded(); await settle() }
        await desk.tick()
        #expect(desk.checks == 1)
        desk.idle = 0
        await desk.tick()
        #expect(posted(h).isEmpty)

        host.rootView = list(active: true)
        #expect(await waitUntil { host.layoutSubtreeIfNeeded(); return posted(h) == [.number(9)] })
        withExtendedLifetime(host) {}
    }

    /// 자리를 비운 사이 본 글은 대화를 옮기거나, 지우거나, 다시 연결하면 나가지 않는다.
    @Test(arguments: ["stay", "move", "delete", "reconnect"])
    func awayReadsFollowTheOpenConversation(change: String) async {
        let h = await TerminalHarness.make {
            $0.plugin("DELETE", "/topics/topic_a", .ok(#"{"id":"topic_a","deleted":true}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let desk = Desk()
        desk.attach(model.readReporter)
        desk.idle = 1000
        model.replyDisplayed(message(5))
        await settle()
        switch change {
        case "move": model.selectTopic("topic_b")
        case "delete": #expect(await model.deleteTopic(id: "topic_a"))
        case "reconnect":
            let before = model.pluginClient?.connectionID
            model.reconnect()
            #expect(await waitUntil {
                model.pluginClient != nil && model.pluginClient?.connectionID != before && model.selectedTopicID == "topic_a"
            })
        default: break
        }
        desk.idle = 0
        await desk.tick()
        if change == "stay" {
            #expect(await waitUntil { posted(h) == [.number(5)] })
            #expect(model.notice == nil, "서버가 이 경로를 몰라도 안내하지 않는다")
        } else {
            #expect(posted(h).isEmpty)
        }
    }

    @Test func answersHeardInACallAreReported() async throws {
        let voice = "topic_voice", space = ControlRoomScene.projectID
        let topic = Fixture.topic(voice, project: space, title: "음성대화", no: 9, recipient: "default")
        let engine = FakeVoiceEngine()
        let h = await TerminalHarness.make({ server in
            ControlRoomScene.install(server)
            server.route("GET", "/api/status", .ok(#"{"version":"1.0.6","auth_required":true,"profiles":["default"]}"#))
            server.plugin("GET", "/head/voice", .ok(
                #"{"profile":"default","ready":true,"auth":"subscription","model":null,"voice":"","voices":[],"instructions":"","restorable":true}"#))
            server.route("GET", "/api/audio/voice-live/status", .ok(
                #"{"ok":true,"engines":{"gpt-live":{"available":true,"auth":"subscription"}}}"#))
            server.route("POST", "/api/audio/voice-live/session", .ok(
                #"{"ok":true,"session":{"id":"rtc_example_1"},"transport":{"type":"webrtc","sdp":"v=0 answer"},"protocol":"frameless_bidi"}"#))
            server.plugin("POST", "/projects/\(space)/topics", .created(topic))
            server.plugin("GET", "/topics/\(voice)", .ok(topic))
            server.plugin("GET", "/topics/\(voice)/messages", .ok(Fixture.page([])))
        }, makeVoiceEngine: { engine })
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        model.installPresentation(settings: PetSettings(defaults: h.settings))
        let desk = Desk()
        desk.attach(model.readReporter)
        desk.idle = 1000
        try #require(await waitUntil { model.head != nil })
        model.voiceCall.start()
        try #require(await waitUntil { engine.ready })
        await engine.post(.session(sdp: "v=0 offer", history: []))
        await engine.post(.phase(name: "listening", deep: false))
        try #require(model.voiceCall.topicID == voice)

        func finish(_ id: String, seq: Int, state: String = "completed", followUp: Bool = false) {
            var reply = Fixture.message(id, topic: voice, seq: seq, profile: "default", text: "회의가 두 건 있어요", state: state)
            if followUp { reply = #"{"follow_up":true,"# + reply.dropFirst() }
            h.server.emit("message.completed", id: "e-\(id)", data: EventJSON.completed(
                topic: voice, message: reply,
                delivery: Fixture.delivery("dlv_\(id)", message: "msg_v1", profile: "default", state: "done", reply: id)))
        }
        finish("stopped", seq: 2, state: "cancelled")
        finish("heard", seq: 3)
        #expect(await waitUntil { posted(h, "/topics/\(voice)/read") == [.number(3)] })
        #expect(!model.hasUnreadReply(voice))
        // 소리로 읽지 않는 후속 답은 안 읽음으로 남는다.
        finish("late", seq: 5, followUp: true)
        #expect(await waitUntil { model.hasUnreadReply(voice) })
        await settle()
        #expect(posted(h, "/topics/\(voice)/read").count == 1)
    }
}

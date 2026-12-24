// 서버 이벤트 → 화면 모델 → 비행 기억을 실제 부품으로 이어, 한 주제의 비행이 처음부터 끝까지 맞게 바뀌는지 본다.
// 시각은 시험이 정해 넣는다. 화면 배선은 `boardKnowsWhichRowsAreVisible`가 실제 창으로 본다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized) @MainActor struct WaitingFlowTests {
    /// 안내판이 하는 일을 시험 시각으로 대신한다. 지켜보는 주제는 topic_b다.
    @MainActor private final class Board {
        let h: TerminalHarness
        private var number = 0
        /// 시험이 정한 지금. 이벤트가 닿을 때도 이 시각이다.
        private var now: TimeInterval = 0
        var store: WaitingFlightStore { h.model.waitingFlights }
        var model: TerminalModel { h.model }
        var topic: Topic? { model.displayedTopics.first { $0.id == "topic_b" } }
        var flight: WaitingFlightStore.Flight? { store.flights["topic_b"] }
        var scene: WaitingScene? { flight?.playing?.scene }
        var craft: FlightCraft? { flight?.playing?.craft }
        /// 줄에 보이는 단어.
        var word: BoardDisplayKind? {
            topic.map {
                BoardPresentation(
                    status: flight?.status ?? model.waitingEntry($0).status, hasUnreadReply: model.hasUnreadReply($0.id), isInstagramUnread: false).kind
            }
        }

        init(_ h: TerminalHarness) {
            self.h = h
            store.clock = { [unowned self] in now }
        }

        func show(at now: TimeInterval) {
            self.now = now
            store.follow(model.displayedTopics.map(model.waitingEntry), screenVisible: true)
            store.setInViewport("topic_b", true)
        }

        private func emit(_ name: String, _ data: String) {
            number += 1
            h.server.emit(name, id: "flow_\(number)", data: data)
        }

        /// 주제의 새 값을 이벤트로 받아 시각 `now`에 화면에 넣는다.
        func update(_ status: String, waiting: [(id: String, state: String)] = [], pending: Int = 0, at now: TimeInterval) async throws {
            self.now = now
            let before = topic
            let list = waiting.map { #"{"delegation_id":"\#($0.id)","profile":"mira","topic_id":"topic_x","state":"\#($0.state)"}"# }
            let json = Fixture.topic("topic_b", title: "견적 정리", no: 2, status: status)
                .replacingOccurrences(of: #""pending_count":0"#, with: #""pending_count":\#(pending)"#)
                .dropLast() + #","waiting_on":[\#(list.joined(separator: ","))]}"#
            emit("topic.updated", #"{"topic":\#(json),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
            try #require(await waitUntil { self.topic != before }, "주제가 바뀌지 않았다")
            show(at: now)
        }

        func emitUpdate(_ status: String) {
            let json = Fixture.topic("topic_b", title: "견적 정리", no: 2, status: status)
            emit("topic.updated", #"{"topic":\#(json),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        }

        func answer(_ id: String, seq: Int, at now: TimeInterval) async throws {
            self.now = now
            emit("message.completed", EventJSON.completed(
                topic: "topic_b", message: Fixture.message(id, topic: "topic_b", seq: seq, text: "끝냈어요"),
                delivery: Fixture.delivery("dlv_\(id)", message: "request_b", state: "done", reply: id)))
            try #require(await waitUntil { self.model.latestAnswerSeq(topicID: "topic_b") == seq })
            show(at: now)
        }

        func ask(at now: TimeInterval) async throws {
            self.now = now
            emit("approval.requested", #"{"pending":\#(Fixture.approval("pnd_b", topic: "topic_b"))}"#)
            try #require(await waitUntil { !self.model.pending.items(forTopic: "topic_b").isEmpty })
            show(at: now)
        }

        func resolve(at now: TimeInterval) async throws {
            await model.perform(.respondApproval(try #require(model.pending.items(forTopic: "topic_b").first), .allowOnce))
            try #require(model.pending.items(forTopic: "topic_b").isEmpty)
            show(at: now)
        }
    }

    private func board(_ customize: (MockHejoServer) -> Void = { _ in }) async -> Board {
        let board = Board(await TerminalHarness.make {
            customize($0)
            $0.plugin("POST", "/pending/pnd_b/respond", .ok(#"{"id":"pnd_b","kind":"approval","state":"resolved","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        })
        board.show(at: 0)
        return board
    }

    // 직접 일함 → 답 도착: 착륙하고, 글자판은 내려앉을 때 넘어간다. 다 보이면 아무것도 남지 않는다.
    @Test func directWorkLandsWhenTheAnswerComes() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        #expect(b.flight == nil && b.word == .departed)
        try await b.update("BOARDING", at: 10)
        #expect(b.scene == .working && b.word == .boarding && b.flight?.profiles.isEmpty == true)
        try await b.answer("reply_1", seq: 2, at: 60)
        #expect(b.scene == .working)
        try await b.update("DEPARTED", at: 60.1)
        #expect(b.scene == .landing && b.word == .boarding)
        b.show(at: 60.1 + WaitingFlightTiming.landingFlip)
        #expect(b.scene == .landing && b.word == .arrived)
        b.show(at: 60.1 + WaitingFlightTiming.landingEnd)
        #expect(b.flight == nil && b.word == .arrived)
    }

    // 직접 일함 → 중단: 답이 없으므로 착륙 없이 비행기만 내린다.
    @Test func stoppedWorkDoesNotLand() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        try await b.update("DEPARTED", at: 20)
        #expect(b.flight == nil && b.word == .departed)
    }

    // 직접 → 맡김 → 내 답 필요 → 답함 → 보고 → 도착: 끝까지 같은 비행기 한 대다.
    @Test func delegationIsOneFlightFromStartToArrival() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        let craft = try #require(b.craft)
        try await b.update("BOARDING", waiting: [("hdg_1", "working")], at: 12)
        #expect(b.flight?.profiles == ["mira"])
        try await b.answer("reply_1", seq: 2, at: 15)
        try await b.update("DEPARTED", waiting: [("hdg_1", "working")], at: 15.1)
        #expect(b.scene == .working && b.word == .boarding && b.craft == craft, "맡겼다는 답은 결과가 아니다")
        try await b.ask(at: 20)
        #expect(b.scene == .asking && b.word == .paging && b.craft == craft)
        try await b.resolve(at: 30)
        #expect(b.scene == .working && b.word == .boarding && b.craft == craft)
        try await b.update("BOARDING", waiting: [("hdg_1", "reporting")], at: 40)
        try await b.answer("reply_2", seq: 3, at: 50)
        try await b.update("DEPARTED", at: 50.1)
        #expect(b.scene == .working && b.word == .boarding, "잠깐 사라진 것일 수 있어 기다린다")
        b.show(at: 50.1 + WaitingFlightTiming.reappearGrace)
        #expect(b.scene == .landing && b.word == .boarding && b.craft == craft && b.flight?.profiles == ["mira"])
        b.show(at: 55)
        #expect(b.flight == nil && b.word == .arrived)
    }

    // 직접 일할 때의 대기 항목: 서버 상태보다 먼저 와도 비행기 색과 글자판은 함께 바뀐다.
    @Test func directQuestionTurnsPlaneAndWordTogether() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        try await b.ask(at: 20)
        #expect(b.scene == .working && b.word == .boarding)
        try await b.update("HOLDING", pending: 1, at: 20.1)
        #expect(b.scene == .asking && b.word == .paging)
        try await b.resolve(at: 30)
        #expect(b.scene == .asking && b.word == .paging)
        try await b.update("BOARDING", at: 30.1)
        #expect(b.scene == .working && b.word == .boarding)
    }

    // 실패: 고장 나는 동안은 앞 단어, 그 뒤 ERROR. 보고가 먼저 끝나 서버 상태가 넘어가도 장면이 끝날 때까지 ERROR이고 착륙하지 않는다.
    @Test(arguments: [0.5, 3.0]) func failureKeepsItsWordUntilTheSceneEnds(reportedAfter: TimeInterval) async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("DEPARTED", waiting: [("hdg_1", "working")], at: 10)
        try await b.update("BOARDING", waiting: [("hdg_1", "failed")], at: 100)
        #expect(b.scene == .failed && b.word == .boarding)
        try await b.answer("reply_1", seq: 2, at: 100 + reportedAfter)
        try await b.update("DEPARTED", at: 100 + reportedAfter)
        #expect(b.scene == .failed && b.word == (reportedAfter < WaitingFlightTiming.failureFlip ? .boarding : .error))
        b.show(at: 100 + WaitingFlightTiming.failureFlip)
        #expect(b.scene == .failed && b.word == .error)
        b.show(at: 100 + WaitingFlightTiming.failureEnd - 0.1)
        #expect(b.scene == .failed && b.word == .error && b.flight?.profiles == ["mira"])
        b.show(at: 100 + WaitingFlightTiming.failureEnd)
        #expect(b.flight == nil && b.word == .arrived)
    }

    // 직접 하던 일의 실패는 한 번 움직이고 비행기를 내린 뒤 ERROR만 남긴다.
    @Test func directFailureLeavesOnlyTheWord() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        try await b.update("DELAYED", at: 20)
        #expect(b.scene == .failed && b.word == .boarding)
        b.show(at: 20 + WaitingFlightTiming.failureEnd)
        #expect(b.scene == nil && b.word == .error)
    }

    // 맡긴 일을 건너뛰면 결과가 없으므로 바로 내린다.
    @Test func skippedDelegationJustDisappears() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", waiting: [("hdg_1", "working")], at: 10)
        try await b.answer("reply_1", seq: 2, at: 11)
        try await b.update("DEPARTED", waiting: [("hdg_1", "working")], at: 11.1)
        try await b.update("DEPARTED", at: 20)
        #expect(b.flight == nil && b.word == .arrived)
    }

    // ACTIVE만 볼 때 끝나 목록에서 빠진 주제도 잊는다. 같은 주제의 다음 일은 새로 고른 비행기다.
    @Test func finishedWorkLeavesTheActiveListAndTheMemory() async throws {
        let b = await board {
            $0.plugin("GET", "/projects/proj_a/topics") { request in
                let working = request.query["filter"] == "active"
                return .ok(Fixture.page([Fixture.topic("topic_b", title: "견적 정리", no: 2, status: working ? "BOARDING" : "DEPARTED")], counts: Fixture.counts))
            }
        }
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        #expect(b.flight != nil)
        await b.model.perform(.setFilter(.active))
        try #require(await waitUntil { b.model.topicFilter == .active && b.topic?.status == .boarding })
        b.show(at: 15)
        try await b.answer("reply_1", seq: 2, at: 20)
        b.emitUpdate("DEPARTED")
        try #require(await waitUntil { b.topic == nil })
        b.show(at: 30)
        #expect(b.flight == nil)
    }

    // 다시 연결해도 진행 중인 일의 비행은 그대로다. 그사이 목록에서 없어진 주제는 끝났는지 알 수 없으므로 잊는다.
    @Test(arguments: [true, false]) func reconnectingKeepsOnlyListedFlights(stillListed: Bool) async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        let flight = try #require(b.flight?.playing)
        b.h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
            [Fixture.topic("topic_c", title: "새 주제", no: 4)]
                + (stillListed ? [Fixture.topic("topic_b", title: "견적 정리", no: 2, status: "BOARDING")] : []), counts: Fixture.counts)))
        await b.model.connectAndLoad()
        try #require(await waitUntil { b.model.displayedTopics.contains { $0.id == "topic_c" } })
        b.show(at: 20)
        #expect(b.flight?.playing == (stillListed ? flight : nil))
    }

    @Test func anotherServerForgetsEveryFlight() async throws {
        let address = ScenarioAddressStore("http://127.0.0.1:9119")
        let b = Board(await TerminalHarness.make(address: address.load()!))
        defer { b.model.shutdown(); b.h.cleanup() }
        b.show(at: 0)
        try await b.update("BOARDING", at: 10)
        #expect(b.flight != nil)
        address.save("http://127.0.0.1:9120")
        let load = Task { await b.model.connectAndLoad() }
        #expect(await waitUntil { b.store.flights.isEmpty })
        await load.value
    }

    @Test func deletingATopicForgetsItsFlight() async throws {
        let b = await board { $0.plugin("DELETE", "/topics/topic_b", .ok(#"{"id":"topic_b","deleted":true}"#)) }
        defer { b.model.shutdown(); b.h.cleanup() }
        try await b.update("BOARDING", at: 10)
        #expect(b.flight != nil)
        #expect(await b.model.deleteTopic(id: "topic_b"))
        #expect(b.flight == nil)
    }

    // AC-3.10: 채팅 머리도 맡기고 기다리는 동안 주제 줄과 같은 상태이고, 직접 하는 일은 서버 상태 그대로다.
    @Test func chatHeaderFollowsTheWaiting() async throws {
        let b = await board()
        defer { b.model.shutdown(); b.h.cleanup() }
        func status() throws -> TopicStatus {
            ChatBoardingPass(topic: try #require(b.topic), project: b.model.selectedProject, model: b.model).header.status
        }
        #expect(try status() == .departed)
        try await b.update("DEPARTED", waiting: [("hdg_1", "working")], at: 10)
        #expect(try status() == .boarding)
        try await b.ask(at: 11)
        #expect(try status() == .paging)
        try await b.resolve(at: 12)
        try await b.update("DEPARTED", waiting: [("hdg_1", "failed")], at: 13)
        #expect(try status() == .delayed)
        try await b.update("HOLDING", pending: 1, at: 14)
        #expect(try status() == .holding)
    }
}

/// 실제 창의 안내판이 보이는 줄에서만 비행기를 띄우는가(AC-3.5, AC-3.8).
@Suite(.serialized, .oneWindow) @MainActor struct WaitingBoardWindowTests {
    @Test func boardKnowsWhichRowsAreVisible() async throws {
        let many = (3...30).map { Fixture.topic("topic_\($0)", title: "주제 \($0)", no: $0, status: "BOARDING") }
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING"), Fixture.topic("topic_b", title: "견적 정리", no: 2)] + many,
                counts: Fixture.counts)))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let stage = Stage()
        let store = h.model.waitingFlights
        let window = CoverableWindow(
            contentRect: NSRect(x: 80, y: 80, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StageView(model: h.model, stage: stage))
        window.orderFront(nil)
        defer { RowInteraction.close(window) }
        func shown(_ id: String) -> Bool? { store.flights[id]?.isShown }

        #expect(await waitUntil { shown("topic_a") == true })
        #expect(store.flights["topic_a"]?.playing?.scene == .working)
        #expect(store.flights["topic_b"] == nil, "일이 없는 줄은 지켜보지 않는다")
        #expect(shown("topic_30") == false, "스크롤 밖의 줄은 보이지 않는 것이다")
        window.isCovered = true
        #expect(await waitUntil { shown("topic_a") == false })
        window.isCovered = false
        #expect(await waitUntil { shown("topic_a") == true })
        #expect(shown("topic_30") == false)
        // 설정 같은 다른 화면이 덮으면 안내판은 막히기만 한다.
        stage.covered = true
        #expect(await waitUntil { shown("topic_a") == false })
        stage.covered = false
        #expect(await waitUntil { shown("topic_a") == true })
        // 라이트 모드에 다녀와 안내판이 다시 만들어져도 같은 비행이다.
        let flight = store.flights["topic_a"]?.playing
        stage.present = false
        #expect(await waitUntil { shown("topic_a") == false })
        stage.present = true
        #expect(await waitUntil { shown("topic_a") == true })
        #expect(store.flights["topic_a"]?.playing == flight)
    }

    private final class Stage: ObservableObject {
        @Published var covered = false
        @Published var present = true
    }

    private struct StageView: View {
        let model: TerminalModel
        @ObservedObject var stage: Stage
        var body: some View {
            if stage.present { DeparturesBoard(model: model).disabled(stage.covered).memoryPhotos() } else { Color.clear }
        }
    }
}

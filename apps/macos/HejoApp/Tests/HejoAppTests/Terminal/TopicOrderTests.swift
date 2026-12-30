import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct TopicOrderTests {
    @Test func implicitReturnTargetSurvivesReordering() throws {
        let rows = try ["a", "b"].map { try JSONDecoder().decode(Topic.self, from: Data(topic($0, 1, nil).utf8)) }
        var focus = LightTopicFocus()
        focus.update(rows.map(\.id))
        let changed = Array(rows.reversed())
        focus.update(changed.map(\.id))
        #expect(changed[focus.index(in: changed)].id == "a")
        focus.update(["b"])
        #expect(focus.id == "b")
    }

    // 줄의 알림이 목록의 움직임보다 먼저 와도 처음 가리킨 줄을 강조하고, 포인터 밑으로 옮겨 온 줄은 강조하지 않는다.
    @Test func firstPointedRowIsHighlightedButRowsMovingUnderThePointerAreNot() {
        var focus = LightTopicFocus()
        focus.update(["a", "b", "c"])
        focus.hover("b", inside: true, moving: false)
        #expect(focus.id == "a")
        focus.pointerMoved()
        #expect(focus.id == "b")
        focus.hover("c", inside: true, moving: false)
        focus.hover("b", inside: false, moving: false)
        #expect(focus.id == "b", "순서가 바뀌어 포인터 밑에 온 줄이다")
        focus.hover("a", inside: true, moving: true)
        #expect(focus.id == "a")
        focus.hover("a", inside: false, moving: true)
        focus.update(["a", "b", "c"])
        focus.pointerMoved()
        #expect(focus.id == "a", "목록을 벗어나면 마지막 강조가 남는다")
    }

    @Test func pinnedRowsShowAPinAndSaySoWithoutChangingTheRowSize() throws {
        func decode(_ json: String) throws -> Topic { try JSONDecoder().decode(Topic.self, from: Data(json.utf8)) }
        let json = Fixture.topic("topic_a", title: "견적", no: 99_999)
        let plain = DepartureRow(topic: try decode(json), isSelected: false, visible: false)
        let marked = DepartureRow(topic: try decode(pinned(json, 2)), isSelected: false, visible: false)
        #expect(marked.rowLabel == plain.rowLabel + ", 고정됨")
        #expect(!plain.rowLabel.contains("고정"))
        let size = CGSize(width: CenterMetrics.boardRowMinimum, height: 40)
        /// 편명 칸의 핀 색(호박색) 화소가 놓인 가로 자리.
        func amber(_ row: DepartureRow) throws -> [Int] {
            #expect(ViewProbe.reportedSize(of: row, proposedWidth: size.width, height: 40) == size)
            let image = try #require(HeaderProbe.render(row.background(TerminalPalette.boardBackground), width: size.width, height: size.height))
            return (0..<78).filter { x in (0..<40).contains { RGBAImage.close(image.rgb(x, $0), 0xFFC53D, tolerance: 60) } }
        }
        #expect(try amber(plain).isEmpty)
        let pin = try amber(marked)
        let number = ViewProbe.naturalWidth(of: Text(BoardText.flightText(flightNo: 99_999)).font(.mono(12, .medium)))
        #expect(CGFloat(try #require(pin.first)) >= CenterMetrics.boardRowPadding + number, "가장 긴 편명과 겹치지 않는다")
    }

    @Test func stationaryPointerReleasesWithoutLeaving() async throws {
        let rows = try ["a", "b"].map { try JSONDecoder().decode(Topic.self, from: Data(topic($0, 1, nil).utf8)) }
        let order = TopicRowOrder()
        order.pressing = { false }
        order.hover(true, rows: rows)
        let next = Array(rows.reversed())
        #expect(order.arranged(next) == rows)
        #expect(await waitUntil(timeout: .seconds(2)) { !order.held })
        #expect(order.arranged(next) == next)
    }

    @Test func heldMouseButtonProtectsRowsUntilRelease() async throws {
        let rows = try ["a", "b"].map { try JSONDecoder().decode(Topic.self, from: Data(topic($0, 1, nil).utf8)) }
        let order = TopicRowOrder()
        var pressed = true
        order.pressing = { pressed }
        order.hover(true, rows: rows)
        try await Task.sleep(for: .milliseconds(500))
        #expect(order.arranged(Array(rows.reversed())) == rows)
        pressed = false
        #expect(await waitUntil(timeout: .seconds(2)) { !order.held })
    }

    private func pinned(_ json: String, _ order: Int) -> String {
        #"{"pin_order":\#(order),"# + json.dropFirst()
    }

    @Test func pinOrderAndStatusEventKeepTheOriginalConversation() async throws {
        let a = topic("topic_a", 3, "50", status: "DELAYED")
        let b = topic("topic_b", 2, "20")
        let c = topic("topic_c", 1, "10")
        let items = [a, pinned(b, 9), pinned(c, 4)]
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(items)))
        }
        defer { h.cleanup() }
        let model = h.model
        #expect(model.topics.items.map(\.id) == ["topic_a", "topic_b", "topic_c"])
        #expect(model.displayedTopics.map(\.id) == ["topic_a", "topic_c", "topic_b"], "진행 중인 주제가 고정보다 위다")
        let changed = pinned(b, 2).replacingOccurrences(of: #""title":"topic_b""#, with: #""title":"변경""#)
        h.server.emit("topic.updated", id: "pin", data:
            #"{"topic":\#(changed),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { model.topics.items[1].title == "변경" })
        #expect(model.displayedTopics.map(\.id) == ["topic_a", "topic_b", "topic_c"])
        #expect(model.selectedTopicID == "topic_a")
    }

    // 일하거나 새 답이 온 고정 주제는 '지금 볼 것'으로 한 번만 올라가고, 핀을 지키다가 읽으면 고정 자리로 돌아간다.
    @Test func pinnedTopicRisesWithANewAnswerAndReturnsToItsPlace() async throws {
        let items = [topic("topic_a", 4, "50"), pinned(topic("topic_b", 3, "20"), 1), pinned(topic("topic_c", 2, "10"), 2), topic("topic_d", 1, "40")]
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(items)))
            $0.plugin("GET", "/unread-topics", .ok(#"{"items":[{"topic_id":"topic_c","project_id":"proj_a","seq":2}]}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        #expect(await waitUntil(timeout: .seconds(3)) { m.displayedTopics.map(\.id) == ["topic_c", "topic_b", "topic_a", "topic_d"] })
        #expect(m.displayedTopics.first?.pinOrder == 2)
        m.selectTopic("topic_c")
        m.replyDisplayed(Message(id: "reply", topicID: "topic_c", seq: 2, authorKind: .agent, deliveryID: "d", text: "답", state: .completed, createdAt: Fixture.ts))
        #expect(await waitUntil { m.displayedTopics.map(\.id) == ["topic_b", "topic_c", "topic_a", "topic_d"] })
    }

    // 가리키는 동안 일이 끝나도 그 줄은 칸을 옮기지 않는다.
    @Test func hoverHoldsTheSectionOfARow() {
        func row(_ id: String) -> Topic {
            Topic(id: id, projectID: "p", title: id, flightNo: 1, flightCode: "HJ001", status: .departed, createdAt: Fixture.ts, updatedAt: Fixture.ts)
        }
        let order = TopicRowOrder()
        order.pressing = { false }
        #expect(order.rank(of: "a", now: 1) == 1)
        order.hover(true, rows: [row("a"), row("b")]) { $0.id == "a" ? 0 : 1 }
        #expect(order.rank(of: "a", now: 2) == 0)
        #expect(order.rank(of: "b", now: 0) == 1)
        #expect(order.rank(of: "new", now: 0) == 2)
        order.hover(false, rows: [Topic]())
        #expect(order.rank(of: "a", now: 2) == 2)
    }

    @Test func priorityBeyondRetentionLimitDoesNotScanFlightPages() async throws {
        let page = Fixture.page([topic("topic_a", 501, "50")], after: "next", counts: Fixture.counts)
        let rows = [pinned(topic("old", 1, nil), 2), topic("running", 2, "10", status: "BOARDING")]
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(page))
            $0.plugin("GET", "/recent-topics", .ok(#"{"items":[\#(rows.joined(separator: ","))],"truncated":true}"#))
        }
        defer { h.cleanup() }
        let m = h.model
        try #require(await waitUntil(timeout: .seconds(3)) { m.displayedTopics.map(\.id) == ["running", "old", "topic_a"] })
        #expect(m.selectedTopicID == "topic_a")
        #expect(h.server.sent("GET", "/projects/proj_a/topics").count == 1)
        let request = try #require(h.server.sent("GET", "/recent-topics").first)
        #expect(request.query["project_id"] == "proj_a")
        #expect(request.query["priority"] == "true")
        #expect(request.query["limit"] == "100")
        #expect(m.topics.items.map(\.id) == ["topic_a"])
        m.selectTopic("old")
        #expect(m.selectedTopic?.id == "old")
    }

    @Test func hoverHoldsOnlyPositionsAndPrefetchUsesThePageEdge() {
        func row(_ id: String) -> Topic {
            Topic(id: id, projectID: "p", title: id, flightNo: 1, flightCode: "HJ001",
                  status: .departed, createdAt: Fixture.ts, updatedAt: Fixture.ts)
        }
        let page = [row("a"), row("b"), row("c")]
        let order = TopicRowOrder()
        order.pressing = { false }
        order.hover(true, rows: page)
        var moved = page[2]
        moved.status = .boarding
        let next = [moved, row("d"), page[1], page[0]]
        let held = order.arranged(next)
        #expect(held.map(\.id) == ["a", "b", "c", "d"])
        #expect(held[2].status == .boarding)
        #expect(order.arranged([moved, page[0]]).map(\.id) == ["a", "c"])
        order.hover(false, rows: held)
        #expect(order.arranged(next) == next)
        #expect(TopicOrder.anchor(at: 3, count: 4, page: page) == "c")
        #expect(TopicOrder.anchor(at: 0, count: 4, page: page) == "a")
    }

    @Test func refreshKeepsNewArrivalsButNotReadOrDeletedRows() {
        let reporter = ReadReporter(isOpen: { _ in true }, send: { _, _ in })
        reporter.idle = { 0 }
        reporter.arrived(topicID: "a", seq: 1)
        reporter.arrived(topicID: "b", seq: 2)
        reporter.arrived(topicID: "c", seq: 3)
        let previous = reporter.unread
        reporter.arrived(topicID: "a", seq: 4)
        reporter.shown(topicID: "b", seq: 2)
        reporter.refresh(["b": ("p", 2)], replacing: previous)
        #expect(reporter.unread.mapValues { $0.seq } == ["a": 4])
        reporter.arrived(topicID: "c", seq: 3)
        #expect(reporter.unread["c"] == nil, "다른 기기에서 이미 읽은 글은 이벤트 재생으로 다시 켜지지 않는다")
        reporter.remove(topicID: "a")
        #expect(reporter.unread.isEmpty)
    }

    private func topic(_ id: String, _ no: Int, _ time: String?, status: String = "DEPARTED") -> String {
        Fixture.topic(id, title: id, no: no, status: status)
            .replacingOccurrences(of: #""last_message_at":"\#(Fixture.ts)""#,
                                  with: #""last_message_at":"# + (time.map { #""2026-01-01T00:00:\#($0)Z""# } ?? "null"))
    }

    @Test func activeAndUnreadShareOneGroupAndReadingDoesNotChangeSelection() async throws {
        let items = [
            topic("topic_a", 5, "50"), topic("empty", 4, nil), topic("topic_b", 3, "01"),
            topic("running", 2, "20", status: "BOARDING"), topic("waiting", 1, "30", status: "PAGING"),
        ]
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(items)))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(m.displayedTopics.map(\.id) == ["waiting", "running", "topic_a", "topic_b", "empty"])
        let answer = Fixture.message("reply", topic: "topic_b", seq: 2, text: "답")
            .replacingOccurrences(of: #""completed_at":"\#(Fixture.ts)""#, with: #""completed_at":"2026-01-01T00:00:25Z""#)
        h.server.emit("message.completed", id: "answer", data: EventJSON.completed(
            topic: "topic_b", message: answer, delivery: Fixture.delivery("dlv_reply", message: "question", state: "done")))
        try #require(await waitUntil { m.hasUnreadReply("topic_b") })
        #expect(m.displayedTopics.map(\.id) == ["waiting", "topic_b", "running", "topic_a", "empty"])
        #expect(m.selectedTopicID == "topic_a")
        #expect(m.topics.items.map(\.id) == ["topic_a", "empty", "topic_b", "running", "waiting"])
        m.selectTopic("topic_b")
        m.replyDisplayed(Message(id: "reply", topicID: "topic_b", seq: 2, authorKind: .agent,
                                 deliveryID: "dlv_reply", text: "답", state: .completed, createdAt: Fixture.ts))
        #expect(m.displayedTopics.map(\.id) == ["waiting", "running", "topic_a", "topic_b", "empty"])
        #expect(m.selectedTopicID == "topic_b")
    }

    @Test func unreadOnServerPrecedesMoreRecentReadTopic() async {
        let items = [topic("topic_a", 2, "50"), topic("topic_b", 1, "10")]
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(items)))
            $0.plugin("GET", "/unread-topics", .ok(#"{"items":[{"topic_id":"topic_b","project_id":"proj_a","seq":2}]}"#))
        }
        defer { h.cleanup() }
        #expect(await waitUntil(timeout: .seconds(3)) { h.model.displayedTopics.first?.id == "topic_b" })
        #expect(h.model.hasUnreadReply("topic_b"))
        #expect(h.model.hasUnread(projectID: "proj_a"))
        #expect(h.model.selectedTopicID == "topic_a")
    }

    @Test func activeTopicBeyondFirstPageIsFoundWithoutMovingTheSelection() async {
        let first = Fixture.page([topic("topic_a", 2, "50")], after: "next", counts: Fixture.counts)
        let next = Fixture.page([topic("topic_b", 1, "10", status: "BOARDING")], before: "back", counts: Fixture.counts)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics") { request in
                .ok(request.query["after"] == "next" ? next : first)
            }
        }
        defer { h.cleanup() }
        #expect(await waitUntil(timeout: .seconds(3)) { h.model.displayedTopics.first?.id == "topic_b" })
        #expect(h.model.selectedTopicID == "topic_a")
        #expect(h.model.topics.items.map(\.id) == ["topic_a", "topic_b"])
    }

    @Test func pinMenuWorksWithoutWaitingForAnEventAndLimitKeepsTheOrder() async throws {
        let a = topic("topic_a", 2, "50", status: "HOLDING")
        let b = topic("topic_b", 1, "10")
        let c = topic("topic_c", 3, "40")
        let pin = pinned(b, 4)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([c, a, b])))
            $0.plugin("GET", "/topics/topic_c/messages", .ok(Fixture.page([])))
            $0.plugin("PUT", "/topics/topic_b/pin") { request in
                .ok(request.json["pinned"] == .bool(true) ? pin : b)
            }
            $0.plugin("PUT", "/topics/topic_a/pin", .error(409, code: "topic_pin_limit"))
        }
        defer { h.cleanup() }
        let m = h.model
        let initial = try #require(m.displayedTopics.last)
        #expect(initial.pinOrder == nil)
        #expect(m.displayedTopics.map(\.id) == ["topic_a", "topic_c", "topic_b"])
        await m.setTopicPinned(initial, pinned: true)
        try #require(await waitUntil { m.displayedTopics[1].pinOrder == 4 })
        #expect(m.displayedTopics.map(\.id) == ["topic_a", "topic_b", "topic_c"])
        #expect(m.selectedTopicID == "topic_c")
        await m.setTopicPinned(m.displayedTopics[0], pinned: true)
        #expect(m.notice == "프로젝트마다 주제를 3개까지 고정할 수 있어요.")
        #expect(m.displayedTopics.map(\.id) == ["topic_a", "topic_b", "topic_c"])
        await m.setTopicPinned(m.displayedTopics[1], pinned: false)
        #expect(await waitUntil { m.displayedTopics.map(\.id) == ["topic_a", "topic_c", "topic_b"] })
        #expect(h.server.sent("PUT", "/topics/topic_b/pin").map { $0.json["pinned"] } == [.bool(true), .bool(false)])
    }

    @Test func anotherDeviceReadingClearsTheDotAndRankWhileConnected() async throws {
        let items = [topic("topic_a", 2, "50"), topic("topic_b", 1, "10")]
        let h = await TerminalHarness.make(ready: false) {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(items)))
            $0.plugin("GET", "/unread-topics", .ok(#"{"items":[{"topic_id":"topic_b","project_id":"proj_a","seq":4}]}"#))
        }
        let m = h.model
        defer { m.shutdown(); h.cleanup() }
        m.unreadRefreshInterval = .milliseconds(100)
        await h.waitReady()
        try #require(await waitUntil { m.hasUnreadReply("topic_b") })
        #expect(m.displayedTopics.first?.id == "topic_b")
        h.server.plugin("GET", "/unread-topics", .ok(#"{"items":[]}"#))
        try #require(await waitUntil(timeout: .seconds(3)) { !m.hasUnreadReply("topic_b") })
        #expect(!m.hasUnread(projectID: "proj_a"))
        #expect(m.displayedTopics.first?.id == "topic_a")
        #expect(m.eventStream == .live)
    }

    // 금융 창을 연 적이 없어 금융 공간의 id를 모르는 상태다. 서버 목록이 프로젝트를 알려 준 주제는 고르지 않은 프로젝트여도 다른 기기의 읽음을 따르고,
    // 서버 목록에 실리지 않는 금융 주제(계약 6절)의 답은 남는다.
    @Test func anotherDeviceReadingClearsEveryProjectButFinance() async throws {
        func answered(_ topic: String) -> String {
            EventJSON.completed(
                topic: topic, message: Fixture.message("msg_\(topic)", topic: topic, seq: 4, text: "답", delivery: "dlv_\(topic)"),
                delivery: Fixture.delivery("dlv_\(topic)", message: "msg_q", state: "done", reply: "msg_\(topic)"))
        }
        let rows = [("topic_b", "proj_a"), ("topic_z", "proj_b"), ("topic_y", "proj_b")]
            .map { #"{"topic_id":"\#($0)","project_id":"\#($1)","seq":4}"# }.joined(separator: ",")
        let h = await TerminalHarness.make(ready: false) {
            $0.plugin("GET", "/unread-topics", .ok(#"{"items":[]}"#))
        }
        let m = h.model
        defer { m.shutdown(); h.cleanup() }
        m.unreadRefreshInterval = .milliseconds(50)
        await h.waitReady()
        try #require(m.financeProject == nil && m.selectedProjectID == "proj_a")
        // topic_y와 topic_fin의 답은 이벤트로 먼저 온다. 완료 이벤트에는 프로젝트가 없다.
        for id in ["topic_y", "topic_fin"] { h.server.emit("message.completed", id: id, data: answered(id)) }
        try #require(await waitUntil { m.hasUnreadReply("topic_y") && m.hasUnreadReply("topic_fin") })
        h.server.plugin("GET", "/unread-topics", .ok(#"{"items":[\#(rows)]}"#))
        try #require(await waitUntil { m.hasUnreadReply("topic_b") && m.hasUnreadReply("topic_z") })
        #expect(m.hasUnread(projectID: "proj_a") && m.hasUnread(projectID: "proj_b"))

        h.server.plugin("GET", "/unread-topics", .ok(#"{"items":[]}"#))
        for id in ["topic_b", "topic_z", "topic_y"] {
            #expect(await waitUntil(timeout: .seconds(3)) { !m.hasUnreadReply(id) }, "\(id): 다른 기기에서 읽었다")
        }
        #expect(!m.hasUnread(projectID: "proj_a") && !m.hasUnread(projectID: "proj_b"))
        let count = h.server.sent("GET", "/unread-topics").count
        try #require(await waitUntil { h.server.sent("GET", "/unread-topics").count >= count + 3 })
        #expect(m.hasUnreadReply("topic_fin"), "금융 주제는 목록에 없다고 읽은 것이 아니다")
    }

    @Test func latePinResponseCannotUndoAnotherDevicesUnpin() async throws {
        let b = topic("topic_b", 1, "10")
        let pin = pinned(b, 4)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([topic("topic_a", 2, "50"), b])))
            $0.plugin("PUT", "/topics/topic_b/pin", .ok(pin))
        }
        let m = h.model
        let gate = h.server.gate("PUT", "/topics/topic_b/pin")
        defer { gate.open(); m.shutdown(); h.cleanup() }
        let target = try #require(m.displayedTopics.last)
        let request = Task { await m.setTopicPinned(target, pinned: true) }
        try #require(await waitUntil { h.server.sent("PUT", "/topics/topic_b/pin").count == 1 })
        for (id, row) in [("pin", pin), ("unpin", b)] {
            h.server.emit("topic.updated", id: id, data:
                #"{"topic":\#(row),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
            let expected = id == "pin" ? "topic_b" : "topic_a"
            try #require(await waitUntil { m.displayedTopics.first?.id == expected })
        }
        gate.open()
        await request.value
        #expect(m.displayedTopics.last == target)
        #expect(m.selectedTopicID == "topic_a")
    }
}

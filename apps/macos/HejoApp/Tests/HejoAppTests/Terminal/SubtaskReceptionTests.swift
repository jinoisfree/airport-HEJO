import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor struct SubtaskReceptionTests {
    private static let old = "2026-01-01T00:00:00Z"
    private static let fresh = "2026-01-01T00:00:08Z"

    private func tasks(_ stamp: String) throws -> TopicSubtasks {
        let json = #"{"revision":"r","items":[{"id":"first","title":"첫 갈래","state":"working","instructed_at":"\#(stamp)"}]}"#
        return try JSONDecoder().decode(TopicSubtasks.self, from: Data(json.utf8))
    }

    @Test func reconnectKeepsManualFoldAndDoesNotReplay() throws {
        let memory = SubtaskBoardMemory()
        memory.attach(server: "a", user: "one")
        _ = memory.receive(["t": try tasks(Self.old)], animate: true, now: 1)
        let sent = try tasks(Self.fresh)
        _ = memory.receive(["t": sent], animate: true, now: 2)
        _ = memory.toggle("t")
        memory.pause()
        memory.attach(server: "a", user: "one")
        _ = memory.receive(["t": nil], animate: true, now: 3)
        let result = memory.receive(["t": sent], animate: true, now: 4)
        #expect(result["t"]?.open == false)
        #expect(memory.inboxes["t"]?.unread["first"]?.start == nil)
        #expect(memory.inboxes["t"]?.unread["first"]?.stamp == Timestamp.date(from: Self.fresh))
    }

    @Test func serverSwitchDiscardsOldFoldAndInstructionTime() throws {
        let memory = SubtaskBoardMemory()
        let sent = try tasks(Self.fresh)
        memory.attach(server: "a", user: "one")
        _ = memory.receive(["t": try tasks("2026-01-01T00:00:45Z")], animate: true, now: 1)
        _ = memory.toggle("t")
        memory.attach(server: "b", user: "one")
        let result = memory.receive(["t": sent], animate: true, now: 2)
        #expect(result["t"]?.open == true)
        #expect(memory.inboxes["t"]?.unread.isEmpty == true)
    }
}

extension SubtaskReceptionTests {
    private func numberedTopic(_ number: String, id: String = "topic_b", project: String = "proj_a") -> String {
        let topic = Fixture.topic(id, project: project, title: "지시 회귀", no: 2)
        return String(topic.dropLast()) + #","subtasks":{"revision":"\#(number)","items":[{"id":"first","title":"갈래","state":"working","instructed_at":"\#(Self.fresh)","instruction_id":"\#(number)"}]}}"#
    }

    @Test func expiredCursorRecoversNumberFromPageWithoutReplay() async throws {
        let h = await RunwayHarness.make()
        defer { h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard
        h.server.emit("topic.updated", id: "event-1", data:
            #"{"topic":\#(numberedTopic("ins_baseline")),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { board.inboxes["topic_b"] != nil })
        #expect(board.inboxes["topic_b"]?.unreadCount == 0)
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
            numberedTopic("ins_recovered"), Fixture.topic("topic_a", title: "대화", no: 1),
        ])))
        let opened = h.link.opens
        h.link.expire()
        try #require(await waitUntil {
            board.inboxes["topic_b"]?.unread["first"]?.instructionID == "ins_recovered"
                && h.link.opens > opened && h.model.eventStream == .live && board.recovery(for: "proj_a") == nil
        })
        let notice = try #require(board.inboxes["topic_b"]?.unread["first"])
        #expect(board.inboxes["topic_b"]?.unreadCount == 1)
        board.read(topic: "topic_b", item: "first", notice: notice)

        let openedAgain = h.link.opens
        let reads = h.server.sent("GET", "/projects/proj_a/topics").count
        h.link.expire()
        try #require(await waitUntil {
            h.link.opens > openedAgain && h.model.eventStream == .live
                && h.server.sent("GET", "/projects/proj_a/topics").count > reads && board.recovery(for: "proj_a") == nil
        })
        #expect(board.inboxes["topic_b"]?.unreadCount == 0)
    }

    @Test(arguments: [true, false])
    func cursorGapRecoversLatestNumberOnlyPresentAfterResubscribe(firstPageSucceeds: Bool) async throws {
        let h = await RunwayHarness.make()
        defer { h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard, link = h.link
        h.server.emit("topic.updated", id: "event-1", data:
            #"{"topic":\#(numberedTopic("ins_baseline")),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { board.inboxes["topic_b"] != nil })
        let opened = link.opens
        let a = MockReply.ok(Fixture.page([numberedTopic("ins_a")]))
        let b = MockReply.ok(Fixture.page([numberedTopic("ins_b")]))
        h.server.plugin("GET", "/projects/proj_a/topics") { _ in
            if link.opens > opened { return b }
            return firstPageSucceeds ? a : .error(500, code: "internal_error")
        }

        link.expire()
        let expected = firstPageSucceeds ? ["ins_a", "ins_b"] : ["ins_b"]
        try #require(await waitUntil {
            board.inboxes["topic_b"]?.unreadCount == expected.count && board.recovery(for: "proj_a") == nil
        })
        var order: [String?] = []
        for _ in expected {
            let notice = try #require(board.inboxes["topic_b"]?.unread["first"])
            order.append(notice.instructionID)
            board.read(topic: "topic_b", item: "first", notice: notice)
        }
        #expect(order == expected.map(Optional.some))
        #expect(board.inboxes["topic_b"]?.unreadCount == 0)
    }

    @Test(arguments: ["success", "failure", "cancel"])
    func cursorRecoveryDoesNotBlockLiveEventsAndRetriesAfterFailure(outcome: String) async throws {
        let h = await RunwayHarness.make()
        let health = h.server.gate("GET", "/health")
        defer { health.open(); h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard, link = h.link
        func emit(_ number: String, id: String) {
            h.server.emit("topic.updated", id: id, data:
                #"{"topic":\#(numberedTopic(number)),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        }
        emit("ins_baseline", id: "event-1")
        try #require(await waitUntil { board.inboxes["topic_b"] != nil })
        let opened = link.opens
        let before = MockReply.ok(Fixture.page([numberedTopic("ins_a")]))
        let recovered = MockReply.ok(Fixture.page([numberedTopic("ins_b")]))
        let after: MockReply = outcome == "failure" ? .error(500, code: "internal_error") : recovered
        h.server.plugin("GET", "/projects/proj_a/topics") { _ in link.opens > opened ? after : before }
        link.expire()
        try #require(await waitUntil { link.opens > opened })

        let page = h.server.gate("GET", "/projects/proj_a/topics")
        defer { page.open() }
        let reads = h.server.sent("GET", "/projects/proj_a/topics").count
        health.open()
        try #require(await waitUntil { board.isRecovering("proj_a") && h.server.sent("GET", "/projects/proj_a/topics").count > reads })
        emit("ins_c", id: "event-2")
        emit("ins_d", id: "event-3")
        try #require(await waitUntil {
            h.model.displayedTopics.first { $0.id == "topic_b" }?.subtasks?.revision == "ins_d"
        })
        #expect(board.isRecovering("proj_a"))

        if outcome == "cancel" {
            link.drop()
            try #require(await waitUntil { !board.isRecovering("proj_a") })
            #expect(board.recovery(for: "proj_a") != nil)
        }
        page.open()
        if outcome == "failure" {
            try #require(await waitUntil { !board.isRecovering("proj_a") && h.model.topics.failure != nil })
            #expect(board.recovery(for: "proj_a") != nil)
            h.server.plugin("GET", "/projects/proj_a/topics", recovered)
            h.model.retryTopics()
        }
        let expected = ["ins_a", "ins_b", "ins_c", "ins_d"]
        try #require(await waitUntil { board.recovery(for: "proj_a") == nil })
        #expect(board.inboxes["topic_b"]?.unreadCount == expected.count)
        var order: [String?] = []
        for _ in expected {
            let notice = try #require(board.inboxes["topic_b"]?.unread["first"])
            order.append(notice.instructionID)
            board.read(topic: "topic_b", item: "first", notice: notice)
        }
        #expect(order == expected.map(Optional.some))
        #expect(board.inboxes["topic_b"]?.unreadCount == 0)
    }

    @Test(arguments: [401, 403])
    func topicListDenialHidesInstructionsUntilAValidPageArrives(status: Int) async throws {
        let h = await RunwayHarness.make()
        defer { h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard, link = h.link
        func emit(_ number: String, id: String) {
            h.server.emit("topic.updated", id: id, data:
                #"{"topic":\#(numberedTopic(number)),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        }
        emit("ins_baseline", id: "event-1")
        emit("ins_old", id: "event-2")
        try #require(await waitUntil { board.inboxes["topic_b"]?.unreadCount == 1 })

        h.server.plugin("GET", "/projects/proj_a/topics", .error(status, code: status == 401 ? "unauthorized" : "forbidden"))
        let opened = link.opens
        link.expire()
        try #require(await waitUntil {
            link.opens > opened && h.model.eventStream == .live && !h.model.canUseSubtaskBoard
                && h.model.topics.failure != nil
        })
        #expect(h.model.displayedTopics.contains { $0.id == "topic_b" })
        emit("ins_denied", id: "event-3")
        try #require(await waitUntil {
            h.model.displayedTopics.first { $0.id == "topic_b" }?.subtasks?.revision == "ins_denied"
        })
        #expect(!h.model.canUseSubtaskBoard && board.inboxes["topic_b"] == nil)

        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_fresh")])))
        h.model.retryTopics()
        try #require(await waitUntil { h.model.canUseSubtaskBoard && board.inboxes["topic_b"] != nil })
        #expect(board.inboxes["topic_b"]?.unreadCount == 0)
    }

    @Test func inFlightTopicReadBeforeCursorResetDoesNotReplaceNewRecoveryPage() async throws {
        let h = await RunwayHarness.make()
        defer { h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard, link = h.link
        h.server.emit("topic.updated", id: "event-1", data:
            #"{"topic":\#(numberedTopic("ins_baseline")),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { board.inboxes["topic_b"] != nil })
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_older_page")])))
        let previous = h.server.gate("GET", "/projects/proj_a/topics")
        defer { previous.open() }
        let reads = h.server.sent("GET", "/projects/proj_a/topics").count
        h.model.setFilter(.done)
        try #require(await waitUntil { h.server.sent("GET", "/projects/proj_a/topics").count > reads })
        let opened = link.opens
        link.expire()
        try #require(await waitUntil { link.opens > opened && h.model.eventStream == .live })
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_fresh")])))
        previous.open()

        try #require(await waitUntil { board.recovery(for: "proj_a") == nil && board.inboxes["topic_b"]?.unreadCount == 1 })
        #expect(board.inboxes["topic_b"]?.unread["first"]?.instructionID == "ins_fresh")
    }

    @Test func returningToOriginalProjectAfterResubscribeCompletesItsRecovery() async throws {
        let h = await RunwayHarness.make()
        let health = h.server.gate("GET", "/health")
        defer { health.open(); h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard, link = h.link
        h.server.emit("topic.updated", id: "event-1", data:
            #"{"topic":\#(numberedTopic("ins_baseline")),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { board.inboxes["topic_b"] != nil })
        let opened = link.opens
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_a")])))
        link.expire()
        try #require(await waitUntil { link.opens > opened })
        h.model.selectProject("proj_b")
        health.open()
        try #require(await waitUntil { h.model.eventStream == .live && h.model.selectedProjectID == "proj_b" })
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_b")])))
        h.model.selectProject("proj_a")
        try #require(await waitUntil { board.recovery(for: "proj_a") == nil && board.inboxes["topic_b"]?.unreadCount == 2 })
        let first = try #require(board.inboxes["topic_b"]?.unread["first"])
        #expect(first.instructionID == "ins_a")
        board.read(topic: "topic_b", item: "first", notice: first)
        #expect(board.inboxes["topic_b"]?.unread["first"]?.instructionID == "ins_b")
    }

    @Test func expiringTheCursorInAnotherProjectPreservesOriginalRecovery() async throws {
        let h = await RunwayHarness.make()
        let health = h.server.gate("GET", "/health")
        defer { health.open(); h.model.shutdown(); h.terminal.cleanup() }
        let board = h.model.subtaskBoard, link = h.link
        h.server.emit("topic.updated", id: "event-1", data:
            #"{"topic":\#(numberedTopic("ins_baseline")),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil { board.inboxes["topic_b"] != nil })
        h.server.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page([
            numberedTopic("ins_other_baseline", id: "topic_z", project: "proj_b"),
        ])))
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_a")])))
        let firstOpen = link.opens
        link.expire()
        try #require(await waitUntil { link.opens > firstOpen })
        let originalRecovery = try #require(board.recovery(for: "proj_a"))
        h.model.selectProject("proj_b")
        health.open()
        try #require(await waitUntil { h.model.eventStream == .live && board.inboxes["topic_z"] != nil })

        h.server.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page([
            numberedTopic("ins_other_gap", id: "topic_z", project: "proj_b"),
        ])))
        let secondOpen = link.opens
        link.expire()
        try #require(await waitUntil {
            link.opens > secondOpen && h.model.eventStream == .live && board.recovery(for: "proj_b") == nil
        })
        #expect(board.recovery(for: "proj_a") == originalRecovery)
        #expect(board.inboxes["topic_z"]?.unread["first"]?.instructionID == "ins_other_gap")

        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([numberedTopic("ins_b")])))
        h.model.selectProject("proj_a")
        try #require(await waitUntil { board.recovery(for: "proj_a") == nil && board.inboxes["topic_b"]?.unreadCount == 2 })
        let first = try #require(board.inboxes["topic_b"]?.unread["first"])
        #expect(first.instructionID == "ins_a")
        board.read(topic: "topic_b", item: "first", notice: first)
        #expect(board.inboxes["topic_b"]?.unread["first"]?.instructionID == "ins_b")
    }

    @Test func recoveryCleanupOnlyDiscardsTheInvalidScope() throws {
        let board = SubtaskBoardMemory()
        board.attach(server: "a", user: "one")
        let first = try JSONDecoder().decode(Topic.self, from: Data(numberedTopic("ins_baseline").utf8))
        let second = try JSONDecoder().decode(Topic.self, from: Data(numberedTopic("ins_other_baseline", id: "topic_z", project: "proj_b").utf8))
        board.seed(first)
        board.seed(second)
        let a = board.beginRecovery(project: first.projectID, awaitingReopen: true)
        board.streamDidReopen()
        let b = board.beginRecovery(project: second.projectID, awaitingReopen: true)
        #expect(!board.isAwaitingReopen(first.projectID) && board.isAwaitingReopen(second.projectID))
        board.pauseRecovery(a)
        #expect(!board.isRecovering(first.projectID) && board.isRecovering(second.projectID))

        board.forgetTopic(first.id)
        board.seed(first)
        #expect(board.inboxes[first.id] == nil)
        #expect(board.recovery(for: first.projectID) == a)

        board.revoke(project: first.projectID)
        board.endRecovery(a)
        #expect(board.recovery(for: first.projectID) == nil)
        #expect(board.recovery(for: second.projectID) == b)
        #expect(board.inboxes[second.id] != nil)

        board.clear()
        #expect(board.recovery(for: second.projectID) == nil && board.inboxes.isEmpty)
    }

    @Test func reauthenticationOfSameUserUsesOnlyAuthorizedPage() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let board = h.model.subtaskBoard
        for (id, number) in [("event-1", "ins_baseline"), ("event-2", "ins_old")] {
            h.server.emit("topic.updated", id: id, data:
                #"{"topic":\#(numberedTopic(number)),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        }
        try #require(await waitUntil { board.inboxes["topic_b"]?.unreadCount == 1 })
        #expect(h.model.canUseSubtaskBoard)

        let connector = HejoConnector(baseURL: URL(string: "http://127.0.0.1:9119")!, transport: h.server,
                                      credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        h.server.route("GET", "/api/auth/me", .error(401, code: "unauthorized"))
        h.server.route("GET", "/api/auth/providers", .ok(#"{"providers":[]}"#))
        h.model.adopt(await connector.connect())
        #expect(!h.model.canUseSubtaskBoard && board.inboxes.isEmpty)

        h.server.route("GET", "/api/auth/me", .ok(#"{"user_id":"user_example_1","email":"user@example.com","display_name":"Example","org_id":null,"provider":"example-password","expires_at":null}"#))
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
            numberedTopic("ins_fresh"), Fixture.topic("topic_a", title: "대화", no: 1),
        ])))
        let authenticated = HejoConnector(baseURL: URL(string: "http://127.0.0.1:9119")!, transport: h.server,
                                          credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_2")))
        h.model.adopt(await authenticated.connect())
        try #require(await waitUntil {
            h.model.canUseSubtaskBoard && board.inboxes["topic_b"] != nil
                && h.model.displayedTopics.first { $0.id == "topic_b" }?.subtasks?.revision == "ins_fresh"
        })
        #expect(board.inboxes["topic_b"]?.unreadCount == 0)
    }

    @Test func streamedInstructionsKeepOrderWhileBoardUsesOnlyNewestSnapshot() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let board = h.model.subtaskBoard, topicID = "topic_b"
        func emit(_ number: String?, id: String, project: String = "proj_a", title: String = "회귀", archived: Bool = false) {
            let original = Fixture.topic(topicID, project: project, title: title, no: 2, archived: archived)
            let topic = if let number {
                String(original.dropLast()) + #","subtasks":{"revision":"\#(number)","items":[{"id":"first","title":"갈래","state":"working","instructed_at":"\#(Self.fresh)","instruction_id":"\#(number)"}]}}"#
            } else { original }
            h.server.emit("topic.updated", id: id, data: #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        }

        emit("ins_baseline", id: "event-1")
        try #require(await waitUntil { board.inboxes[topicID] != nil })
        #expect(board.inboxes[topicID]?.unreadCount == 0)
        emit("ins_a", id: "event-2")
        emit("ins_b", id: "event-3")
        try #require(await waitUntil {
            h.model.displayedTopics.first { $0.id == topicID }?.subtasks?.revision == "ins_b"
        })
        let latest = try #require(h.model.displayedTopics.first { $0.id == topicID }?.subtasks)
        #expect(board.inboxes[topicID]?.unreadCount == 2)
        #expect(board.inboxes[topicID]?.unread["first"]?.start == nil)

        _ = board.receive([topicID: latest], animate: true, now: 10)
        let first = try #require(board.inboxes[topicID]?.unread["first"])
        #expect(first.instructionID == "ins_a" && first.start == 10)
        board.read(topic: topicID, item: "first", notice: first, nextStart: 20)
        let second = try #require(board.inboxes[topicID]?.unread["first"])
        #expect(second.instructionID == "ins_b" && second.start == 20)
        board.read(topic: topicID, item: "first", notice: first)
        #expect(board.inboxes[topicID]?.unread["first"] == second)

        emit("ins_a", id: "event-4")
        emit("ins_foreign", id: "event-5", project: "proj_b")
        emit("ins_b", id: "event-6", title: "재조회 확인")
        try #require(await waitUntil { h.model.displayedTopics.first { $0.id == topicID }?.title == "재조회 확인" })
        #expect(board.inboxes[topicID]?.unreadCount == 1)
        #expect(board.inboxes[topicID]?.unread["first"] == second)
        emit(nil, id: "event-7", archived: true)
        try #require(await waitUntil { !board.allows(topicID) })
        #expect(board.inboxes[topicID]?.unread.isEmpty == true)
        #expect(board.receive([topicID: latest], animate: true, now: 25).isEmpty)
    }

    @Test func delayedBaselineAndChangesAcrossReconnect() throws {
        let memory = SubtaskBoardMemory()
        memory.attach(server: "a", user: "one")
        _ = memory.receive(["t": nil], animate: true, now: 0)
        _ = memory.receive(["t": try tasks(Self.fresh)], animate: true, now: 1)
        #expect(memory.inboxes["t"]?.unread.isEmpty == true)
        memory.attach(server: "a", user: "one")
        let newer = try tasks("2026-01-01T00:00:09Z")
        _ = memory.receive(["t": newer], animate: true, now: 2)
        #expect(memory.inboxes["t"]?.unread["first"]?.start == 2)
        _ = memory.receive(["t": nil], animate: true, now: 3)
        _ = memory.receive(["t": newer], animate: true, now: 4)
        #expect(memory.inboxes["t"]?.unread["first"]?.start == 2)
    }

    @Test func newBranchesCompareAgainstPreviousBatch() throws {
        let fixture = SubtaskBoardTests()
        var inbox = InstructionInbox()
        inbox.receive(try fixture.instructed([Self.fresh, Self.old]), animate: true, now: 1)
        #expect(inbox.unread.isEmpty)
        let next = try fixture.instructed([Self.fresh, "2026-01-01T00:00:01Z", Self.old,
                                           "2026-01-01T00:00:11Z", "2026-01-01T00:00:10Z"])
        inbox.receive(next, animate: true, now: 2)
        #expect(Set(inbox.unread.keys) == ["1", "3", "4"])
        var empty = InstructionInbox()
        empty.receive(try fixture.instructed([]), animate: true, now: 1)
        empty.receive(next, animate: true, now: 2)
        #expect(empty.unread.count == 5)
    }

    @Test(arguments: ["user_example_1", "user_example_2", ""])
    func reconnectIdentity(user: String) async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let board = h.model.subtaskBoard
        let first = try tasks(Self.old)
        let next = try tasks("2099-01-01T00:00:10Z")
        _ = board.receive(["t": first], animate: true, now: 1)
        _ = board.receive(["t": next], animate: true, now: 2)
        _ = board.toggle("t")
        #expect(board.inboxes["t"]?.unread.count == 1)
        if user != "user_example_1" {
            h.server.route("GET", "/api/auth/me", .error(401, code: "unauthorized"))
            h.server.route("GET", "/api/auth/providers", .ok(#"{"providers":[]}"#))
            let expired = HejoConnector(baseURL: URL(string: "http://127.0.0.1:9119")!, transport: h.server,
                                        credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
            let rejected = await expired.connect()
            guard case .authRequired = rejected.state else { Issue.record("인증 만료가 재현되지 않음"); return }
            h.model.adopt(rejected)
        }
        h.server.route("GET", "/api/auth/me", .ok(#"{"user_id":"\#(user)","email":"user@example.com","display_name":"Example","org_id":null,"provider":"example-password","expires_at":null}"#))
        let connector = HejoConnector(baseURL: URL(string: "http://127.0.0.1:9119")!, transport: h.server,
                                      credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_2")))
        let result = await connector.connect()
        _ = try #require(result.clients)
        h.model.adopt(result)
        let same = user == "user_example_1"
        #expect(board.inboxes.isEmpty == !same)
        let rows = board.receive(["t": next], animate: true, now: 3)
        #expect(rows["t"]?.open == !same)
        #expect(board.inboxes["t"]?.unread.count == (same ? 1 : 0))
    }
}

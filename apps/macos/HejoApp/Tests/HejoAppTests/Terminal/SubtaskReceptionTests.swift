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

import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// One loaded page, one project and the same filter throughout. No window or connection.
@MainActor
struct DirectSubtaskExpansionTests {
    private let stamp = "2026-01-01T00:00:00Z"
    private let later = "2026-01-01T00:00:08Z"

    private func topic(_ id: String, pinned: Bool = false, status: TopicStatus = .departed) -> Topic {
        var row = Topic(id: id, projectID: "tower", title: id, flightNo: pinned ? 1 : 2,
                        flightCode: pinned ? "HJ001" : "HJ002", status: status,
                        createdAt: stamp, updatedAt: stamp)
        if pinned { row.pinOrder = 1 }
        return row
    }

    private func page(_ rows: [Topic]) async -> PageLoader<Topic> {
        let loader = PageLoader<Topic> { _ in
            Page(items: rows, page: PageInfo(limit: 30, before: nil, after: nil))
        }
        await loader.loadInitial()
        return loader
    }

    // emit_dev keeps the parent status and emits the complete topic, including pin_order.
    private func event(_ original: Topic, _ state: String, instruction: String? = nil) throws -> HejoEvent {
        var item = ["id": "branch", "title": "검산", "state": state,
                    "model": "Astra 6.3", "reasoning": "medium"]
        if state == "working" { item["phase"] = "building" }
        item["instructed_at"] = instruction
        let tasks: [String: Any] = ["revision": state + (instruction ?? ""), "items": [item]]
        var row = original
        row.subtasks = try JSONDecoder().decode(TopicSubtasks.self, from: JSONSerialization.data(withJSONObject: tasks))
        let update = TopicUpdatedData(topic: row, previousStatus: row.status, reason: .status, takeoff: false)
        return try HejoEvent.decode(name: "topic.updated", data: JSONEncoder().encode(update))
    }

    // CenterView.TaskFeed is private. Pass the same topic-keyed values to the real memory.
    private func receive(_ loader: PageLoader<Topic>, _ memory: SubtaskBoardMemory,
                         _ event: HejoEvent? = nil, at time: TimeInterval) async -> [String: SubtaskFold] {
        if let event { await loader.apply(event, projectID: "tower", filter: .all) }
        let snapshot = await loader.state
        return feed(snapshot, memory, at: time)
    }

    private func feed(_ snapshot: PageLoaderState<Topic>, _ memory: SubtaskBoardMemory,
                      at time: TimeInterval) -> [String: SubtaskFold] {
        let rows = TopicOrder.sorted(snapshot.items, messageTimes: [:], unread: { _ in false })
        return memory.receive(Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.subtasks) }),
                              animate: true, now: time)
    }

    @Test(arguments: ["working", "blocked", "waiting", "done"])
    func firstRegistrationOnLoadedPin(state: String) async throws {
        let pin = topic("pin", pinned: true)
        let loader = await page([topic("other"), pin])
        let memory = SubtaskBoardMemory()
        let before = await loader.state
        let initial = feed(before, memory, at: 0)
        #expect(initial.isEmpty)
        // states() buffers the newest snapshot. Keep the initial one queued so a
        // missing publish yields the old row and a failure instead of a hung test.
        let changes = await loader.states()
        let change = try event(pin, state, instruction: stamp)
        await loader.apply(change, projectID: "tower", filter: .all)
        var iterator = changes.makeAsyncIterator()
        let received = await iterator.next()
        let after = try #require(received)
        let shown = feed(after, memory, at: 1)
        #expect(after.generation == before.generation)
        let ordered = TopicOrder.sorted(after.items, messageTimes: [:], unread: { _ in false })
        #expect(ordered.map(\.id) == ["pin", "other"])
        #expect(ordered.first?.pinOrder == 1)
        #expect(ordered.first?.status == .departed)
        #expect(shown["other"] == nil)
        let fold = try #require(shown["pin"])
        #expect(fold.open == (state == "working" || state == "blocked"))
        let item = try #require(fold.tasks.items.first)
        #expect(item.state.rawValue == state)
        #expect(item.modelLabel(narrow: false) == "Astra 6.3 medium")
        #expect(memory.inboxes["pin"]?.unread.isEmpty == true)
        let replay = await receive(loader, memory, change, at: 2)
        #expect(replay == shown)
        #expect(memory.inboxes["pin"]?.unread.isEmpty == true)
    }

    @Test func manualFoldIsLocalUntilCompletionAndResume() async throws {
        let pin = topic("pin", pinned: true), other = topic("other")
        let loader = await page([other, pin])
        let memory = SubtaskBoardMemory()
        _ = await receive(loader, memory, at: 0)
        _ = await receive(loader, memory, try event(pin, "working"), at: 1)
        let folded = memory.toggle(pin.id)
        #expect(folded?.open == false)
        let blocked = try event(pin, "blocked", instruction: later)
        _ = await receive(loader, memory, blocked, at: 2)
        _ = await receive(loader, memory, try event(other, "blocked"), at: 3)
        let replay = await receive(loader, memory, blocked, at: 4)
        #expect(replay["pin"]?.open == false)
        #expect(replay["pin"]?.tasks.items.first?.detail == "막힘")
        #expect(replay["other"]?.open == true)
        let notice = try #require(memory.inboxes["pin"]?.unread["branch"])
        #expect(notice.start == nil)
        #expect(memory.inboxes["other"]?.unread.isEmpty == true)
        _ = await receive(loader, memory, try event(pin, "done", instruction: later), at: 5)
        let done = await receive(loader, memory, try event(other, "done"), at: 6)
        #expect(done["pin"]?.open == false)
        #expect(done["other"]?.open == false)
        let resumed = await receive(loader, memory, try event(pin, "working", instruction: later), at: 7)
        #expect(resumed["pin"]?.open == true)
        #expect(resumed["other"]?.open == false)
        #expect(memory.inboxes["pin"]?.unread["branch"] == notice)
    }

    @Test func livePreviewThenInstructionDoesNotRestartParentFlight() async throws {
        let parent = topic("active", status: .boarding)
        let loader = await page([parent])
        let memory = SubtaskBoardMemory()
        let original = WaitingFlightStore.Entry(topic: parent, hasPending: false, answerSeq: 0)
        var tracker = WaitingFlightTracker()
        tracker.update(original.input, visible: true, now: 0)
        let playing = try #require(tracker.playing)
        #expect(playing.scene == .working)
        _ = await receive(loader, memory, at: 0)
        let preview = await receive(loader, memory, try event(parent, "working"), at: 1)
        #expect(preview[parent.id]?.open == true)
        let instructed = try event(parent, "working", instruction: later)
        let shown = await receive(loader, memory, instructed, at: 2)
        #expect(shown[parent.id]?.tasks.items.first?.detail == "만드는 중")
        let notice = try #require(memory.inboxes[parent.id]?.unread["branch"])
        #expect(notice.start == 2)
        _ = await receive(loader, memory, instructed, at: 3)
        #expect(memory.inboxes[parent.id]?.unread["branch"] == notice)
        memory.read(topic: parent.id, item: "branch", notice: notice)
        _ = await receive(loader, memory, instructed, at: 4)
        #expect(memory.inboxes[parent.id]?.unread.isEmpty == true)
        let snapshot = await loader.state
        let updated = try #require(snapshot.items.first)
        let current = WaitingFlightStore.Entry(topic: updated, hasPending: false, answerSeq: 0)
        #expect(current == original)
        tracker.update(current.input, visible: true, now: 4)
        #expect(tracker.playing == playing)
    }
}

import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioFlightOrderTests {
    typealias F = StudioFixture

    private func version(_ mode: String, old: Bool, revision: Int?) throws -> StudioDevJob {
        let seed = F.leadJob("race", session: "example")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(seed)) as? [String: Any])
        fields["revision"] = revision
        fields["state"] = old ? (mode == "resume" ? "paused" : "waiting") : (mode == "cancel" ? "cancelled" : "running")
        if old {
            fields["attention"] = mode == "question" ? "question" : "review"
            if mode == "question" { fields["questions"] = [F.question()] }
        }
        return try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test(arguments: ["lead", "chat", "develop"])
    func firstTickAfterRestore(_ mode: String) async throws {
        let seed = mode == "lead" ? F.leadJob("a", session: "example") : mode == "chat" ? F.chat("a") : F.paseo("a")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(seed)) as? [String: Any])
        fields["revision"] = 9
        let high = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
        fields["revision"] = 2
        if mode == "lead" { fields["attention"] = "review" }
        else { fields["state"] = "running"; fields["busy"] = true }
        let low = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
        let fake = FakeStudioSessionClient()
        await fake.setJobs([high])
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        await workspace.select("a")
        #expect(workspace.selectedJob == high)
        await fake.setJobs([low])
        await workspace.tick()
        let restored = try #require(workspace.selectedJob)
        #expect(restored.revision == 2)
        if mode == "lead" {
            #expect(StudioFlightStatus(job: restored, link: nil, loaded: true, failed: false).action == .decision("review"))
        } else { #expect(restored.state == "running") }
    }

    @Test(arguments: [401, 403, 404, 500])
    func delayedFailure(_ code: Int) async throws {
        let fake = FakeStudioSessionClient()
        let current = try version("review", old: false, revision: 2)
        await fake.setJobs([current])
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        await workspace.select("race")
        let gate = StudioGate()
        let count = await fake.count("status")
        await fake.hold("status:race", gate)
        let delayed = Task { await workspace.refreshStatus() }
        #expect(await waitFor { await fake.count("status") > count })
        let error: HejoError = switch code {
        case 401: .unauthorized(ServerMessage())
        case 403: .forbidden(ServerMessage())
        case 404: .notFound(.topic, ServerMessage())
        default: .http(status: 500, ServerMessage())
        }
        await fake.scriptStatus("race", .success(F.richStatus(current, [
            .init(seq: 2, kind: "lead_message", actor: "lead", summary: "최신")
        ])))
        await fake.scriptStatus("race", .failure(error))
        await workspace.refreshStatus()
        #expect(workspace.timeline.map(\.seq) == [2])
        await gate.open()
        await delayed.value
        if code == 401 || code == 403 {
            #expect(workspace.timeline.isEmpty && workspace.statusError != nil)
        } else {
            #expect(workspace.timeline.map(\.seq) == [2])
            #expect(workspace.statusError == nil)
        }
        if code == 404 {
            await workspace.tick()
            #expect(workspace.timeline.isEmpty && workspace.statusError != nil)
        }
    }

    @Test func answerOverlapsReadThenRestore() async throws {
        let fake = FakeStudioSessionClient()
        let pending = F.paseo("p", revision: 8, questions: [F.question()])
        let answered = F.paseo("p", revision: 9)
        let restored = F.paseo("p", revision: 2, questions: [F.question()])
        await fake.setJobs([pending])
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        await workspace.select("p")
        await fake.delayOne()
        let read = Task { await workspace.refreshStatus() }
        let started = await waitFor { await fake.reading() }
        try #require(started)
        await fake.script("question", .success(answered))
        let gate = StudioGate()
        let count = await fake.count("status")
        await fake.hold("status:p", gate)
        let write = Task { await workspace.answer(questionID: "q-1", answers: ["예시": "첫째"], actionID: nil) }
        #expect(await waitFor { await fake.count("status") > count })
        await fake.releaseOne(pending)
        await read.value
        #expect(workspace.selectedJob == answered)
        await fake.scriptStatus("p", .success(F.status(restored)))
        await gate.open()
        #expect(await write.value)
        #expect(workspace.selectedJob == restored)
    }

    @Test func failureDoesNotMoveRestoreBoundary() {
        var order = StudioJobResponseOrder()
        let first = order.issue()
        let failing = order.issue()
        let accepted = order.accept(F.paseo("p", revision: 9), request: first)
        #expect(accepted)
        let afterRestore = order.issue()
        order.recordFailure("p", request: failing)
        let restored = order.accept(F.paseo("p", revision: 2), request: afterRestore)
        #expect(restored)
    }

    @Test func missingRevisionBetweenNumberedReads() throws {
        var order = StudioJobResponseOrder()
        let first = try version("review", old: true, revision: 2)
        let later = try version("review", old: false, revision: nil)
        let old = try version("review", old: true, revision: 1)
        let newer = try version("review", old: false, revision: 3)
        let start = order.issue()
        let delayed = order.issue()
        let stale = order.issue()
        let last = order.issue()
        let acceptedStart = order.accept(first, request: start)
        #expect(acceptedStart)
        let acceptedLast = order.accept(later, request: last)
        #expect(acceptedLast)
        let acceptedDelayed = order.accept(newer, request: delayed)
        #expect(!acceptedDelayed)
        let acceptedStale = order.accept(old, request: stale)
        #expect(!acceptedStale)
        let current = order.issue()
        let acceptedCurrent = order.accept(newer, request: current)
        #expect(acceptedCurrent)
    }

    @Test(arguments: ["question", "review", "cancel", "resume"], ["older", "equal", "missing", "laterOld"])
    func inversion(_ mode: String, _ order: String) async throws {
        let fake = FakeStudioSessionClient()
        let old = try version(mode, old: true, revision: order == "missing" ? nil : order == "equal" ? 2 : 1)
        let new = try version(mode, old: false, revision: order == "missing" ? nil : 2)
        let card = StudioDevCard(kind: "follow-up-wait", id: "old", data: [:])
        let stale = F.richStatus(old, [.init(seq: 1, kind: "card", actor: "assistant", summary: "이전", card: card)])
        let fresh = F.richStatus(new, [.init(seq: 2, kind: "lead_message", actor: "lead", summary: "최신")])
        await fake.setJobs([old])
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        await fake.delayOne()
        let read = Task { await workspace.refreshStatus() }
        let started = await waitFor { await fake.reading() }
        try #require(started)
        await fake.scriptStatus("race", .success(order == "laterOld" ? stale : fresh))
        await workspace.refreshStatus()
        await fake.releaseStatus(order == "laterOld" ? fresh : stale)
        await read.value
        #expect(workspace.selectedJob == new)
        #expect(workspace.timeline.map(\.seq) == [2])
        #expect(workspace.timeline.allSatisfy { $0.card == nil })
        #expect(workspace.flightEntries.map(\.id) == [2])
        if order == "older" {
            await fake.setJobs([old])
            let gate = StudioGate()
            let count = await fake.count("list")
            await fake.hold("list:dev", gate)
            let listing = Task { await workspace.reload() }
            #expect(await waitFor { await fake.count("list") > count })
            await workspace.refreshStatus()
            await gate.open()
            await listing.value
            #expect(workspace.selectedJob == new)
        }
    }
}

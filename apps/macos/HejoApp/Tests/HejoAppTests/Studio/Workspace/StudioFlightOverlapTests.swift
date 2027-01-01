import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioFlightOverlapTests {
    typealias F = StudioFixture

    // 모든 요청을 발행한 뒤 성공 3종·실패 3종과 가능한 모든 도착 순서를 교차한다.
    @Test(arguments: [3, 4])
    func sweep(_ size: Int) {
        let jobs = (8...10).map { F.paseo("p", revision: $0) }
        let restored = F.paseo("p", revision: 2)
        var count = 0, lower = 0, late404 = 0, stuck = 0
        func visit(_ order: StudioJobResponseOrder, _ remaining: [UInt64], peak: Int, latest: UInt64,
                   regressed: Bool, cleared: Bool) {
            if remaining.isEmpty {
                count += 1
                if regressed { lower += 1 }
                if cleared { late404 += 1 }
                var next = order
                let request = next.issue()
                if !next.accept(restored, request: request) { stuck += 1 }
                return
            }
            for request in remaining {
                let rest = remaining.filter { $0 != request }
                for outcome in 0..<6 {
                    var next = order
                    var best = peak, last = latest, wrong = regressed, lost = cleared
                    if outcome < 3 {
                        if next.accept(jobs[outcome], request: request) {
                            wrong = wrong || outcome < peak
                            best = max(peak, outcome)
                            last = max(latest, request)
                        }
                    } else {
                        let stale = next.superseded("p", request: request)
                        if outcome == 4 && request < latest && !stale { lost = true }
                        if outcome == 5 || !stale { next.recordFailure("p", request: request) }
                    }
                    visit(next, rest, peak: best, latest: last, regressed: wrong, cleared: lost)
                }
            }
        }
        var order = StudioJobResponseOrder()
        let requests = (0..<size).map { _ in order.issue() }
        visit(order, requests, peak: -1, latest: 0, regressed: false, cleared: false)
        #expect(count == (size == 3 ? 1296 : 31104))
        #expect(lower == 0)
        #expect(late404 == 0)
        #expect(stuck == 0)
    }

    private func delayedRead(_ model: StudioWorkspaceModel, _ fake: FakeStudioSessionClient) async throws
        -> (StudioGate, Task<Void, Never>) {
        let gate = StudioGate()
        let count = await fake.count("status")
        await fake.hold("status:p", gate)
        let task = Task { await model.refreshStatus() }
        let started = await waitFor { await fake.count("status") > count }
        try #require(started)
        return (gate, task)
    }

    @Test func middle404() async throws {
        let fake = FakeStudioSessionClient()
        let model = StudioWorkspaceModel(client: fake)
        let old = F.leadJob("p", revision: 8, session: "example")
        let new = F.leadJob("p", revision: 9, session: "example", attention: "review")
        await fake.setJobs([old])
        await model.configure(developer: "dev", server: "server-1")
        await model.select("p")
        let first = try await delayedRead(model, fake)
        let middle = try await delayedRead(model, fake)
        await model.refreshStatus()
        await fake.scriptStatus("p", .success(F.richStatus(new, [
            .init(seq: 9, kind: "lead_message", actor: "lead", summary: "최신")
        ])))
        await fake.scriptStatus("p", .failure(HejoError.notFound(.topic, ServerMessage())))
        await first.0.open()
        await first.1.value
        #expect(model.timeline.map(\.seq) == [9])
        await middle.0.open()
        await middle.1.value
        #expect(model.timeline.map(\.seq) == [9])
        #expect(model.statusError == nil)
        await model.tick()
        #expect(model.timeline.isEmpty && model.statusError != nil)
    }

    @Test(arguments: [500, 404, 401, 403], ["read", "answer", "permission"])
    func failureBetweenSuccesses(_ code: Int, _ mode: String) async throws {
        let fake = FakeStudioSessionClient()
        let kind = mode == "permission" ? "permission" : "question"
        let old = F.paseo("p", revision: 8, questions: [F.question(kind: kind)])
        let fresh = F.paseo("p", revision: 9)
        let model = StudioWorkspaceModel(client: fake)
        await fake.setJobs([old])
        await model.configure(developer: "dev", server: "server-1")
        await model.select("p")
        let write = mode != "read"
        let first = StudioGate(), follow = StudioGate()
        let command = write ? "question" : "status"
        let base = await fake.count(command)
        await fake.hold(write ? command : "status:p", first)
        if write { await fake.script("question", .success(fresh)) }
        let task = Task {
            if write {
                _ = await model.answer(questionID: "q-1", answers: mode == "answer" ? ["예시": "첫째"] : nil,
                                       actionID: mode == "permission" ? "allow" : nil)
            } else { await model.refreshStatus() }
        }
        let started = await waitFor { await fake.count(command) > base }
        try #require(started)
        let second = try await delayedRead(model, fake)
        let third = try await delayedRead(model, fake)
        let count = await fake.count("status")
        if write { await fake.hold("status:p", follow) }
        else { await fake.scriptStatus("p", .success(F.status(fresh))) }
        let error: HejoError = switch code {
        case 401: .unauthorized(ServerMessage())
        case 403: .forbidden(ServerMessage())
        case 404: .notFound(.topic, ServerMessage())
        default: .http(status: 500, ServerMessage())
        }
        await fake.scriptStatus("p", .failure(error))
        await fake.scriptStatus("p", .success(F.status(old)))
        await fake.scriptStatus("p", .success(F.status(fresh)))
        await first.open()
        if write { #expect(await waitFor { await fake.count("status") > count }) }
        else { await task.value }
        #expect(model.selectedJob == fresh)
        await second.0.open()
        await second.1.value
        await third.0.open()
        await third.1.value
        #expect(model.selectedJob?.revision == 9)
        #expect(model.selectedJob?.questions.isEmpty == true)
        if write { await follow.open(); await task.value }
        else { await model.refreshStatus() }
        #expect(model.selectedJob == fresh && model.statusError == nil)
    }

    @Test func questionRecovery() throws {
        let ticket = DevLink(jobID: "p", topicID: "topic", flight: "HJ042", title: "예시",
                             lead: "dev", attention: .question, stage: .build, status: .paging)
        let seed = F.leadJob("p", session: "example")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(seed)) as? [String: Any])
        var flow = F.flowObject()
        flow["mode"] = "federated"
        flow["phase"] = "execute"
        fields["flow"] = flow
        fields["tabs"] = [F.tab("example", main: true, pending: 0)]
        for present in [true, false, true] {
            fields["questions"] = present ? [F.question()] : []
            fields["attention"] = present ? "question" : nil
            let job = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
            let status = StudioFlightStatus(job: job, link: ticket, loaded: true, failed: false)
            #expect(status.action == (present ? .questions : .checking))
            if !present {
                #expect(StudioFlightStatus(job: job, link: nil, loaded: true, failed: false).action == .none)
            }
        }
    }
}

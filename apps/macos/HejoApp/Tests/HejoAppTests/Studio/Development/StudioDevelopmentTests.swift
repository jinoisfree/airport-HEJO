import Foundation
import Testing
import CryptoKit
@testable import HejoApp

private actor Guest: StudioRecovery {
    var jobs: [StudioJob] = []
    var concurrent = 0
    var peak = 0
    var recovered = false
    let fault: String
    init(_ fault: String = "") { self.fault = fault }

    func execute(_ job: StudioJob) async throws -> StudioResult {
        jobs.append(job)
        if job.phase == "plan", fault == "recover" || fault == "wrong" {
            throw URLError(.networkConnectionLost)
        }
        if job.phase == "implement" {
            concurrent += 1
            peak = max(peak, concurrent)
            try await Task.sleep(for: .milliseconds(40))
            concurrent -= 1
        }
        if job.phase == "test", fault == "disconnect" { throw URLError(.timedOut) }
        if job.phase == "result-review", fault == "cancel-review" {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return reply(job)
    }

    func recover(id: UUID, inputHash: Data) async throws -> StudioResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let job = jobs.first, job.id == id,
              Data(SHA256.hash(data: try encoder.encode(job))) == inputHash else { throw URLError(.badServerResponse) }
        recovered = true
        return reply(job)
    }

    private func reply(_ job: StudioJob) -> StudioResult {
        let plan = #"{"branches":[{"task":"code","files":["code.py"]},{"task":"docs","files":["doc.md"]}]}"#
        let files = job.phase == "implement" ? job.files.mapValues { _ in Data([1]) } : [:]
        return StudioResult(id: fault == "wrong" ? UUID() : job.id, passed: job.phase != fault,
                            output: job.phase == "plan" ? plan : "approved", files: files)
    }
}

@MainActor
struct StudioDevelopmentTests {
    private func room(_ guest: Guest) -> StudioDevelopment {
        let room = StudioDevelopment(executor: guest)
        room.options.model = "example"
        room.options.reasoning = "medium"
        room.options.mode = "full-access"
        room.prompt = "주문 확인 도구"
        return room
    }

    @Test func parallelWithRecovery() async {
        let guest = Guest("recover")
        let state = room(guest)
        await state.search(available: true) { _ in [] }?.value
        #expect(state.stage == .ready)
        await state.implement()?.value
        #expect(state.stage == .reviewed)
        #expect(await guest.recovered)
        #expect(await guest.peak == 2)
        let jobs = await guest.jobs
        #expect(jobs.map(\.phase) == ["plan", "plan-review", "implement", "implement", "test", "result-review"])
        #expect(Set(jobs.map(\.id)).count == 6)
        #expect(jobs.allSatisfy { $0.model == "example" && $0.reasoning == "medium"
            && $0.mode == ($0.phase == "implement" ? "full-access" : "read-only") })
        #expect(jobs.last?.files == state.files)
    }

    @Test(arguments: ["plan-review", "result-review", "wrong", "disconnect", "test"])
    func failure(_ fault: String) async {
        let guest = Guest(fault)
        let state = room(guest)
        state.options.parallel = false
        await state.search(available: true) { _ in [] }?.value
        await state.implement()?.value
        #expect(state.files.isEmpty)
        #expect(state.stage == (fault == "disconnect" ? .interrupted : .failed))
        let jobs = await guest.jobs
        #expect(jobs.filter { $0.phase == "implement" }.count == (["wrong", "plan-review"].contains(fault) ? 0 : 1))
    }

    @Test func cancelledReviewCannotPublishLateApproval() async {
        let guest = Guest("cancel-review")
        let state = room(guest)
        await state.search(available: true) { _ in [] }?.value
        await state.implement()?.value
        #expect(await guest.jobs.last?.phase == "result-review")
        #expect(state.stage == .cancelled)
        #expect(state.files.isEmpty)
        #expect(!state.busy)
        await state.search(available: true) { _ in ["기존 도구"] }?.value
        #expect(state.stage == .reuse)
    }

    @Test func cancelledSearchCannotClearReplacement() async {
        let state = room(Guest())
        let previous = state.search(available: true) { _ in [] }
        state.cancel()
        let replacement = state.search(available: true) { _ in
            await previous?.value
            #expect(state.busy)
            return ["기존 도구"]
        }
        await replacement?.value
        #expect(state.stage == .reuse)
        #expect(!state.busy)
    }

    @Test func gates() async {
        let guest = Guest()
        let state = room(guest)
        state.prompt = "비밀번호 입력"
        await state.search(available: true) { _ in Issue.record("민감 입력 검색"); return [] }?.value
        #expect(state.stage == .blocked)
        state.prompt = "주문"
        await state.search(available: true) { _ in ["주문 확인"] }?.value
        #expect(state.stage == .reuse)
        await state.search(available: true) { _ in throw URLError(.badServerResponse) }?.value
        #expect(state.stage == .failedSearch)
        await state.search(available: false) { _ in [] }?.value
        #expect(state.stage == .unavailable)
        let previous = state.search(available: true) { _ in [] }
        state.cancel()
        await previous?.value
        #expect(state.stage == .cancelled)
        #expect(await guest.jobs.isEmpty)
        state.options.planReview = false
        await state.search(available: true) { _ in [] }?.value
        await state.implement()?.value
        #expect(state.stage == .unverified)
        #expect(state.files.isEmpty)
    }
}

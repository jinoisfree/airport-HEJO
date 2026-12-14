import Foundation
import Testing
import CryptoKit
@testable import HejoApp

private actor Guest: StudioRecovery {
    var jobs: [StudioJob] = []
    var concurrent = 0
    var peak = 0
    var recoveries: [UUID] = []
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
        if job.phase == "result-review", fault.hasPrefix("recover-review-") {
            throw URLError(.networkConnectionLost)
        }
        return reply(job)
    }

    func recover(id: UUID, inputHash: Data) async throws -> StudioResult {
        recoveries.append(id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let job = try #require(jobs.last)
        #expect(job.id == id)
        let digest = Data(SHA256.hash(data: try encoder.encode(job)))
        #expect(digest == inputHash)
        switch fault {
        case "recover-review-lost": throw URLError(.networkConnectionLost)
        case "recover-review-cancel": withUnsafeCurrentTask { $0?.cancel() }
        case "recover-review-stale":
            guard let previous = jobs.dropLast().last else { throw URLError(.badServerResponse) }
            return reply(previous)
        default: break
        }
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

    @Test func assignmentAndInputsFollowOnlyTheirOwnPlan() async throws {
        let guest = Guest("recover")
        let state = room(guest)
        let token = UUID()
        state.options.assignment = token
        let reference = ["input-1.txt": Data("모의 자료".utf8)]
        state.options.attachments = reference
        await state.search(available: true) { _ in [] }?.value
        #expect(state.stage == .ready)
        state.options.assignment = UUID()
        #expect(state.implement() == nil)
        state.options.assignment = token
        state.options.attachments = nil
        #expect(state.implement() == nil)
        state.options.attachments = reference
        await state.implement()?.value
        #expect(state.stage == .reviewed)
        let jobs = await guest.jobs
        #expect(jobs.count == 6)
        for job in jobs {
            #expect(job.assignment == token && job.attachments == reference)
            #expect(job.files["input-1.txt"] == nil)
        }
        let first = try #require(jobs.first)
        var changed = first
        changed.assignment = UUID()
        #expect(try changed.inputHash() != first.inputHash())
        changed = first
        changed.attachments = nil
        #expect(try changed.inputHash() != first.inputHash())
    }

    @Test func changedProfileCannotStartOrRecover() async throws {
        for validChecks in [0, 1] {
            let guest = Guest("recover")
            let state = room(guest)
            var checks = 0
            state.bind(AssignedStudioExecutor(base: guest, generation: UUID()) {
                checks += 1
                return checks <= validChecks
            })
            await state.search(available: true) { _ in [] }?.value
            #expect(state.stage == .failed)
            #expect(await guest.jobs.count == validChecks)
            #expect(await guest.recoveries.isEmpty)
        }
    }

    @Test func parallelWithRecovery() async {
        let guest = Guest("recover")
        let state = room(guest)
        await state.search(available: true) { _ in [] }?.value
        #expect(state.stage == .ready)
        await state.implement()?.value
        #expect(state.stage == .reviewed)
        #expect(await guest.peak == 2)
        let jobs = await guest.jobs
        #expect(await guest.recoveries == jobs.prefix(1).map(\.id))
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

    @Test(arguments: ["recover-review-lost", "recover-review-cancel", "recover-review-stale"])
    func failedRecoveryCannotRerunOrPublish(_ fault: String) async {
        let guest = Guest(fault)
        let state = room(guest)
        state.options.parallel = false
        await state.search(available: true) { _ in [] }?.value
        await state.implement()?.value
        let jobs = await guest.jobs
        #expect(jobs.map(\.phase) == ["plan", "plan-review", "implement", "test", "result-review"])
        #expect(await guest.recoveries == jobs.suffix(1).map(\.id))
        let expected: StudioDevelopment.Stage = switch fault {
        case "recover-review-lost": .interrupted
        case "recover-review-cancel": .cancelled
        default: .failed
        }
        #expect(state.stage == expected)
        #expect(state.files.isEmpty)
        #expect(!state.busy)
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

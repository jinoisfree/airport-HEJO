import Foundation

/// 담당 변경이나 서버 전환 뒤에는 실행을 시작하거나 이전 응답을 수락하지 않는다.
struct AssignedStudioExecutor: StudioRecovery {
    let base: any StudioRecovery
    let generation: UUID
    let valid: @MainActor @Sendable () async -> Bool

    private func check() async throws {
        try Task.checkCancellation()
        guard await valid() else { throw StudioFailure.unavailable }
        try Task.checkCancellation()
    }

    func execute(_ job: StudioJob) async throws -> StudioResult {
        guard job.assignment == generation else { throw StudioFailure.unavailable }
        try await check()
        let result = try await base.execute(job)
        try await check()
        return result
    }

    func recover(id: UUID, inputHash: Data) async throws -> StudioResult {
        try await check()
        let result = try await base.recover(id: id, inputHash: inputHash)
        try await check()
        return result
    }
}

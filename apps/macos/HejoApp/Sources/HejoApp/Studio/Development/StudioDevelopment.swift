import Foundation
import Observation

struct DevelopmentOptions: Sendable, Equatable {
    var parallel = true
    var planReview = true
    var resultReview = true
    var model = ""
    var reasoning = ""
    var mode = "approval"
    var assignment: UUID? = nil
    var attachments: [String: Data]? = nil
}

private enum DevelopmentFailure: Error {
    case invalid, rejected
}

private struct DevelopmentPlan: Decodable {
    struct Branch: Decodable {
        let task: String
        let files: [String]
    }
    let branches: [Branch]

    func validate() throws {
        var paths = Set<String>()
        guard (1...8).contains(branches.count) else { throw DevelopmentFailure.invalid }
        for branch in branches {
            guard StudioDevelopment.safe(branch.task), !branch.files.isEmpty else { throw DevelopmentFailure.invalid }
            for path in branch.files {
                let parts = path.lowercased().components(separatedBy: "/")
                guard path.utf8.count <= 240, parts.allSatisfy({
                    $0.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*\z"#, options: .regularExpression) != nil
                }), paths.insert(path.lowercased()).inserted, paths.count <= 128 else {
                    throw DevelopmentFailure.invalid
                }
            }
        }
        for path in paths where paths.contains(where: { $0.hasPrefix(path + "/") }) {
            throw DevelopmentFailure.invalid
        }
    }
}

// A lost reply can only be recovered by looking up the original job, never by rerunning it.
protocol StudioRecovery: StudioExecutor {
    func recover(id: UUID, inputHash: Data) async throws -> StudioResult
}

@Observable @MainActor
final class StudioDevelopment {
    enum Stage: String {
        case idle = "어떤 능력을 추가할까요?"
        case search = "기존 도구 및 스킬 확인 중"
        case reuse = "공유 라이브러리에서 다음 항목을 확인하고 부여하세요."
        case unavailable = "격리된 개발 환경을 사용할 수 없어요."
        case blocked = "인증 정보와 개인 정보를 빼고 요청을 다시 작성하세요."
        case planning = "계획 작성 중"
        case reviewing = "계획 검증 중"
        case ready = "계획 확인"
        case implementing = "개발 중"
        case testing = "통합 시험 중"
        case checking = "결과 검증 중"
        case reviewed = "검증 통과 · 개인정보 검사 및 게시 승인 대기"
        case unverified = "미검증 · 게시 전에 두 검증을 모두 켜고 다시 실행하세요."
        case cancelled = "작업 취소됨"
        case interrupted = "연결이 끊겨 작업을 중단했어요."
        case failedSearch = "목록을 확인하지 못해 개발을 시작하지 않았어요."
        case failed = "작업이 실패하거나 검증 증거가 부족해 중단했어요."
    }

    var options = DevelopmentOptions()
    var prompt = ""
    private(set) var stage = Stage.idle
    private(set) var details: [String] = []
    private(set) var files: [String: Data] = [:]
    private var plan: DevelopmentPlan?
    private var plannedOptions: DevelopmentOptions?
    private var plannedRequest = ""
    private var running: (id: UUID, task: Task<Void, Never>)?
    private var executor: any StudioExecutor

    func bind(_ assigned: AssignedStudioExecutor) {
        guard !busy, stage != .ready else { return }
        executor = assigned
        options.assignment = assigned.generation
    }
    var busy: Bool { running != nil }

    init(executor: any StudioExecutor) { self.executor = executor }

    nonisolated static func safe(_ text: String, maxBytes: Int = 8192) -> Bool {
        let denied = #"(?i)api[\s_-]*key|api\s*키|비밀\s*번호|인증\s*키|토큰|쿠키|password|passwd|authorization|bearer|cookie|secret|token|private\s+key|sk-|gh[pousr]_|github_pat_|[a-z0-9_+=/-]{28,}|@|://|\x00"#
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf8.count <= maxBytes
            && text.precomposedStringWithCompatibilityMapping.range(of: denied, options: .regularExpression) == nil
    }

    func cancel() {
        running?.task.cancel()
        running = nil
        plan = nil
        plannedOptions = nil
        plannedRequest = ""
        files = [:]
        details = []
        stage = .cancelled
    }

    private func finish(_ id: UUID) {
        guard running?.id == id else { return }
        if Task.isCancelled { cancel() }
        else { running = nil }
    }

    @discardableResult
    func search(available: Bool, matches: @escaping @MainActor (String) async throws -> [String]) -> Task<Void, Never>? {
        guard !busy else { return nil }
        cancel()
        guard Self.safe(prompt) else { stage = .blocked; return nil }
        let request = prompt
        let settings = options
        stage = .search
        let id = UUID()
        let task = Task {
            defer { finish(id) }
            do {
                try Task.checkCancellation()
                let found = try await matches(request)
                try Task.checkCancellation()
                if !found.isEmpty { details = found; stage = .reuse; return }
                guard available, !settings.model.isEmpty, !settings.reasoning.isEmpty else {
                    stage = .unavailable
                    return
                }
                stage = .planning
                let instruction = #"Return JSON only {"branches":[{"task":"...","files":["src/code.py"]}]} with 1-8 disjoint branches."#
                let result = try await Self.perform(executor, settings, "plan", instruction + "\n" + request, [:])
                try Task.checkCancellation()
                let data = Data(result.output.utf8)
                let proposed = try JSONDecoder().decode(DevelopmentPlan.self, from: data)
                try proposed.validate()
                if settings.planReview {
                    stage = .reviewing
                    _ = try await Self.perform(executor, settings, "plan-review", request, ["plan.json": data])
                }
                try Task.checkCancellation()
                plan = proposed
                plannedOptions = settings
                plannedRequest = request
                details = proposed.branches.map { $0.task + " · " + $0.files.joined(separator: ", ") }
                stage = .ready
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
        running = (id, task)
        return task
    }

    private func fail(_ error: Error) {
        if stage == .search { stage = .failedSearch }
        else { stage = error is URLError ? .interrupted : .failed }
    }

    @discardableResult
    func implement() -> Task<Void, Never>? {
        guard !busy, stage == .ready, let plan, options == plannedOptions, prompt == plannedRequest,
              ["approval", "full-access"].contains(options.mode) else { return nil }
        let settings = options
        let request = prompt
        guard Self.safe(request) else { stage = .blocked; return nil }
        stage = .implementing
        let id = UUID()
        let task = Task {
            defer { finish(id) }
            do {
                try Task.checkCancellation()
                let tasks = settings.parallel ? plan.branches : [
                    DevelopmentPlan.Branch(task: plan.branches.map(\.task).joined(separator: "\n"),
                                           files: plan.branches.flatMap(\.files))
                ]
                let merged = try await withThrowingTaskGroup(of: StudioResult.self) { group in
                    for branch in tasks {
                        group.addTask { [executor] in
                            let scope = Dictionary(uniqueKeysWithValues: branch.files.map { ($0, Data()) })
                            return try await Self.perform(executor, settings, "implement", request + "\n" + branch.task, scope)
                        }
                    }
                    var artifacts: [String: Data] = [:]
                    for try await result in group {
                        try artifacts.merge(result.files) { _, _ in throw DevelopmentFailure.invalid }
                    }
                    return artifacts
                }
                try Task.checkCancellation()
                stage = .testing
                _ = try await Self.perform(executor, settings, "test", request, merged)
                try Task.checkCancellation()
                if settings.resultReview {
                    stage = .checking
                    _ = try await Self.perform(executor, settings, "result-review", request, merged)
                }
                try Task.checkCancellation()
                if settings.planReview && settings.resultReview {
                    files = merged
                    stage = .reviewed
                } else { stage = .unverified }
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
        running = (id, task)
        return task
    }

    nonisolated private static func perform(_ executor: any StudioExecutor, _ settings: DevelopmentOptions,
                                            _ phase: String, _ prompt: String, _ files: [String: Data]) async throws -> StudioResult {
        try Task.checkCancellation()
        let writing = phase == "implement"
        let job = StudioJob(id: UUID(), phase: phase, prompt: prompt, model: settings.model,
                            reasoning: settings.reasoning, mode: writing ? settings.mode : "read-only", files: files,
                            assignment: settings.assignment, attachments: settings.attachments)
        let result: StudioResult
        do { result = try await executor.execute(job) }
        catch let error as URLError where error.code == .networkConnectionLost {
            try Task.checkCancellation()
            guard let recovery = executor as? any StudioRecovery else { throw error }
            let inputHash = try job.inputHash()
            try Task.checkCancellation()
            result = try await recovery.recover(id: job.id, inputHash: inputHash)
        }
        try Task.checkCancellation()
        guard result.id == job.id, result.passed else { throw DevelopmentFailure.rejected }
        guard result.output.utf8.count <= 65536,
              writing ? Set(files.keys) == Set(result.files.keys) : result.files.isEmpty,
              result.files.values.allSatisfy({ !$0.isEmpty && $0.count <= 1_048_576 })
        else { throw DevelopmentFailure.invalid }
        return result
    }
}

import Foundation
import HejoCore
import StudioIPC
@testable import HejoApp

/// 작업 VM을 띄우지 않는 가짜 실행기. 시작·정지를 기록하고 받은 판별기·알림 통로를 시험이 쓰게 둔다.
actor FakeJobLauncher: StudioJobLauncher {
    private(set) var launches: [StudioRunnerLaunch] = []
    private(set) var stops: [String] = []
    private(set) var stoppedAll = 0
    private var active: [String: String] = [:]
    private var resolvers: [String: Resolver] = [:]
    private var sinks: [String: @Sendable (StudioRunnerEvent) -> Void] = [:]
    private var failures: Set<String> = []

    /// 이 (작업, 세대)의 시작은 실패한다.
    func failStart(job: String, generation: String) { failures.insert(job + "#" + generation) }

    func start(launch: StudioRunnerLaunch, resolve: @escaping Resolver,
               events: @escaping @Sendable (StudioRunnerEvent) -> Void) async throws {
        launches.append(launch)
        if failures.contains(launch.job + "#" + launch.generation) { throw HejoError.unexpected("시작 실패") }
        active[launch.job] = launch.generation
        resolvers[launch.job + "#" + launch.generation] = resolve
        sinks[launch.job] = events
    }

    func stop(job: String) async {
        stops.append(job)
        guard active.removeValue(forKey: job) != nil else { return }
        sinks.removeValue(forKey: job)?(.ended("stopped"))
    }

    func generation(of job: String) async -> String? { active[job] }

    func stopAll() async {
        stoppedAll += 1
        for job in active.keys { await stop(job: job) }
    }

    func emit(_ job: String, _ event: StudioRunnerEvent) { sinks[job]?(event) }

    func resolve(_ job: String, _ generation: String, caller: StudioToolCaller) async -> String? {
        guard let resolver = resolvers[job + "#" + generation] else { return nil }
        return await resolver(caller)
    }

    func count(_ job: String) -> Int { launches.filter { $0.job == job }.count }
}

/// 서버 실행 경계의 가짜. seed·caller·apply를 기록하고 결과를 미리 정한다.
actor FakeExecutionClient: StudioExecutionClient {
    struct Apply: Equatable, Sendable { let requestID, jobID, generation: String; let files: [StudioDevFile] }

    private(set) var seeds: [String] = []
    private(set) var callers: [StudioToolCaller] = []
    private(set) var applies: [Apply] = []
    /// seed가 돌려줄 세대(없으면 요청 세대 그대로).
    private var seedGeneration: [String: String] = [:]
    private var seedFailure = false
    var callerAnswer: Result<String?, any Error> = .success("work")
    private var applyFailure = false

    func answerSeed(generation: String, for requested: String) { seedGeneration[requested] = generation }
    func failSeed() { seedFailure = true }
    func answerCaller(_ value: Result<String?, any Error>) { callerAnswer = value }
    func failApply() { applyFailure = true }

    static func files(_ generation: String) -> [StudioDevFile] {
        [StudioDevFile(path: "tools/excel/analyze.py", sha256: String(repeating: "a", count: 64), content: "print(1)\n"),
         StudioDevFile(path: "tools/excel/test_analyze.py", sha256: String(repeating: "b", count: 64), content: "")]
    }

    func seed(jobID: String, generation: String) async throws -> StudioDevSeed {
        seeds.append(jobID + "#" + generation)
        if seedFailure { throw HejoError.http(status: 409, ServerMessage()) }
        struct Body: Encodable { let generation: String; let files: [StudioDevFile] }
        let body = Body(generation: seedGeneration[generation] ?? generation, files: Self.files(generation))
        return try JSONDecoder().decode(StudioDevSeed.self, from: JSONEncoder().encode(body))
    }

    func caller(jobID: String, generation: String, session: String, toolUse: String) async throws -> String? {
        callers.append(StudioToolCaller(job: jobID, generation: generation, session: session, toolUse: toolUse))
        return try callerAnswer.get()
    }

    func apply(requestID: String, jobID: String, generation: String, files: [StudioDevFile]) async throws -> StudioDevApplied {
        applies.append(Apply(requestID: requestID, jobID: jobID, generation: generation, files: files))
        if applyFailure { throw HejoError.http(status: 409, ServerMessage()) }
        struct Body: Encodable { let job: StudioDevJob; let commit: String }
        let body = Body(job: StudioFixture.job(jobID), commit: String(repeating: "c", count: 40))
        return try JSONDecoder().decode(StudioDevApplied.self, from: JSONEncoder().encode(body))
    }
}

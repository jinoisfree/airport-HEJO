import CryptoKit
import Foundation
import HejoCore
import Observation
import StudioIPC

/// 작업 VM 하나를 띄우는 요청. 파일 내용은 서버 seed 그대로다.
struct StudioRunnerLaunch: Sendable, Equatable {
    let job: String
    let generation: String
    let files: [String]
    let seed: [StudioDevFile]
}

/// 작업 VM이 알리는 일. exported는 VM 안에서 고친 확정 범위 파일들이다.
enum StudioRunnerEvent: Sendable, Equatable {
    case observed(String)
    case exported([StudioDevFile])
    case ended(String)
}

/// 작업 VM 실행기 경계. 실제 구현은 StudioJobRegistry 어댑터(`StudioRegistryLauncher`)이고 시험은 가짜를 쓴다.
protocol StudioJobLauncher: Sendable {
    typealias Resolver = @Sendable (StudioToolCaller) async -> String?
    /// VM이 준비되면 돌아온다. 실패하면 오류를 낸다(다시 시도하지 않는다).
    func start(launch: StudioRunnerLaunch, resolve: @escaping Resolver,
               events: @escaping @Sendable (StudioRunnerEvent) -> Void) async throws
    func stop(job: String) async
    func generation(of job: String) async -> String?
    func stopAll() async
}

/// 확정된 파일 범위의 작업마다 격리 실행(작업 VM)을 한 번 띄우고, 반출물을 서버 apply로 한 번만 커밋한다.
/// - 같은 (작업, 세대)는 한 번만 시작한다. 시작에 실패한 세대는 다시 시도하지 않는다.
/// - 도구 호출자 확인은 지금 실행 중인 작업·세대와 같을 때만 서버에 묻는다. 오류면 nil(실행 안 함)이다.
/// - apply가 실패하면 오류만 보이고 자동으로 다시 보내지 않는다. 성공하면 새 세대를 받도록 갱신을 요청한다.
@Observable @MainActor
final class StudioDevelopmentRunner {
    enum State: Equatable, Sendable {
        case starting, running, applying, stopped
        case failed(String)

        /// 범위 줄 옆에 보일 짧은 글. 실행 중·오류만 보인다.
        var label: String? {
            switch self {
            case .starting: "격리 실행 준비 중"
            case .running, .applying: "격리 실행 중"
            case .stopped: nil
            case .failed(let text): text
            }
        }

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    static let startFailure = "격리 실행을 시작하지 못했어요"
    static let applyFailure = "변경을 반영하지 못했어요. 자동으로 다시 보내지 않아요."
    nonisolated static let inactiveStates: Set<String> = ["paused", "completed", "cancelled", "failed"]

    @ObservationIgnored let launcher: any StudioJobLauncher
    @ObservationIgnored let execution: any StudioExecutionClient
    /// apply 성공 뒤 목록·상태를 다시 받게 하는 콜백(새 세대를 받아 다음 sync에서 다시 시작한다).
    @ObservationIgnored var refresh: (@MainActor () async -> Void)?

    private(set) var states: [String: State] = [:]
    /// 시작했거나 시작 중인 작업의 세대. 도구 호출자 확인은 이 값과 같을 때만 한다.
    @ObservationIgnored private var running: [String: String] = [:]
    @ObservationIgnored private var attempted = Set<String>()
    @ObservationIgnored private var applied = Set<String>()
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    /// "작업#세대"마다의 알림 통로. 옛 세대의 종료 알림이 새 세대 통로를 닫지 않게 세대로 나눈다.
    @ObservationIgnored private var streams: [String: AsyncStream<StudioRunnerEvent>.Continuation] = [:]
    @ObservationIgnored private var latest: [String: StudioDevJob] = [:]

    init(launcher: any StudioJobLauncher, execution: any StudioExecutionClient) {
        self.launcher = launcher
        self.execution = execution
    }

    func state(of job: String) -> State? { states[job] }

    /// 격리 실행 대상인가: develop 작업, 범위 확정, 멈춤·완료·취소·실패가 아님.
    nonisolated static func eligible(_ job: StudioDevJob) -> Bool {
        !job.isChat && !job.completed && job.scope.isApproved && !inactiveStates.contains(job.state)
    }

    private func wanted(_ job: String) -> String? {
        latest[job].flatMap { Self.eligible($0) ? $0.scope.generation : nil }
    }

    /// 목록·상태를 받을 때마다 부른다. 대상이 아니거나 세대가 바뀐 실행은 끝내고, 새 세대는 한 번만 시작한다.
    func sync(_ jobs: [StudioDevJob]) async {
        latest = Dictionary(jobs.map { ($0.jobID, $0) }, uniquingKeysWith: { _, last in last })
        for (job, generation) in running where wanted(job) != generation {
            await stop(job)
        }
        var started: [Task<Void, Never>] = []
        for job in jobs where Self.eligible(job) {
            guard let generation = job.scope.generation, running[job.jobID] != generation,
                  attempted.insert(job.jobID + "#" + generation).inserted else { continue }
            let previous = pending[job.jobID]
            let task = Task { @MainActor [weak self] in
                await previous?.value
                await self?.launch(job, generation: generation)
            }
            pending[job.jobID] = task
            started.append(task)
        }
        for task in started { await task.value }
    }

    /// 앱 종료. 모든 작업 VM을 끝낸다.
    func stopAll() async {
        running = [:]
        states = states.mapValues { $0.isFailure ? $0 : .stopped }
        await launcher.stopAll()
        streams.values.forEach { $0.finish() }
        streams = [:]
    }

    // MARK: 내부

    private func stop(_ job: String) async {
        let generation = running.removeValue(forKey: job)
        if states[job]?.isFailure == false { states[job] = .stopped }
        await launcher.stop(job: job)
        if let generation { streams.removeValue(forKey: job + "#" + generation)?.finish() }
    }

    private func launch(_ job: StudioDevJob, generation: String) async {
        let id = job.jobID
        guard wanted(id) == generation else { return }
        if running[id] != nil { await stop(id) }
        states[id] = .starting
        running[id] = generation
        let (stream, continuation) = AsyncStream.makeStream(of: StudioRunnerEvent.self)
        do {
            let seed = try await execution.seed(jobID: id, generation: generation)
            guard seed.generation == generation else { throw HejoError.unexpected("세대 불일치") }
            guard running[id] == generation, wanted(id) == generation else {
                continuation.finish()
                if running[id] == generation { running[id] = nil }
                states[id] = .stopped
                return
            }
            streams[id + "#" + generation] = continuation
            Task { @MainActor [weak self] in
                for await event in stream { self?.handle(event, job: id, generation: generation) }
            }
            try await launcher.start(
                launch: StudioRunnerLaunch(job: id, generation: generation, files: job.scope.files, seed: seed.files),
                resolve: resolver(job: id, generation: generation),
                events: { continuation.yield($0) })
            guard running[id] == generation else { return }
            states[id] = .running
            // 시작을 기다리는 동안 대상에서 빠졌거나 세대가 바뀌었으면 바로 끝낸다.
            if wanted(id) != generation { await stop(id) }
        } catch {
            continuation.finish()
            streams[id + "#" + generation] = nil
            guard running[id] == generation else { return }
            running[id] = nil
            states[id] = .failed(Self.startFailure)
        }
    }

    private func isRunning(_ job: String, _ generation: String) -> Bool { running[job] == generation }

    private func resolver(job: String, generation: String) -> StudioJobLauncher.Resolver {
        let execution = execution
        return { [weak self] caller in
            guard caller.job == job, caller.generation == generation,
                  await self?.isRunning(job, generation) == true else { return nil }
            return (try? await execution.caller(jobID: job, generation: generation,
                                                session: caller.session, toolUse: caller.toolUse)) ?? nil
        }
    }

    private func handle(_ event: StudioRunnerEvent, job: String, generation: String) {
        switch event {
        case .observed:
            break
        case .exported(let files):
            guard running[job] == generation, !files.isEmpty else { return }
            let requestID = Self.applyRequestID(files: files, generation: generation)
            guard applied.insert(requestID).inserted else { return }
            states[job] = .applying
            Task { @MainActor [weak self] in await self?.apply(requestID, job: job, generation: generation, files: files) }
        case .ended:
            streams.removeValue(forKey: job + "#" + generation)?.finish()
            guard running[job] == generation else { return }
            running[job] = nil
            if states[job]?.isFailure == false { states[job] = .stopped }
        }
    }

    private func apply(_ requestID: String, job: String, generation: String, files: [StudioDevFile]) async {
        do {
            _ = try await execution.apply(requestID: requestID, jobID: job, generation: generation, files: files)
            if running[job] == generation, states[job] == .applying { states[job] = .running }
            await refresh?()
        } catch {
            // 그사이 새 세대가 시작됐으면 그 상태를 덮지 않는다.
            if running[job] == nil || running[job] == generation { states[job] = .failed(Self.applyFailure) }
        }
    }

    /// apply의 request_id. 경로순으로 정렬한 "path\0sha256\n" 줄들과 세대의 sha256 앞 32자리다.
    nonisolated static func applyRequestID(files: [StudioDevFile], generation: String) -> String {
        let lines = files.map { $0.path + "\0" + $0.sha256 + "\n" }.sorted().joined() + generation
        let digest = SHA256.hash(data: Data(lines.utf8)).map { String(format: "%02x", $0) }.joined()
        return "apply-" + digest.prefix(32)
    }
}

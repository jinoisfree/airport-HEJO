import Foundation
import HejoCore
import StudioIPC

/// `StudioJobRegistry`(작업 VM 헬퍼의 수명 관리)를 실행 조정자 경계로 옮기는 어댑터.
/// 헬퍼는 서명된 앱 묶음 안의 것만 띄운다(`StudioJobRegistry.helperProcess`).
struct StudioRegistryLauncher: StudioJobLauncher {
    let registry: StudioJobRegistry
    let bundle: Bundle

    init(registry: StudioJobRegistry, bundle: Bundle = .main) {
        self.registry = registry
        self.bundle = bundle
    }

    func start(launch: StudioRunnerLaunch, resolve: @escaping Resolver,
               events: @escaping @Sendable (StudioRunnerEvent) -> Void) async throws {
        let request = StudioJobLaunch(
            job: launch.job, generation: launch.generation, files: launch.files,
            seed: launch.seed.map { StudioSeedFile(path: $0.path, sha256: $0.sha256, content: $0.content) })
        try await registry.start(request, process: StudioJobRegistry.helperProcess(bundle: bundle), resolve: resolve) { event in
            switch event {
            case .observed(let line):
                events(.observed(line))
            case .exported(let files):
                events(.exported(files.map { StudioDevFile(path: $0.path, sha256: $0.sha256, content: $0.content) }))
            case .ended(let reason):
                events(.ended(reason))
            }
        }
    }

    func stop(job: String) async { await registry.stop(job: job) }
    func generation(of job: String) async -> String? { await registry.generation(of: job) }
    func stopAll() async { await registry.stopAll() }
}

import CryptoKit
import Foundation
import HejoCore
import StudioIPC
import Testing
@testable import HejoApp

@MainActor final class RefreshCounter { var value = 0 }

/// 확정 범위의 격리 실행: 세대마다 한 번 시작, 호출자 확인은 지금 세대만, 반출물은 한 번만 apply.
@MainActor
struct StudioDevelopmentRunnerTests {
    typealias F = StudioFixture

    private func make() -> (StudioDevelopmentRunner, FakeJobLauncher, FakeExecutionClient) {
        let launcher = FakeJobLauncher()
        let execution = FakeExecutionClient()
        return (StudioDevelopmentRunner(launcher: launcher, execution: execution), launcher, execution)
    }

    private func job(_ id: String = "j1", generation: String = "gen-1", state: String = "waiting",
                     completed: Bool = false) -> StudioDevJob {
        F.job(id, state: state, completed: completed, access: "approve", scope: F.approved(generation: generation))
    }

    @Test func startsOncePerGenerationWithSeedAndFiles() async throws {
        let (runner, launcher, execution) = make()
        await runner.sync([job()])
        await runner.sync([job()])
        let launches = await launcher.launches
        #expect(launches.count == 1)
        let launch = try #require(launches.first)
        #expect(launch.job == "j1" && launch.generation == "gen-1")
        #expect(launch.files == ["tools/excel/analyze.py", "tools/excel/test_analyze.py"])
        #expect(launch.seed == FakeExecutionClient.files("gen-1"))
        #expect(await execution.seeds == ["j1#gen-1"])
        #expect(runner.state(of: "j1") == .running)
        #expect(runner.state(of: "j1")?.label == "격리 실행 중")

        // 새 세대가 오면 이전 실행을 끝내고 새 내용으로 다시 시작한다.
        await runner.sync([job(generation: "gen-2")])
        #expect(await launcher.stops == ["j1"])
        #expect(await launcher.launches.map(\.generation) == ["gen-1", "gen-2"])
        #expect(await launcher.generation(of: "j1") == "gen-2")
    }

    @Test func notApprovedOrChatJobsNeverStart() async throws {
        let (runner, launcher, execution) = make()
        await runner.sync([F.job("p", access: "approve", scope: F.proposed()),
                           F.job("n"),
                           F.chat("c")])
        #expect(await launcher.launches.isEmpty)
        #expect(await execution.seeds.isEmpty)
    }

    @Test func seedGenerationMismatchDoesNotStart() async throws {
        let (runner, launcher, execution) = make()
        await execution.answerSeed(generation: "gen-other", for: "gen-1")
        await runner.sync([job()])
        #expect(await launcher.launches.isEmpty)
        #expect(runner.state(of: "j1") == .failed(StudioDevelopmentRunner.startFailure))
        // 같은 세대는 다시 시도하지 않는다.
        await runner.sync([job()])
        #expect(await execution.seeds.count == 1)
    }

    @Test func failedStartIsNotRetriedForSameGeneration() async throws {
        let (runner, launcher, _) = make()
        await launcher.failStart(job: "j1", generation: "gen-1")
        await runner.sync([job()])
        await runner.sync([job()])
        #expect(await launcher.count("j1") == 1)
        #expect(runner.state(of: "j1")?.label == "격리 실행을 시작하지 못했어요")
    }

    @Test func resolverOnlyForRunningJobAndGeneration() async throws {
        let (runner, launcher, execution) = make()
        await runner.sync([job()])
        let good = StudioToolCaller(job: "j1", generation: "gen-1", session: "s1", toolUse: "t1")
        #expect(await launcher.resolve("j1", "gen-1", caller: good) == "work")
        #expect(await execution.callers == [good])

        let otherGeneration = StudioToolCaller(job: "j1", generation: "gen-0", session: "s1", toolUse: "t2")
        let otherJob = StudioToolCaller(job: "j2", generation: "gen-1", session: "s1", toolUse: "t3")
        #expect(await launcher.resolve("j1", "gen-1", caller: otherGeneration) == nil)
        #expect(await launcher.resolve("j1", "gen-1", caller: otherJob) == nil)
        #expect(await execution.callers.count == 1)

        await execution.answerCaller(.failure(HejoError.http(status: 409, ServerMessage())))
        #expect(await launcher.resolve("j1", "gen-1", caller: good) == nil)

        // 세대가 바뀐 뒤 옛 판별기는 서버에 묻지 않는다.
        await execution.answerCaller(.success("work"))
        await runner.sync([job(generation: "gen-2")])
        let before = await execution.callers.count
        #expect(await launcher.resolve("j1", "gen-1", caller: good) == nil)
        #expect(await execution.callers.count == before)
    }

    @Test func exportAppliesOnceWithDeterministicRequestIDThenRefreshes() async throws {
        let (runner, launcher, execution) = make()
        let refreshed = RefreshCounter()
        runner.refresh = { refreshed.value += 1 }
        await runner.sync([job()])
        let files = [StudioDevFile(path: "tools/excel/test_analyze.py", sha256: String(repeating: "2", count: 64), content: "t"),
                     StudioDevFile(path: "tools/excel/analyze.py", sha256: String(repeating: "1", count: 64), content: "a")]
        await launcher.emit("j1", .exported(files))
        await launcher.emit("j1", .exported(files))       // 같은 반출물
        #expect(await waitFor { refreshed.value == 1 })
        try? await Task.sleep(for: .milliseconds(30))
        let applies = await execution.applies
        #expect(applies.count == 1)
        let apply = try #require(applies.first)
        let lines = "tools/excel/analyze.py\0" + String(repeating: "1", count: 64) + "\n"
            + "tools/excel/test_analyze.py\0" + String(repeating: "2", count: 64) + "\n" + "gen-1"
        let hex = SHA256.hash(data: Data(lines.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(apply.requestID == "apply-" + hex.prefix(32))
        #expect(apply.requestID.count == 38)
        #expect(apply.jobID == "j1" && apply.generation == "gen-1" && apply.files == files)
        #expect(refreshed.value == 1)
    }

    @Test func applyFailureShowsErrorAndIsNotResent() async throws {
        let (runner, launcher, execution) = make()
        let refreshed = RefreshCounter()
        runner.refresh = { refreshed.value += 1 }
        await execution.failApply()
        await runner.sync([job()])
        let files = FakeExecutionClient.files("gen-1")
        await launcher.emit("j1", .exported(files))
        #expect(await waitFor { runner.state(of: "j1")?.isFailure == true })
        await launcher.emit("j1", .exported(files))
        await runner.sync([job()])
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await execution.applies.count == 1)
        #expect(refreshed.value == 0)
        #expect(runner.state(of: "j1") == .failed(StudioDevelopmentRunner.applyFailure))
    }

    @Test(arguments: ["paused", "completed", "cancelled", "failed"])
    func ineligibleStatesStop(state: String) async throws {
        let (runner, launcher, _) = make()
        await runner.sync([job()])
        await runner.sync([job(state: state, completed: state == "completed")])
        #expect(await launcher.stops == ["j1"])
        #expect(await launcher.generation(of: "j1") == nil)
        #expect(runner.state(of: "j1") == .stopped)
        // 같은 세대로 돌아와도 다시 시작하지 않는다(새 세대가 필요하다).
        await runner.sync([job()])
        #expect(await launcher.count("j1") == 1)
    }

    @Test func jobMissingFromListStops() async throws {
        let (runner, launcher, _) = make()
        await runner.sync([job("j1"), job("j2")])
        await runner.sync([job("j2")])
        #expect(await launcher.stops == ["j1"])
    }

    @Test func endedMarksStopped() async throws {
        let (runner, launcher, _) = make()
        await runner.sync([job()])
        await launcher.emit("j1", .ended("helper_gone"))
        #expect(await waitFor { runner.state(of: "j1") == .stopped })
        #expect(runner.state(of: "j1")?.label == nil)
    }

    @Test func stopAllStopsEverything() async throws {
        let (runner, launcher, _) = make()
        await runner.sync([job("j1"), job("j2")])
        await runner.stopAll()
        #expect(await launcher.stoppedAll == 1)
        #expect(await launcher.generation(of: "j1") == nil)
        #expect(await launcher.generation(of: "j2") == nil)
        #expect(runner.state(of: "j1") == .stopped && runner.state(of: "j2") == .stopped)
    }
}

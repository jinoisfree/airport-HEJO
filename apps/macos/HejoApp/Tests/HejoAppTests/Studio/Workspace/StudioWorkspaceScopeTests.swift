import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 권한 칩(사용자 승인·자동 허용)과 파일 범위 승인, 격리 실행 조정자 연결.
@MainActor
struct StudioWorkspaceScopeTests {
    typealias F = StudioFixture

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob] = [F.job("j1")],
                      runner: StudioDevelopmentRunner? = nil, ready: Bool = true) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        if !ready { await fake.setReadiness(F.readiness("paseo_missing")) }
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, runner: runner, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    // MARK: 권한 칩

    @Test func draftDefaultsToApproveAndCreateSendsChosenAccess() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        model.newProject()
        model.setBeneficiary("helper")
        #expect(model.selectedAccess == "approve")
        #expect(model.accessLabel == "사용자 승인")
        let bindings = model.accessComposerBindings(open: { _ in }, chooseAccess: {})
        #expect(bindings.permission == "사용자 승인")
        #expect(bindings.choosePermission != nil)

        model.text = "첫 요청"
        await fake.script("create", .success(F.job("j2", access: "approve")))
        await model.send()
        #expect(await fake.calls.first { $0.command == "create" }?.access == "approve")

        model.newProject()
        model.setBeneficiary("helper")
        await model.chooseAccess("auto")
        #expect(model.accessLabel == "자동 허용")
        #expect(await fake.count("access") == 0)        // 새 주제는 서버에 보내지 않는다
        model.text = "두 번째"
        await fake.script("create", .success(F.job("j3", access: "auto")))
        await model.send()
        #expect(await fake.calls.last { $0.command == "create" }?.access == "auto")
        #expect(model.selectedAccess == "auto")
    }

    @Test func changingChipOnJobCallsSetAccessOnce() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1", access: "approve")])
        #expect(model.selectedAccess == "approve")
        await model.chooseAccess("approve")                 // 같은 값은 보내지 않는다
        #expect(await fake.count("access") == 0)
        await fake.script("access", .success(F.job("j1", revision: 1, access: "auto")))
        await model.chooseAccess("auto")
        let call = try #require(await fake.calls.first { $0.command == "access" })
        #expect(call.jobID == "j1" && call.access == "auto" && call.requestID != nil)
        #expect(await fake.count("access") == 1)
        #expect(model.selectedAccess == "auto")
        #expect(model.accessLabel == "자동 허용")
        await model.chooseAccess("unknown")
        #expect(await fake.count("access") == 1)
    }

    @Test func chatJobsHaveNoAccessChoice() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.chat("c1")], ready: false)
        #expect(model.chatMode)
        #expect(model.selectedAccess == nil)
        #expect(model.accessBlocker == StudioWorkspaceModel.chatModeNote)
        #expect(model.chatComposerBindings().choosePermission == nil)
        await model.chooseAccess("auto")
        #expect(await fake.count("access") == 0)
        #expect(model.scopeDisplay == nil)

        // 준비가 안 된 동안의 새 주제(대화 모드)는 access를 싣지 않는다.
        model.newProject()
        model.setBeneficiary("helper")
        model.text = "질문"
        await fake.script("create", .success(F.chat("c2")))
        await model.send()
        let create = try #require(await fake.calls.first { $0.command == "create" })
        #expect(create.access == nil)
    }

    // MARK: 범위 승인 카드

    @Test func proposalCardOnlyForApproveMode() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1", access: "approve", scope: F.proposed()),
                                            F.job("j2", access: "auto", scope: F.proposed()),
                                            F.job("j3", access: "approve")])
        #expect(model.scopeDisplay == .proposal(reason: "엑셀 분석 도구와 시험",
                                                files: ["tools/excel/analyze.py", "tools/excel/test_analyze.py"]))
        #expect(model.approveBlocker == nil)
        await model.select("j2")
        #expect(model.scopeDisplay == nil)
        #expect(model.approveBlocker != nil)
        await model.select("j3")
        #expect(model.scopeDisplay == nil)
    }

    @Test func approveCallsServerOnceThenShowsApprovedLine() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1", access: "approve", scope: F.proposed())])
        let gate = StudioGate()
        await fake.hold("approve_scope", gate)
        await fake.script("approve_scope", .success(F.job("j1", revision: 1, access: "approve", scope: F.approved())))
        let first = Task { await model.approveScope() }
        #expect(await waitFor { await fake.count("approve_scope") == 1 })
        #expect(model.approveBlocker == "요청을 처리하는 중이에요.")   // 버튼은 꺼진다
        await model.approveScope()                                      // 연타
        await gate.open()
        await first.value
        #expect(await fake.count("approve_scope") == 1)
        let call = try #require(await fake.calls.first { $0.command == "approve_scope" })
        #expect(call.jobID == "j1" && call.text == String(repeating: "e", count: 64))
        #expect(model.scopeDisplay == .approved(count: 2))
        await model.approveScope()                                      // 확정 뒤에는 보내지 않는다
        #expect(await fake.count("approve_scope") == 1)
    }

    @Test(arguments: [("outside_paths", "허용 폴더 밖 파일이 있어 열 수 없어요"),
                      ("too_many_files", "파일이 64개를 넘어요"),
                      ("invalid_path", "허용되지 않는 경로가 있어요")])
    func problemShowsTextWithoutButton(code: String, text: String) async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1", access: "approve", scope: F.proposed(problem: code))])
        #expect(model.scopeDisplay == .problem(text))
        #expect(model.approveBlocker != nil)
        await model.approveScope()
        #expect(await fake.count("approve_scope") == 0)
    }

    @Test func modelNeverApprovesByItself() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1", access: "approve", scope: F.proposed())])
        await model.reload()
        await model.tick()
        await model.refreshStatus()
        #expect(await fake.count("approve_scope") == 0)
    }

    // MARK: 격리 실행 조정자

    @Test func refreshSyncsRunnerAndShowsState() async throws {
        let fake = FakeStudioSessionClient()
        let launcher = FakeJobLauncher()
        let execution = FakeExecutionClient()
        let runner = StudioDevelopmentRunner(launcher: launcher, execution: execution)
        let model = await make(fake, jobs: [F.job("j1", access: "approve", scope: F.approved())], runner: runner)
        #expect(await waitFor { await launcher.count("j1") == 1 })
        #expect(await waitFor { model.runnerNote == "격리 실행 중" })
        #expect(model.scopeDisplay == .approved(count: 2))
        // 같은 세대로 몇 번을 갱신해도 한 번만 시작한다.
        await model.tick()
        await model.reload()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await launcher.count("j1") == 1)

        // apply 성공 → 목록·상태를 다시 받고, 새 세대로 다시 시작한다.
        await fake.setJobs([F.job("j1", revision: 2, access: "approve", scope: F.approved(generation: "gen-2"))])
        await fake.scriptStatus("j1", .success(F.status(F.job("j1", revision: 2, access: "approve",
                                                              scope: F.approved(generation: "gen-2")))))
        await launcher.emit("j1", .exported(FakeExecutionClient.files("gen-1")))
        #expect(await waitFor { await launcher.launches.map(\.generation) == ["gen-1", "gen-2"] })
        #expect(await execution.applies.count == 1)
    }

    @Test func startFailureIsShownForJob() async throws {
        let fake = FakeStudioSessionClient()
        let launcher = FakeJobLauncher()
        await launcher.failStart(job: "j1", generation: "gen-1")
        let runner = StudioDevelopmentRunner(launcher: launcher, execution: FakeExecutionClient())
        let model = await make(fake, jobs: [F.job("j1", access: "approve", scope: F.approved())], runner: runner)
        #expect(await waitFor { model.runnerNote == "격리 실행을 시작하지 못했어요" })
        #expect(model.runnerFailed)
    }
}

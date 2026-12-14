import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 개발 준비 상태와 대화 모드(계약 "개발 준비 상태와 대화 모드."): 화면 모델.
@MainActor
struct StudioWorkspaceChatModeTests {
    typealias F = StudioFixture
    nonisolated static let notReadyStates = ["paseo_missing", "daemon_stopped", "paseo_denied", "paseo_unsupported",
                                 "provider_missing", "isolation_unavailable", "targets_missing"]

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob] = [F.job("j1")],
                      readiness: StudioDevReadiness?) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        await fake.setReadiness(readiness)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    // MARK: 안내 줄

    @Test(arguments: notReadyStates)
    func noticeShowsServerMessageAndInstallOnlyForPaseoMissing(state: String) async throws {
        let message = "서버 안내 " + state
        let model = await make(FakeStudioSessionClient(), readiness: F.readiness(state, message: message))
        let notice = try #require(model.readinessNotice)
        #expect(notice.message == message)
        let url = try #require(URL(string: "https://example.com/guide"))
        let expected: StudioWorkspaceModel.ReadinessAction = state == "paseo_missing" ? .install(url) : .guide(url)
        #expect(notice.action == expected)
    }

    @Test func guideURLIsServerValueOnlyAndMustBeHTTPS() async throws {
        for guide in [nil, "http://example.com/guide", "javascript:alert(1)", "https://", "not a url"] as [String?] {
            let model = await make(FakeStudioSessionClient(), readiness: F.readiness("paseo_missing", guide: guide))
            #expect(model.guideURL == nil, "\(String(describing: guide))")
            let notice = try #require(model.readinessNotice)
            #expect(notice.action == nil)
        }
        let model = await make(FakeStudioSessionClient(),
                               readiness: F.readiness("paseo_missing", guide: "https://example.com/paseo/download"))
        let url = try #require(URL(string: "https://example.com/paseo/download"))
        let expected: StudioWorkspaceModel.ReadinessAction = .install(url)
        #expect(model.readinessNotice?.action == expected)
    }

    @Test func readyOrUnknownReadinessShowsNothingAndKeepsDevelopBehavior() async throws {
        for readiness in [F.readiness("ready", message: "준비됐어요.", guide: nil), nil] as [StudioDevReadiness?] {
            let fake = FakeStudioSessionClient()
            let model = await make(fake, readiness: readiness)
            #expect(model.readinessNotice == nil)
            #expect(model.notReady == false)
            #expect(model.chatMode == false)
            model.newProject()
            #expect(model.chatMode == false)
            model.setBeneficiary("helper")
            model.text = "엑셀 분석 도구를 만들어 줘"
            await fake.script("create", .success(F.job("j2")))
            await model.send()
            let call = try #require(await fake.calls.first { $0.command == "create" })
            #expect(call.model == "model-a" && call.reasoning == "high")
            #expect(model.pushBlocker == nil)
            let bindings = model.composerBindings { _ in }
            #expect(bindings.chooseModel != nil && bindings.chooseReasoning != nil)
        }
    }

    @Test func recheckReloadsOverview() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, readiness: F.readiness("daemon_stopped"))
        #expect(model.readinessNotice != nil)
        let before = await fake.count("list")
        await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        await model.recheckReadiness()
        #expect(await fake.count("list") == before + 1)
        #expect(model.readinessNotice == nil)
        #expect(model.readiness?.isReady == true)
    }

    // MARK: 대화 모드 전송

    @Test func notReadyCreateSendsNullModelWithoutCatalog() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [], readiness: F.readiness("paseo_missing"))
        #expect(model.catalog.isEmpty)
        model.newProject()
        #expect(model.chatMode)
        #expect(model.availableModels.isEmpty)
        model.setBeneficiary("helper")
        model.text = "Paseo는 어떻게 설치해?"
        #expect(model.sendBlocker == nil)
        await fake.script("create", .success(F.chat("c1", state: "running", busy: true,
                                                     capabilities: ["status", "message", "pause", "cancel"])))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "create" })
        #expect(call.model == nil && call.reasoning == nil)
        #expect(call.beneficiary == "helper" && call.target == "tool" && call.text == "Paseo는 어떻게 설치해?")
        #expect(model.selectedID == "c1" && model.chatMode)
    }

    @Test func notReadyCreateIgnoresStaleCatalog() async throws {
        let fake = FakeStudioSessionClient()
        // 목록에 예전 develop 작업이 남아 있어 모델 목록이 있어도 준비가 안 됐으면 null로 보낸다.
        let model = await make(fake, readiness: F.readiness("provider_missing"))
        #expect(!model.catalog.isEmpty)
        model.newProject()
        model.setBeneficiary("helper")
        model.text = "도와줘"
        await fake.script("create", .success(F.chat("c1")))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "create" })
        #expect(call.model == nil && call.reasoning == nil)
    }

    @Test func chatJobMessageSendsNullModelAndReasoning() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.chat("c1")], readiness: F.readiness("paseo_missing"))
        #expect(model.selectedID == "c1")
        #expect(model.chatMode)
        #expect(model.sendBlocker == nil)
        model.text = "설치 순서를 알려 줘"
        await fake.script("message", .success(F.chat("c1", state: "running", busy: true,
                                                      capabilities: ["status", "message", "pause", "cancel"])))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "message" })
        #expect(call.jobID == "c1" && call.model == nil && call.reasoning == nil)
    }

    @Test func chatJobStaysChatAfterReady() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.chat("c1")], readiness: F.readiness("ready", message: "준비됐어요.", guide: nil))
        #expect(model.readinessNotice == nil)
        #expect(model.chatMode)
        model.text = "계속"
        await fake.script("message", .success(F.chat("c1")))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "message" })
        #expect(call.model == nil && call.reasoning == nil)
    }

    // MARK: 입력창·푸시

    @Test func chatComposerChipsAreReadOnlyWithReason() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.chat("c1")], readiness: F.readiness("paseo_missing"))
        let bindings = model.chatComposerBindings()
        #expect(bindings.chooseModel == nil && bindings.chooseReasoning == nil)
        #expect(bindings.disabledReason == "대화 모드는 직원 기본 설정을 써요")
        #expect(bindings.usage == nil)
        #expect(bindings.compact == nil)
        #expect(bindings.attach == nil)
    }

    @Test func chatJobPushIsDisabledWithReason() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.chat("c1")], readiness: F.readiness("paseo_missing"))
        #expect(model.pushBlocker == "개발 준비가 안 돼 대화 모드에서는 푸시할 수 없어요")
        // develop 작업은 준비 상태와 무관하게 서버 capability를 따른다.
        let develop = await make(FakeStudioSessionClient(), jobs: [F.job("j1")], readiness: nil)
        #expect(develop.pushBlocker == nil)
    }

    @Test func unavailableDevelopCommandReloadsReadiness() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, readiness: F.readiness("ready", message: "준비됐어요.", guide: nil))
        model.text = "이어서 해 줘"
        await fake.setReadiness(F.readiness("daemon_stopped"))
        await fake.script("message", .failure(HejoError.http(status: 503, ServerMessage(code: "studio_unavailable"))))
        await model.send()
        #expect(model.error == "개발 세션에 연결할 수 없어요.")
        #expect(model.readinessNotice?.message == "개발 준비가 안 돼 일반 대화로 도와드려요.")
    }
}

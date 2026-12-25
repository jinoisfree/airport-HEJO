import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioWorkspaceModelTests {
    typealias F = StudioFixture

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob] = [F.job("j1")],
                      clock: StudioClock = StudioClock()) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, now: { clock.now }, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    private func startDraft(_ model: StudioWorkspaceModel, _ text: String = "엑셀 분석 도구를 만들어 줘") {
        model.newProject()
        model.setBeneficiary("helper")
        model.text = text
    }

    // MARK: 생성·재시도

    @Test func doubleSendCreatesOnce() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        startDraft(model)
        let draftID = try #require(model.selectedID)
        let gate = StudioGate()
        await fake.hold("create", gate)
        await fake.script("create", .success(F.job("j2")))
        let first = Task { await model.send() }
        #expect(await waitFor { await fake.count("create") == 1 })
        await model.send()                     // 연타
        #expect(model.canSend == false)
        #expect(model.rows.first { $0.id == draftID }?.busy == true)
        await gate.open()
        await first.value
        #expect(await fake.count("create") == 1)
        let call = try #require(await fake.calls.first { $0.command == "create" })
        #expect(call.developer == "dev" && call.beneficiary == "helper" && call.target == "tool")
        #expect(call.model == "model-a" && call.reasoning == "high")
        #expect(model.selectedID == "j2")
        #expect(model.drafts.isEmpty)
        #expect(model.text.isEmpty)
    }

    @Test func retryAfterLostResponseReusesRequestID() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        startDraft(model)
        await fake.script("create", .failure(F.lost))
        await fake.script("create", .success(F.job("j2")))
        await model.send()
        #expect(model.error != nil)
        #expect(model.selectedDraft != nil)
        #expect(model.text == "엑셀 분석 도구를 만들어 줘")
        await model.send()
        let ids = await fake.calls.filter { $0.command == "create" }.map(\.requestID)
        #expect(ids.count == 2 && ids[0] != nil && ids[0] == ids[1])
        #expect(model.selectedID == "j2")
        #expect(model.error == nil)

        // 서버가 거절하면 다음 시도는 새 request_id다.
        startDraft(model, "두 번째")
        await fake.script("create", .failure(F.refused))
        await fake.script("create", .success(F.job("j3", requestID: "rid-3")))
        await model.send()
        #expect(model.error == "이 작업을 할 권한이 없어요.")
        await model.send()
        let later = await fake.calls.filter { $0.command == "create" }.map(\.requestID)
        #expect(later.suffix(2).first != later.last)
    }

    @Test func lostCreateFoundInListIsAdoptedWithoutResending() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        startDraft(model)
        await fake.script("create", .failure(F.lost))
        await model.send()
        let requestID = try #require(await fake.calls.first { $0.command == "create" }?.requestID)
        await fake.setJobs([F.job("j2", requestID: requestID), F.job("j1")])
        await model.reload()
        #expect(model.drafts.isEmpty)
        #expect(model.selectedID == "j2")
        #expect(!model.hasUnsentWork)
        #expect(await fake.count("create") == 1)
    }

    // MARK: 초안·선택

    @Test func draftsStayWithTheirTopic() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1"), F.job("j2")])
        #expect(model.selectedID == "j1")
        model.text = "A 초안"
        await model.select("j2")
        #expect(model.text.isEmpty)
        model.text = "B 초안"
        await model.select("j1")
        #expect(model.text == "A 초안")
        model.newProject()
        #expect(model.text.isEmpty)
        await model.select("j2")
        #expect(model.text == "B 초안")
        #expect(model.hasUnsentWork)
    }

    @Test func lateStatusForPreviousSelectionIsIgnored() async {
        let fake = FakeStudioSessionClient()
        let jobs = [F.job("j1"), F.job("j2")]
        await fake.scriptStatus("j1", .success(F.status(jobs[0], timeline: [(1, "message", "parent", "하나")])))
        await fake.scriptStatus("j2", .success(F.status(jobs[1], timeline: [(1, "message", "parent", "둘")])))
        let model = await make(fake, jobs: jobs)
        await model.select("j2")
        let gate = StudioGate()
        await fake.hold("status:j1", gate)
        let late = Task { await model.select("j1") }
        #expect(await waitFor { await fake.calls.filter { $0.jobID == "j1" }.count == 2 })
        await model.select("j2")
        await gate.open()
        await late.value
        #expect(model.selectedID == "j2")
        #expect(model.timeline.map(\.summary) == ["둘"])
    }

    @Test func developerChangeResetsAndIgnoresLateResults() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        model.text = "보내는 중"
        let gate = StudioGate()
        await fake.hold("message", gate)
        await fake.script("message", .success(F.job("j1", revision: 1, title: "늦은 응답")))
        let sending = Task { await model.send() }
        #expect(await waitFor { await fake.count("message") == 1 })
        await fake.setJobs([], developer: "other")
        await model.configure(developer: "other", server: "server-1")
        await gate.open()
        await sending.value
        #expect(model.jobs.isEmpty)
        #expect(model.selectedID == nil)
        #expect(model.inFlight.isEmpty)
        #expect(model.error == nil)
        #expect(!model.hasUnsentWork)

        // 이전 담당의 늦은 목록도 버린다.
        let list = StudioGate()
        await fake.hold("list:dev", list)
        let back = Task { await model.configure(developer: "dev", server: "server-1") }
        #expect(await waitFor { await fake.calls.filter { $0.command == "list" && $0.developer == "dev" }.count == 2 })
        await model.configure(developer: "other", server: "server-2")
        await list.open()
        await back.value
        #expect(model.developer == "other")
        #expect(model.jobs.isEmpty)
    }

    // MARK: 모델·추론·사용률

    @Test func modelsAndReasoningComeOnlyFromServer() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        #expect(model.availableModels.map(\.id) == ["model-a", "model-b"])
        #expect(model.selectedReasoning?.id == "high")
        model.chooseModel("bundled-model")
        #expect(model.selectedModel?.id == "model-a")
        model.chooseModel("model-b")
        #expect(model.availableReasoning.map(\.id) == ["medium"])
        #expect(model.selectedReasoning?.id == "medium")
        model.chooseReasoning("high")
        #expect(model.selectedReasoning?.id == "medium")
        model.text = "고쳐 줘"
        await fake.script("message", .success(F.job("j1", revision: 1)))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "message" })
        #expect(call.model == "model-b" && call.reasoning == "medium" && call.requestID != nil)
    }

    @Test func emptyServerListsDisableSending() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.job("j1", models: [])])
        model.text = "보내기"
        #expect(model.availableModels.isEmpty)
        #expect(model.canSend == false)
        #expect(model.sendBlocker?.contains("모델 목록") == true)
        let bindings = model.composerBindings { _ in }
        #expect(bindings.chooseModel == nil && bindings.canSend == false)
        #expect(bindings.disabledReason.contains("모델 목록"))

        // 작업이 하나도 없으면 새 프로젝트도 모델을 모르므로 막는다(내장 목록 없음).
        let empty = await make(FakeStudioSessionClient(), jobs: [])
        startDraft(empty)
        #expect(empty.availableModels.isEmpty)
        #expect(empty.canSend == false)
        #expect(empty.sendBlocker?.contains("모델 목록") == true)
        await empty.send()
        #expect(empty.drafts.count == 1)
    }

    @Test func draftNeedsBeneficiaryAndUsesCatalog() async {
        let model = await make(FakeStudioSessionClient())
        model.newProject()
        model.text = "도구"
        #expect(model.availableModels.map(\.id) == ["model-a", "model-b"])
        #expect(model.sendBlocker?.contains("쓸 직원") == true)
        model.setBeneficiary("nobody")
        #expect(model.selectedDraft?.beneficiary == nil)
        model.setBeneficiary("other")
        model.setTarget("skill")
        model.setTarget("public")
        #expect(model.selectedDraft?.beneficiary == "other" && model.selectedDraft?.target == "skill")
        #expect(model.canSend)
    }

    @Test func usageUsesOnlyVerifiedPairs() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [
            F.job("a", usage: StudioDevUsage(used: 25, max: 100)),
            F.job("b"),
            F.job("c", usage: StudioDevUsage(used: 0, max: 0)),
            F.job("d", usage: StudioDevUsage(used: 10, max: 100))
        ])
        #expect(model.usage == 0.25)
        #expect(model.composerBindings { _ in }.usageLabel == "25%")
        await model.select("b")
        #expect(model.usage == nil)
        #expect(model.composerBindings { _ in }.usageLabel == "알 수 없음")
        await model.select("c")
        #expect(model.usage == nil)
        await model.select("d")
        #expect(model.usage == 0.1)
    }

    // MARK: 압축

    @Test func compactionRequestsOnceAndCompletesFromStatus() async {
        let fake = FakeStudioSessionClient()
        let job = F.job("j1")
        await fake.scriptStatus("j1", .success(F.status(job, timeline: [(1, "message", "user", "안녕")])))
        await fake.scriptStatus("j1", .success(F.status(F.job("j1", revision: 1), timeline: [(1, "message", "user", "안녕")])))
        await fake.scriptStatus("j1", .success(F.status(F.job("j1", revision: 1, usage: StudioDevUsage(used: 10, max: 100)),
            timeline: [(1, "message", "user", "안녕"), (2, "compaction", "parent", "completed")])))
        let model = await make(fake, jobs: [job])
        let gate = StudioGate()
        await fake.hold("compact", gate)
        await fake.script("compact", .success(F.job("j1", revision: 1)))
        let first = Task { await model.compact() }
        #expect(await waitFor { await fake.count("compact") == 1 })
        await model.compact()
        #expect(model.compactBlocker != nil)
        #expect(model.composerBindings { _ in }.compact == nil)
        await gate.open()
        await first.value
        #expect(model.compaction["j1"]?.pending == true)
        await model.compact()
        #expect(await fake.count("compact") == 1)
        await model.refreshStatus()
        #expect(model.compaction["j1"] == .completed)
        #expect(model.usage == 0.1)
        #expect(model.compactBlocker == nil)
    }

    @Test func compactionExpiresAfter180Seconds() async {
        let fake = FakeStudioSessionClient()
        let clock = StudioClock()
        let model = await make(fake, clock: clock)
        await fake.script("compact", .failure(F.lost))
        await model.compact()
        #expect(model.compaction["j1"]?.pending == true)
        clock.advance(179)
        await model.refreshStatus()
        #expect(model.compaction["j1"]?.pending == true)
        await model.compact()
        #expect(await fake.count("compact") == 1)
        clock.advance(1)
        await model.refreshStatus()
        #expect(model.compaction["j1"] == .expired)
        #expect(model.notice?.contains("180초") == true)
    }

    @Test func compactionFailureAndCancelAreDistinguished() {
        func item(_ kind: String, _ summary: String) -> StudioDevTimelineItem {
            F.status(F.job("x"), timeline: [(1, kind, "parent", summary)]).timeline[0]
        }
        #expect(StudioWorkspaceModel.compactionOutcome(item("compaction", "completed")) == .completed)
        #expect(StudioWorkspaceModel.compactionOutcome(item("compaction", "failed")) == .failed)
        #expect(StudioWorkspaceModel.compactionOutcome(item("compaction", "cancelled")) == .cancelled)
        #expect(StudioWorkspaceModel.compactionOutcome(item("compaction", "loading")) == nil)
    }

    @Test func paseoCompactionUsesStatusInsteadOfTrigger() {
        func outcome(_ status: String) -> StudioCompaction? {
            StudioWorkspaceModel.compactionOutcome(StudioDevTimelineItem(
                seq: 1, kind: "compaction", actor: "parent", summary: "compaction manual", status: status))
        }
        #expect(outcome("loading") == nil)
        #expect(outcome("failed") == .failed)
        #expect(outcome("error") == .failed)
        #expect(outcome("cancelled") == .cancelled)
        #expect(outcome("completed") == .completed)
    }

    @Test func refusedCompactionFails() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        await fake.script("compact", .failure(F.refused))
        await model.compact()
        #expect(model.compaction["j1"] == .failed)
        #expect(model.error == "이 작업을 할 권한이 없어요.")
    }

    // MARK: 허용 동작

    @Test func controlsFollowServerCapabilities() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [
            F.job("done", state: "cancelled", capabilities: ["status"]),
            F.job("run", state: "running", busy: true, capabilities: F.running),
            F.job("queued", state: "queued", busy: true, capabilities: ["status", "message", "cancel"]),
            F.job("wait")
        ])
        #expect(model.selectedID == "done")
        model.text = "보내기"
        #expect(model.sendBlocker == "취소된 작업이에요.")
        #expect(model.stopCommand == nil)
        #expect(model.completionBlocker != nil)
        #expect(model.compactBlocker != nil)
        #expect(model.pushBlocker != nil)
        await model.stop()
        #expect(model.error == "지금은 이 작업을 멈출 수 없어요.")

        await model.select("run")
        #expect(model.stopCommand == .pause)
        #expect(model.compactBlocker?.contains("쉬고 있을 때") == true)
        #expect(model.composerBindings { _ in }.running)
        await fake.script("pause", .success(F.job("run", revision: 1, state: "paused", capabilities: ["status", "resume", "cancel"])))
        await model.stop()
        #expect(await fake.calls.last { $0.command == "pause" }?.jobID == "run")
        #expect(model.canResume)
        #expect(model.sendBlocker?.contains("일시정지") == true)

        await model.select("queued")
        #expect(model.stopCommand == .cancel)

        await model.select("wait")
        #expect(model.pushBlocker == nil && model.completionBlocker == nil && model.compactBlocker == nil)
        #expect(await fake.calls.allSatisfy { ["list", "status", "pause"].contains($0.command) })
    }

    @Test func completionToggleUsesCompleteAndReopen() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        let gate = StudioGate()
        await fake.hold("complete", gate)
        await fake.script("complete", .success(F.job("j1", revision: 1, state: "completed", completed: true,
                                                     capabilities: ["status", "reopen"])))
        let first = Task { await model.toggleCompletion() }
        #expect(await waitFor { await fake.count("complete") == 1 })
        await model.toggleCompletion()
        await gate.open()
        await first.value
        #expect(await fake.count("complete") == 1)
        #expect(model.selectedJob?.completed == true)
        #expect(model.rows.first?.completed == true)
        #expect(model.sendBlocker?.contains("완료된 작업") == true)
        await fake.script("reopen", .success(F.job("j1", revision: 2)))
        await model.toggleCompletion()
        #expect(await fake.count("reopen") == 1)
        #expect(model.selectedJob?.completed == false)
    }

    @Test func refusedActionShowsReasonWithoutFallback() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake)
        await fake.script("complete", .failure(F.refused))
        await model.toggleCompletion()
        #expect(model.error == "이 작업을 할 권한이 없어요.")
        await fake.script("message", .failure(F.conflict))
        model.text = "다시"
        await model.send()
        #expect(model.error?.contains("상태가 바뀌었") == true)
        #expect(model.text == "다시")
        let commands = await fake.calls.map(\.command)
        #expect(commands.filter { $0 == "message" }.count == 1)
        #expect(!commands.contains("create"))
    }

    @Test func rowsReflectServerBusyOnly() async {
        let model = await make(FakeStudioSessionClient(), jobs: [
            F.job("a", state: "running", busy: true, capabilities: F.running),
            F.job("b"), F.job("c", completed: true, capabilities: ["status", "reopen"])
        ])
        #expect(model.rows.map(\.busy) == [true, false, false])
        #expect(model.rows.map(\.completed) == [false, false, true])
        #expect(model.rows.map(\.title) == ["작업 a", "작업 b", "작업 c"])
    }
}

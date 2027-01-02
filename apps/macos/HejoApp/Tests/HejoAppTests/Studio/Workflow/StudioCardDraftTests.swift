import ApplicationServices
import Foundation
import HejoCore
import Observation
import Testing
@testable import HejoApp

/// 카드의 쓰다 만 입력(AC-29): 뷰가 내려갔다 올라와도 남고, 카드가 처리되거나 바뀌면 지워진다.
/// 카드 뷰를 새로 만드는 것이 곧 '다시 올라온 뷰'다. 화면에 올리지 않은 뷰의 @Local은 처음 값만 돌려주므로,
/// 값이 남아 있으면 모델의 초안함에서 온 것이다.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioCardDraftTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob]) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() })
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    /// 계약 11 전의 연합개발 흐름(실행자 선택 카드가 살아 있다).
    private static func federated(status: String = "active", workflow: String = "wf-1") -> [String: Any] {
        var flow = F.flowObject(status: status)
        flow["workflow_id"] = workflow
        flow["contract"] = 8
        flow["mode"] = "federated"
        return flow
    }

    private static func startKey(_ job: StudioDevJob, card: String = "card-1") -> StudioCardDraftKey {
        StudioCardDraftKey(job: job.jobID, kind: .start, card: card, workflow: job.flow?.workflowID)
    }
    private static func executorKey(_ job: StudioDevJob, card: String = "card-1") -> StudioCardDraftKey {
        StudioCardDraftKey(job: job.jobID, kind: .executor, card: card, workflow: job.flow?.workflowID)
    }

    /// 고른 작업의 시작 카드를 새로 올린다.
    private func start(_ model: StudioWorkspaceModel, card: String = "card-1") throws -> StudioStartForm {
        let job = try #require(model.selectedJob)
        let flow = try #require(job.flow)
        return StudioStartForm(job: job, flow: flow, actions: model, key: Self.startKey(job, card: card)) { _ in }
    }
    private func executor(_ model: StudioWorkspaceModel, card: String = "card-1") throws -> StudioExecutorPicker {
        let job = try #require(model.selectedJob)
        let flow = try #require(job.flow)
        return StudioExecutorPicker(flow: flow, actions: model, key: Self.executorKey(job, card: card))
    }
    private func question(_ model: StudioWorkspaceModel, _ id: String = "q-1") throws -> StudioQuestionForm {
        let requests = model.otherTab == nil ? model.selectedJob?.questions ?? [] : model.visibleTabQuestions
        let request = try #require(requests.first { $0.id == id })
        return StudioQuestionForm(request: request, actions: model, key: model.questionDraftKey(id))
    }

    // MARK: 뷰를 버리고 다시 만들어도 남는다

    @Test func startDraftSurvivesRemountAndStaysWithItsJobAndCard() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.paseo("p"), F.paseo("r")])
        #expect(try start(model).value.scope == "엑셀 분석")                    // 초안이 없으면 처음 값
        #expect(model.cardDrafts.isEmpty)                                       // 그리기만으로는 적지 않는다
        try start(model).edit { $0.choose("solo") }
        try start(model).edit { $0.scope = "시트별 합계만" }
        let back = try start(model).value
        #expect(back.method == "solo" && back.scope == "시트별 합계만")

        #expect(try start(model, card: "card-2").value.method == nil)
        await model.select("r")                                                 // 흐름 id와 카드 id가 같아도 다른 작업이다
        #expect(try start(model).value.method == nil)
        try start(model).edit { $0.choose("cross") }
        await model.select("p")
        #expect(try start(model).value == back)
    }

    @Test func questionDraftSurvivesRemountAndStaysWithItsQuestion() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.paseo("p", questions: [F.question("q-1"), F.question("q-2")]),
                                                                 F.paseo("r", questions: [F.question("q-1")])])
        try question(model).edit { $0.toggle(0, label: StudioQuestionDraft.otherLabel, multi: false) }
        try question(model).edit { $0.other[0] = "둘째 시트" }
        let back = try question(model)
        #expect(back.value.answers(back.request.questions) == ["어느 시트를 분석할까요?": "둘째 시트"])
        #expect(try question(model, "q-2").value == StudioQuestionDraft(count: 1))
        await model.select("r")
        #expect(try question(model).value == StudioQuestionDraft(count: 1))
        await model.select("p")
        #expect(try question(model).value == back.value)
    }

    @Test func executorDraftSurvivesRemountAndStaysWithItsJobAndCard() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.paseo("p", flow: Self.federated()), F.paseo("r", flow: Self.federated())])
        try executor(model).edit { $0.provider = "claude"; $0.model = "model-example"; $0.thinking = "low" }
        try executor(model).edit { $0.placement = "wait"; $0.review.enabled = false }
        let back = try executor(model).value
        #expect(back.provider == "claude" && back.model == "model-example" && back.thinking == "low")
        #expect(back.placement == "wait" && back.review.enabled == false)
        #expect(try executor(model, card: "card-2").value.model.isEmpty)
        await model.select("r")
        #expect(try executor(model).value.model.isEmpty)
    }

    // MARK: 지금 카드와 맞지 않는 초안

    @Test func questionDraftOfAnotherShapeIsNotUsed() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.paseo("p", questions: [F.question()])])
        model.cardDrafts.keep(StudioQuestionDraft(count: 3), for: model.questionDraftKey("q-1"))
        #expect(try question(model).value == StudioQuestionDraft(count: 1))
    }

    @Test func executorDraftDropsModelsMissingFromCatalog() {
        let catalog = FlowFixture.catalog("codex")
        var draft = StudioExecutorDraft(selection: nil, reviewSelection: nil)
        draft.model = "model-example"; draft.thinking = "low"; draft.placement = "wait"
        #expect(draft.fitted(catalog, selection: nil) == draft)
        #expect(draft.fitted(FlowFixture.catalog("claude"), selection: nil) == draft)          // 다른 제품의 목록으로는 판단하지 않는다
        #expect(draft.fitted(StudioFlowCatalog(provider: "codex", models: [], error: "실패"), selection: nil) == draft)
        draft.thinking = "gone"
        let thinking = draft.fitted(catalog, selection: nil)
        #expect(thinking.model == "model-example" && thinking.thinking == nil)
        draft.model = "gone"
        let model = draft.fitted(catalog, selection: nil)
        #expect(model.model.isEmpty && model.thinking == nil && model.placement == "wait")
        // 흐름에 저장된 선택은 지금처럼 그대로 둔다.
        let saved = FlowFixture.decode(StudioDevFlowSelection.self, #"{"stage":"ready","provider":"codex","model":"gone","thinking":"gone"}"#)
        #expect(draft.fitted(catalog, selection: saved) == draft)
    }

    // MARK: 카드가 처리되면 지운다

    @Test func startDraftIsKeptWhenRejectedAndClearedWhenAccepted() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p")])
        let key = Self.startKey(try #require(model.selectedJob))
        try start(model).edit { $0.choose("solo") }

        await fake.script("flow", .success(F.paseo("p", revision: 1)))
        await fake.scriptFlowResult(F.flowResult(ok: false, detail: "지금은 시작할 수 없습니다."))
        let picked = try start(model).value
        let rejected = try #require(await StudioStartBegin.send(picked, nil, nil, model))
        #expect(rejected.choice == nil)
        #expect(try start(model).value.method == "solo")

        // 서버의 흐름이 아직 시작 전으로 읽혀도 받아들여진 카드의 초안은 지운다.
        await fake.script("flow", .success(F.paseo("p", revision: 2)))
        await fake.scriptFlowResult(F.flowResult(ok: true, detail: "시작했습니다."))
        try start(model).begin()
        #expect(await waitFor { model.cardDrafts.value(key, as: StudioStartDraft.self) == nil })
        let calls = await fake.calls.filter { $0.command == "flow" }
        #expect(calls.map(\.action) == ["begin_development", "begin_development"])
        #expect(calls.last?.input?["method"] == .string("solo"))
    }

    @Test func questionDraftIsKeptWhenRefusedAndClearedWhenAnswered() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p", questions: [F.question()])])
        let key = model.questionDraftKey("q-1")
        try question(model).edit { $0.toggle(0, label: "첫 시트", multi: false) }

        await fake.script("question", .failure(F.refused))
        let card = try question(model)
        #expect(await StudioFlowCommands.answer(card.request, draft: card.value, model) == false)
        #expect(try question(model).value.picked == [["첫 시트"]])

        await fake.script("question", .success(F.paseo("p", revision: 1)))
        let retry = try question(model)
        await retry.submit(retry.value)
        #expect(model.cardDrafts.value(key, as: StudioQuestionDraft.self) == nil)
        let call = try #require(await fake.calls.last { $0.command == "question" })
        #expect(call.answers == ["어느 시트를 분석할까요?": "첫 시트"])
    }

    @Test(arguments: [false, true])
    func previousQuestionCardCannotAnswerAfterSelectionChanges(differentJob: Bool) async throws {
        let fake = FakeStudioSessionClient()
        let tabs = StudioWorkspaceTabTests.threeTabs
        let original = F.workspaceJob("w", tabs: tabs)
        let next = differentJob ? F.workspaceJob("x", tabs: tabs) : original
        let nextTab = differentJob ? "s2" : "s3"
        let requests = [F.question(), F.question("tool", kind: "tool")]
        await fake.scriptTabStatus("w", tab: "s2", .success(F.tabStatus(original, tab: "s2", questions: requests)))
        await fake.scriptTabStatus(next.jobID, tab: nextTab, .success(F.tabStatus(next, tab: nextTab, questions: requests)))
        let model = await make(fake, jobs: differentJob ? [original, next] : [original])
        await model.selectTab("s2")
        try question(model).edit { $0.toggle(0, label: "첫 시트", multi: false) }
        let previousAnswer = try question(model)
        let previousPermission = try question(model, "tool")

        if differentJob { await model.select(next.jobID) }
        await model.selectTab(nextTab)
        #expect(model.selectedJob?.jobID == next.jobID && model.otherTab?.id == nextTab)
        #expect(model.visibleTabQuestions.map(\.id) == ["q-1", "tool"])
        await previousAnswer.submit(previousAnswer.value)
        await previousPermission.act("allow")
        #expect(await fake.count("question") == 0)
        #expect(model.cardDrafts.value(previousAnswer.key, as: StudioQuestionDraft.self) == previousAnswer.value)
    }

    @Test func lateQuestionSuccessClearsOnlyTheTabThatAnswered() async throws {
        let fake = FakeStudioSessionClient()
        let tabs = StudioWorkspaceTabTests.threeTabs
        let job = F.workspaceJob("w", tabs: tabs)
        for tab in ["s2", "s3"] {
            await fake.scriptTabStatus("w", tab: tab, .success(F.tabStatus(job, tab: tab, questions: [F.question()])))
        }
        let model = await make(fake, jobs: [job])
        await model.selectTab("s2")
        try question(model).edit { $0.toggle(0, label: "첫 시트", multi: false) }
        let answered = try question(model)
        let response = StudioGate()
        defer { Task { await response.open() } }
        await fake.hold("question", response)
        await fake.script("question", .success(F.workspaceJob("w", revision: 1, tabs: tabs)))
        let sending = Task { await answered.submit(answered.value) }
        #expect(await waitFor { await fake.count("question") == 1 })

        await model.selectTab("s3")
        try question(model).edit { $0.toggle(0, label: StudioQuestionDraft.otherLabel, multi: false); $0.other[0] = "둘째 시트" }
        let kept = try question(model)
        await response.open()
        await sending.value

        #expect(model.cardDrafts.value(answered.key, as: StudioQuestionDraft.self) == nil)
        #expect(model.cardDrafts.value(kept.key, as: StudioQuestionDraft.self) == kept.value)
        let call = try #require(await fake.calls.last { $0.command == "question" })
        #expect(call.tab == "s2" && call.answers == ["어느 시트를 분석할까요?": "첫 시트"])
    }

    @Test func executorDraftIsClearedWhenAccepted() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p", flow: Self.federated())])
        try executor(model).edit { $0.model = "plain"; $0.thinking = ""; $0.placement = "wait"; $0.review.enabled = false }
        await fake.script("flow", .success(F.paseo("p", revision: 1, flow: Self.federated())))
        try executor(model).submit(using: FlowFixture.catalog("codex"), unverified: false)
        #expect(await waitFor { model.cardDrafts.isEmpty })
        let call = try #require(await fake.calls.last { $0.command == "flow" })
        #expect(call.action == "select_executor" && call.input?["model"] == .string("plain"))
    }

    @Test func oldExecutorCardCannotAssignTheNewFlow() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p", flow: Self.federated())])
        try executor(model).edit { $0.model = "plain"; $0.thinking = ""; $0.placement = "wait"; $0.review.enabled = false }
        let previous = try executor(model)
        #expect(model.matchesFlowCard(previous.key))

        await fake.setJobs([F.paseo("p", flow: Self.federated(workflow: "wf-2"))])
        await model.reload()
        #expect(!model.matchesFlowCard(previous.key))
        previous.submit(using: FlowFixture.catalog("codex"), unverified: false)
        await Task.yield()
        #expect(await fake.calls.filter { $0.command == "flow" }.isEmpty)
    }

    // MARK: 카드가 다른 카드로 바뀌면 지운다

    @Test func startAndExecutorDraftsFollowTheFlow() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p")])
        try start(model).edit { $0.choose("solo") }
        await fake.setJobs([F.paseo("p", flow: nil)])                           // 흐름을 잠깐 읽지 못한 응답
        await model.reload()
        #expect(!model.cardDrafts.isEmpty)
        var brainstorm = F.flowObject()
        brainstorm["brainstorm"] = true
        await fake.setJobs([F.paseo("p", flow: brainstorm)])                    // 논의 뒤 이어서 고른다
        await model.reload()
        #expect(try start(model).value.method == "solo")
        await fake.setJobs([F.paseo("p", flow: Self.federated())])              // 다른 곳에서 방식을 골랐다
        await model.reload()
        #expect(model.cardDrafts.isEmpty)

        try executor(model).edit { $0.model = "plain" }
        await model.reload()
        #expect(try executor(model).value.model == "plain")
        await fake.setJobs([F.paseo("p", flow: Self.federated(workflow: "wf-2"))])
        await model.reload()
        #expect(model.cardDrafts.isEmpty)
        try executor(model).edit { $0.model = "plain" }
        await fake.setJobs([F.paseo("p", flow: Self.federated(status: "completed", workflow: "wf-2"))])
        await model.reload()
        #expect(model.cardDrafts.isEmpty)
    }

    @Test func questionDraftIsDroppedWhenAnotherQuestionReplacesIt() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p", questions: [F.question("q-1")])])
        try question(model).edit { $0.toggle(0, label: "첫 시트", multi: false) }
        await fake.setJobs([F.paseo("p")])                                      // 질문을 잠깐 읽지 못한 응답과 구별할 수 없다
        await model.reload()
        #expect(!model.cardDrafts.isEmpty)
        await fake.setJobs([F.paseo("p", questions: [F.question("q-2")])])
        await model.reload()
        #expect(model.cardDrafts.isEmpty)
    }

    /// 다른 탭의 질문은 그 탭의 질문 목록으로만 정리한다.
    @Test func tabQuestionDraftFollowsItsOwnTab() async throws {
        let fake = FakeStudioSessionClient()
        let job = F.workspaceJob("w", tabs: StudioWorkspaceTabTests.threeTabs, questions: [F.question("q-1")])
        await fake.scriptTabStatus("w", tab: "s2", .success(F.tabStatus(job, tab: "s2", questions: [F.question("t-1")])))
        await fake.scriptTabStatus("w", tab: "s2", .success(F.tabStatus(job, tab: "s2", questions: [F.question("t-2")])))
        let model = await make(fake, jobs: [job])
        await model.selectTab("s2")
        try question(model, "t-1").edit { $0.toggle(0, label: "첫 시트", multi: false) }
        await model.reload()                                                    // 주 탭의 질문 목록에 없어도 남는다
        #expect(try question(model, "t-1").value.picked == [["첫 시트"]])
        await model.refreshStatus()
        #expect(model.visibleTabQuestions.map(\.id) == ["t-2"])
        #expect(model.cardDrafts.isEmpty)
    }

    // MARK: 모델이 비워지면 함께 비운다

    @Test func reconfiguringEmptiesDrafts() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.paseo("p")])
        try start(model).edit { $0.choose("solo") }
        await model.configure(developer: "dev", server: "server-1")             // 바뀐 것이 없으면 그대로다
        #expect(try start(model).value.method == "solo")
        await model.configure(developer: "dev", server: "server-2")
        #expect(model.cardDrafts.isEmpty)
        #expect(try start(model).value.method == nil)                           // 같은 작업 id여도 다른 서버다
    }

    @Test func finishedAndMissingJobsDropOnlyTheirDrafts() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p"), F.paseo("r")])
        try start(model).edit { $0.choose("solo") }
        await model.select("r")
        try start(model).edit { $0.choose("solo") }
        await fake.setJobs([F.paseo("p", state: "completed", completed: true, flow: nil), F.paseo("r")])
        await model.reload()
        #expect(model.cardDrafts.value(Self.startKey(F.paseo("p")), as: StudioStartDraft.self) == nil)
        #expect(try start(model).value.method == "solo")
        await fake.setJobs([F.paseo("p", state: "completed", completed: true, flow: nil)])
        await model.reload()
        #expect(model.cardDrafts.isEmpty)
    }

    // MARK: 관찰

    /// 글자를 칠 때마다 모델을 보는 화면(타임라인·목록)이 다시 그려지면 안 된다.
    @Test func editingDoesNotInvalidateViewsOfTheModel() async throws {
        let model = await make(FakeStudioSessionClient(), jobs: [F.paseo("p", questions: [F.question()])])
        let card = try question(model)
        let fired = StudioIDs()
        withObservationTracking {
            _ = (model.selectedJob, model.timeline, model.rows, model.otherTab?.id)
            _ = StudioQuestionForm(request: card.request, actions: model, key: model.questionDraftKey("q-1")).value
        } onChange: { _ = fired.next() }
        card.edit { $0.toggle(0, label: "첫 시트", multi: false) }
        #expect(!model.cardDrafts.isEmpty)
        #expect(fired.next() == "rid-1")                                        // 알림이 있었으면 rid-2다
    }

    // MARK: 실제 창

    /// 탭을 옮겨 카드를 내렸다 올린다. 타임라인이 넘기는 카드 id까지 이어지는지 본다.
    @Test func startCardShowsDraftAfterTabRoundTrip() async throws {
        let job = HostedStudioChatTests.leadJob()
        let chat = await HostedStudioChatTests.Host(hosted: true, job: job) { fake in
            await fake.scriptStatus("L", .success(F.richStatus(job, [
                Item(seq: 1, kind: "card", actor: "system", summary: "시작 선택", card: F.card("mode-picker"))
            ])))
        }
        defer { chat.close() }
        #expect(await chat.settle { chat.has("studio.flow.start.begin") })
        #expect(!chat.has("studio.flow.start.cancel"))                          // 방식을 고르기 전에는 취소가 없다
        // 화면에 떠 있는 카드에서 고른다(따로 만든 카드로 바꾸면 떠 있는 카드의 값은 그대로다). 부하로 누름이 유실되면 다시 누른다.
        for _ in 0..<5 where !chat.has("studio.flow.start.cancel") {
            let solo = try #require(chat.nodes.first { $0.identifier == "studio.flow.start.method.solo" })
            await RowInteraction.click(chat.window, AXNode(element: solo.element))
            await chat.settle { chat.has("studio.flow.start.cancel") }
        }
        try #require(chat.has("studio.flow.start.cancel"))
        #expect(try start(chat.workspace).value.method == "solo")

        await chat.workspace.selectTab("s2")
        #expect(await chat.settle { !chat.has("studio.flow.start.begin") })
        await chat.workspace.selectTab(StudioWorkspaceModel.leadTabID)
        #expect(await chat.settle { chat.has("studio.flow.start.cancel") })
    }

    /// 바꾼 카드는 다시 올라와도 개발 기본값으로 돌아가지 않는다.
    @Test func changedStartCardKeepsItsDraftOverDefaults() async throws {
        let job = HostedStudioChatTests.leadJob()
        let chat = await HostedStudioChatTests.Host(hosted: true, job: job) { fake in
            await fake.setDefaults(FlowFixture.defaults("cross", build: "single"))
            await fake.scriptStatus("L", .success(F.richStatus(job, [
                Item(seq: 1, kind: "card", actor: "system", summary: "시작 선택", card: F.card("mode-picker"))
            ])))
        }
        defer { chat.close() }
        try #require(await chat.settle { chat.has("studio.flow.start.build") })
        #expect(chat.workspace.cardDrafts.isEmpty)                              // 기본값을 채운 것은 초안이 아니다
        // 기본값이 펼친 상자 때문에 창 밖으로 밀릴 수 있는 단추는 접근성 동작으로 누른다.
        let solo = try #require(chat.nodes.first { $0.identifier == "studio.flow.start.method.solo" && $0.enabled })
        try #require(inNestedRunLoop { AXUIElementPerformAction(solo.element, kAXPressAction as CFString) } == .success)
        try #require(await chat.settle { !chat.has("studio.flow.start.build") })
        #expect(try start(chat.workspace).value.method == "solo")
        await chat.workspace.selectTab("s2")
        #expect(await chat.settle { !chat.has("studio.flow.start.begin") })
        await chat.workspace.selectTab(StudioWorkspaceModel.leadTabID)
        #expect(await chat.settle { chat.has("studio.flow.start.cancel") })
        #expect(!chat.has("studio.flow.start.build"))
        #expect(await chat.fake.count("defaults") == 1)
    }

    @Test func questionCardShowsDraftAfterTabRoundTrip() async throws {
        let job = F.workspaceJob("w", tabs: StudioWorkspaceTabTests.threeTabs, questions: [F.question()])
        let chat = await HostedStudioChatTests.Host(hosted: true, job: job)
        defer { chat.close() }
        let submit = { @MainActor in chat.nodes.first { $0.identifier == "studio.flow.question.submit" }?.enabled }
        #expect(await chat.settle { submit() == false })                        // 답이 없으면 보낼 수 없다
        try question(chat.workspace).edit { $0.toggle(0, label: StudioQuestionDraft.otherLabel, multi: false); $0.other[0] = "둘째 시트" }

        await chat.workspace.selectTab("s2")
        #expect(await chat.settle { submit() == nil })
        await chat.workspace.selectTab("m")
        #expect(await chat.settle { submit() == true })                         // 고른 '기타'와 적은 글이 함께 돌아왔다
    }

    @Test func executorCardShowsDraftAfterTopicRoundTrip() async throws {
        let job = F.paseo("p", flow: Self.federated())
        let chat = await HostedStudioChatTests.Host(hosted: true, job: job) { fake in
            await fake.setJobs([job, F.paseo("r")])
            await fake.scriptStatus("p", .success(F.richStatus(job, [
                Item(seq: 1, kind: "card", actor: "system", summary: "구현 담당", card: F.card("executor-picker"))
            ])))
        }
        defer { chat.close() }
        #expect(await chat.settle { chat.has("studio.flow.executor.start") })
        #expect(!chat.has("studio.flow.start.review-model"))                    // 검증을 켜기 전에는 검증 모델 상자가 없다
        try executor(chat.workspace).edit { $0.review.enabled = true }

        await chat.workspace.select("r")
        #expect(await chat.settle { !chat.has("studio.flow.executor.start") })
        await chat.workspace.select("p")
        #expect(await chat.settle { chat.has("studio.flow.start.review-model") })
    }
}

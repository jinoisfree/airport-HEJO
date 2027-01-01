import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 세션 탭(REQ-7)의 화면 모델: T-A12~T-A15.
@MainActor
struct StudioWorkspaceTabTests {
    typealias F = StudioFixture
    typealias M = StudioWorkspaceModel
    typealias Item = StudioDevTimelineItem

    static let threeTabs = [F.tab("m", title: "계획", main: true), F.tab("s2", title: "구현", state: "running"),
                            F.tab("s3", title: "검증", pending: 2)]

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob]) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    // MARK: T-A12 탭 줄

    @Test func tabsFollowServerListAndMainTabIsSelectedFirst() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs),
                                            F.workspaceJob("one", capabilities: F.paseoCapabilities + ["archive"]),
                                            F.workspaceJob("solo"),
                                            F.paseo("old")])
        #expect(model.selectedID == "w")
        #expect(model.showsTabs)
        #expect(model.tabItems.map(\.id) == ["m", "s2", "s3"])
        #expect(model.tabItems.map(\.title) == ["계획", "구현", "검증"])
        #expect(model.tabItems.map(\.running) == [false, true, false])
        #expect(model.tabItems.map(\.pending) == [0, 0, 2])
        #expect(model.selectedTab == "m" && model.otherTab == nil)            // 주제를 고르면 주 탭
        #expect(M.tabAccessibility(model.tabItems[2]) == "검증 탭, 결정 대기 2건")
        #expect(M.tabAccessibility(model.tabItems[1]) == "구현 탭, 실행 중")
        #expect(await fake.calls.allSatisfy { $0.tab == nil })                // 주 탭은 지금처럼 status(jobID:)

        await model.select("one")                                             // 탭 하나이고 새 탭 불가: 탭 줄 없음
        #expect(!model.showsTabs && model.selectedTab == "main-one")
        await model.select("solo")                                            // 탭 하나라도 새 탭이 되면 탭 줄
        #expect(model.showsTabs)
        await model.select("old")                                             // tabs 없는 응답: 탭 줄 없이 기존 화면
        #expect(!model.showsTabs && model.tabItems.isEmpty && model.selectedTab == nil && model.otherTab == nil)
        model.text = "이어서"
        await fake.script("message", .success(F.paseo("old", revision: 1)))
        await model.send()
        let call = try #require(await fake.calls.last { $0.command == "message" })
        #expect(call.tab == nil && call.model == "model-a")
    }

    @Test func tabChoiceIsRememberedPerTopic() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs), F.workspaceJob("x", tabs: Self.threeTabs)])
        await model.selectTab("s3")
        #expect(model.selectedTab == "s3")
        await model.select("x")
        #expect(model.selectedTab == "m")                                     // 다른 주제는 그 주제의 주 탭
        await model.select("w")
        #expect(model.selectedTab == "s3")
    }

    // MARK: T-A13 다른 탭

    @Test func otherTabReadsSendsStopsAndAnswersThroughTab() async throws {
        let fake = FakeStudioSessionClient()
        let job = F.workspaceJob("w", tabs: Self.threeTabs)
        await fake.scriptTabStatus("w", tab: "s2", .success(F.tabStatus(job, tab: "s2", [
            Item(seq: 1, kind: "user_message", actor: "user", summary: "요청", text: "구현을 이어서 해 줘"),
            Item(seq: 2, kind: "assistant_message", actor: "parent", summary: "답", text: "구현을 마쳤어요")
        ], questions: [F.question("tq")])))
        let model = await make(fake, jobs: [job])
        await model.selectTab("s2")
        #expect(model.otherTab?.id == "s2")
        let read = try #require(await fake.calls.last { $0.command == "status" })
        #expect(read.tab == "s2" && read.jobID == "w")
        #expect(model.visibleTabTimeline.map(\.seq) == [1, 2])
        #expect(model.visibleTabQuestions.map(\.id) == ["tq"])

        // 주기 갱신도 그 탭으로 한다.
        let before = await fake.calls.filter { $0.command == "status" && $0.tab == "s2" }.count
        await model.tick()
        #expect(await fake.calls.filter { $0.command == "status" && $0.tab == "s2" }.count == before + 1)
        #expect(await fake.calls.last { $0.command == "status" }?.tab == "s2")

        // 입력창: 모델·추론·권한 칩은 고르지 않고, 실행 중이면 정지가 선다.
        let bindings = model.tabComposerBindings()
        #expect(bindings.chooseModel == nil && bindings.chooseReasoning == nil && bindings.choosePermission == nil)
        #expect(bindings.compact == nil && bindings.running)
        model.text = "시험도 넣어 줘"
        #expect(model.tabComposerBindings().disabledReason == M.tabSettingsNote)

        // 보내기는 tab과 함께 글만.
        await fake.script("message", .success(F.workspaceJob("w", revision: 1, tabs: Self.threeTabs)))
        await model.send()
        let sent = try #require(await fake.calls.last { $0.command == "message" })
        #expect(sent.tab == "s2" && sent.text == "시험도 넣어 줘" && sent.model == nil && sent.reasoning == nil)
        #expect(model.text.isEmpty)

        // 멈춤은 tab_stop(주제의 pause가 아님).
        await fake.script("tab_stop", .success(F.workspaceJob("w", revision: 2, tabs: Self.threeTabs)))
        await model.stop()
        let stop = try #require(await fake.calls.last { $0.command == "tab_stop" })
        #expect(stop.tab == "s2" && stop.jobID == "w")
        #expect(await fake.count("pause") == 0)

        // 질문 답은 tab과 함께.
        await fake.script("question", .success(F.workspaceJob("w", revision: 3, tabs: Self.threeTabs)))
        #expect(await model.answer(questionID: "tq", answers: nil, actionID: "allow"))
        let answer = try #require(await fake.calls.last { $0.command == "question" })
        #expect(answer.tab == "s2" && answer.questionID == "tq" && answer.actionID == "allow")
    }

    @Test func lostTabSendReusesRequestID() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs)])
        await model.selectTab("s3")
        model.text = "다시 확인해 줘"
        await fake.script("message", .failure(F.lost))
        await model.send()
        #expect(model.error != nil && model.text == "다시 확인해 줘")
        await fake.script("message", .success(F.workspaceJob("w", revision: 1, tabs: Self.threeTabs)))
        await model.send()
        let ids = await fake.calls.filter { $0.command == "message" }.map(\.requestID)
        #expect(ids.count == 2 && ids[0] == ids[1])
    }

    @Test func lostTabStopReusesRequestID() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs)])
        await model.selectTab("s2")
        await fake.script("tab_stop", .failure(F.lost))
        await model.stop()
        await fake.script("tab_stop", .success(F.workspaceJob("w", revision: 1, tabs: Self.threeTabs)))
        await model.stop()
        let calls = await fake.calls.filter { $0.command == "tab_stop" }
        #expect(calls.count == 2 && calls[0] == calls[1])
        #expect(await fake.calls.last?.command == "status")                   // 멈춘 뒤 그 탭을 다시 읽는다
    }

    /// 보내는 중에도, 보낸 뒤 상태를 읽는 중에도 다시 누르면 또 보내지 않는다.
    @Test(arguments: ["m", "s3", "new"])
    func pressingAgainSendsOnce(tab: String) async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs)])
        if tab == "new" { model.beginNewTab() } else { await model.selectTab(tab) }
        let command = tab == "new" ? "tab_create" : "message"
        model.text = "이어서 해 줘"
        let sending = StudioGate(), reading = StudioGate()
        await fake.hold(command, sending)
        await fake.script(command, .success(F.workspaceJob("w", revision: 1, tabs: Self.threeTabs + [F.tab("tab-new")])))
        await fake.script(command, .success(F.workspaceJob("w", revision: 2, tabs: Self.threeTabs + [F.tab("tab-new")])))
        let first = Task { await model.send() }
        #expect(await waitFor { await fake.count(command) == 1 })
        await model.send()
        await fake.hold(tab == "m" ? "status:w" : "status:w#" + (tab == "new" ? "tab-new" : tab), reading)
        await sending.open()
        #expect(await waitFor { await fake.calls.last?.command == "status" })
        #expect(model.text.isEmpty && !model.hasUnsentWork)
        await model.send()
        await reading.open()
        await first.value
        #expect(await fake.count("message") + fake.count("tab_create") == 1)
    }

    @Test func lateNotFoundKeepsRefreshedTab() async {
        let fake = FakeStudioSessionClient()
        let job = F.workspaceJob("w", tabs: Self.threeTabs)
        let model = await make(fake, jobs: [job])
        await model.selectTab("s3")
        let count = await fake.count("status")
        let gate = StudioGate()
        await fake.hold("status:w#s3", gate)
        let old = Task { await model.refreshStatus() }
        #expect(await waitFor { await fake.count("status") > count })
        await fake.scriptTabStatus("w", tab: "s3", .success(F.tabStatus(job, tab: "s3")))
        await fake.scriptTabStatus("w", tab: "s3", .failure(HejoError.notFound(.topic, ServerMessage())))
        await model.refreshStatus()
        await gate.open()
        await old.value
        #expect(model.selectedTab == "s3")
        #expect(model.statusError == nil)
    }

    @Test func otherTabStatusNotFoundReturnsToMainTab() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs)])
        await fake.scriptTabStatus("w", tab: "s3", .failure(HejoError.notFound(.topic, ServerMessage())))
        await model.selectTab("s3")
        #expect(model.selectedTab == "m")
        #expect(model.error == nil)
        #expect(await fake.calls.last { $0.command == "status" }?.tab == nil)
    }

    // MARK: T-A14 새 탭

    @Test func newTabCreatesOnceAndSelectsReturnedTab() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w", tabs: Self.threeTabs), F.workspaceJob("legacy", capabilities: F.paseoCapabilities + ["archive"])])
        #expect(model.tabCreateBlocker == nil)
        model.beginNewTab()
        #expect(model.composingNewTab)
        #expect(model.tabComposerBindings().placeholder == "새 세션에 보낼 첫 글")
        model.cancelNewTab()                                                  // 취소하면 아무것도 보내지 않는다
        #expect(!model.composingNewTab)

        model.beginNewTab()
        model.text = "문서도 정리해 줘"
        await fake.script("tab_create", .failure(F.lost))
        await model.send()
        #expect(model.composingNewTab && model.text == "문서도 정리해 줘")       // 결과를 모르면 그대로 남긴다
        model.chooseModel("model-b")
        let withNew = Self.threeTabs + [F.tab("s9", title: "문서")]
        await fake.script("tab_create", .success(F.workspaceJob("w", revision: 1, tabs: withNew)))
        await fake.scriptCreatedTab("s9")
        await model.send()
        let calls = await fake.calls.filter { $0.command == "tab_create" }
        #expect(calls.count == 2 && calls[0] == calls[1])                      // 모델을 바꿔도 처음 요청 그대로다
        #expect(calls[1].text == "문서도 정리해 줘" && calls[1].model == "model-a")
        #expect(!model.composingNewTab)
        #expect(model.selectedTab == "s9" && model.otherTab?.id == "s9")
        #expect(await fake.calls.last { $0.command == "status" }?.tab == "s9")

        // 선택한 탭이 목록에서 사라지면 주 탭으로 돌아간다.
        await fake.scriptTabStatus("w", tab: "s9", .success(F.tabStatus(F.workspaceJob("w", revision: 2, tabs: Self.threeTabs), tab: "s9")))
        await model.refreshStatus()
        #expect(model.selectedTab == "m" && model.otherTab == nil)

        // tab_create가 없는 주제에서는 "+"를 누를 수 없다.
        await model.select("legacy")
        #expect(model.tabCreateBlocker != nil)
        model.beginNewTab()
        #expect(!model.composingNewTab)
        #expect(await fake.count("tab_create") == 2)
    }

    // MARK: T-A15 팀장 주제

    @Test func leadTopicStartsWithLeadTabAndAppendsSessionsAfterOrder() async throws {
        let fake = FakeStudioSessionClient()
        await fake.setLead(F.leadPerson)
        let before = F.amend(F.leadJob("L"), archived: false, tabs: [])
        let model = await make(fake, jobs: [before])
        #expect(model.tabItems.map(\.id) == [M.leadTabID])
        #expect(model.tabItems.first?.title == "팀장")
        #expect(!model.showsTabs)                                            // 발주 전: 탭 하나, 새 탭 불가
        #expect(model.selectedTab == M.leadTabID && model.otherTab == nil)
        #expect(model.selectedRecipient == "lead")                           // 받는 쪽 칩 그대로

        let after = F.amend(F.leadJob("L", capabilities: F.leadCapabilities + ["archive", "tab_create", "tab_stop"], session: "ses-1"),
                            archived: false, tabs: [F.tab("ses-1", title: "계획", main: true), F.tab("s2", title: "구현")])
        await fake.setJobs([after])
        await model.reload()
        #expect(model.tabItems.map(\.id) == [M.leadTabID, "ses-1", "s2"])
        #expect(model.showsTabs)
        #expect(model.selectedTab == M.leadTabID && model.otherTab == nil)
        #expect(model.leadJob != nil)                                        // 팀장 탭은 합친 기록·받는 쪽 칩 그대로
        await model.refreshStatus()
        #expect(await fake.calls.last { $0.command == "status" }?.tab == nil)

        await model.selectTab("s2")
        #expect(await fake.calls.last { $0.command == "status" }?.tab == "s2")
        await model.selectTab(M.leadTabID)
        #expect(model.otherTab == nil)
        #expect(await fake.calls.last { $0.command == "status" }?.tab == nil)
    }
}

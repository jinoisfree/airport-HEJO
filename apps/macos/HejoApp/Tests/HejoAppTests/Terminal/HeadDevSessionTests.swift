import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 헤드 채팅 전용 개발실 모델(AC-12): 짝인 작업에 고정, AI 개발실 인스턴스와 분리, 서버를 거친 공유, 갱신 멈춤.
@MainActor
struct HeadDevSessionTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem
    private var linkedJob: StudioDevJob { F.leadJob("L", topicID: "topic-L") }

    @MainActor final class Server {
        var id = "server-1"
    }

    private func link(_ job: String = "L", lead: String = "dev", attention: DevAttention? = nil) -> DevLink {
        DevLink(jobID: job, topicID: "topic-" + job, flight: "HJ042", title: "답 복사 버튼 추가", lead: lead,
                attention: attention, hold: nil, stage: .plan, status: attention == nil ? .boarding : .paging)
    }

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob], server: Server = Server(),
                      agents: [SettingsAgentSummary] = F.agents) async -> HeadDevSession {
        await fake.setJobs(jobs)
        return HeadDevSession(client: fake, server: { server.id }, roster: { agents }, interval: .milliseconds(10))
    }

    @Test func attachSelectsLinkedJobOnItsOwnSilentInstance() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [F.leadJob("a"), linkedJob])
        #expect(session.leadName == "")
        await session.attach(link())
        #expect(session.workspace.selectedID == "L")                         // 목록의 첫 작업이 아니라 짝이다
        let calls = await fake.calls
        #expect(calls.filter { $0.command == "status" }.map(\.jobID) == ["L"])
        #expect(session.workspace.developer == "dev" && session.workspace.server == "server-1")
        #expect(session.workspace.visible)
        #expect(session.leadName == "개발자")
        #expect(session.workspace.runner == nil)
        #expect(session.workspace.notifier is StudioSilentAttentionNotifier)
        #expect(session.workspace.inbox !== StudioWorkspaceModel(client: FakeStudioSessionClient()).inbox)
    }

    @Test func leadNameWithoutRosterUsesServedNameOrProfile() async throws {
        let session = await make(FakeStudioSessionClient(), jobs: [linkedJob], agents: [])
        await session.attach(link())
        #expect(session.leadName == F.leadPerson.displayName)
        let plain = await make(FakeStudioSessionClient(), jobs: [], agents: [])
        await plain.attach(link())
        #expect(plain.leadName == "dev")
    }

    @Test func attachingSameLinkAgainDoesNothing() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [F.leadJob("a"), linkedJob])
        await session.attach(link())
        session.workspace.text = "쓰다 만 글"
        let calls = await fake.calls, generation = session.workspace.generation
        #expect(calls.filter { $0.command == "list" }.count == 1)
        await session.attach(link())
        await session.attach(link(attention: .push))                         // 표시 값만 바뀐 같은 짝
        #expect(await fake.calls == calls)
        #expect(session.workspace.generation == generation)
        #expect(session.workspace.text == "쓰다 만 글")
    }

    @Test func missingJobIsSelectedOnceListed() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [F.leadJob("a")])
        await session.attach(link())
        #expect(session.workspace.selectedID != "L")
        await fake.setJobs([F.leadJob("a"), linkedJob])
        let loop = Task { await session.run() }
        #expect(await waitFor { session.workspace.selectedID == "L" })
        loop.cancel()
        await loop.value
    }

    @Test func serverChangeReconfigures() async throws {
        let server = Server()
        let session = await make(FakeStudioSessionClient(), jobs: [linkedJob], server: server)
        await session.attach(link())
        let generation = session.workspace.generation
        server.id = "server-2"
        await session.attach(link())
        #expect(session.workspace.server == "server-2" && session.workspace.generation != generation)
        #expect(session.workspace.selectedID == "L")
    }

    // MARK: AI 개발실 인스턴스와의 관계

    @Test func developmentRoomSelectionAndDraftStay() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [F.leadJob("a"), linkedJob])
        let room = StudioWorkspaceModel(client: fake)
        await room.configure(developer: "dev", server: "server-1")
        #expect(room.selectedID == "a")
        room.text = "개발실에서 쓰던 글"

        await session.attach(link())
        session.workspace.text = "뒷면에서 쓰던 글"
        await session.workspace.tick()
        session.detach()
        #expect(room.selectedID == "a" && room.text == "개발실에서 쓰던 글" && room.visible)
        await room.select("L")
        #expect(room.text == "")                                             // 같은 작업이어도 초안은 따로다
        #expect(session.workspace.text == "뒷면에서 쓰던 글")
    }

    @Test(arguments: [true, false])
    func messageAppearsOnOtherSideAtNextTick(fromHead: Bool) async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [linkedJob])
        await session.attach(link())
        let room = StudioWorkspaceModel(client: fake)
        await room.configure(developer: "dev", server: "server-1")
        let sender = fromHead ? session.workspace : room
        let reader = fromHead ? room : session.workspace

        let updated = F.leadJob("L", revision: 1, topicID: "topic-L")
        await fake.script("message", .success(updated))
        await fake.scriptStatus("L", .success(F.richStatus(updated, [
            Item(seq: 1, kind: "lead_message", actor: "user", summary: "확인", text: "버튼 위치도 확인해 줘")
        ])))
        sender.text = "버튼 위치도 확인해 줘"
        await sender.send()
        #expect(await fake.count("message") == 1)
        #expect(reader.timeline.isEmpty)
        await reader.tick()
        #expect(reader.timeline.map(\.text) == ["버튼 위치도 확인해 줘"])
        #expect(reader.selectedJob?.revision == 1)
    }

    // MARK: 주기 갱신

    @Test func cancelledRunStopsPolling() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [linkedJob])
        await session.attach(link())
        let before = await fake.count("status")
        let loop = Task { await session.run() }
        #expect(await waitFor { await fake.count("status") >= before + 2 })
        loop.cancel()
        await loop.value
        let stopped = await fake.calls.count
        try await Task.sleep(for: .milliseconds(80))
        #expect(await fake.calls.count == stopped)
    }

    @Test func detachHidesUntilAttachedAgain() async throws {
        let session = await make(FakeStudioSessionClient(), jobs: [linkedJob])
        await session.attach(link())
        session.detach()
        #expect(!session.workspace.visible)
        #expect(session.workspace.selectedID == "L")
        await session.attach(link())
        #expect(session.workspace.visible)
    }

    /// 보관했다 다시 쓰는 연결: 돌아오면 바로 한 번 갱신하고, 쓰던 글은 그대로다.
    @Test func returningRefreshesOnceAndKeepsDraft() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [linkedJob])
        await session.attach(link())
        session.workspace.text = "쓰다 만 글"
        session.detach()
        let before = await fake.count("status")
        await session.attach(link())
        #expect(await fake.count("status") == before + 1)
        #expect(session.workspace.selectedID == "L" && session.workspace.text == "쓰다 만 글")
        await session.attach(link())                                        // 떠나지 않았으면 다시 부르지 않는다
        #expect(await fake.count("status") == before + 1)
    }

    @Test func pollAndManualRefreshJoinOneDetailRead() async {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [linkedJob])
        await session.attach(link())
        let before = await fake.count("status")
        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let polling = Task { await session.workspace.tick() }
        #expect(await waitFor { await fake.count("status") == before + 1 })

        var manualStarted = false
        let manual = Task {
            manualStarted = true
            await session.workspace.refreshStatus()
        }
        #expect(await waitFor { manualStarted })
        await gate.open()
        await polling.value
        await manual.value
        #expect(await fake.count("status") == before + 1)
    }

    @Test func hiddenRoomDiscardsLateDetailAndRefreshesOnceOnReturn() async {
        let fake = FakeStudioSessionClient()
        let job = linkedJob
        let session = await make(fake, jobs: [job])
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "user", "처음")])))
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(2, "lead_message", "user", "숨은 동안 응답")])))
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(3, "lead_message", "user", "다시 열린 응답")])))
        await session.attach(link())
        session.workspace.text = "남은 초안"
        let before = await fake.count("status")
        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let reading = Task { await session.workspace.refreshStatus() }
        #expect(await waitFor { await fake.count("status") == before + 1 })
        session.detach()
        await session.workspace.tick()
        await gate.open()
        await reading.value
        #expect(await fake.count("status") == before + 1)
        #expect(session.workspace.timeline.map(\.summary) == ["처음"])

        await session.attach(link())
        #expect(await fake.count("status") == before + 2)
        #expect(session.workspace.timeline.map(\.summary) == ["다시 열린 응답"])
        #expect(session.workspace.text == "남은 초안")
    }

    @Test func changingTabWaitsForThePreviousDetailWithoutApplyingIt() async {
        let fake = FakeStudioSessionClient()
        let job = F.amend(F.leadJob("L", session: "main", topicID: "topic-L"), archived: false,
                          tabs: [F.tab("main", main: true), F.tab("side")])
        let session = await make(fake, jobs: [job])
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "user", "이미 읽은 주 탭")])))
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(2, "lead_message", "user", "이전 탭의 늦은 응답")])))
        await session.attach(link())
        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let lead = Task { await session.workspace.refreshStatus() }
        #expect(await waitFor { await fake.count("status") == 2 })

        let side = Task { await session.workspace.selectTab("side") }
        #expect(await waitFor { session.workspace.selectedTab == "side" })
        #expect(await fake.count("status") == 2)
        await gate.open()
        await lead.value
        await side.value

        let calls = await fake.calls.filter { $0.command == "status" }
        #expect(calls.map(\.tab) == [nil, nil, "side"])
        #expect(session.workspace.timeline.map(\.summary) == ["이미 읽은 주 탭"])
    }

    @Test func replacedPairCannotBeReopenedByAnOldReference() async throws {
        let rooms = HeadDevRooms()
        let fake = FakeStudioSessionClient()
        let a = F.leadJob("A", topicID: "topic-A"), b = F.leadJob("B", topicID: "topic-B")
        let old = await make(fake, jobs: [a, b])
        _ = rooms.session(topicID: "head", jobID: "A") { old }
        await old.attach(link("A"))
        old.workspace.text = "A 초안"

        let gate = StudioGate()
        await fake.hold("status:A", gate)
        let late = Task { await old.workspace.refreshStatus() }
        #expect(await waitFor { await fake.count("status") == 2 })
        let replacement = try #require(rooms.session(topicID: "head", jobID: "B") {
            HeadDevSession(client: fake, server: { "server-1" })
        })
        await replacement.attach(link("B"))
        await gate.open()
        await late.value
        let before = await fake.calls
        await old.attach(link("A"))
        #expect(await fake.calls == before)
        #expect(!old.workspace.visible && old.workspace.draftText("A").isEmpty && old.workspace.timeline.isEmpty)
        #expect(replacement.workspace.selectedID == "B" && replacement.workspace.text.isEmpty)
    }

    @Test func missingListEntryKeepsDraftButAccessDenialHidesTheRoom() async {
        let fake = FakeStudioSessionClient()
        let job = linkedJob
        let session = await make(fake, jobs: [job])
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "user", "이전 대화")])))
        await fake.scriptStatus("L", .failure(HejoError.http(status: 403, ServerMessage())))
        await session.attach(link())
        session.workspace.text = "남은 초안"
        await fake.setJobs([])
        await session.workspace.reload()
        #expect(session.workspace.selectedID == "L" && session.workspace.text == "남은 초안")
        #expect(session.workspace.timeline.map(\.summary) == ["이전 대화"])

        await session.workspace.refreshStatus()
        #expect(session.workspace.selectedJob == nil && session.workspace.timeline.isEmpty)
        #expect(session.workspace.listError == "이 대화를 볼 권한이 없어요.")
        #expect(session.workspace.draftText("L") == "남은 초안")
    }

    @Test(arguments: [HejoError.http(status: 404, ServerMessage()), .pluginNotEnabled])
    func unavailableDetailDropsHistoryUntilAnotherDetailSucceeds(unavailable: HejoError) async {
        let fake = FakeStudioSessionClient()
        let job = linkedJob
        let session = await make(fake, jobs: [job])
        let workspace = session.workspace
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "user", "예전 대화")],
                                                      files: ["tools/old.py"])))
        await fake.scriptStatus("L", .failure(unavailable))
        await fake.scriptStatus("L", .failure(HejoError.connectionFailed(.timeout)))
        await fake.scriptStatus("L", .failure(HejoError.http(status: 503, ServerMessage())))
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(2, "lead_message", "user", "복구된 대화")],
                                                      files: ["tools/new.py"])))
        await fake.scriptStatus("L", .failure(HejoError.connectionFailed(.timeout)))
        await session.attach(link())
        workspace.text = "남은 초안"
        #expect(workspace.hasReadTimeline && workspace.timeline.map(\.summary) == ["예전 대화"])

        await workspace.refreshStatus()
        #expect(workspace.statusError != nil && workspace.transientStatusFailure == nil)
        #expect(!workspace.hasReadTimeline && workspace.timeline.isEmpty && workspace.changes == nil)
        for _ in 0..<2 {
            await workspace.refreshStatus()
            #expect(workspace.transientStatusFailure != nil)
            #expect(!workspace.hasReadTimeline && workspace.timeline.isEmpty && workspace.changes == nil)
        }

        await workspace.refreshStatus()
        #expect(workspace.statusError == nil && workspace.hasReadTimeline)
        #expect(workspace.timeline.map(\.summary) == ["복구된 대화"] && workspace.changes?.files == ["tools/new.py"])
        await workspace.refreshStatus()
        #expect(workspace.transientStatusFailure != nil && workspace.hasReadTimeline)
        #expect(workspace.timeline.map(\.summary) == ["복구된 대화"] && workspace.draftText("L") == "남은 초안")
    }

    // 일시 실패 동안에는 화면을 두고 보내기·승인만 막는다. 다음 상태를 읽으면 다시 열린다.
    @Test(arguments: [HejoError.connectionFailed(.timeout), .http(status: 500, ServerMessage()),
                      .internalError(ServerMessage())])
    func aTransientReadFailureHoldsSendingAndApproval(failure: HejoError) async {
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L", proposals: [F.proposal("g")], topicID: "topic-L")
        let session = await make(fake, jobs: [job])
        let workspace = session.workspace
        let healthy = F.status(job, timeline: [(1, "lead_message", "user", "이전 대화")])
        await fake.scriptStatus("L", .success(healthy))
        await fake.scriptStatus("L", .failure(failure))
        await session.attach(link())
        workspace.text = "남은 초안"
        #expect(workspace.canSend && workspace.pushBlocker == nil)

        await workspace.refreshStatus()
        #expect(workspace.transientStatusFailure != nil)
        #expect(HubPairedMonitor.mountedJob(link: link(), workspace: workspace)?.jobID == "L")
        #expect(HubPairedMonitor.matchingJob(link: link(), workspace: workspace) == nil)
        #expect(!workspace.canSend && workspace.sendBlocker != nil && workspace.pushBlocker != nil)
        await workspace.send()
        workspace.openPushReview()
        #expect(await workspace.flow("transition", input: [:]) == nil)
        #expect(await workspace.answer(questionID: "q-1", answers: nil, actionID: "allow") == false)
        #expect(await workspace.proposal("g", action: "accept") == false)
        #expect(workspace.reviewing == nil && workspace.text == "남은 초안")
        for command in ["message", "flow", "question", "proposal"] { #expect(await fake.count(command) == 0) }

        await fake.scriptStatus("L", .success(healthy))
        await workspace.refreshStatus()
        await workspace.refreshStatus()
        #expect(workspace.canSend && workspace.pushBlocker == nil)
        workspace.openPushReview()
        #expect(workspace.reviewing?.jobID == "L")
    }

    @Test func aFailedReadHoldsScopeApproval() async {
        let fake = FakeStudioSessionClient()
        let job = F.job("L", topicID: "topic-L", access: "approve", scope: F.proposed())
        let session = await make(fake, jobs: [job])
        let workspace = session.workspace
        await fake.scriptStatus("L", .success(F.status(job)))
        await fake.scriptStatus("L", .failure(HejoError.connectionFailed(.timeout)))
        await session.attach(link())
        #expect(workspace.approveBlocker == nil)
        await workspace.refreshStatus()
        #expect(workspace.approveBlocker != nil)
        await workspace.approveScope()
        #expect(await fake.count("approve_scope") == 0)
    }

    @Test(arguments: ["message", "resume", "approve_scope"], [401, 403])
    func writeAccessDenialLocksTheRoomAndKeepsTheDraft(command: String, status: Int) async {
        let fake = FakeStudioSessionClient()
        let job = F.job("L", capabilities: F.waiting + ["resume"], topicID: "topic-L", access: "approve", scope: F.proposed())
        let session = await make(fake, jobs: [job])
        let workspace = session.workspace
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "message", "user", "이전 대화")])))
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(2, "message", "user", "늦게 도착한 대화")])))
        await session.attach(link())
        workspace.text = "보낼 초안"
        let failure: HejoError = status == 401 ? .unauthorized(ServerMessage()) : .http(status: 403, ServerMessage())
        await fake.script(command, .failure(failure))

        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let late = Task { await workspace.refreshStatus() }
        #expect(await waitFor { await fake.count("status") == 2 })

        switch command {
        case "message": await workspace.send()
        case "resume": await workspace.resume()
        default: await workspace.approveScope()
        }
        #expect(await fake.count(command) == 1)
        #expect(workspace.jobs.isEmpty && workspace.selectedJob == nil && workspace.timeline.isEmpty)
        #expect(workspace.visibleTabTimeline.isEmpty && workspace.changes == nil)
        #expect(workspace.listError == "이 대화를 볼 권한이 없어요.")
        #expect(workspace.draftText("L") == "보낼 초안")

        await workspace.send()
        await workspace.resume()
        await workspace.approveScope()
        await gate.open()
        await late.value
        #expect(await fake.count(command) == 1)
        #expect(await fake.count("status") == 2)
        #expect(workspace.selectedJob == nil && workspace.timeline.isEmpty)
        #expect(workspace.draftText("L") == "보낼 초안")
    }

    @Test(arguments: [false, true])
    func sameJobWithDifferentPairDiscardsOldRoomAndRejectsStaleJob(leadChanged: Bool) async throws {
        let fake = FakeStudioSessionClient()
        let rooms = HeadDevRooms()
        let oldLink = link()
        let newLink = DevLink(jobID: "L", topicID: leadChanged ? oldLink.topicID : "new-topic-L", flight: "HJ042", title: "개발",
                              lead: leadChanged ? "another-dev" : oldLink.lead)
        let oldJob = F.job("L", developer: oldLink.lead, topicID: oldLink.topicID)
        let newJob = F.job("L", developer: newLink.lead, topicID: newLink.topicID)
        await fake.setJobs([oldJob], developer: oldLink.lead)
        await fake.scriptStatus("L", .success(F.status(oldJob, timeline: [(1, "message", "user", "옛 대화")])))
        await fake.scriptStatus("L", .success(F.status(oldJob, timeline: [(2, "message", "user", "옛 방의 늦은 답")])))
        await fake.scriptStatus("L", .success(F.status(newJob, timeline: [(1, "message", "user", "새 대화")])))
        let old = try #require(rooms.session(topicID: "head", link: oldLink) {
            HeadDevSession(client: fake, server: { "server-1" })
        })
        await old.attach(oldLink)
        old.workspace.text = "옛 초안"
        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let late = Task { await old.workspace.refreshStatus() }
        #expect(await waitFor { await fake.count("status") == 2 })

        await fake.setJobs([oldJob], developer: newLink.lead)
        let new = try #require(rooms.session(topicID: "head", link: newLink) {
            HeadDevSession(client: fake, server: { "server-1" })
        })
        #expect(new !== old)
        await new.attach(newLink)
        await old.workspace.send()
        await new.workspace.send()
        #expect(await fake.count("message") == 0)
        #expect(await fake.count("status") == 2)
        #expect(new.workspace.selectedJob == nil && new.workspace.timeline.isEmpty)

        await gate.open()
        await late.value
        #expect(!old.workspace.visible && old.workspace.timeline.isEmpty && old.workspace.draftText("L").isEmpty)
        await fake.setJobs([newJob], developer: newLink.lead)
        await new.attach(newLink)
        #expect(new.workspace.selectedJob?.topicID == newLink.topicID && new.workspace.text.isEmpty)
        #expect(new.workspace.timeline.map(\.summary) == ["새 대화"])
    }

    // MARK: 앱에서 만들기

    @Test func pendingQuoteIsClearedOnShutdown() async throws {
        let h = await TerminalHarness.make()
        let context = navigationFixture(h.settings)
        defer { h.cleanup() }
        h.model.navigation.context = context
        let inbox = context.agents.studioInbox
        await context.agents.loadAgents()
        #expect(!context.agents.agents.isEmpty)
        let reply = try #require(h.model.messages.items.last)
        h.model.handOffToStudio(reply, from: "도우미", dbEpoch: "old-epoch")
        #expect(inbox.draft == nil)
        h.model.handOffToStudio(reply, from: "도우미", dbEpoch: h.server.epoch)
        #expect(inbox.draft?.text.contains(reply.text) == true)
        h.model.shutdown()
        #expect(inbox.draft == nil)
        #expect(context.agents.agents.isEmpty && context.agents.profile == nil && context.agents.config == nil)
        #expect(context.agents.confirmedAgents.isEmpty && context.agents.studioAssignment.profile == nil)
    }

    @Test func secretReplyDoesNotEnterStudio() async throws {
        let h = await TerminalHarness.make { server in
            let secret = String(Fixture.topic("topic_a", title: "시크릿 대화", no: 1).dropLast()) + #","secret":true}"#
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([secret], counts: Fixture.counts)))
            server.plugin("GET", "/topics/topic_a", .ok(secret))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let context = navigationFixture(h.settings)
        h.model.navigation.context = context
        try #require(h.model.selectedTopic?.secret == true)
        let reply = try #require(h.model.messages.items.last)
        h.model.handOffToStudio(reply, from: "도우미", dbEpoch: h.server.epoch)
        #expect(context.agents.studioInbox.draft == nil)
        #expect(!h.model.navigation.showingSettings)
    }

    @Test func makeUsesSettingsServerAndTerminalRoster() async throws {
        let agents = #"{"items":[{"profile":"atlas","display_name":"Atlas","role":"developer"}]}"#
        let harness = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agents)) }
        defer { harness.cleanup() }
        #expect(HeadDevSession.make(for: harness.model) == nil)              // 설정 문맥이 없다

        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        harness.model.navigation.context = context
        let session = try #require(HeadDevSession.make(for: harness.model))
        #expect(session.workspace.inbox !== context.agents.studioInbox)
        await session.attach(link(lead: "atlas"))
        #expect(session.workspace.server == context.agents.studioServerGeneration.uuidString)
        #expect(session.workspace.runner == nil)
        // 설정 화면을 연 적이 없어도 이름이 나오고, 설정의 직원 선택과 개발실 담당은 그대로 비어 있다.
        #expect(session.leadName == "Atlas")
        #expect(context.agents.agents.isEmpty && context.agents.profile == nil)
        #expect(context.agents.studioAssignment.profile == nil)
    }
}

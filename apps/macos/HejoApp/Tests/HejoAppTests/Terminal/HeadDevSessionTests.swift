import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 헤드 채팅 전용 개발실 모델(AC-12): 짝인 작업에 고정, AI 개발실 인스턴스와 분리, 서버를 거친 공유, 갱신 멈춤.
@MainActor
struct HeadDevSessionTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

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
        let session = await make(FakeStudioSessionClient(), jobs: [F.leadJob("a"), F.leadJob("L")])
        #expect(session.leadName == "")
        await session.attach(link())
        #expect(session.workspace.selectedID == "L")                         // 목록의 첫 작업이 아니라 짝이다
        #expect(session.workspace.developer == "dev" && session.workspace.server == "server-1")
        #expect(session.workspace.visible)
        #expect(session.leadName == "개발자")
        #expect(session.workspace.runner == nil)
        #expect(session.workspace.notifier is StudioSilentAttentionNotifier)
        #expect(session.workspace.inbox !== StudioWorkspaceModel(client: FakeStudioSessionClient()).inbox)
    }

    @Test func leadNameWithoutRosterUsesServedNameOrProfile() async throws {
        let session = await make(FakeStudioSessionClient(), jobs: [F.leadJob("L")], agents: [])
        await session.attach(link())
        #expect(session.leadName == F.leadPerson.displayName)
        let plain = await make(FakeStudioSessionClient(), jobs: [], agents: [])
        await plain.attach(link())
        #expect(plain.leadName == "dev")
    }

    @Test func attachingSameLinkAgainDoesNothing() async throws {
        let fake = FakeStudioSessionClient()
        let session = await make(fake, jobs: [F.leadJob("a"), F.leadJob("L")])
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
        await fake.setJobs([F.leadJob("a"), F.leadJob("L")])
        let loop = Task { await session.run() }
        #expect(await waitFor { session.workspace.selectedID == "L" })
        loop.cancel()
        await loop.value
    }

    @Test func serverChangeReconfigures() async throws {
        let server = Server()
        let session = await make(FakeStudioSessionClient(), jobs: [F.leadJob("L")], server: server)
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
        let session = await make(fake, jobs: [F.leadJob("a"), F.leadJob("L")])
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
        let session = await make(fake, jobs: [F.leadJob("L")])
        await session.attach(link())
        let room = StudioWorkspaceModel(client: fake)
        await room.configure(developer: "dev", server: "server-1")
        let sender = fromHead ? session.workspace : room
        let reader = fromHead ? room : session.workspace

        let updated = F.leadJob("L", revision: 1)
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
        let session = await make(fake, jobs: [F.leadJob("L")])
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
        let session = await make(FakeStudioSessionClient(), jobs: [F.leadJob("L")])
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
        let session = await make(fake, jobs: [F.leadJob("L")])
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

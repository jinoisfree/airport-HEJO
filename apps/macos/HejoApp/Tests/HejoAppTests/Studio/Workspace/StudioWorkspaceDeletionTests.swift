import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioWorkspaceDeletionTests {
    typealias F = StudioFixture
    private let allowed = ["status", "delete"]

    private func make(_ client: FakeStudioSessionClient, _ jobs: [StudioDevJob]) async -> StudioWorkspaceModel {
        await client.setJobs(jobs)
        let workspace = StudioWorkspaceModel(client: client)
        await workspace.configure(developer: "dev", server: "server")
        return workspace
    }

    @Test func confirmationPinsOnlyTheStoredRowAndPreservesOtherDrafts() async throws {
        let client = FakeStudioSessionClient()
        let a = F.chat("a", title: "공통", capabilities: allowed)
        let b = F.leadJob("b", revision: 7, title: "공통", capabilities: allowed)
        let model = await make(client, [a, b])
        model.newProject()
        let draft = try #require(model.selectedID)
        #expect(model.deletionTarget(for: draft) == nil)
        model.text = "새 글"
        await model.select("a")
        model.text = "기존 글"
        let target = try #require(model.deletionTarget(for: "b"))
        #expect(target.title == "공통" && target.detail.contains("b"))
        #expect(target.note == nil)
        // 일반 대화에 이어진 작업은 그 대화를 지워도 남는 결과물을 알린다.
        #expect(await model.deletionTarget(for: "a")?.note?() == "남는 것: \(a.topicID ?? "")")
        #expect(await client.count("delete") == 0)
        target.confirm()
        target.confirm()
        #expect(await waitFor { model.jobs.map(\.jobID) == ["a"] })
        let calls = await client.calls.filter { $0.command == "delete" }
        #expect(calls.count == 1)
        #expect(calls.first?.jobID == "b" && calls.first?.revision == 7)
        #expect(model.selectedID == "a" && model.text == "기존 글")
        #expect(model.draftText(draft) == "새 글")
    }

    @Test func changedRevisionAssignmentServerOrConnectionRequiresReconfirmation() async throws {
        for change in ["revision", "developer", "server", "connection"] {
            let client = FakeStudioSessionClient()
            let model = await make(client, [F.job("a", capabilities: allowed)])
            let target = try #require(model.deletionTarget(for: "a"))
            switch change {
            case "revision":
                await client.setJobs([F.job("a", revision: 1, capabilities: allowed)])
                await model.reload()
            case "developer": await model.configure(developer: "other", server: "server")
            case "server": await model.configure(developer: "dev", server: "new")
            default: await client.reconnect()
            }
            target.confirm()
            #expect(await waitFor { model.error != nil })
            #expect(await client.count("delete") == 0)
            if change == "connection" {
                let refreshed = try #require(model.deletionTarget(for: "a"))
                refreshed.confirm()
                #expect(await waitFor { model.jobs.isEmpty })
                #expect(await client.count("delete") == 1)
            }
        }
    }

    @Test func archivedSelectionUsesCurrentFilterAndSearchEvenAfterOldListAndStatusReturn() async throws {
        let client = FakeStudioSessionClient()
        let a = F.workspaceJob("a", title: "찾기", capabilities: allowed, archived: true, tabs: [])
        let b = F.workspaceJob("b", title: "찾기", capabilities: allowed, archived: true, tabs: [])
        let model = await make(client, [F.job("open"), a, F.workspaceJob("hidden", archived: true), b])
        model.filter = .archived
        model.search = "찾기"
        await model.select("a")
        model.text = "사라질 글"
        await client.scriptStatus("a", .success(F.status(a, timeline: [(1, "message", "user", "과거")])))
        let gate = StudioGate()
        await client.hold("list:dev", gate)
        await client.hold("status:a", gate)
        let list = Task { await model.reload() }
        let status = Task { await model.refreshStatus() }
        #expect(await waitFor { await client.count("list") == 2 })
        #expect(await waitFor { await client.count("status") == 3 })
        let target = try #require(model.deletionTarget(for: "a"))
        target.confirm()
        #expect(await waitFor { model.selectedID == "b" })
        await gate.open()
        await list.value
        await status.value
        #expect(model.jobs.map(\.jobID) == ["open", "hidden", "b"])
        #expect(model.timeline.isEmpty && !model.hasUnsentWork)
        let last = try #require(model.deletionTarget(for: "b"))
        last.confirm()
        #expect(await waitFor { model.selectedID == nil })
        await model.reload()
        #expect(model.selectedID == nil && model.filter == .archived && model.search == "찾기")
    }

    @Test func deletionNoticesAreScopedToTheConnectionAndLinkedTopic() async throws {
        let client = FakeStudioSessionClient()
        let job = F.chat("a", capabilities: allowed)
        let model = await make(client, [job, F.job("b")])
        let second = await make(client, [job, F.job("b")])
        let unrelated = await make(FakeStudioSessionClient(), [job])
        let target = try #require(model.deletionTarget(for: "a"))
        target.confirm()
        #expect(await waitFor { second.selectedID == "b" })
        #expect(unrelated.selectedID == "a")
        let connection = try #require(await client.deletionConnectionID())
        let linked = F.chat("x")
        let third = await make(client, [linked, F.job("b")])
        TopicDeletionNotice(connectionID: connection, topicID: "topic-x", jobID: nil).post(from: second)
        #expect(third.jobs.map(\.jobID) == ["b"])
        #expect(third.selectedID == "b")
    }

    @Test func refreshedListDropsOnlyTheRemovedJobAndItsUnsentText() async {
        let client = FakeStudioSessionClient()
        let a = F.chat("a")
        let b = F.job("b")
        let model = await make(client, [a, b])
        model.text = "삭제된 작업의 글"
        await model.select("b")
        model.text = "보존할 글"
        await model.select("a")
        await client.setJobs([b])
        await model.reload()
        #expect(model.selectedID == "b" && model.text == "보존할 글")
        #expect(model.draftText("a").isEmpty)
        #expect(await client.count("delete") == 0)
    }

    @Test func slowRefreshAfterDeletionPreservesANewlyCreatedJobAndItsDraft() async throws {
        let client = FakeStudioSessionClient()
        let model = await make(client, [F.job("old", capabilities: allowed), F.job("other")])
        model.agents = F.agents
        let gate = StudioGate()
        await client.hold("list:dev", gate)
        let target = try #require(model.deletionTarget(for: "old"))
        target.confirm()
        #expect(await waitFor { await client.count("list") == 2 })
        model.newProject()
        model.setBeneficiary("helper")
        model.text = "새 작업"
        await client.script("create", .success(F.job("new")))
        await model.send()
        #expect(model.selectedID == "new")
        model.text = "계속 쓰는 글"
        await gate.open()
        #expect(await waitFor { !model.loading })
        #expect(model.jobs.map(\.jobID) == ["new", "other"])
        #expect(model.selectedID == "new" && model.text == "계속 쓰는 글")
    }

    @Test func busyPendingAndUnsupportedJobsAreNeverSent() async throws {
        for job in [
            F.job("a"), F.job("a", busy: true, capabilities: allowed),
            F.workspaceJob("a", capabilities: allowed, tabs: [F.tab("t", state: "running")]),
            F.workspaceJob("a", capabilities: allowed, tabs: [F.tab("t", pending: 1)]),
            F.paseo("a", capabilities: allowed, questions: [F.question()]),
            F.workspaceJob("a", capabilities: ["status"])        // 푸시 결과 확인 중
        ] {
            let client = FakeStudioSessionClient()
            let model = await make(client, [job])
            let target = try #require(model.deletionTarget(for: "a"))
            target.confirm()
            #expect(await waitFor { model.error != nil })
            #expect(model.selectedID == "a")
            #expect(await client.count("delete") == 0)
        }
    }

    @Test func refusalPreservesTextAndLostReplyReconcilesWithoutRetrying() async throws {
        let client = FakeStudioSessionClient()
        let model = await make(client, [F.job("a", capabilities: allowed)])
        model.text = "아직 보내지 않은 글"
        await client.failDeletion(F.refused)
        let first = try #require(model.deletionTarget(for: "a"))
        first.confirm()
        #expect(await waitFor { model.error != nil && model.inFlight.isEmpty })
        #expect(model.text == "아직 보내지 않은 글")
        await client.failDeletion(F.lost, committed: true)
        let second = try #require(model.deletionTarget(for: "a"))
        second.confirm()
        #expect(await waitFor { model.jobs.isEmpty })
        #expect(model.selectedID == nil && !model.hasUnsentWork)
        #expect(await client.count("delete") == 2)
    }
}

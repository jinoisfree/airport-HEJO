import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 보관 처리(REQ-3)와 개발실 목록 탭(REQ-4)의 화면 모델: T-A3~T-A7.
@MainActor
struct StudioWorkspaceArchiveTests {
    typealias F = StudioFixture
    typealias M = StudioWorkspaceModel
    static let archivedCapabilities = ["status", "unarchive"]

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob],
                      notifier: RecordingAttentionNotifier? = nil) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() }, notifier: notifier)
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    private func archived(_ id: String, revision: Int = 1, completed: Bool = false, busy: Bool = false,
                          capabilities: [String] = archivedCapabilities) -> StudioDevJob {
        F.workspaceJob(id, revision: revision, busy: busy, completed: completed, capabilities: capabilities,
                       archived: true, tabs: [])
    }

    // MARK: T-A3 목록 탭 4개와 보관 행

    @Test func topicListHasFourShortTabsAndArchivedRowsAreQuiet() async throws {
        #expect(M.topicFilters == [.all, .active, .completed, .archived])
        let view = try StudioSources.read("Studio/Workspace/StudioWorkspace.swift")
        #expect(view.contains("filters: StudioWorkspaceModel.topicFilters, shortLabels: true"))

        let quiet = F.amend(F.leadJob("z"), archived: true, tabs: [], busy: true, attention: "question")
        let model = await make(FakeStudioSessionClient(), jobs: [F.workspaceJob("w"), quiet])
        let rows = model.rows
        let row = try #require(rows.first { $0.id == "z" })
        #expect(row.archived && !row.busy)
        #expect(row.preview == quiet.preview)                                // 결정 필요 표시도 붙이지 않는다
        #expect(rows.first { $0.id == "w" }?.archived == false)
    }

    // MARK: T-A4 보관 버튼

    @Test func idleTopicArchivesOnceAndIsDeselected() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.workspaceJob("w"), F.workspaceJob("x")])
        #expect(model.selectedID == "w" && model.archiveBlocker == nil)
        await fake.script("archive", .success(archived("w")))
        await model.toggleArchive()
        #expect(await fake.count("archive") == 1)
        let call = try #require(await fake.calls.first { $0.command == "archive" })
        #expect(call.jobID == "w")
        #expect(model.archiveConfirmation == nil)
        #expect(model.selectedID == nil)                                     // 선택이 풀린다
        #expect(model.rows.first { $0.id == "w" }?.archived == true)          // 보관 탭에서는 보인다
        // 다음 목록에서도 보관된 주제를 저절로 고르지 않는다.
        await fake.setJobs([archived("w")])
        await model.reload()
        #expect(model.selectedID == nil)
    }

    @Test func busyTopicOrRunningTabArchivesOnlyAfterConfirmation() async throws {
        let fake = FakeStudioSessionClient()
        let busy = F.workspaceJob("w", busy: true)
        let running = F.workspaceJob("r", tabs: [F.tab("main-r", main: true), F.tab("s2", state: "running")])
        let model = await make(fake, jobs: [busy, running])
        #expect(M.archiveNeedsConfirmation(busy) && M.archiveNeedsConfirmation(running))
        #expect(!M.archiveNeedsConfirmation(F.workspaceJob("idle")))

        await model.toggleArchive()
        #expect(model.archiveConfirmation == "w")
        model.cancelArchive()                                                // 취소하면 아무것도 보내지 않는다
        #expect(model.archiveConfirmation == nil)
        #expect(await fake.count("archive") == 0)

        await model.toggleArchive()
        await fake.script("archive", .success(archived("w")))
        await model.confirmArchive("w")
        #expect(await fake.count("archive") == 1)
        #expect(model.selectedID == nil)

        await model.select("r")
        await model.toggleArchive()
        #expect(model.archiveConfirmation == "r")                            // 실행 중인 탭이 하나라도 있으면 확인
        #expect(await fake.count("archive") == 1)
        model.cancelArchive()
        #expect(await fake.count("archive") == 1)
    }

    // MARK: T-A5 보관된 주제

    @Test func archivedTopicBlocksEverythingUntilUnarchived() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [archived("w", completed: true)])
        #expect(model.selectedID == nil)
        await model.select("w")
        model.text = "이어서 해 줘"
        #expect(model.archiveBlocker == nil)                                 // "보관 해제"는 켜짐
        #expect(model.sendBlocker == M.archivedNote)
        #expect(model.completionBlocker == M.archivedNote)
        #expect(model.pushBlocker == M.archivedNote)
        #expect(model.resumeBlocker == M.archivedNote && !model.canResume)
        #expect(model.tabCreateBlocker == M.archivedNote)
        #expect(!model.canSend)
        model.beginNewTab()
        #expect(!model.composingNewTab)
        #expect(M.archivedNote == "보관된 작업이에요. 보관 해제하면 이어서 할 수 있어요.")

        await fake.script("unarchive", .success(F.workspaceJob("w", revision: 2, completed: true,
                                                                capabilities: ["status", "reopen", "archive"])))
        await model.toggleArchive()
        #expect(await fake.count("unarchive") == 1)
        #expect(model.selectedID == "w")
        #expect(model.selectedJob?.isArchived == false)
        #expect(model.selectedJob?.completed == true)                         // 보관 전 완료 상태 그대로
        #expect(model.completionBlocker == nil)                               // 다시 열기가 켜진다
        #expect(model.pushBlocker != M.archivedNote && model.resumeBlocker != M.archivedNote)
        #expect(model.sendBlocker?.contains("완료된 작업") == true)
    }

    // MARK: T-A6 안내 우선순위

    @Test func archiveBlockerFollowsSixStepPriority() async throws {
        // ① 요청 처리 중
        let fake = FakeStudioSessionClient()
        let busyModel = await make(fake, jobs: [F.workspaceJob("w")])
        let gate = StudioGate()
        await fake.hold("archive", gate)
        await fake.script("archive", .success(archived("w")))
        let first = Task { await busyModel.toggleArchive() }
        #expect(await waitFor { await fake.count("archive") == 1 })
        #expect(busyModel.archiveBlocker == "요청을 처리하는 중이에요.")
        await busyModel.toggleArchive()
        await gate.open()
        await first.value
        #expect(await fake.count("archive") == 1)

        func blocker(_ job: StudioDevJob) async -> String? {
            let model = await make(FakeStudioSessionClient(), jobs: [job])
            await model.select(job.jobID)
            return model.archiveBlocker
        }
        // ② 보관됨: unarchive가 있으면 켜짐, 없으면 꺼짐
        #expect(await blocker(archived("a")) == nil)
        #expect(await blocker(archived("b", capabilities: ["status"])) != nil)
        // ③ archived 칸 없음(이전 서버): 업데이트 안내. capabilities에 archive가 있어도 같다.
        let old = F.paseo("old", capabilities: F.paseoCapabilities + ["archive"])
        #expect(old.archived == nil)
        #expect(await blocker(old) == "서버 플러그인을 업데이트하면 보관할 수 있어요")
        // ④ capabilities가 비었거나 recheck가 있음
        #expect(await blocker(F.workspaceJob("e", capabilities: [])) == "푸시 결과를 확인한 뒤 보관할 수 있어요")
        #expect(await blocker(F.workspaceJob("k", capabilities: ["status", "recheck", "archive"])) == "푸시 결과를 확인한 뒤 보관할 수 있어요")
        // ⑤ archive 있음: 켜짐
        #expect(await blocker(F.workspaceJob("ok")) == nil)
        // ⑥ 그 밖
        #expect(await blocker(F.workspaceJob("no", capabilities: F.paseoCapabilities)) == "지금 상태에서는 보관할 수 없어요")
        // 업데이트 안내는 archived 칸이 없는 응답에만 나온다.
        #expect(await blocker(F.workspaceJob("no2", capabilities: ["status"])) != M.archiveOldServerNote)
    }

    @Test func blockedArchiveSendsNothing() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("old", capabilities: F.paseoCapabilities + ["archive"])])
        await model.toggleArchive()
        #expect(await fake.count("archive") == 0)
        #expect(model.archiveConfirmation == nil)
    }

    // MARK: T-A7 주기 확인과 알림

    @Test func archivedTopicsAreNotPolledOrNotified() async throws {
        #expect(!M.needsPolling(F.amend(F.paseo("p", busy: true), archived: true, tabs: [])))
        #expect(!M.needsPolling(F.amend(F.leadJob("L", attention: "question"), archived: true, tabs: [])))
        #expect(M.needsPolling(F.amend(F.leadJob("L"), archived: false, tabs: [])))

        let fake = FakeStudioSessionClient()
        let notifier = RecordingAttentionNotifier()
        let gone = F.amend(F.leadJob("z", title: "보관한 주제"), archived: true, tabs: [], busy: true)
        let model = await make(fake, jobs: [F.amend(F.leadJob("a"), archived: false, tabs: []), gone], notifier: notifier)
        model.visible = false
        await fake.setJobs([F.amend(F.leadJob("a"), archived: false, tabs: []),
                            F.amend(F.leadJob("z", title: "보관한 주제"), archived: true, tabs: [], busy: true, attention: "question")])
        await model.reload()
        #expect(notifier.notices.isEmpty)                                   // 보관된 주제의 attention 변화는 알리지 않는다
        await fake.setJobs([F.amend(F.leadJob("a", attention: "review"), archived: false, tabs: []), gone])
        await model.reload()
        #expect(notifier.notices.map(\.jobID) == ["a"])                     // 보관 안 된 주제는 그대로 알린다

        // 보관된 주제를 보고 있으면 주기 갱신이 status·list를 부르지 않는다(다른 주제가 다 쉬고 있을 때).
        let quiet = FakeStudioSessionClient()
        let parked = await make(quiet, jobs: [F.amend(F.paseo("p", busy: true), archived: true, tabs: []), F.job("i")])
        await parked.select("p")
        let status = await quiet.count("status")
        let lists = await quiet.count("list")
        for _ in 0..<4 { await parked.tick() }
        #expect(await quiet.count("status") == status)
        #expect(await quiet.count("list") == lists)
    }
}

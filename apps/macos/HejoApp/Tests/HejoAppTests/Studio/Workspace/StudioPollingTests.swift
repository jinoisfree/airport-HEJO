import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioPollingTests {
    typealias F = StudioFixture

    private func withEvidence(_ job: StudioDevJob, at observed: Date) throws -> StudioDevJob {
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        fields["execution"] = ["provider": "codex", "model": "observed-model", "reasoning": "high", "source": "primary_turn"]
        fields["usage_gauge"] = ["product": "codex", "remaining_percent": 62,
                                 "observed_at": observed.ISO8601Format(),
                                 "resets_at": observed.addingTimeInterval(3600).ISO8601Format()] as [String: Any]
        return try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test func fourthTickKeepsTheVerifiedMainEvidenceWithoutRepeatingDetail() async throws {
        let fake = FakeStudioSessionClient(), clock = StudioClock()
        let job = F.leadJob("L", session: "primary")
        await fake.setJobs([job])
        await fake.scriptStatus("L", .success(F.status(try withEvidence(job, at: clock.now))))
        let workspace = StudioWorkspaceModel(client: fake, now: { clock.now })
        await workspace.configure(developer: "dev", server: "server-1")
        #expect(workspace.selectedJob?.execution?.model == "observed-model")

        for _ in 0..<4 { await workspace.tick() }
        #expect(await fake.count("list") == 2)
        #expect(await fake.count("status") == 5)
        #expect(workspace.selectedJob?.execution == nil && workspace.selectedJob?.usageGauge == nil)
        #expect(workspace.currentModelEvidence.execution?.model == "observed-model")
        #expect(workspace.currentModelEvidence.usageGauge?.remainingPercent == 62)

        clock.advance(301)
        #expect(workspace.currentModelEvidence.execution?.model == "observed-model")
        #expect(workspace.currentModelEvidence.usageGauge == nil)
    }

    @Test(arguments: [false, true])
    func aChangedSessionOrRevisionRequiresNewEvidence(sessionChanged: Bool) async throws {
        let fake = FakeStudioSessionClient(), clock = StudioClock()
        let job = F.leadJob("L", revision: 1, session: "primary")
        let changed = F.leadJob("L", revision: sessionChanged ? 1 : 2,
                                session: sessionChanged ? "replacement" : "primary")
        await fake.setJobs([job])
        await fake.scriptStatus("L", .success(F.status(try withEvidence(job, at: clock.now))))
        let workspace = StudioWorkspaceModel(client: fake, now: { clock.now })
        await workspace.configure(developer: "dev", server: "server-1")
        #expect(workspace.currentModelEvidence.execution != nil)

        await fake.setJobs([changed])
        await workspace.reload()
        #expect(workspace.currentModelEvidence == StudioModelEvidence())

        await fake.setJobs([job])
        await workspace.reload()
        #expect(workspace.currentModelEvidence == StudioModelEvidence())
        await workspace.refreshStatus()
        #expect(workspace.currentModelEvidence.execution?.model == "observed-model")
    }

    @Test func failedDetailClearsEvidenceAndOlderReplyCannotRestoreIt() async throws {
        let fake = FakeStudioSessionClient(), clock = StudioClock()
        let job = F.leadJob("L", session: "primary")
        let verified = F.status(try withEvidence(job, at: clock.now))
        await fake.setJobs([job])
        await fake.scriptStatus("L", .success(verified))
        await fake.scriptStatus("L", .failure(HejoError.connectionFailed(.timeout)))
        let workspace = StudioWorkspaceModel(client: fake, now: { clock.now })
        await workspace.configure(developer: "dev", server: "server-1")
        #expect(workspace.currentModelEvidence.execution != nil)

        await fake.delayOne()
        let oldRead = Task { await workspace.refreshStatus() }
        #expect(await waitFor { await fake.reading() })
        await workspace.refreshStatus()
        #expect(workspace.statusError != nil && workspace.currentModelEvidence == StudioModelEvidence())

        await fake.releaseStatus(verified)
        await oldRead.value
        #expect(workspace.currentModelEvidence == StudioModelEvidence())
    }

    @Test func anotherJobCannotDisplayEvidenceFromASharedSessionIdentifier() async throws {
        let fake = FakeStudioSessionClient(), clock = StudioClock()
        let job = F.leadJob("L", session: "primary"), other = F.leadJob("M", session: "primary")
        await fake.setJobs([job, other])
        await fake.scriptStatus("L", .success(F.status(try withEvidence(job, at: clock.now))))
        await fake.scriptStatus("L", .success(F.status(job)))
        let workspace = StudioWorkspaceModel(client: fake, now: { clock.now })
        await workspace.configure(developer: "dev", server: "server-1")
        #expect(workspace.currentModelEvidence.execution != nil)

        await workspace.select("M")
        #expect(workspace.selectedJob?.jobID == "M" && workspace.currentModelEvidence == StudioModelEvidence())
        await workspace.select("L")
        #expect(workspace.selectedJob?.jobID == "L" && workspace.currentModelEvidence == StudioModelEvidence())
    }

    @Test func sideTabsAndReconnectionsDoNotReuseOldEvidence() async throws {
        let fake = FakeStudioSessionClient(), clock = StudioClock()
        let job = F.amend(F.leadJob("L", session: "primary"), archived: false,
                          tabs: [F.tab("primary", main: true), F.tab("side")])
        let observed = try withEvidence(job, at: clock.now)
        await fake.setJobs([job])
        await fake.scriptStatus("L", .success(F.status(observed)))
        await fake.scriptStatus("L", .success(F.status(observed)))
        await fake.scriptStatus("L", .success(F.status(job)))
        await fake.scriptTabStatus("L", tab: "side", .success(F.tabStatus(observed, tab: "side")))
        let workspace = StudioWorkspaceModel(client: fake, now: { clock.now })
        await workspace.configure(developer: "dev", server: "server-1")
        #expect(workspace.currentModelEvidence.usageGauge != nil)

        await workspace.selectTab("side")
        #expect(workspace.selectedTab == "side" && workspace.currentModelEvidence == StudioModelEvidence())
        await workspace.selectTab(StudioWorkspaceModel.leadTabID)
        #expect(workspace.currentModelEvidence.usageGauge != nil)

        await fake.reconnect()
        await workspace.tick()
        #expect(workspace.currentModelEvidence == StudioModelEvidence())
    }
}

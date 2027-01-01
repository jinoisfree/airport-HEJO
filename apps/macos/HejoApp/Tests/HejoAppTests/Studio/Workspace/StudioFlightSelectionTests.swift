import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct StudioFlightSelectionTests {
    typealias F = StudioFixture

    @Test(arguments: ["normal", "restore", "server", "epoch", "drop"])
    func selection(_ mode: String) async throws {
        let f = FakeStudioSessionClient()
        let a = F.leadJob("A", revision: 9, session: "example")
        let b = F.leadJob("B", revision: 1, session: "example")
        let newest = F.leadJob("A", revision: mode == "normal" ? 10 : 2, session: "example", attention: "review")
        await f.setJobs([a, b])
        let w = StudioWorkspaceModel(client: f)
        await w.configure(developer: "dev", server: "server-1")
        await w.select("A")
        w.flightDisclosure.binding(7).wrappedValue = true
        await f.delayOne()
        let late = Task { await w.refreshStatus() }
        let held = await waitFor { await f.reading() }
        try #require(held)
        await w.select("B")
        #expect(w.selectedJob == b && !w.flightDisclosure.binding(7).wrappedValue && w.statusError == nil)
        await f.setJobs([newest, b])
        await f.scriptStatus("A", .success(F.status(newest, timeline: [(2, "lead_message", "lead", "복원")])))
        if mode == "server" { await w.configure(developer: "dev", server: "server-2") }
        if mode == "epoch" { await f.setEpoch(.success("epoch-2")); await f.reconnect(); await w.tick() }
        if mode == "drop" { w.dropWork(); await w.configure(developer: "dev", server: "server-1") }
        await w.select("A")
        #expect(w.selectedJob == newest && w.timeline.map(\.seq) == [2])
        await f.releaseStatus(F.status(a, timeline: [(9, "lead_message", "lead", "이전")]))
        await late.value
        #expect(w.selectedJob == newest && w.timeline.map(\.seq) == [2])
        await w.tick()
        #expect(w.selectedJob == newest)
    }

    @Test(arguments: [HejoError.unauthorized(ServerMessage()), .forbidden(ServerMessage()),
                      .notFound(.topic, ServerMessage()), .conflict(.topicDeleted, ServerMessage()),
                      .notAMember(profiles: [], ServerMessage())])
    func revokedAway(_ denial: HejoError) async throws {
        let f = FakeStudioSessionClient()
        let a = F.leadJob("A", revision: 9, session: "example")
        let b = F.leadJob("B", revision: 1, session: "example")
        await f.setJobs([a, b])
        await f.scriptStatus("A", .success(F.status(a, timeline: [(9, "lead_message", "lead", "이전")])))
        await f.scriptStatus("A", .failure(denial))
        await f.scriptStatus("A", .failure(F.lost))
        let w = StudioWorkspaceModel(client: f)
        await w.configure(developer: "dev", server: "server-1")
        await w.select("A")
        try #require(w.timeline.count == 1)
        let gate = StudioGate()
        let start = await f.count("status")
        await f.hold("status:A", gate)
        let late = Task { await w.refreshStatus() }
        let held = await waitFor { await f.count("status") > start }
        try #require(held)
        await w.select("B")
        w.flightDisclosure.binding(7).wrappedValue = true
        await gate.open()
        await late.value
        #expect(w.selectedJob == b && w.statusError == nil)
        #expect(w.flightDisclosure.binding(7).wrappedValue)
        await w.select("A")
        #expect(w.timeline.isEmpty && w.statusError != nil)
    }

    @Test func previousTabCannotOverwriteRestoredTab() async throws {
        let fake = FakeStudioSessionClient()
        let tabs = [F.tab("m", main: true), F.tab("side")]
        let old = F.workspaceJob("A", revision: 9, tabs: tabs)
        let restored = F.workspaceJob("A", revision: 2, tabs: tabs)
        let model = StudioWorkspaceModel(client: fake)
        await fake.setJobs([old])
        await model.configure(developer: "dev", server: "server-1")
        await model.selectTab("side")
        let gate = StudioGate()
        let count = await fake.count("status")
        await fake.hold("status:A#side", gate)
        let late = Task { await model.refreshStatus() }
        let started = await waitFor { await fake.count("status") > count }
        try #require(started)
        await model.selectTab("m")
        await fake.scriptTabStatus("A", tab: "side", .success(F.tabStatus(restored, tab: "side")))
        await fake.scriptTabStatus("A", tab: "side", .success(F.tabStatus(old, tab: "side")))
        await model.selectTab("side")
        #expect(model.selectedJob == restored)
        await gate.open()
        await late.value
        #expect(model.selectedJob == restored)
    }

    @Test func previousListCannotOverwriteRestoredSelection() async throws {
        let fake = FakeStudioSessionClient()
        let old = F.leadJob("A", revision: 9, session: "example")
        let b = F.leadJob("B", session: "example")
        let restored = F.leadJob("A", revision: 2, session: "example", attention: "review")
        let model = StudioWorkspaceModel(client: fake)
        await fake.setJobs([old, b])
        await model.configure(developer: "dev", server: "server-1")
        await model.select("A")
        let gate = StudioGate()
        let count = await fake.count("list")
        await fake.hold("list:dev", gate)
        let list = Task { await model.reload() }
        let started = await waitFor { await fake.count("list") > count }
        try #require(started)
        await model.select("B")
        await fake.setJobs([restored, b])
        await model.select("A")
        #expect(model.selectedJob == restored)
        await gate.open()
        await list.value
        #expect(model.selectedJob == restored)
    }

    @Test func discardAndRestore() {
        var order = StudioJobResponseOrder()
        let r = order.issue()
        let next = order.issue()
        let other = order.issue()
        let success = order.accept(F.paseo("a", revision: 9), request: r)
        order.discard("a")
        let reset = order.accept(F.paseo("a", revision: 2), request: next)
        let independent = order.accept(F.paseo("b", revision: 1), request: other)
        #expect(success && reset && independent)
    }
}

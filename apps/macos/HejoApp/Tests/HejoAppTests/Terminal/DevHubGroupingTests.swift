import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor struct DevHubGroupingTests {
    @Test func verifiedPairAndIndependentMonitorsKeepDistinctIdentities() async throws {
        let link = DevLink(jobID: "linked", topicID: "lead-topic", flight: "HJ042", title: "접수한 작업",
                           lead: "dev", attention: .question, status: .paging)
        let base = StudioFixture.leadJob("linked")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        object["topic_id"] = "lead-topic"
        object["state"] = "queued"
        object["busy"] = true
        object["tabs"] = [
            StudioFixture.tab("tab-a", title: "같은 이름", main: true, pending: 1),
            StudioFixture.tab("tab-b", title: "같은 이름", state: "running"),
            StudioFixture.tab("tab-b", title: "같은 이름", state: "running"),
            StudioFixture.tab("tab-c", title: "큐에서 대기", state: "queued"),
        ]
        let job = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: object))
        let client = FakeStudioSessionClient()
        await client.setJobs([job])
        let session = HeadDevSession(client: client, server: { "demo" })
        await session.attach(link)
        let paired = HubPairedMonitor.rows(link: link, workspace: session.workspace)
        #expect(paired.map(\.id.tabID) == [nil, "tab-a", "tab-b", "tab-c"])
        #expect(paired.map(\.name) == ["개발팀장", "같은 이름", "같은 이름", "큐에서 대기"])
        #expect(paired.map(\.state) == [.standby, .waiting, .running, .standby])
        #expect(paired.allSatisfy { $0.canOpen })

        let hub = DevHub()
        let first = row("one", state: "waiting", permissions: 1)
        let second = row("two", state: "running")
        hub.apply(try list([first, second, second]))
        #expect(hub.items.map(\.id) == ["demo/one", "demo/two"])
        #expect(hub.items.map(\.name) == ["같은 이름", "같은 이름"])
        #expect(hub.counts(including: paired) == ["running": 2, "waiting": 2, "standby": 2])

        let mismatch = DevLink(jobID: "linked", topicID: "other-topic", flight: "HJ043", title: "다른 팀장 대화", lead: "dev")
        let disconnected = HubPairedMonitor.rows(link: mismatch, workspace: session.workspace)
        #expect(disconnected.count == 1)
        #expect(disconnected.first?.state == .disconnected)
        #expect(disconnected.first?.canOpen == false)
        #expect(HubPairedMonitor.rows(link: nil, workspace: session.workspace).isEmpty)
    }

    @Test func partialEmptyAndDisconnectedListsHaveDifferentAvailability() throws {
        let hub = DevHub()
        hub.apply(try list([], skipped: 1))
        #expect(!hub.complete && !hub.notice.isEmpty && hub.items.isEmpty)
        hub.apply(try list([]))
        #expect(hub.complete && hub.notice.isEmpty && hub.items.isEmpty)
        hub.apply(nil)
        #expect(!hub.complete && hub.notice == "연결 끊김" && hub.items.isEmpty)
    }

    @Test func waitingWithoutRequestsKeepsItsRowWithoutAnAttentionBadge() throws {
        let hub = DevHub()
        let standby = row("standby", state: "waiting")
        let running = row("running", state: "running")
        hub.apply(try list([standby, running]))
        #expect(hub.waiting.isEmpty)
        #expect(hub.items.map(\.id) == ["demo/standby", "demo/running"])
        let item = try #require(hub.items.first)
        #expect(item.state == "waiting" && item.statusLine == "대기 중")
        #expect(hub.lastUpdate(item) == "대기 중")

        let approval = row("approval", state: "waiting", permissions: 1)
        let question = row("question", state: "waiting", questions: 1)
        hub.apply(try list([standby, running, approval, question, row("finished", state: "finished"),
                           row("disconnected", state: "disconnected"), row("error", state: "error")]))
        #expect(hub.items.map(\.id) == ["demo/approval", "demo/question", "demo/standby", "demo/running",
                                          "demo/finished", "demo/disconnected", "demo/error"])
        #expect(hub.waiting.map(\.id) == ["demo/approval", "demo/question"])
        #expect(hub.fresh == ["demo/approval", "demo/question"])
        #expect(hub.counts == ["waiting": 2, "standby": 1, "running": 1, "finished": 1, "disconnected": 1, "error": 1])

        hub.apply(try list([standby, row("question", state: "waiting")]))
        #expect(hub.items.count == 2 && hub.waiting.isEmpty && hub.fresh.isEmpty)
        #expect(hub.items.allSatisfy { $0.monitorState == .standby })
    }

    private func row(_ id: String, state: String, permissions: Int = 0, questions: Int = 0) -> String {
        #"{"server_id":"demo","agent_id":"\#(id)","state":"\#(state)","name":"같은 이름","permissions":\#(permissions),"questions":\#(questions),"updated_at":"2026-12-30T11:30:00Z"}"#
    }

    private func list(_ items: [String], skipped: Int = 0) throws -> HubList {
        let rows = items.joined(separator: ",")
        return try JSONDecoder().decode(HubList.self, from: Data(#"{"state":"connected","items":[\#(rows)],"skipped":\#(skipped)}"#.utf8))
    }
}

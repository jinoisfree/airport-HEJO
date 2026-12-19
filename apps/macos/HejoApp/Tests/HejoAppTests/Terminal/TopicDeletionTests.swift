import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor @Suite struct TopicDeletionTests {
    @Test(arguments: [true, false])
    func linkedWindowsUseOneRequestAndDiscardBothRows(fromStudio: Bool) async throws {
        let job = StudioFixture.chat("a", capabilities: ["status", "delete"])
        let jobs = String(decoding: try JSONEncoder().encode([job]), as: UTF8.self)
        let status = String(decoding: try JSONEncoder().encode(StudioFixture.status(job)), as: UTF8.self)
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.topic("topic-a", title: "연결", no: 1), Fixture.topic("topic_b", title: "일반", no: 2)
            ])))
            server.plugin("GET", "/topics/topic-a/messages", .ok(Fixture.page([])))
            server.plugin("DELETE", "/topics/topic-a", .ok(#"{"id":"topic-a","deleted":true}"#))
            server.plugin("POST", "/studio/jobs") { request in
                switch request.json["command"] {
                case .string("list"): return .ok(#"{"items":\#(jobs),"models":[]}"#)
                case .string("status"): return .ok(status)
                case .string("delete"): return .ok(#"{"id":"a","deleted":true}"#)
                default: return .error(422, code: "invalid_value")
                }
            }
        }
        defer { h.model.shutdown(); h.cleanup() }
        let plugin = try #require(h.model.pluginClient)
        let workspace = StudioWorkspaceModel(client: SettingsStudioSessionClient(resolve: { plugin }))
        await workspace.configure(developer: job.developer, server: "test")
        #expect(h.model.selectedTopicID == "topic-a" && workspace.selectedID == "a")
        let target = try #require(workspace.deletionTarget(for: "a"))
        if fromStudio {
            let gate = h.server.gate("POST", "/studio/jobs")
            defer { gate.open() }
            target.confirm()
            try #require(await waitUntil { workspace.inFlight.contains("a") })
            #expect(await !h.model.deleteTopic(id: "topic-a"))
            gate.open()
        } else {
            let gate = h.server.gate("DELETE", "/topics/topic-a")
            defer { gate.open() }
            let first = Task { await h.model.deleteTopic(id: "topic-a") }
            try #require(await waitUntil { h.server.sent("DELETE", "/topics/topic-a").count == 1 })
            target.confirm()
            #expect(await waitUntil { workspace.error?.contains("다른 창") == true })
            gate.open()
            #expect(await first.value)
        }
        #expect(await waitUntil { h.model.selectedTopicID == "topic_b" && workspace.selectedID == nil })
        await workspace.reload()
        #expect(workspace.jobs.isEmpty && workspace.timeline.isEmpty)
        #expect(h.model.displayedTopics.map(\.id) == ["topic_b"])
        #expect(h.server.sent("DELETE", "/topics/topic-a").count == (fromStudio ? 0 : 1))
        let commands = h.server.sent("POST", "/studio/jobs").filter { $0.json["command"] == .string("delete") }
        #expect(commands.count == (fromStudio ? 1 : 0))
    }

    @Test func anotherDeviceDeletedTopicIsDroppedAfterMessageRefresh() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.setDraftText("사라진 주제")
        m.selectTopic("topic_b")
        m.setDraftText("남은 주제")
        h.server.plugin("GET", "/topics/topic_a/messages", .error(404, code: "topic_not_found"))
        m.selectTopic("topic_a")
        #expect(await waitUntil { m.selectedTopicID == "topic_b" && m.displayedTopics.count == 1 })
        #expect(m.drafts["topic_a"] == nil && m.draft.text == "남은 주제")
        #expect(h.server.writes.isEmpty)
    }

    @Test func deletedStartCannotBeRecreatedByRetryOrLateSuccess() async throws {
        for lateResponse in [false, true] {
            let h = await TerminalHarness.make()
            defer { h.model.shutdown(); h.cleanup() }
            let m = h.model
            m.overlay = .newTopic
            m.setTopicStartText("첫 요청")
            h.server.plugin("POST", StartFixture.path, .failure(.timedOut))
            #expect(await m.sendTopicStart() != nil)
            #expect(m.topicStart?.phase == .unknownResult)
            if lateResponse {
                let connection = try #require(m.pluginClient?.connectionID)
                m.topicWasDeleted(TopicDeletionNotice(connectionID: connection, topicID: StartFixture.topicID, jobID: nil))
                h.server.plugin("POST", StartFixture.path, .ok(StartFixture.result()))
            } else {
                h.server.plugin("POST", StartFixture.path, .error(409, code: "topic_deleted"))
            }
            _ = await m.retryTopicStart()
            #expect(m.topicStart == nil && m.overlay == nil)
            #expect(m.notice?.contains("삭제") == true)
            #expect(!m.displayedTopics.contains { $0.id == StartFixture.topicID })
            #expect(m.drafts[StartFixture.topicID] == nil && m.selectedTopicID == "topic_a")
            #expect(h.server.sent("POST", StartFixture.path).count == 2)
        }
    }

    @Test func staleConfirmationNeverDeletesOnAnotherConnectionOrAfterRename() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let topic = try #require(m.selectedTopic)
        let old = try #require(m.deletionTarget(for: topic))
        await m.connectAndLoad()
        await h.waitReady()
        old.confirm()
        #expect(await waitUntil { m.notice?.contains("다시 확인") == true })
        let prior = try #require(m.deletionTarget(for: topic))
        h.server.plugin("PATCH", "/topics/topic_a", .ok(Fixture.topic("topic_a", title: "새 이름", no: 1)))
        #expect(await m.renameTopic(id: "topic_a", title: "새 이름"))
        #expect(await waitUntil { m.selectedTopic?.title == "새 이름" })
        prior.confirm()
        #expect(await waitUntil { m.notice?.contains("다시 확인") == true })
        #expect(!h.server.writes.contains { $0.method == "DELETE" })
    }

    @Test func inFlightDeletionCannotClearSameIDOnNextConnection() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        h.server.plugin("DELETE", "/topics/topic_a", .ok(#"{"id":"topic_a","deleted":true}"#))
        let gate = h.server.gate("DELETE", "/topics/topic_a")
        defer { gate.open() }
        let pending = Task { await m.deleteTopic(id: "topic_a") }
        #expect(await waitUntil { h.server.sent("DELETE", "/topics/topic_a").count == 1 })
        #expect(m.deletionTarget(for: m.displayedTopics[0]) == nil)
        await m.connectAndLoad()
        await h.waitReady()
        m.setDraftText("새 연결")
        gate.open()
        #expect(await pending.value)
        #expect(m.selectedTopicID == "topic_a" && m.draft.text == "새 연결")
        #expect(m.displayedTopics.count == 2 && m.messages.items.count == 2)
    }

    @Test func selectedTopicClearsOnlyItsOwnStateAndIgnoresLateEvents() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "일반", topics: 1)))
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([
                Fixture.approval("p1", topic: "topic_a"), Fixture.question("p2", topic: "topic_b"),
            ])))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.selectTopic("topic_b")
        m.setDraftText("남은 글")
        m.selectTopic("topic_a")
        m.setDraftText("지울 글")
        #expect(await waitUntil { m.attentionCount == 2 && m.messages.items.count == 2 })
        h.server.plugin("DELETE", "/topics/topic_a", .ok(#"{"id":"topic_a","deleted":true}"#))
        // 재조회에도 삭제 전 행과 대기 카드가 오는 상황.
        #expect(await m.perform(.deleteTopic(id: "topic_a")) == nil)
        #expect(await waitUntil { m.topics.generation >= 2 && m.selectedProject?.topicCount == 1 })
        #expect(m.selectedTopicID == "topic_b" && m.draft.text == "남은 글")
        #expect(m.drafts["topic_a"] == nil && m.messages.items.isEmpty)
        #expect(m.topics.counts == TopicCounts(all: 1, active: 0, done: 1))
        #expect(m.pending.topicIDsNeedingAnswer == ["topic_b"])
        for (id, number) in [("topic_a", 1), ("topic_b", 2)] {
            let topic = Fixture.topic(id, title: "늦은 응답", no: number, status: "HOLDING")
            h.server.emit("topic.updated", id: "event_\(number)", data:
                #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        }
        #expect(await waitUntil { m.selectedTopic?.title == "늦은 응답" })
        #expect(m.displayedTopics.map(\.id) == ["topic_b"])
        #expect(m.takeoff.knownStatus["topic_a"] == nil && m.attentionCount == 1)
        m.selectTopic("topic_a")
        #expect(m.selectedTopicID == "topic_b")
    }

    @Test func controlRoomKeepsItsProjectAfterLastDeletion() async {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        #expect(await m.enterHead())
        #expect(await waitUntil { m.selectedTopicID == "topic_twr" })
        h.server.plugin("DELETE", "/topics/topic_twr", .ok(#"{"id":"topic_twr","deleted":true}"#))
        h.server.plugin("GET", "/projects/proj_twr/topics", .ok(Fixture.page([], counts: #"{"all":0,"active":0,"done":0}"#)))
        #expect(await m.deleteTopic(id: "topic_twr"))
        #expect(await waitUntil { m.topics.counts?.all == 0 })
        #expect(m.isHeadSelected && m.selectedTopicID == nil && m.displayedTopics.isEmpty)
        #expect(m.messages.items.isEmpty)
    }

    @Test func refusalAndUnavailableServerKeepMessagesAndDraft() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.setDraftText("보존")
        let replies: [MockReply] = [.error(409, code: "topic_busy"), .error(403, code: "forbidden"),
                                    .json(405, "{}"), .failure(.notConnectedToInternet)]
        h.server.plugin("GET", "/topics/topic_a", .failure(.notConnectedToInternet))
        for reply in replies {
            h.server.plugin("DELETE", "/topics/topic_a", reply)
            #expect(await m.perform(.deleteTopic(id: "topic_a")) != nil)
            #expect(m.notice != nil && m.selectedTopicID == "topic_a" && m.draft.text == "보존")
            #expect(m.messages.items.count == 2 && m.displayedTopics.count == 2)
        }
        #expect(h.server.sent("GET", "/topics/topic_a").count == 1)
        #expect(h.server.writes.count == replies.count)
    }

    @Test func unknownResultReconcilesByIDWithoutRetryingDeletion() async {
        for reply in [MockReply.error(404, code: "topic_not_found"), .failure(.timedOut)] {
            let h = await TerminalHarness.make()
            defer { h.model.shutdown(); h.cleanup() }
            h.server.plugin("DELETE", "/topics/topic_a", reply)
            h.server.plugin("GET", "/topics/topic_a", .error(404, code: "topic_not_found"))
            #expect(await h.model.deleteTopic(id: "topic_a"))
            #expect(h.model.selectedTopicID == "topic_b")
            #expect(h.server.sent("GET", "/topics/topic_a").count == 1)
            #expect(h.server.writes.count == 1)
        }
    }

    @Test func otherWindowOnlyAffectsMatchingConnectionAndStalePagesStayDeleted() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let connection = try #require(m.pluginClient?.connectionID)
        m.topicWasDeleted(TopicDeletionNotice(connectionID: UUID(), topicID: "topic_a", jobID: nil))
        #expect(m.selectedTopicID == "topic_a")
        let gate = h.server.gate("GET", "/projects/proj_a/topics")
        defer { gate.open() }
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
            Fixture.topic("topic_a", title: "삭제된 주제", no: 1, status: "BOARDING"),
        ], counts: Fixture.counts)))
        m.setFilter(.active)
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_a/topics").count == 2 })
        m.topicWasDeleted(TopicDeletionNotice(connectionID: connection, topicID: "topic_a", jobID: "job_a"))
        gate.open()
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        #expect(!m.displayedTopics.contains { $0.id == "topic_a" })
        #expect(m.selectedTopicID == nil && m.topicFilter == .active)
        #expect(m.topics.counts == TopicCounts(all: 1, active: 0, done: 1))
        #expect(h.server.writes.isEmpty)
    }
}

import Foundation
import HejoCore
import Observation
import Testing
@testable import HejoApp

@MainActor private func devSession() -> HeadDevSession {
    HeadDevSession(client: FakeStudioSessionClient(), server: { "server-1" })
}

/// 이미 보관된 연결만 꺼낸다. 없으면 만들지 않고 nil이다.
@MainActor private func kept(_ rooms: HeadDevRooms, _ topic: String, _ job: String) -> HeadDevSession? {
    rooms.session(topicID: topic, jobID: job) { nil }
}

/// detach되지 않았는가(보관함이 버리면 거짓이 된다).
@MainActor private func shown(_ sessions: [HeadDevSession]) -> [Bool] {
    sessions.map { $0.workspace.visible }
}

/// 헤드 주제별 개발실 연결 보관함(AC-27).
@MainActor
struct HeadDevRoomsTests {
    typealias F = StudioFixture

    @Test func samePairReusesOneSessionAndMakesOnce() {
        let rooms = HeadDevRooms()
        var made = 0
        let make: () -> HeadDevSession? = { made += 1; return devSession() }
        let first = rooms.session(topicID: "t", jobID: "L", make: make)
        let again = rooms.session(topicID: "t", jobID: "L", make: make)
        #expect(first != nil && first === again)
        #expect(made == 1)
    }

    @Test func draftSurvivesLeavingTheTopic() async throws {
        let rooms = HeadDevRooms()
        let fake = FakeStudioSessionClient()
        await fake.setJobs([F.leadJob("L", topicID: "topic-L")])
        let link = DevLink(jobID: "L", topicID: "topic-L", flight: "HJ042", title: "답 복사 버튼 추가", lead: "dev")
        let session = HeadDevSession(client: fake, server: { "server-1" })
        _ = rooms.session(topicID: "t", jobID: "L") { session }
        await session.attach(link)
        session.workspace.text = "뒷면에서 쓰던 글"
        session.detach()
        _ = rooms.session(topicID: "other", jobID: "M") { devSession() }

        let back = try #require(kept(rooms, "t", "L"))
        #expect(back.workspace === session.workspace)
        await back.attach(link)
        #expect(back.workspace.text == "뒷면에서 쓰던 글")
    }

    @Test func failedMakeIsNotKept() {
        let rooms = HeadDevRooms()
        #expect(kept(rooms, "t", "L") == nil)
        let session = devSession()
        let made = rooms.session(topicID: "t", jobID: "L") { session }      // 다음 요청에서 다시 만들어 본다
        #expect(made === session)
    }

    @Test func anotherJobReplacesTheSession() {
        let rooms = HeadDevRooms()
        let old = devSession(), new = devSession()
        _ = rooms.session(topicID: "t", jobID: "L") { old }
        let replaced = rooms.session(topicID: "t", jobID: "M") { new }
        #expect(replaced === new)
        #expect(shown([old, new]) == [false, true])
        #expect(kept(rooms, "t", "M") === new)
        #expect(kept(rooms, "t", "L") == nil)                               // 옛 작업의 연결은 남아 있지 않다
    }

    @Test func overLimitDropsTheLeastRecentlyUsed() {
        let rooms = HeadDevRooms()
        let sessions = (0...HeadDevRooms.limit).map { _ in devSession() }
        for index in 0..<HeadDevRooms.limit {
            _ = rooms.session(topicID: "t\(index)", jobID: "L\(index)") { sessions[index] }
        }
        #expect(shown(sessions) == [true, true, true, true, true])
        for index in 0..<HeadDevRooms.limit { sessions[index].detach() }
        #expect(kept(rooms, "t0", "L0") === sessions[0])                    // 가장 먼저 만든 것을 방금 다시 썼다
        let last = HeadDevRooms.limit
        _ = rooms.session(topicID: "t\(last)", jobID: "L\(last)") { sessions[last] }
        #expect(kept(rooms, "t1", "L1") == nil)
        for index in sessions.indices where index != 1 {
            #expect(kept(rooms, "t\(index)", "L\(index)") === sessions[index])
        }
    }

    @Test func deferredTrimRunsWhenTheLastProtectedInputClears() async throws {
        let rooms = HeadDevRooms()
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L", topicID: "topic-L")
        await fake.setJobs([job])
        let link = DevLink(jobID: "L", topicID: "topic-L", flight: "HJ042", title: "개발", lead: "dev")
        let sessions = (0...HeadDevRooms.limit).map { _ in
            HeadDevSession(client: fake, server: { "server-1" })
        }
        for (index, session) in sessions.enumerated() {
            _ = rooms.session(topicID: "t\(index)", jobID: "L") { session }
            await session.attach(link)
            try #require(session.workspace.selectedID == "L")
            switch index {
            case 0: session.workspace.text = " \n"
            case 1: session.workspace.cardDrafts.keep("답변 초안", for: .init(job: "L", kind: .question, card: "q"))
            case 2: session.workspace.photoDrafts["L"] = [StudioPhoto(id: "p", name: "test.png", mime: "image/png", data: Data([1]), preview: nil)]
            case 3: session.workspace.inputComposing = true
            default: session.workspace.reviewing = job
            }
            session.detach()
        }
        #expect(sessions.allSatisfy { $0.workspace.selectedID == "L" })

        sessions[1].workspace.cardDrafts.clear()
        #expect(await waitFor { sessions[1].workspace.selectedID == nil })
        for index in sessions.indices where index != 1 {
            #expect(kept(rooms, "t\(index)", "L") === sessions[index])
        }
    }

    @Test func hiddenSendKeepsItsRoomUntilCompletion() async throws {
        let rooms = HeadDevRooms()
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L", topicID: "topic-L")
        await fake.setJobs([job])
        await fake.script("message", .success(job))
        let sending = HeadDevSession(client: fake, server: { "server-1" })
        _ = rooms.session(topicID: "sending", jobID: "L") { sending }
        await sending.attach(DevLink(jobID: "L", topicID: "topic-L", flight: "HJ042", title: "개발", lead: "dev"))
        sending.workspace.text = "보낼 글"
        let gate = StudioGate()
        await fake.hold("message", gate)
        let send = Task { await sending.workspace.send() }
        #expect(await waitFor { await fake.count("message") == 1 })
        sending.workspace.text = ""
        sending.detach()
        for index in 0..<HeadDevRooms.limit {
            _ = rooms.session(topicID: "t\(index)", jobID: "J\(index)") { devSession() }
        }
        #expect(kept(rooms, "sending", "L") === sending)
        #expect(sending.workspace.inFlight == ["L"])

        await gate.open()
        await send.value
        #expect(await waitFor { sending.workspace.selectedID == nil })
        #expect(await fake.count("message") == 1)
    }

    @Test func dropAndResetDetach() {
        let rooms = HeadDevRooms()
        let sessions = (0..<3).map { _ in devSession() }
        for index in sessions.indices { _ = rooms.session(topicID: "t\(index)", jobID: "L") { sessions[index] } }
        rooms.drop(topicID: "없는 주제")
        #expect(shown(sessions) == [true, true, true])
        rooms.drop(topicID: "t1")
        #expect(shown(sessions) == [true, false, true])
        #expect(kept(rooms, "t1", "L") == nil && kept(rooms, "t0", "L") === sessions[0])
        rooms.reset()
        #expect(shown(sessions) == [false, false, false])
        #expect(kept(rooms, "t0", "L") == nil && kept(rooms, "t2", "L") == nil)
    }

    /// 본문 계산에서 불러도 다시 그리게 만들지 않는다.
    @Test func lookupsDoNotNotifyObservers() {
        final class Flag: @unchecked Sendable { var changed = false }
        let rooms = HeadDevRooms()
        let flag = Flag()
        withObservationTracking {
            _ = rooms.session(topicID: "a", jobID: "L") { devSession() }
        } onChange: { flag.changed = true }
        _ = rooms.session(topicID: "b", jobID: "M") { devSession() }
        _ = kept(rooms, "a", "L")
        _ = kept(rooms, "b", "M")
        #expect(!flag.changed)
    }
}

/// 터미널 모델이 보관함을 비우는 자리.
@Suite @MainActor struct HeadDevRoomsModelTests {
    @Test func filterAndTopicChangesKeepRooms() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let session = devSession()
        _ = m.devRooms.session(topicID: "topic_a", jobID: "L") { session }
        m.setFilter(.active)
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        m.setFilter(.all)
        m.selectTopic("topic_b")
        m.selectProject("proj_b")
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        #expect(session.workspace.visible)
        #expect(kept(m.devRooms, "topic_a", "L") === session)
    }

    @Test func reconnectingToTheSameServerKeepsRooms() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let session = devSession()
        _ = h.model.devRooms.session(topicID: "topic_a", jobID: "L") { session }
        await h.model.connectAndLoad()
        #expect(session.workspace.visible)
        #expect(kept(h.model.devRooms, "topic_a", "L") === session)
    }

    @Test(arguments: [true, false])
    func anotherServerAndShutdownDropRooms(shutdown: Bool) async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let session = devSession()
        _ = h.model.devRooms.session(topicID: "topic_a", jobID: "L") { session }
        if shutdown {
            h.model.shutdown()
        } else {
            h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: "b2")))
            await h.model.connectAndLoad()
        }
        #expect(!session.workspace.visible)
        #expect(kept(h.model.devRooms, "topic_a", "L") == nil)
    }

    /// 개발실 창은 따로 연결하지만 로그아웃은 터미널에서 한다. 다시 이어질 때는 비우지 않는다.
    @Test func shutdownEmptiesTheStudioOfThatServerOnly() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let mine = await studio(epoch: h.server.epoch), other = await studio(epoch: UUID().uuidString)
        await h.model.connectAndLoad()
        #expect(mine.hasUnsentWork && other.hasUnsentWork)
        h.model.shutdown()
        #expect(!mine.hasUnsentWork && mine.jobs.isEmpty && other.hasUnsentWork)
    }

    private func studio(epoch: String) async -> StudioWorkspaceModel {
        let fake = FakeStudioSessionClient()
        await fake.setEpoch(.success(epoch))
        await fake.setJobs([StudioFixture.job("j1")])
        let model = StudioWorkspaceModel(client: fake)
        await model.configure(developer: "dev", server: "http://127.0.0.1:9119")
        model.text = "쓰던 지시"
        return model
    }

    @Test func deletedTopicDropsOnlyItsRoom() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let gone = devSession(), stays = devSession()
        _ = m.devRooms.session(topicID: "topic_a", jobID: "L") { gone }
        _ = m.devRooms.session(topicID: "topic_b", jobID: "M") { stays }
        let connection = try #require(m.pluginClient?.connectionID)
        m.topicWasDeleted(TopicDeletionNotice(connectionID: connection, topicID: "topic_a", jobID: nil))
        #expect(!gone.workspace.visible && stays.workspace.visible)
        #expect(kept(m.devRooms, "topic_a", "L") == nil && kept(m.devRooms, "topic_b", "M") === stays)
    }
}

/// 이벤트로 온 주제를 지금 필터에 넣을지의 판정이 짝의 상태까지 본다(AC-28).
@Suite @MainActor struct DevPairFilterTests {
    /// 주제 자신은 DEPARTED다. dev는 짝의 상태이고 nil이면 짝이 없다.
    private func topic(_ id: String, no: Int, dev: String?) -> String {
        var json = Fixture.customerTopic(id, title: "고객 문의", no: no, source: "instagram")
        guard let dev else { return json }
        json.removeLast()
        return json + #","dev_link":{"job_id":"L","topic_id":"topic_lead","flight":"HJ042","title":"개발","lead":"dev","attention":null,"hold":null,"stage":"plan","status":"\#(dev)"}}"#
    }

    private func message(_ server: MockHejoServer, _ topic: String) {
        let text = Fixture.message("msg_\(topic)", topic: topic, seq: 1, text: "고객 문의")
            .replacingOccurrences(of: #""delivery_id":"dlv_msg_\#(topic)""#, with: #""delivery_id":null"#)
        server.emit("message.created", id: "message-\(topic)", data: #"{"topic_id":"\#(topic)","message":\#(text),"deliveries":[]}"#)
    }

    private func update(_ server: MockHejoServer, _ topic: String, id: String) {
        server.emit("topic.updated", id: id, data:
            #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
    }

    @Test func activeBoardFollowsTheUnfinishedPair() async {
        let paired = topic("paired", no: 5, dev: "paging"), plain = topic("plain", no: 6, dev: nil)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.topic("topic_a", title: "진행 중", no: 1, status: "BOARDING"),
            ], counts: Fixture.counts)))
            $0.plugin("GET", "/topics/paired", .ok(paired))
            $0.plugin("GET", "/topics/plain", .ok(plain))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.setFilter(.active)
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        let revision = m.instagramArrivalRevision

        message(h.server, "paired")
        message(h.server, "plain")
        #expect(await waitUntil { m.isInstagramUnread("paired") && m.isInstagramUnread("plain") })
        #expect(Set(m.displayedTopics.map(\.id)) == ["paired", "topic_a"])
        #expect(m.instagramArrivalRevision == revision + 1)

        // 주제 자신의 상태는 그대로이고 짝만 생겼다.
        update(h.server, topic("plain", no: 6, dev: "boarding"), id: "linked")
        #expect(await waitUntil { m.displayedTopics.contains { $0.id == "plain" } })
        #expect(m.instagramArrivalRevision == revision + 2)

        // 짝이 반영되면 주제 자신의 상태를 따른다.
        update(h.server, topic("paired", no: 5, dev: "departed"), id: "landed")
        #expect(await waitUntil { !m.displayedTopics.contains { $0.id == "paired" } })
        #expect(m.displayedTopics.contains { $0.id == "plain" })
    }
}

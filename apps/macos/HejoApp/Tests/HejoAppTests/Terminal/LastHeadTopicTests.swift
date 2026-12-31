import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("관제실 마지막 대화와 화면 복귀")
struct LastHeadTopicTests {
    private static let room = ControlRoomScene.projectID
    private static let old = ControlRoomScene.topicID
    private static func topic(_ id: String, _ no: Int, archived: Bool = false, secret: Bool = false) -> String {
        let base = Fixture.topic(id, project: room, title: id, no: no, archived: archived)
        return secret ? #"{"secret":true,"# + base.dropFirst() : base
    }

    private func scene(user: String = "user_example_1", rows: [String]? = nil, after: String? = nil) async -> TerminalHarness {
        await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            FinanceScene.install(server)
            server.route("GET", "/api/auth/me", .ok(#"{"user_id":"\#(user)"}"#))
            server.plugin("GET", "/projects/\(Self.room)/topics",
                          .ok(Fixture.page(rows ?? [Self.topic("hidden", 3, secret: true), Self.topic("newer", 2), Self.topic(Self.old, 1)], after: after)))
            for id in ["newer", "hidden", "kept"] {
                server.plugin("GET", "/topics/\(id)/messages", .ok(Fixture.page([])))
            }
            server.plugin("GET", "/topics/newer", .ok(Self.topic("newer", 2)))
            server.plugin("GET", "/topics/hidden", .ok(Self.topic("hidden", 3, secret: true)))
            server.plugin("GET", "/topics/kept", .ok(Self.topic("kept", 4, archived: true)))
        }
    }

    private func enter(_ m: TerminalModel, _ id: String) async throws {
        try #require(await m.enterHead())
        try #require(await waitUntil { m.selectedTopicID != nil && m.topics.hasLoadedInitialPage })
        m.selectTopic(id)
        try #require(m.selectedTopicID == id)
    }

    @Test("R1 시크릿 대화를 보다 금융에 갔다 오면 그 대화")
    func financeRestoresSecretDraft() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, "newer")
        m.selectTopic("hidden")
        m.setDraftText("쓰던 글")
        try #require(await m.enterFinance(projectID: FinanceScene.projectID))
        m.leaveFinance()
        #expect(await waitUntil(timeout: .seconds(5)) { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == "hidden")
        #expect(m.draft.text == "쓰던 글")
        let stored = h.settings.dictionaryRepresentation().filter { "\($0.key)\($0.value)".contains("hidden") }
        #expect(stored.isEmpty)
    }

    @Test("R2 아티팩트에서 금융으로 갔다 나오면 들어오기 전 관제실 대화")
    func financeRestoresDeskOrigin() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, "newer")
        m.deskReturn = (Self.room, "newer")
        m.selectTopic(Self.old)  // 결과물이 속한 관제실 대화를 앱이 잠깐 보인다
        #expect(m.openInChat { $0.selectProject(FinanceScene.projectID, topic: FinanceScene.topicID) })
        #expect(await waitUntil { m.isFinanceSelected })
        m.leaveFinance()
        #expect(await waitUntil(timeout: .seconds(5)) { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == "newer")
    }

    @Test("R3 보관한 대화를 읽다 금융에 갔다 오면 그 대화")
    func financeRestoresArchivedTopic() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, "newer")
        try #require(await m.openTopic(id: "kept"))
        try #require(await waitUntil { m.selectedTopic?.archived == true })
        try #require(await m.enterFinance(projectID: FinanceScene.projectID))
        m.leaveFinance()
        #expect(await waitUntil(timeout: .seconds(5)) { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == "kept")
    }

    @Test("R4 빠르게 오가도 다른 프로젝트의 대화가 열리지 않는다")
    func rapidProjectChanges() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, Self.old)
        let gate = h.server.gate("GET", "/projects/\(Self.room)/topics")
        defer { gate.open() }
        for _ in 0..<5 {
            m.selectProject("proj_a"); m.selectProject(Self.room); m.selectProject("proj_b"); m.selectProject(Self.room); m.selectProject("proj_a")
        }
        gate.open()
        #expect(await waitUntil { m.selectedTopicID != nil })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(m.selectedProjectID == "proj_a" && m.selectedTopic?.projectID == "proj_a")
        m.selectProject(Self.room)
        #expect(await waitUntil { m.selectedTopicID == Self.old })
    }

    @Test("R5 단건 확인 중 알림이나 직접 고른 대화가 우선")
    func explicitChoiceDuringLookup() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, Self.old)
        m.selectProject("proj_a")
        h.server.plugin("GET", "/projects/\(Self.room)/topics", .ok(Fixture.page([Self.topic("newer", 2)], after: "more")))
        let gate = h.server.gate("GET", "/topics/\(Self.old)")
        defer { gate.open() }
        m.selectProject(Self.room)
        #expect(await waitUntil { !h.server.sent("GET", "/topics/\(Self.old)").isEmpty && m.topics.hasLoadedInitialPage })
        #expect(m.selectedTopicID == nil)
        m.selectTopic("newer")
        gate.open()
        try? await Task.sleep(for: .milliseconds(400))
        #expect(m.selectedTopicID == "newer")
        m.selectProject("proj_a")
        m.selectProject(Self.room)
        #expect(await waitUntil { m.selectedTopicID == "newer" })
    }

    @Test("R6 쓰던 글과 새 주제 글이 남는다")
    func draftsSurviveDetours() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, Self.old)
        m.setDraftText("답글 초안")
        m.switchComposer(toNew: true)
        try #require(m.writingNewTopic)
        m.setTopicStartText("새 주제 초안")
        m.selectProject("proj_a")
        try #require(await waitUntil { m.selectedTopicID != nil })
        #expect(m.draft.text.isEmpty && !m.hasNewTopicDraft)
        try #require(await m.enterHead())
        #expect(await waitUntil { m.selectedTopicID == Self.old })
        #expect(m.draft.text == "답글 초안" && m.hasNewTopicDraft)
        m.switchComposer(toNew: true)
        #expect(m.topicStart?.text == "새 주제 초안")
        try #require(await m.enterFinance(projectID: FinanceScene.projectID))
        m.leaveFinance()
        #expect(await waitUntil { m.selectedTopicID == Self.old && m.writingNewTopic })
        #expect(m.topicStart?.text == "새 주제 초안")
    }

    @Test("R7 다시 켜고 라이트로 들어가도 마지막 대화, 없어진 대화면 첫 대화")
    func lightRestart() async throws {
        let first = await scene(); defer { first.model.shutdown(); first.cleanup() }
        try await enter(first.model, Self.old)
        let prefs = first.settings.dictionaryRepresentation().filter { $0.key.hasPrefix("hejo.controlRoom.") }
        #expect(prefs.count == 1 && !prefs.keys.joined().contains("user_example"))
        for gone in [false, true] {
            let next = await scene(rows: gone ? [Self.topic("newer", 2)] : nil, after: gone ? "more" : nil)
            defer { next.model.shutdown(); next.cleanup() }
            if gone { next.server.plugin("GET", "/topics/\(Self.old)", .error(404, code: "topic_not_found")) }
            for (key, value) in prefs { next.settings.set(value, forKey: key) }
            next.model.installPresentation(settings: PetSettings(defaults: next.settings))
            next.model.presentation.onSwitch = { _ in true }
            try #require(next.model.switchTerminalMode())
            #expect(await waitUntil { next.model.lightReady && next.model.selectedTopicID == (gone ? "newer" : Self.old) })
        }
    }

    @Test("R8 확인 요청이 한 번 실패해도 마지막 대화를 잊지 않는다")
    func temporaryLookupFailure() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, Self.old)
        m.selectProject("proj_a")
        h.server.plugin("GET", "/projects/\(Self.room)/topics", .ok(Fixture.page([Self.topic("newer", 2)], after: "more")))
        h.server.plugin("GET", "/topics/\(Self.old)", .error(503, code: "hermes_unavailable"))
        m.selectProject(Self.room)
        #expect(await waitUntil { m.selectedTopicID == "newer" })
        m.selectProject("proj_a")
        h.server.plugin("GET", "/topics/\(Self.old)", .ok(Self.topic(Self.old, 1)))
        m.selectProject(Self.room)
        #expect(await waitUntil(timeout: .seconds(5)) { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == Self.old)
    }

    @Test("아티팩트와 라이트 창에서 돌아오면 시크릿 대화와 초안이 남는다")
    func secretAcrossDeskAndLight() async throws {
        let h = await scene()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.installPresentation(settings: PetSettings(defaults: h.settings))
        m.presentation.onSwitch = { _ in true }
        try await enter(m, "newer")
        m.selectTopic("hidden")
        m.setDraftText("보내지 않은 글")
        m.deskReturn = (Self.room, "hidden")
        m.selectTopic(Self.old)
        m.restoreDeskReturn()
        m.deskReturn = nil
        #expect(m.selectedTopicID == "hidden")
        try #require(m.switchTerminalMode())
        try #require(await waitUntil { m.lightReady })
        #expect(m.selectedTopicID == "hidden")
        try #require(m.switchTerminalMode())
        #expect(m.selectedTopicID == "hidden")
        #expect(m.draft.text == "보내지 않은 글")
        #expect(m.presentation.lastHeadTopic == Self.old)
    }

    @Test("임시 선택에서 금융을 왕복한 다음에도 복원")
    func temporaryFinance() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, Self.old)
        m.selectProject("proj_a")
        h.server.plugin("GET", "/projects/\(Self.room)/topics", .ok(Fixture.page([Self.topic("newer", 2)], after: "more")))
        h.server.plugin("GET", "/topics/\(Self.old)", .error(503, code: "hermes_unavailable"))
        m.selectProject(Self.room)
        try #require(await waitUntil { m.selectedTopicID == "newer" })
        try #require(await m.enterFinance(projectID: FinanceScene.projectID))
        m.leaveFinance()
        try #require(await waitUntil { m.selectedTopic?.id == "newer" })
        m.selectProject("proj_a")
        h.server.plugin("GET", "/topics/\(Self.old)", .ok(Self.topic(Self.old, 1)))
        m.selectProject(Self.room)
        try #require(await waitUntil { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == Self.old)
    }

    @Test("임시 대화는 개발실·아티팩트·시크릿·보관을 다녀와도 직접 고른 뒤에만 기억한다")
    func temporaryDetours() async throws {
        let h = await scene(); defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try await enter(m, Self.old)
        m.selectProject("proj_a")
        h.server.plugin("GET", "/projects/\(Self.room)/topics", .ok(Fixture.page([Self.topic("newer", 2)], after: "more")))
        h.server.plugin("GET", "/topics/\(Self.old)", .error(503, code: "hermes_unavailable"))
        m.selectProject(Self.room)
        try #require(await waitUntil { m.selectedTopicID == "newer" })
        m.navigation.show(.settings)
        m.navigation.showChat()
        #expect(m.presentation.lastHeadTopic == Self.old)
        for id in ["hidden", "kept", "artifact"] {
            m.deskReturn = (Self.room, "newer")
            let row = try JSONDecoder().decode(Topic.self, from: Data(Self.topic(id, 4, archived: id == "kept", secret: id == "hidden").utf8))
            m.selectTopic(id, known: row, markRead: false)
            #expect(m.selectedTopicID == id)
            m.restoreDeskReturn()
            m.deskReturn = nil
            try #require(await waitUntil { m.selectedTopic?.id == "newer" })
            #expect(m.presentation.lastHeadTopic == Self.old)
        }
        m.selectTopic("newer")
        #expect(m.presentation.lastHeadTopic == "newer")
        m.selectProject("proj_a")
        m.selectProject(Self.room)
        try #require(await waitUntil { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == "newer")
    }
}
